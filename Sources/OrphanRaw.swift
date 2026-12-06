import Foundation
import Darwin

struct RawDirectoryIdentity: Equatable {
    let device: Int32
    let inode: UInt64
    let birthSeconds: Int64
    let birthNanos: Int64
    static func capture(_ url: URL) throws -> Self {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw FileActionError.message("目录不可用或已被替换：\(url.path)") }
        return .init(device: info.st_dev, inode: UInt64(info.st_ino), birthSeconds: Int64(info.st_birthtimespec.tv_sec), birthNanos: Int64(info.st_birthtimespec.tv_nsec))
    }
}

struct OrphanRawScan {
    let jpgFolder: URL
    let rawFolder: URL
    let jpgIdentity: RawDirectoryIdentity
    let rawIdentity: RawDirectoryIdentity
    let jpgCount: Int
    let rawCount: Int
    let candidates: [TaggedFile]
}

struct OrphanRawRecheck {
    let files: [TaggedFile]
    let skipped: [(url: URL, message: String)]
}

enum OrphanRawScanner {
    static func defaults(for folder: URL) -> (jpg: URL, raw: URL) {
        let folder = folder.standardizedFileURL
        if folder.lastPathComponent.lowercased() == "raw" { return (folder.deletingLastPathComponent(), folder) }
        for name in ["RAW", "raw", "Raw"] {
            let child = folder.appendingPathComponent(name, isDirectory: true)
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: child.path, isDirectory: &directory), directory.boolValue { return (folder, child) }
        }
        return (folder, folder)
    }

    static func key(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func scan(jpgFolder: URL, rawFolder: URL) throws -> OrphanRawScan {
        let jpgFolder = jpgFolder.resolvingSymlinksInPath().standardizedFileURL
        let rawFolder = rawFolder.resolvingSymlinksInPath().standardizedFileURL
        let jpgIdentity = try RawDirectoryIdentity.capture(jpgFolder), rawIdentity = try RawDirectoryIdentity.capture(rawFolder)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        // Enumerate explicitly; permission/read failures abort rather than implying "no JPG".
        let jpgURLs = try FileManager.default.contentsOfDirectory(at: jpgFolder, includingPropertiesForKeys: keys)
        var jpgNames = Set<String>(), jpgCount = 0
        for url in jpgURLs where ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
            let values = try url.resourceValues(forKeys: Set(keys))
            // A JPEG symlink also protects its corresponding RAW, even if its target is offline.
            if values.isDirectory != true && (values.isRegularFile == true || values.isSymbolicLink == true) {
                jpgNames.insert(key(url)); jpgCount += 1
            }
        }
        let rawURLs = try FileManager.default.contentsOfDirectory(at: rawFolder, includingPropertiesForKeys: keys)
        var candidates: [TaggedFile] = [], rawCount = 0
        for url in rawURLs where MediaItem.read(url).isRAW {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isDirectory != true, values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            rawCount += 1
            if !jpgNames.contains(key(url)) {
                candidates.append(.init(id: UUID(), url: url, identity: try TaggedFileIdentity.capture(url), tags: []))
            }
        }
        guard try RawDirectoryIdentity.capture(jpgFolder) == jpgIdentity,
              try RawDirectoryIdentity.capture(rawFolder) == rawIdentity else { throw FileActionError.message("扫描过程中目录发生变化，请重新扫描。") }
        return .init(jpgFolder: jpgFolder, rawFolder: rawFolder, jpgIdentity: jpgIdentity, rawIdentity: rawIdentity, jpgCount: jpgCount, rawCount: rawCount, candidates: candidates.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending })
    }

    static func recheck(_ plan: OrphanRawScan) throws -> OrphanRawRecheck {
        guard try RawDirectoryIdentity.capture(plan.jpgFolder) == plan.jpgIdentity,
              try RawDirectoryIdentity.capture(plan.rawFolder) == plan.rawIdentity else { throw FileActionError.message("扫描目录已被替换，请重新扫描后确认。") }
        let fresh = try scan(jpgFolder: plan.jpgFolder, rawFolder: plan.rawFolder)
        let freshByPath = Dictionary(uniqueKeysWithValues: fresh.candidates.map { ($0.url.path, $0) })
        var files: [TaggedFile] = [], skipped: [(URL, String)] = []
        for original in plan.candidates {
            if let current = freshByPath[original.url.path], current.identity == original.identity { files.append(original) }
            else { skipped.append((original.url, "对应 JPG 已出现，或 RAW 已移走、被替换，未标记。")) }
        }
        // New unmatched RAWs were not in the user's confirmation and must not be added here.
        return .init(files: files, skipped: skipped)
    }
}
