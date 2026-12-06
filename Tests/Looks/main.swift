import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

var checks = 0
func require(_ value: Bool, _ message: String) {
    guard value else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    checks += 1
}
func waitFor(_ message: String, _ predicate: () -> Bool) {
    let end = Date().addingTimeInterval(45)
    while !predicate() {
        require(Date() < end, message)
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
}
func bytes(_ image: CGImage) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    data.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: PhotoLookRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return data
}
func difference(_ first: CGImage, _ second: CGImage) -> Double {
    require(first.width == second.width && first.height == second.height, "comparison dimensions")
    let a = bytes(first), b = bytes(second)
    return zip(a, b).enumerated().filter { $0.offset % 4 != 3 }.reduce(0.0) { $0 + abs(Double($1.element.0) - Double($1.element.1)) } / Double(first.width * first.height * 3)
}
func rejects(_ description: String, _ action: () throws -> Void) {
    do { try action(); require(false, description) } catch { checks += 1 }
}
func writeImage(_ image: CGImage, to url: URL, type: UTType = .png, properties: [String: Any] = [:]) {
    let writer = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, image, properties as CFDictionary)
    require(CGImageDestinationFinalize(writer), "write test image")
}
func digest(_ url: URL) throws -> SHA256.Digest { SHA256.hash(data: try Data(contentsOf: url)) }

let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
let build = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let root = build.appendingPathComponent("look-fixtures-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let context = CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 480 * 4, space: PhotoLookRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
for y in 0..<320 { for x in 0..<480 {
    let r = Double(x)/479, g = Double(y)/319, b = Double((x+y)%480)/479
    context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)); context.fill(CGRect(x: x, y: y, width: 1, height: 1))
} }
let source = root.appendingPathComponent("color.png")
writeImage(context.makeImage()!, to: source)
let renderer = PhotoLookRenderer(), item = MediaItem.read(source)
let base = try renderer.develop(item)
let legacyRecipe = try JSONDecoder().decode(PhotoLookSettings.self, from: Data(#"{"look":"original","amount":1}"#.utf8))
require(legacyRecipe.vignetteCorrection == 0, "old batch logs decode with correction disabled")
let flatContext = CGContext(data: nil, width: 256, height: 192, bitsPerComponent: 8, bytesPerRow: 256*4, space: PhotoLookRenderer.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
flatContext.setFillColor(CGColor(srgbRed: 0.22, green: 0.22, blue: 0.22, alpha: 1)); flatContext.fill(CGRect(x: 0, y: 0, width: 256, height: 192))
let flat = flatContext.makeImage()!
let corrected = try renderer.apply(.init(vignetteCorrection: 1), to: flat)
let flatPixels = bytes(flat), correctedPixels = bytes(corrected)
let centerOffset = (96*256+128)*4
require(abs(Int(correctedPixels[centerOffset])-Int(flatPixels[centerOffset])) <= 1, "de-vignette keeps central exposure unchanged")
require(Int(correctedPixels[0]) > Int(flatPixels[0])+15, "de-vignette lifts corners")
let rightCorner = (255)*4, bottomCorner = (191*256)*4
require(abs(Int(correctedPixels[0])-Int(correctedPixels[rightCorner])) <= 2 && abs(Int(correctedPixels[0])-Int(correctedPixels[bottomCorner])) <= 2, "radial compensation is symmetric")
require(difference(flat, try renderer.apply(.init(vignetteCorrection: 0), to: flat)) == 0, "disabled correction is pixel-identical")
let halfCorrection = try renderer.apply(.init(vignetteCorrection: 0.5), to: flat)
require(difference(flat, halfCorrection) < difference(flat, corrected), "correction strength increases smoothly")
let flatURL = root.appendingPathComponent("flat.png"); writeImage(flat, to: flatURL)
let smallBase = try renderer.develop(MediaItem.read(flatURL), pixels: 128)
let smallCorrected = try renderer.apply(.init(vignetteCorrection: 1), to: smallBase)
let correctedURL = root.appendingPathComponent("corrected.png"); writeImage(corrected, to: correctedURL)
require(difference(smallCorrected, try renderer.develop(MediaItem.read(correctedURL), pixels: 128)) < 2, "correction shape is resolution-independent")
let correctionJPEG = try PhotoJPEGExporter.export(MediaItem.read(flatURL), settings: .init(vignetteCorrection: 0.6), to: root.appendingPathComponent("de-vignette.jpg"))
require(difference(try renderer.apply(.init(vignetteCorrection: 0.6), to: flat), try renderer.develop(MediaItem.read(correctionJPEG.url))) < 4, "correction-only JPG matches preview")
var gallery: [(String, CGImage)] = [("原图", base)]
for look in PhotoLook.allCases where look != .original {
    let settings = PhotoLookSettings(look: look, amount: 1)
    let full = try renderer.apply(settings, to: base)
    require(difference(base, full) > 2, "\(look) visibly changes image")
    require(difference(base, try renderer.apply(.init(look: look, amount: 0), to: base)) == 0, "\(look) zero strength is original")
    let half = try renderer.apply(.init(look: look, amount: 0.5), to: base)
    require(difference(base, half) < difference(base, full), "\(look) half strength is closer to original")
    if look.monochrome {
        let pixels = bytes(full)
        var neutral = true
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[offset]), green = Int(pixels[offset+1]), blue = Int(pixels[offset+2])
            if abs(red-green) > 1 || abs(green-blue) > 1 { neutral = false; break }
        }
        require(neutral, "\(look) neutral monochrome")
    }
    let destination = root.appendingPathComponent("\(look.rawValue).jpg")
    let output = try PhotoJPEGExporter.export(item, settings: settings, to: destination)
    require(output.width == base.width && output.height == base.height, "\(look) original export dimensions")
    let decoded = try renderer.develop(MediaItem.read(destination))
    require(difference(full, decoded) < 4, "\(look) preview/export match within JPEG loss")
    let properties = CGImageSourceCopyPropertiesAtIndex(MediaLoader.source(destination)!, 0, nil)! as NSDictionary
    require(properties[kCGImagePropertyProfileName] as? String == "sRGB IEC61966-2.1" || (properties[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true, "sRGB profile embedded")
    gallery.append((look.title, full))
}
let existing = root.appendingPathComponent("existing.jpg"); try Data("keep".utf8).write(to: existing)
rejects("same-name destination refused") { _ = try PhotoJPEGExporter.export(item, settings: .init(), to: existing) }
require(try Data(contentsOf: existing) == Data("keep".utf8), "existing file untouched")
rejects("original cannot be overwritten") { _ = try PhotoJPEGExporter.export(MediaItem.read(existing), settings: .init(), to: existing) }
rejects("wrong export type refused") { _ = try PhotoJPEGExporter.export(item, settings: .init(), to: root.appendingPathComponent("bad.png")) }
let broken = root.appendingPathComponent("bad.ARW"); try Data("not RAW".utf8).write(to: broken)
let brokenOutput = root.appendingPathComponent("bad.jpg")
rejects("invalid RAW fails without thumbnail fallback") { _ = try PhotoJPEGExporter.export(MediaItem.read(broken), settings: .init(look: .velvia), to: brokenOutput) }
require(!FileManager.default.fileExists(atPath: brokenOutput.path), "failed export leaves no JPG")
require(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".lightlook-export-") }, "temporary files cleaned")

let oriented = root.appendingPathComponent("oriented.jpg")
writeImage(base, to: oriented, type: .jpeg, properties: [kCGImagePropertyOrientation as String: 6, kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: "2026:01:02 03:04:05", kCGImagePropertyExifFNumber as String: 2.8], kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFMake as String: "TEST", kCGImagePropertyTIFFModel as String: "Fixture"], kCGImagePropertyGPSDictionary as String: [kCGImagePropertyGPSLatitude as String: 22.5, kCGImagePropertyGPSLatitudeRef as String: "N", kCGImagePropertyGPSLongitude as String: 114.0, kCGImagePropertyGPSLongitudeRef as String: "E"]])
let orientedOut = root.appendingPathComponent("orientation-export.jpg")
let rotated = try PhotoJPEGExporter.export(MediaItem.read(oriented), settings: .init(look: .positiveFilm), to: orientedOut)
require(rotated.width == 320 && rotated.height == 480, "EXIF orientation is applied to pixels once")
let meta = MediaLoader.metadata(MediaItem.read(orientedOut))
require(meta["date"]?.contains("2026:01:02") == true && meta["aperture"]?.contains("2.8") == true && meta["make"] == "TEST" && meta["location"]?.contains("22.5") == true, "capture time/camera/aperture/GPS retained")
require(MediaLoader.decode(orientedOut, pixels: 1000)?.width == 320, "export no longer rotates on reopening")

// Real CC0 camera files are optional on other machines; --raw requires them here.
for file in ["06-Sony-A7S.ARW", "07-Canon-5D3.DNG"] {
    let url = build.appendingPathComponent("测试素材/\(file)")
    if !FileManager.default.fileExists(atPath: url.path) { require(!CommandLine.arguments.contains("--raw"), "required RAW fixture \(file)"); continue }
    let hash = try digest(url), media = MediaItem.read(url)
    require(media.isRAW, "recognize \(file)")
    guard let raw = CIRAWFilter(imageURL: url) else { require(false, "RAW development supports \(file)"); continue }
    let native = raw.nativeSize, oriented = raw.orientation.rawValue >= 5
    let width = Int(oriented ? native.height : native.width), height = Int(oriented ? native.width : native.height)
    let settings = PhotoLookSettings(look: file.hasSuffix("ARW") ? .sonyFL2 : .leicaNatural, vignetteCorrection: 0.3)
    let preview = try renderer.preview(media, pixels: 1000, settings: settings)
    require(max(preview.width, preview.height) <= 1001, "bounded RAW preview")
    let output = try PhotoJPEGExporter.export(media, settings: settings, to: root.appendingPathComponent(file + ".jpg"))
    require(abs(output.width-width) <= 2 && abs(output.height-height) <= 2, "RAW exports native sensor dimensions rather than embedded preview")
    let decoded = MediaLoader.decode(output.url, pixels: 1000)!
    require(difference(preview, decoded) < 8, "RAW reduced preview matches full-resolution export")
    require(try digest(url) == hash, "RAW bytes unchanged")
    print("RAW \(file): preview \(preview.width)×\(preview.height), export \(output.width)×\(output.height)")
    gallery.append((file, preview))
}

let previous = UserDefaults.standard.object(forKey: "lastFolder")
defer { UserDefaults.standard.set(previous, forKey: "lastFolder") }
let tags = FileTagStore(fileURL: root.appendingPathComponent("state/tags.json"))
let browser = BrowserController(tagStore: tags, restoreLastFolder: false)
browser.allItems = [item, MediaItem.read(oriented), MediaItem(url: root, size: 0, modified: Date(), isDirectory: true), MediaItem(url: root.appendingPathComponent("test.mp4"), size: 0, modified: Date())]
browser.items = browser.allItems; browser.collection.reloadData(); browser.files.reloadData(); browser.select(0)
waitFor("initial look preview") { browser.lookReady }
require(browser.lookPopup.numberOfItems == 16 && browser.exportJPEGButton.isEnabled, "original plus fifteen looks and export available")
require([PhotoLook.sonyFL, .sonyFL2, .sonyFL3, .leicaClassic, .leicaContemporary, .leicaNatural, .leicaVivid].allSatisfy { browser.lookPopup.itemTitles.contains($0.title) }, "Sony FL family and Leica color choices appear in picker")
browser.removeVignette.state = .on; browser.toggleVignette(browser.removeVignette)
waitFor("de-vignette preview") { browser.lookReady }
require(browser.lookSettings.vignetteCorrection == 0.5 && browser.vignetteAmount.isEnabled && browser.compareLook.isEnabled, "correction alone enables preview comparison and strength")
browser.configureFullLookBar()
require(browser.fullRemoveVignette.state == .on, "fullscreen correction switch matches main window")
browser.compareLook.state = .on; browser.compareOriginal(browser.compareLook)
require(browser.displayedLookSettings.vignetteCorrection == 0 && browser.lookSettings.vignetteCorrection == 0.5, "original comparison bypasses correction without losing export settings")
browser.fullRemoveVignette.state = .off; browser.toggleVignette(browser.fullRemoveVignette)
waitFor("disabled de-vignette preview") { browser.lookReady }
require(browser.lookSettings.vignetteCorrection == 0 && browser.removeVignette.state == .off, "fullscreen correction switch updates main settings")
let shortcutPhoto = browser.selected
browser.lookSettings = .init(look: .original, amount: 0.73); browser.comparingOriginal = true
require(browser.handleLookShortcut(125, modifiers: .option, isARepeat: false), "Option down is handled")
require(browser.lookSettings == .init(look: .classicChrome, amount: 0.73) && !browser.comparingOriginal && browser.selected == shortcutPhoto, "shortcut advances filter, retains strength and photo, and leaves original comparison")
require(browser.handleLookShortcut(125, modifiers: .option, isARepeat: true) && browser.lookSettings.look == .classicChrome, "holding shortcut does not repeat or navigate photos")
require(browser.handleLookShortcut(126, modifiers: .option, isARepeat: false) && browser.lookSettings.look == .original, "Option up selects previous look")
require(browser.handleLookShortcut(126, modifiers: .option, isARepeat: false) && browser.lookSettings.look == .leicaVivid, "previous look wraps from original to last")
require(browser.handleLookShortcut(125, modifiers: .option, isARepeat: false) && browser.lookSettings.look == .original, "next look wraps back to original")
for modifiers: NSEvent.ModifierFlags in [[], [.option,.command], [.option,.control], [.option,.shift]] {
    require(!browser.handleLookShortcut(125, modifiers: modifiers, isARepeat: false), "other arrow modifiers do not change filters")
}
require(!browser.handleLookShortcut(123, modifiers: .option, isARepeat: false) && !browser.handleLookShortcut(124, modifiers: .option, isARepeat: false), "Option left and right retain photo navigation")
browser.lookSettings.amount = 1
browser.lookPopup.selectItem(at: 1); browser.changeLook(browser.lookPopup)
browser.lookPopup.selectItem(at: 7); browser.changeLook(browser.lookPopup)
waitFor("latest look wins") { browser.lookReady }
require(browser.lookSettings.look == .highContrastBW, "rapid filter switching keeps newest choice")
require(difference(try renderer.apply(.init(look: .highContrastBW), to: base), browser.previewImage!.cgImage(forProposedRect: nil, context: nil, hints: nil)!) < 1, "stale color preview cannot replace latest monochrome")
browser.compareLook.state = .on; browser.compareOriginal(browser.compareLook)
waitFor("original comparison") { browser.lookReady }
require(browser.lookSettings.look == .highContrastBW && browser.displayedLookSettings.look == .original, "comparison retains export recipe")
browser.configureFullLookBar()
require(browser.fullLookPopup.indexOfSelectedItem == 7 && browser.fullCompareLook.state == .on, "fullscreen controls synchronized")
browser.select(1)
waitFor("selection invalidates old preview") { browser.lookReady }
require(!browser.comparingOriginal && browser.previewImage?.size == NSSize(width: 320, height: 480), "photo change resets comparison and rejects stale dimensions")
let fullWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .titled, backing: .buffered, defer: false)
fullWindow.isReleasedWhenClosed = false; browser.fullWindow = fullWindow
browser.setZoom(true)
waitFor("100 percent filtered rendering") { browser.fullImage != nil }
require(browser.fullCanvas.image?.size == NSSize(width: 320, height: 480), "100 percent view retains filtered original dimensions")
let fullPhoto = browser.selected
require(browser.handleLookShortcut(125, modifiers: .option, isARepeat: false), "filter shortcut works in fullscreen")
waitFor("fullscreen shortcut rerenders full resolution") { browser.lookReady && browser.fullImage != nil }
require(browser.lookSettings.look == .bleachBypass && browser.fullCanvas.actualSize && browser.selected == fullPhoto && browser.fullLookPopup.indexOfSelectedItem == 8, "fullscreen shortcut synchronizes picker and retains 100 percent and current photo")
let fullCG = browser.fullImage!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
require(difference(try renderer.apply(browser.lookSettings, to: renderer.develop(MediaItem.read(oriented))), fullCG) < 1, "fullscreen shortcut displays the newly selected look at original size")
browser.fullWindow = nil; fullWindow.close()
browser.select(2)
require(!browser.lookPopup.isEnabled && !browser.exportJPEGButton.isEnabled, "folder cannot filter or export")
require(!browser.handleLookShortcut(125, modifiers: .option, isARepeat: false), "folder does not activate filter shortcut")
browser.select(3)
require(!browser.lookPopup.isEnabled && !browser.exportJPEGButton.isEnabled, "video cannot filter or export")
require(!browser.handleLookShortcut(125, modifiers: .option, isARepeat: false), "video does not activate filter shortcut")
browser.select(0); waitFor("return to photo") { browser.lookReady }
browser.fileOperationRunning = true; browser.updateLookControls()
require(!browser.exportJPEGButton.isEnabled, "export blocked during file batch")
browser.fileOperationRunning = false
browser.adoptSelection(IndexSet([0,1]), primary: 1)
require(browser.selectedURLs.count == 2 && browser.files.selectedRowIndexes.count == 2 && browser.collection.selectionIndexPaths.count == 2, "multiple selection synchronizes grid and list")
require(browser.selectedPhotos.count == 2 && browser.exportJPEGButton.title.contains("2"), "batch button counts photos")
let group = browser.selectedURLs
require(browser.handleLookShortcut(125, modifiers: .option, isARepeat: false) && browser.selectedURLs == group && browser.selectedPhotos.count == 2, "filter shortcut preserves batch selection")
browser.mode.selectedSegment = 1; browser.switchBrowserMode()
require(browser.selectedURLs.count == 2 && browser.files.selectedRowIndexes.count == 2, "view mode switch preserves selection")
browser.sort.selectItem(at: 1); browser.filterItems()
require(browser.selectedURLs.count == 2, "sort preserves selection by URL")
browser.sort.selectItem(at: 0); browser.filterItems()
let colorIndex = browser.items.firstIndex { $0.url == source }!
let orientedIndex = browser.items.firstIndex { $0.url == oriented }!
browser.files.selectRowIndexes(IndexSet([colorIndex,orientedIndex]), byExtendingSelection: false)
browser.tableViewSelectionDidChange(Notification(name: NSTableView.selectionDidChangeNotification, object: browser.files))
require(browser.selectedPhotos.count == 2, "native table callback adopts all selected rows")
browser.mode.selectedSegment = 0; browser.switchBrowserMode()
browser.collection.selectionIndexPaths = [IndexPath(item: colorIndex, section: 0)]
browser.collectionView(browser.collection, didDeselectItemsAt: [IndexPath(item: orientedIndex, section: 0)])
require(browser.selectedURLs == [source], "native collection deselection removes only deselected item")
browser.collection.selectionIndexPaths = [IndexPath(item: colorIndex, section: 0), IndexPath(item: orientedIndex, section: 0)]
browser.collectionView(browser.collection, didSelectItemsAt: [IndexPath(item: orientedIndex, section: 0)])
require(browser.selectedURLs.count == 2 && browser.selected == oriented, "native collection callback keeps group and previews most recent photo")
browser.select(orientedIndex)
require(browser.selectedURLs == [oriented], "plain navigation collapses multi-selection even at current preview")
browser.collection.selectAll(nil)
require(browser.selectedURLs.count == 4 && browser.selectedPhotos.count == 2 && browser.exportJPEGButton.isEnabled, "select all includes items but batch exports photos only")
browser.search.stringValue = "color"; browser.filterItems()
require(browser.selectedURLs == [source] && browser.selectedPhotos.count == 1, "search removes hidden selections from export")
browser.search.stringValue = ""; browser.filterItems()
let extra = root.appendingPathComponent("a-color.png")
try FileManager.default.copyItem(at: source, to: extra)
browser.allItems.append(MediaItem.read(extra)); browser.filterItems()
let chosenIndexes = IndexSet(browser.items.indices.filter { [source, oriented].contains(browser.items[$0].url) })
browser.adoptSelection(chosenIndexes, primary: browser.items.firstIndex { $0.url == oriented }!)
browser.search.stringValue = "color"; browser.filterItems()
require(browser.selectedURLs == [source] && browser.selected == source, "hiding primary retains chosen photo without adding the first unselected search result")
browser.allItems.removeAll { $0.url == extra }; browser.search.stringValue = ""; browser.filterItems()
browser.adoptSelection(IndexSet(), primary: nil)
require(browser.selected == nil && browser.selectedURLs.isEmpty && !browser.exportJPEGButton.isEnabled, "deselect all clears preview and export")
browser.select(browser.items.firstIndex { $0.url == source }!)
waitFor("selected photo preview after group changes") { browser.lookReady }
browser.window?.setFrame(NSRect(x: 0, y: 0, width: 960, height: 620), display: false)
browser.window?.contentView?.layoutSubtreeIfNeeded()
let content = browser.window!.contentView!
let controls = browser.lookPopup.convert(browser.lookPopup.bounds, to: content)
let exportFrame = browser.exportJPEGButton.convert(browser.exportJPEGButton.bounds, to: content)
require(controls.width > 150 && controls.minX >= 0 && controls.maxX <= content.bounds.maxX+1 && controls.minY >= 0, "filter choice fits minimum window width")
require(exportFrame.minY >= 0 && exportFrame.maxY <= content.bounds.maxY && browser.metadata.enclosingScrollView!.bounds.height >= 39, "export and metadata remain usable at minimum window height")
browser.window?.setFrame(NSRect(x: 0, y: 0, width: 1280, height: 820), display: false)
content.layoutSubtreeIfNeeded()
if let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
    content.cacheDisplay(in: content.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: build.appendingPathComponent("looks-main-window.png"))
}
browser.openFullscreen()
require(browser.fullWindow != nil && !browser.fullLookBar.isHidden, "actual fullscreen builds filter bar")
if let fullContent = browser.fullWindow?.contentView {
    fullContent.layoutSubtreeIfNeeded()
    let rect = browser.fullLookBar.convert(browser.fullLookBar.bounds, to: fullContent)
    require(rect.width > 200 && rect.minX >= 0 && rect.maxX <= fullContent.bounds.maxX && rect.minY >= 0, "fullscreen filter bar fits screen")
    if let bitmap = fullContent.bitmapImageRepForCachingDisplay(in: fullContent.bounds) {
        fullContent.cacheDisplay(in: fullContent.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: build.appendingPathComponent("looks-fullscreen.png"))
    }
}
browser.closeFullscreen()
let uiOutput = root.appendingPathComponent("ui-batch", isDirectory: true)
try FileManager.default.createDirectory(at: uiOutput, withIntermediateDirectories: true)
browser.runBatchLookExport([PhotoExportInput(item), PhotoExportInput(MediaItem.read(oriented))], settings: .init(look: .leicaContemporary, amount: 0.6), destination: uiOutput)
require(browser.fileOperationRunning && !browser.exportJPEGButton.isEnabled, "batch UI locks file actions and opens progress")
waitFor("batch UI completion") { !browser.fileOperationRunning }
require(try FileManager.default.contentsOfDirectory(atPath: uiOutput.path).filter { $0.hasSuffix(".jpg") }.count == 2, "batch UI exports selected photos and completes progress")
let uiReports = tags.fileURL.deletingLastPathComponent().appendingPathComponent("Exports")
let uiLog = try FileManager.default.contentsOfDirectory(at: uiReports, includingPropertiesForKeys: nil).first!
let uiReport = try JSONDecoder().decode(PhotoBatchExportReport.self, from: Data(contentsOf: uiLog))
require(uiReport.settings == .init(look: .leicaContemporary, amount: 0.6) && uiReport.successes.count == 2, "batch UI records the frozen common recipe")
if let sheet = browser.window?.attachedSheet { browser.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
browser.window?.delegate = nil; browser.window?.close()

// A batch freezes one recipe, handles colliding names and records partial results.
let inputsFolder = root.appendingPathComponent("other", isDirectory: true)
try FileManager.default.createDirectory(at: inputsFolder, withIntermediateDirectories: true)
let duplicate = inputsFolder.appendingPathComponent(source.lastPathComponent)
try FileManager.default.copyItem(at: source, to: duplicate)
let outputFolder = root.appendingPathComponent("batch-output", isDirectory: true)
try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
let recipe = PhotoLookSettings(look: .sonyFL3, amount: 0.73, vignetteCorrection: 0.4)
let collision = outputFolder.appendingPathComponent("color-sonyFL3.jpg")
try Data("preserve existing output".utf8).write(to: collision)
let originalHash = try digest(source)
let batch = try PhotoBatchExporter.run([item, MediaItem.read(broken), MediaItem.read(duplicate), MediaItem.read(oriented)].map { PhotoExportInput($0) }, settings: recipe, destination: outputFolder, reportsDirectory: root.appendingPathComponent("reports"))
require(batch.0.successes.count == 3 && batch.0.failures.count == 1 && batch.0.remaining == 0, "invalid RAW does not stop other batch photos")
require(try Data(contentsOf: collision) == Data("preserve existing output".utf8), "batch preserves preexisting destination")
require(Set(batch.0.successes.map { $0.destination.lastPathComponent }).count == 3 && batch.0.successes.contains { $0.destination.lastPathComponent == "color-sonyFL3 (2).jpg" } && batch.0.successes.contains { $0.destination.lastPathComponent == "color-sonyFL3 (3).jpg" }, "same source names across folders receive unique numbering")
require(batch.0.successes.last?.width == 320 && batch.0.successes.last?.height == 480, "batch preserves each image's own orientation and dimensions")
let report = try JSONDecoder().decode(PhotoBatchExportReport.self, from: Data(contentsOf: batch.1))
require(report.settings == recipe && report.successes.count == 3 && report.failures.first?.source == broken, "batch log stores exact shared recipe and failure source")
require(difference(try renderer.apply(recipe, to: base), try renderer.develop(MediaItem.read(batch.0.successes[0].destination))) < 4, "batch applies frozen strength and filter to JPEG pixels")
require(try digest(source) == originalHash, "batch leaves source bytes untouched")
let cancel = Progress(totalUnitCount: 3)
let stopped = try PhotoBatchExporter.run([item, MediaItem.read(duplicate), MediaItem.read(oriented)].map { PhotoExportInput($0) }, settings: .init(look: .leicaClassic), destination: outputFolder, reportsDirectory: root.appendingPathComponent("reports"), cancellation: cancel) { done, _ in if done == 1 { cancel.cancel() } }
require(stopped.0.cancelled && stopped.0.successes.count == 1 && stopped.0.remaining == 2, "cancel preserves completed JPG and skips remaining photos")
let staleInput = PhotoExportInput(MediaItem.read(duplicate))
try FileManager.default.removeItem(at: duplicate); try Data(contentsOf: source).write(to: duplicate)
let stale = try PhotoBatchExporter.run([staleInput], settings: .init(look: .leicaVivid), destination: outputFolder, reportsDirectory: root.appendingPathComponent("reports"))
require(stale.0.successes.isEmpty && stale.0.failures.count == 1, "batch refuses source replaced after selection")
let staleTagInput = PhotoExportInput(MediaItem.read(duplicate), expectedIdentity: try TaggedFileIdentity.capture(source))
let staleTag = try PhotoBatchExporter.run([staleTagInput], settings: recipe, destination: outputFolder, reportsDirectory: root.appendingPathComponent("reports"))
require(staleTag.0.failures.count == 1 && staleTag.0.successes.isEmpty, "tag review cannot export a replacement file at a stale tagged path")
rejects("batch refuses unavailable destination") { _ = try PhotoBatchExporter.run([PhotoExportInput(item)], settings: recipe, destination: root.appendingPathComponent("missing"), reportsDirectory: root.appendingPathComponent("reports")) }
rejects("unwritable log prevents batch before writing images") { _ = try PhotoBatchExporter.run([PhotoExportInput(item)], settings: recipe, destination: outputFolder, reportsDirectory: existing) }

let sheet = NSImage(size: NSSize(width: 900, height: ceil(Double(gallery.count)/3)*240))
sheet.lockFocus(); NSColor(calibratedWhite: 0.08, alpha: 1).setFill(); NSRect(origin: .zero, size: sheet.size).fill()
for (i, entry) in gallery.enumerated() {
    let x = CGFloat(i%3)*300, y = sheet.size.height-CGFloat(i/3+1)*240
    let image = NSImage(cgImage: entry.1, size: NSSize(width: entry.1.width, height: entry.1.height))
    let scale = min(280/image.size.width, 200/image.size.height)
    image.draw(in: NSRect(x: x+(300-image.size.width*scale)/2, y: y+32, width: image.size.width*scale, height: image.size.height*scale))
    entry.0.draw(at: NSPoint(x: x+12, y: y+10), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white])
}
sheet.unlockFocus()
try NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: build.appendingPathComponent("look-contact-sheet.png"))
print("PASS: \(checks) assertions, image/export guards and AppKit filter integration")
