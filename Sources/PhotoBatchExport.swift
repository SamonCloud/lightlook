import Foundation
import Darwin

struct PhotoExportInput {
    let item: MediaItem
    let snapshot: FileBatchRunner.Snapshot?
    let error: String?
    init(_ item: MediaItem, expectedIdentity: TaggedFileIdentity? = nil) {
        self.item = item
        do {
            let captured = try FileBatchRunner.Snapshot.capture(item.url)
            if let expectedIdentity, captured.identity != expectedIdentity { throw PhotoLookError.message("标签所指的原文件已被替换，已跳过。") }
            snapshot = captured; error = nil
        }
        catch { snapshot = nil; self.error = error.localizedDescription }
    }
}

struct PhotoBatchExportSuccess: Codable {
    let source: URL
    let destination: URL
    let width: Int
    let height: Int
}

struct PhotoBatchExportReport: Codable {
    let id: UUID
    let date: Date
    let files: [URL]
    let destination: URL
    let settings: PhotoLookSettings
    var successes: [PhotoBatchExportSuccess] = []
    var failures: [FileBatchFailure] = []
    var cancelled = false
    var journalError: String?
    var processed: Int { successes.count + failures.count }
    var remaining: Int { files.count - processed }
    func save(to url: URL) throws { try JSONEncoder().encode(self).write(to: url, options: .atomic) }
}

enum PhotoBatchExporter {
    static func run(_ inputs: [PhotoExportInput], settings: PhotoLookSettings, destination: URL,
                    reportsDirectory: URL, cancellation: Progress = Progress(),
                    progress: ((Int, Int) -> Void)? = nil) throws -> (PhotoBatchExportReport, URL) {
        let fm = FileManager.default
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: destination.path, isDirectory: &directory), directory.boolValue else {
            throw PhotoLookError.message("目标文件夹不可用。")
        }
        try fm.createDirectory(at: reportsDirectory, withIntermediateDirectories: true)
        var report = PhotoBatchExportReport(id: UUID(), date: Date(), files: inputs.map { $0.item.url }, destination: destination, settings: settings)
        let reportURL = reportsDirectory.appendingPathComponent("\(Int(report.date.timeIntervalSince1970))-\(report.id.uuidString).json")
        try report.save(to: reportURL)
        for input in inputs {
            if cancellation.isCancelled { report.cancelled = true; break }
            autoreleasepool {
                do {
                    guard !input.item.isDirectory, !input.item.isVideo else { throw PhotoLookError.message("只支持照片，已跳过文件夹或视频。") }
                    guard let snapshot = input.snapshot else { throw PhotoLookError.message(input.error ?? "无法读取源文件。") }
                    guard try FileBatchRunner.Snapshot.capture(input.item.url) == snapshot else {
                        throw PhotoLookError.message("源文件在选择后发生变化，已跳过。")
                    }
                    let target = try availableURL(for: input.item, settings: settings, in: destination)
                    let output = try PhotoJPEGExporter.export(input.item, settings: settings, to: target)
                    report.successes.append(.init(source: input.item.url, destination: output.url, width: output.width, height: output.height))
                } catch { report.failures.append(.init(source: input.item.url, message: error.localizedDescription)) }
            }
            do { try report.save(to: reportURL) }
            catch { report.journalError = "结果日志保存失败，已停止继续导出：\(error.localizedDescription)"; break }
            progress?(report.processed, inputs.count)
        }
        do { try report.save(to: reportURL) }
        catch { report.journalError = "结果日志保存失败：\(error.localizedDescription)" }
        return (report, reportURL)
    }

    private static func availableURL(for item: MediaItem, settings: PhotoLookSettings, in directory: URL) throws -> URL {
        let name = item.url.deletingPathExtension().lastPathComponent + "-" + settings.look.rawValue
        for counter in 0..<10000 {
            let suffix = counter == 0 ? "" : " (\(counter+1))"
            let url = directory.appendingPathComponent(name + suffix + ".jpg")
            var info = stat()
            if lstat(url.path, &info) != 0 {
                if errno == ENOENT { return url }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        throw PhotoLookError.message("同名文件过多，请选择其他输出目录。")
    }
}
