import AppKit

var checks = 0
func require(_ value: Bool, _ message: String) {
    guard value else { fputs("FAIL: \(message)\n", stderr); exit(1) }; checks += 1
}
func rejects(_ title: String, _ operation: () throws -> Void) {
    do { try operation(); require(false, title) } catch { checks += 1 }
}
func waitFor(_ title: String, _ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(15)
    while !predicate() {
        require(Date() < deadline, title)
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
}
let fm = FileManager.default
let app = NSApplication.shared; app.setActivationPolicy(.prohibited)
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).appendingPathComponent("raw-pair-fixtures-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }
func directory(_ path: String) throws -> URL {
    let url = root.appendingPathComponent(path, isDirectory: true)
    try fm.createDirectory(at: url, withIntermediateDirectories: true); return url
}
func file(_ url: URL, _ text: String = "unchanged fixture bytes") throws -> URL { try Data(text.utf8).write(to: url); return url }
let album = try directory("Album"), raw = try directory("Album/RAW")
for name in ["DSC0001.JPG", "dsc0002.JpEg", "éclair.jpg", ".hidden.JPG", "DSC0005-edit.jpg"] { _ = try file(album.appendingPathComponent(name)) }
for name in ["DSC0001.ARW", "DSC0001.DNG", "DSC0002.DNG", "e\u{301}clair.RAF", ".hidden.ARW", "DSC0003.ARW", "DSC0004.NEF", "DSC0005.CR3", "only.ARW", "fake.DNG"] { _ = try file(raw.appendingPathComponent(name)) }
let nestedJPG = try directory("Album/nested"), nestedRAW = try directory("Album/RAW/nested")
_ = try file(nestedJPG.appendingPathComponent("only.jpg")); _ = try file(nestedRAW.appendingPathComponent("nested.ARW"))
_ = try directory("Album/fake.jpg")
_ = try file(raw.appendingPathComponent("not-RAW.txt")); _ = try file(raw.appendingPathComponent("video.mp4"))
let link = raw.appendingPathComponent("link.ARW")
try fm.createSymbolicLink(at: link, withDestinationURL: raw.appendingPathComponent("DSC0003.ARW"))
let defaults = OrphanRawScanner.defaults(for: album)
require(defaults.jpg == album && defaults.raw == raw, "album defaults to JPG parent and RAW child")
require(OrphanRawScanner.defaults(for: raw).jpg == album, "opening RAW defaults JPG folder to its parent")
let plan = try OrphanRawScanner.scan(jpgFolder: album, rawFolder: raw)
let expected: Set<String> = ["DSC0003.ARW", "DSC0004.NEF", "DSC0005.CR3", "only.ARW", "fake.DNG"]
require(Set(plan.candidates.map { $0.url.lastPathComponent }) == expected, "exact stems match JPG/JPEG case-insensitively; renamed JPEG does not match")
require(plan.rawCount == 10 && plan.jpgCount == 5, "scan counts regular RAW only, skips RAW symlinks and nested files")
require(!plan.candidates.contains { $0.url.lastPathComponent.contains("clair") }, "Unicode canonical normalization pairs composed and decomposed stems")
require(plan.candidates.contains { $0.url.lastPathComponent == "only.ARW" }, "nested JPG does not silently expand the selected comparison scope")
require(plan.candidates.contains { $0.url.lastPathComponent == "fake.DNG" }, "directory with JPG suffix is not a corresponding photograph")

let mixed = try directory("Mixed")
_ = try file(mixed.appendingPathComponent("one.ARW")); _ = try file(mixed.appendingPathComponent("ONE.jpeg"))
_ = try file(mixed.appendingPathComponent("two.DNG")); _ = try file(mixed.appendingPathComponent("café.ARW")); _ = try file(mixed.appendingPathComponent("cafe.jpg"))
require(OrphanRawScanner.defaults(for: mixed).raw == mixed, "same-folder RAW/JPG layout defaults correctly")
let sameFolder = try OrphanRawScanner.scan(jpgFolder: mixed, rawFolder: mixed)
require(Set(sameFolder.candidates.map { $0.url.lastPathComponent }) == ["two.DNG", "café.ARW"], "same-folder pairing works without collapsing distinct accented stems")
let links = try directory("Links")
_ = try file(links.appendingPathComponent("protected.ARW"))
try fm.createSymbolicLink(at: links.appendingPathComponent("protected.JPG"), withDestinationURL: album.appendingPathComponent("DSC0001.JPG"))
require(try OrphanRawScanner.scan(jpgFolder: links, rawFolder: links).candidates.isEmpty, "JPEG symlink protects corresponding RAW")
rejects("missing JPG directory aborts scan") { _ = try OrphanRawScanner.scan(jpgFolder: root.appendingPathComponent("missing"), rawFolder: raw) }

let tags = FileTagStore(fileURL: root.appendingPathComponent("state/tags.json"))
let chosen = raw.appendingPathComponent("only.ARW"), already = raw.appendingPathComponent("DSC0005.CR3")
_ = try tags.toggle(.chosen, url: chosen); _ = try tags.toggle(.pendingDelete, url: already)
let replaced = raw.appendingPathComponent("DSC0004.NEF")
_ = try tags.toggle(.pendingDelete, url: replaced)
// Changes made after preview must not expand or apply stale confirmation.
_ = try file(album.appendingPathComponent("DSC0003.JPG"))
try fm.moveItem(at: replaced, to: root.appendingPathComponent("old-DSC0004.NEF"))
_ = try file(replaced, "replacement bytes")
let unconfirmed = try file(raw.appendingPathComponent("new.CR2"))
let checked = try OrphanRawScanner.recheck(plan)
require(checked.files.count == 3 && checked.skipped.count == 2, "recheck skips newly restored JPG and replaced RAW")
require(!checked.files.contains { $0.url == unconfirmed }, "RAW added after confirmation preview is not included")
let tagged = try tags.add(.pendingDelete, to: checked.files)
require(tagged.added == 2 && tagged.alreadyPresent == 1 && tagged.failures.isEmpty, "bulk tag adds missing tags and preserves existing pending tags")
require(tags.flags(for: chosen) == [.chosen,.pendingDelete], "bulk tagging preserves chosen tag")
require(tags.flags(for: replaced).isEmpty && tags.flags(for: unconfirmed).isEmpty, "replacement and unconfirmed RAW do not inherit tags")
let repeated = try tags.add(.pendingDelete, to: checked.files)
require(repeated.added == 0 && repeated.alreadyPresent == 3, "repeated scan/tag is idempotent, never toggles pending off")
let restored = FileTagStore(fileURL: tags.fileURL)
require(restored.flags(for: chosen) == [.chosen,.pendingDelete], "bulk labels survive restart")
for candidate in checked.files { require(try String(contentsOf: candidate.url, encoding: .utf8) == "unchanged fixture bytes", "RAW bytes unchanged") }

var failWrite = false
let guarded = FileTagStore(fileURL: root.appendingPathComponent("guarded.json"), writer: { data, url in
    if failWrite { throw FileActionError.message("injected write failure") }; try data.write(to: url, options: .atomic)
})
_ = try guarded.toggle(.chosen, url: chosen); failWrite = true
rejects("bulk persistence failure") { _ = try guarded.add(.pendingDelete, to: checked.files) }
require(guarded.flags(for: chosen) == [.chosen] && guarded.flags(for: already).isEmpty, "failed atomic save applies no partial labels in memory")
let staleFile = try file(mixed.appendingPathComponent("stale.ARW"))
let staleRecord = TaggedFile(id: UUID(), url: staleFile, identity: try TaggedFileIdentity.capture(staleFile), tags: [])
try fm.moveItem(at: staleFile, to: root.appendingPathComponent("stale-away.ARW")); _ = try file(staleFile, "new")
require(try tags.add(.pendingDelete, to: [staleRecord]).failures.count == 1 && tags.flags(for: staleFile).isEmpty, "last-moment source replacement is rejected at tag commit")

let browser = BrowserController(tagStore: tags, restoreLastFolder: false)
let confirmation = browser.makeOrphanRawConfirmation(plan)
require(confirmation.buttons[0].title == "取消" && confirmation.buttons[0].keyEquivalent == "\r" && confirmation.buttons[1].keyEquivalent.isEmpty, "Return defaults to cancel, not bulk marking")
require(confirmation.informativeText.contains(album.path) && confirmation.informativeText.contains(raw.path) && confirmation.informativeText.contains("不会移动或删除"), "confirmation discloses exact directories and label-only action")
let noJPG = try directory("NoJPG"); _ = try file(noJPG.appendingPathComponent("single.ARW"))
let emptyPlan = try OrphanRawScanner.scan(jpgFolder: noJPG, rawFolder: noJPG)
let emptyWarning = browser.makeOrphanRawConfirmation(emptyPlan)
require(emptyWarning.alertStyle == .warning && emptyWarning.informativeText.contains("没有找到 JPG/JPEG"), "zero-JPG directory is explicitly called out before confirming all RAW")
let beforeCancel = try Data(contentsOf: tags.fileURL)
browser.handleOrphanRawConfirmation(plan, response: .alertFirstButtonReturn)
let afterCancel = try Data(contentsOf: tags.fileURL)
require(!browser.fileOperationRunning && afterCancel == beforeCancel, "cancel performs no label writes")
browser.scanOrphanRawFiles(jpg: album, raw: raw)
waitFor("read-only scan presents confirmation") { !browser.fileOperationRunning && browser.window?.attachedSheet != nil }
require(try Data(contentsOf: tags.fileURL) == beforeCancel, "scanning alone never adds tags")
if let sheet = browser.window?.attachedSheet { browser.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
_ = try tags.toggle(.pendingDelete, url: raw.appendingPathComponent("fake.DNG"))
browser.handleOrphanRawConfirmation(plan, response: .alertSecondButtonReturn)
require(browser.fileOperationRunning, "positive confirmation starts recheck and marking")
waitFor("confirmed batch marking finishes") { !browser.fileOperationRunning }
require(tags.flags(for: raw.appendingPathComponent("fake.DNG")).contains(.pendingDelete) && tags.flags(for: chosen).contains(.chosen), "explicit confirmation adds pending labels while preserving chosen")
require(tags.flags(for: unconfirmed).isEmpty && tags.flags(for: replaced).isEmpty, "UI confirmation also honors original candidate identities and scope")
require(plan.candidates.allSatisfy { fm.fileExists(atPath: $0.url.path) }, "confirmed tagging does not move or delete any RAW")
if let sheet = browser.window?.attachedSheet { browser.window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
browser.window?.delegate = nil; browser.window?.close()

let replaceRoot = try directory("ReplaceDirectory"), jpgDirectory = try directory("ReplaceDirectory/JPG"), rawDirectory = try directory("ReplaceDirectory/RAW")
_ = try file(rawDirectory.appendingPathComponent("one.ARW"))
let directoryPlan = try OrphanRawScanner.scan(jpgFolder: jpgDirectory, rawFolder: rawDirectory)
try fm.moveItem(at: jpgDirectory, to: replaceRoot.appendingPathComponent("JPG-old")); try fm.createDirectory(at: jpgDirectory, withIntermediateDirectories: false)
rejects("replaced comparison directory rejects stale confirmation") { _ = try OrphanRawScanner.recheck(directoryPlan) }
print("PASS: \(checks) assertions; pairing, scope, recheck, atomic tags, cancellation and confirmation UI")
