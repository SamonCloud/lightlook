import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Darwin

// These are original approximations inspired by camera looks, not manufacturer LUTs.
enum PhotoLook: String, CaseIterable, Codable {
    case original, classicChrome, classicNegative, velvia, acros
    case positiveFilm, negativeFilm, highContrastBW, bleachBypass
    case sonyFL, sonyFL2, sonyFL3
    case leicaClassic, leicaContemporary, leicaNatural, leicaVivid

    var title: String {
        switch self {
        case .original: return "原图"
        case .classicChrome: return "富士 · 经典正片"
        case .classicNegative: return "富士 · 经典负片"
        case .velvia: return "富士 · 鲜艳"
        case .acros: return "富士 · ACROS 黑白"
        case .positiveFilm: return "理光 · 正片"
        case .negativeFilm: return "理光 · 负片"
        case .highContrastBW: return "理光 · 高反差黑白"
        case .bleachBypass: return "理光 · 漂白旁路"
        case .sonyFL: return "索尼 · FL"
        case .sonyFL2: return "索尼 · FL2"
        case .sonyFL3: return "索尼 · FL3"
        case .leicaClassic: return "徕卡 · Classic 经典"
        case .leicaContemporary: return "徕卡 · Contemporary 当代"
        case .leicaNatural: return "徕卡 · Natural 自然"
        case .leicaVivid: return "徕卡 · Vivid 鲜艳"
        }
    }
    var detail: String {
        switch self {
        case .original: return "系统解码后的原始色彩"
        case .classicChrome: return "低饱和、冷色阴影，适合纪实与街拍"
        case .classicNegative: return "暖高光、青绿阴影，带负片色彩反差"
        case .velvia: return "鲜明色彩与较强反差，适合风光"
        case .acros: return "细腻灰阶与柔和高光的黑白风格"
        case .positiveFilm: return "浓郁色彩、深沉暗部的正片风格"
        case .negativeFilm: return "暖色、柔和反差与轻微褪色"
        case .highContrastBW: return "深黑、明亮高光，突出街头光影"
        case .bleachBypass: return "低饱和、高反差，带冷调金属质感"
        case .sonyFL: return "沉静色彩、鲜明反差，突出蓝天与绿意"
        case .sonyFL2: return "克制色彩与较强反差，呈现怀旧氛围"
        case .sonyFL3: return "清澈色彩与柔和反差，画面明快轻盈"
        case .leicaClassic: return "暖调、低饱和与较强反差的经典电影感"
        case .leicaContemporary: return "明亮暗部、自然色彩与轻微红调"
        case .leicaNatural: return "柔和饱和度、平顺灰阶与适度反差"
        case .leicaVivid: return "浓郁色彩与鲜明反差，突出画面张力"
        }
    }
    var monochrome: Bool { self == .acros || self == .highContrastBW }
}

struct PhotoLookSettings: Equatable, Codable {
    var look: PhotoLook = .original
    var amount: Double = 1
    var vignetteCorrection: Double = 0
    init(look: PhotoLook = .original, amount: Double = 1, vignetteCorrection: Double = 0) {
        self.look = look; self.amount = amount; self.vignetteCorrection = vignetteCorrection
    }
    private enum CodingKeys: String, CodingKey { case look, amount, vignetteCorrection }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        look = try values.decode(PhotoLook.self, forKey: .look)
        amount = try values.decode(Double.self, forKey: .amount)
        vignetteCorrection = try values.decodeIfPresent(Double.self, forKey: .vignetteCorrection) ?? 0
    }
    var correctionText: String { vignetteCorrection > 0 ? " · 去暗角 \(Int((vignetteCorrection * 100).rounded()))%" : "" }
}

enum PhotoLookError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

final class PhotoLookRenderer {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let context = CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace, .cacheIntermediates: false])
    private var previewKey: String?
    private var previewBase: CGImage?
    private static let cubes: [PhotoLook: Data] = Dictionary(uniqueKeysWithValues: PhotoLook.allCases.filter { $0 != .original }.map { ($0, cube($0)) })

    // Only used on the serial preview queue; retain one developed preview, not a RAW library.
    func preview(_ item: MediaItem, pixels: Int, settings: PhotoLookSettings) throws -> CGImage {
        let values = try item.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = "\(item.url.path):\(values.fileSize ?? 0):\(values.contentModificationDate?.timeIntervalSince1970 ?? 0):\(pixels)"
        if previewKey != key {
            previewBase = nil; previewKey = nil
            let image = try develop(item, pixels: pixels)
            previewBase = image; previewKey = key
        }
        return try apply(settings, to: previewBase!)
    }

    func develop(_ item: MediaItem, pixels: Int? = nil) throws -> CGImage {
        guard !item.isVideo, !item.isDirectory else { throw PhotoLookError.message("请选择一张照片。") }
        let image: CIImage
        if item.isRAW {
            guard let raw = CIRAWFilter(imageURL: item.url) else {
                throw PhotoLookError.message("系统 RAW 引擎无法显影此文件。该机型或压缩模式可能尚不受支持；滤镜和导出不会使用内嵌缩略图代替 RAW。")
            }
            raw.isDraftModeEnabled = false
            if let pixels { raw.scaleFactor = Float(min(1, Double(pixels) / max(raw.nativeSize.width, raw.nativeSize.height))) }
            guard let output = raw.outputImage else { throw PhotoLookError.message("RAW 显影失败，请检查相机机型是否受 macOS 支持。") }
            image = output
        } else {
            guard let cg = MediaLoader.decode(item.url, pixels: pixels ?? 100000) else { throw PhotoLookError.message("系统无法解码此图片。") }
            image = CIImage(cgImage: cg)
        }
        var sized = image
        if let pixels, max(image.extent.width, image.extent.height) > Double(pixels) {
            let scale = Double(pixels) / max(image.extent.width, image.extent.height)
            sized = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return try render(sized)
    }

    func apply(_ settings: PhotoLookSettings, to base: CGImage) throws -> CGImage {
        let correction = min(1, max(0, settings.vignetteCorrection))
        guard (settings.look != .original && settings.amount > 0) || correction > 0 else { return base }
        var input = CIImage(cgImage: base)
        let extent = input.extent
        if correction > 0 {
            // Radial exposure compensation in image-relative coordinates: same shape at every resolution.
            let radius = hypot(extent.width, extent.height) * 0.5
            guard let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: extent.midX, y: extent.midY),
                "inputRadius0": radius * 0.12, "inputRadius1": radius,
                "inputColor0": CIColor(red: 0, green: 0, blue: 0),
                "inputColor1": CIColor(red: 1, green: 1, blue: 1)
            ])?.outputImage else { throw PhotoLookError.message("无法生成去暗角校正。") }
            let brighter = input.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: correction * 1.5])
            input = brighter.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: input, kCIInputMaskImageKey: gradient.cropped(to: extent)])
        }
        var output = input
        if settings.look != .original, settings.amount > 0 {
            guard let cube = Self.cubes[settings.look], let filter = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
                kCIInputImageKey: input, "inputCubeDimension": 33, "inputCubeData": cube, "inputColorSpace": Self.colorSpace
            ]), let colored = filter.outputImage else { throw PhotoLookError.message("无法加载滤镜。") }
            let amount = min(1, max(0, settings.amount))
            output = amount >= 1 ? colored : colored.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: input, kCIInputTimeKey: 1 - amount])
        }
        return try render(output.cropped(to: extent))
    }

    private func render(_ image: CIImage) throws -> CGImage {
        guard !image.extent.isEmpty, !image.extent.isInfinite,
              let result = context.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: Self.colorSpace) else {
            throw PhotoLookError.message("图片渲染失败，可能内存不足或文件无法解码。")
        }
        return result
    }

    private static func cube(_ look: PhotoLook) -> Data {
        var values = [Float](); values.reserveCapacity(33 * 33 * 33 * 4)
        for b in 0..<33 { for g in 0..<33 { for r in 0..<33 {
            let result = color(Double(r)/32, Double(g)/32, Double(b)/32, look: look)
            values += [Float(result.0), Float(result.1), Float(result.2), 1]
        } } }
        return values.withUnsafeBytes { Data($0) }
    }

    private static func color(_ r: Double, _ g: Double, _ b: Double, look: PhotoLook) -> (Double, Double, Double) {
        let luma = 0.2126*r + 0.7152*g + 0.0722*b
        var saturation = 1.0, contrast = 1.0, lift = 0.0, ceiling = 1.0
        var warmth = 0.0, coolShadow = 0.0, greenShift = 0.0
        var greenBoost = 0.0, blueBoost = 0.0, redTint = 0.0
        switch look {
        case .original: return (r, g, b)
        case .classicChrome: saturation = 0.72; contrast = 1.12; lift = 0.018; ceiling = 0.975; warmth = 0.009; coolShadow = 0.032; greenShift = 0.018
        case .classicNegative: saturation = 0.9; contrast = 1.23; lift = 0.012; ceiling = 0.98; warmth = 0.042; coolShadow = 0.045; greenShift = 0.042
        case .velvia: saturation = 1.32; contrast = 1.16; warmth = 0.008; greenShift = -0.008
        case .acros: saturation = 0; contrast = 1.12; lift = 0.012; ceiling = 0.97
        case .positiveFilm: saturation = 1.16; contrast = 1.2; warmth = 0.026; coolShadow = 0.015; greenShift = 0.012
        case .negativeFilm: saturation = 0.86; contrast = 0.94; lift = 0.045; ceiling = 0.96; warmth = 0.032; coolShadow = 0.012; greenShift = 0.018
        case .highContrastBW: saturation = 0; contrast = 1.62; ceiling = 0.995
        case .bleachBypass: saturation = 0.34; contrast = 1.32; lift = 0.008; ceiling = 0.97; coolShadow = 0.032
        case .sonyFL: saturation = 0.82; contrast = 1.23; lift = 0.008; ceiling = 0.985; warmth = 0.012; coolShadow = 0.018; greenBoost = 0.16; blueBoost = 0.20
        case .sonyFL2: saturation = 0.68; contrast = 1.26; lift = 0.022; ceiling = 0.97; warmth = 0.028; coolShadow = 0.020
        case .sonyFL3: saturation = 1.08; contrast = 0.90; lift = 0.026; ceiling = 0.985; warmth = 0.008; coolShadow = 0.005
        case .leicaClassic: saturation = 0.82; contrast = 1.23; lift = 0.025; ceiling = 0.97; warmth = 0.035; coolShadow = 0.008; redTint = 0.004
        case .leicaContemporary: saturation = 0.98; contrast = 0.96; lift = 0.045; ceiling = 0.99; redTint = 0.018
        case .leicaNatural: saturation = 0.87; contrast = 0.96; lift = 0.008; ceiling = 0.99; warmth = 0.006
        case .leicaVivid: saturation = 1.18; contrast = 1.18; ceiling = 0.995; warmth = 0.009; redTint = 0.012
        }
        let shadow = pow(1-luma, 2), highlight = luma*luma
        let green = max(0, g - (r+b)/2)
        let blue = max(0, b - (r+g)/2)
        let midtone = 4*luma*(1-luma)
        func tone(_ value: Double) -> Double {
            let x = min(1, max(0, value))
            // A smooth S curve with a separate toe and shoulder keeps gradients continuous.
            let shaped = x + (contrast-1) * (x-0.5) * 4*x*(1-x)
            return min(1, max(0, lift + (ceiling-lift) * shaped))
        }
        let red = luma + (r-luma)*saturation + warmth*highlight - coolShadow*shadow - greenShift*green - greenBoost*green*0.4 - blueBoost*blue*0.35 + redTint*midtone
        let blueOut = luma + (b-luma)*saturation - warmth*highlight + coolShadow*shadow + greenShift*green*0.4 + blueBoost*blue - greenBoost*green*0.2
        let greenOut = luma + (g-luma)*saturation + coolShadow*shadow*0.22 + greenShift*green*0.1 + greenBoost*green - redTint*midtone*0.25
        return (tone(red), tone(greenOut), tone(blueOut))
    }
}

struct PhotoExportResult {
    let url: URL
    let width: Int
    let height: Int
}

enum PhotoJPEGExporter {
    // New-file commit only: a same-name file appearing during rendering is never overwritten.
    static func export(_ item: MediaItem, settings: PhotoLookSettings, to destination: URL) throws -> PhotoExportResult {
        guard ["jpg", "jpeg"].contains(destination.pathExtension.lowercased()) else { throw PhotoLookError.message("导出文件扩展名必须为 .jpg 或 .jpeg。") }
        guard item.url.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath() else { throw PhotoLookError.message("不能覆盖原照片，请使用新的文件名。") }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw PhotoLookError.message("目标已有同名文件，请换一个文件名。") }
        let identity = try TaggedFileIdentity.capture(item.url)
        let before = try item.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let renderer = PhotoLookRenderer()
        let base = try renderer.develop(item)
        let image = try renderer.apply(settings, to: base)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".lightlook-export-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let writer = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PhotoLookError.message("无法创建 JPG，请检查目标目录的写入权限。")
        }
        var metadata: [String: Any] = [kCGImageDestinationLossyCompressionQuality as String: 0.95, kCGImagePropertyOrientation as String: 1]
        if let source = MediaLoader.source(item.url), let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [String: Any] {
            // Carry camera/time/GPS EXIF, but never RAW offsets, thumbnails or private MakerNotes.
            if var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                exif.removeValue(forKey: kCGImagePropertyExifMakerNote as String)
                exif[kCGImagePropertyExifPixelXDimension as String] = image.width
                exif[kCGImagePropertyExifPixelYDimension as String] = image.height
                exif[kCGImagePropertyExifColorSpace as String] = 1
                metadata[kCGImagePropertyExifDictionary as String] = exif
            }
            if let gps = properties[kCGImagePropertyGPSDictionary as String] { metadata[kCGImagePropertyGPSDictionary as String] = gps }
            if let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                metadata[kCGImagePropertyTIFFDictionary as String] = tiff.filter { [kCGImagePropertyTIFFMake as String, kCGImagePropertyTIFFModel as String, kCGImagePropertyTIFFDateTime as String, kCGImagePropertyTIFFArtist as String, kCGImagePropertyTIFFCopyright as String].contains($0.key) }
            }
        }
        var tiff = metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFSoftware as String] = "LightLook · \(settings.look.title) · \(Int(settings.amount * 100))%\(settings.correctionText)"
        metadata[kCGImagePropertyTIFFDictionary as String] = tiff
        CGImageDestinationAddImage(writer, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw PhotoLookError.message("JPG 写入失败，可能磁盘空间不足。") }
        let after = try item.url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard try TaggedFileIdentity.capture(item.url) == identity, before.fileSize == after.fileSize,
              before.contentModificationDate == after.contentModificationDate else { throw PhotoLookError.message("导出过程中原文件发生变化，请刷新后重试。") }
        guard renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw PhotoLookError.message("目标已有同名文件，请换一个文件名。") }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return PhotoExportResult(url: destination, width: image.width, height: image.height)
    }
}
