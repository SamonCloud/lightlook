import AppKit

extension BrowserController {
    func chooseBatchExportDestination() {
        guard !fileOperationRunning, let owner = window else { return }
        let photos = selectedPhotos, excluded = selectedItems.count - selectedPhotos.count
        guard !photos.isEmpty else { return }
        let inputs = photos.map { PhotoExportInput($0, expectedIdentity: reviewingTag ? tagStore.record(for: $0.url)?.identity : nil) }
        let settings = lookSettings
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.directoryURL = folder; panel.prompt = "导出到此目录"; panel.title = "批量导出 \(photos.count) 张照片"
        panel.message = "\(settings.look.title) · 强度 \(Int(settings.amount * 100))%\(settings.correctionText)\n全部按各自原分辨率导出 sRGB JPG，同名自动编号。" + (excluded > 0 ? "\n所选的 \(excluded) 个文件夹或视频不参与导出。" : "")
        panel.beginSheetModal(for: owner) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            self?.runBatchLookExport(inputs, settings: settings, destination: destination)
        }
    }

    func runBatchLookExport(_ inputs: [PhotoExportInput], settings: PhotoLookSettings, destination: URL) {
        guard !fileOperationRunning, !inputs.isEmpty, let owner = window else { return }
        fileOperationRunning = true; batchButton.isEnabled = false; updateLookControls()
        let cancellation = Progress(totalUnitCount: Int64(inputs.count))
        let progressAlert = NSAlert(); progressAlert.messageText = "正在批量导出 JPG"
        progressAlert.informativeText = "\(settings.look.title)\(settings.correctionText) · \(inputs.count) 张照片。停止后会保留已导出的文件，并在当前照片处理完成后结束。"
        progressAlert.addButton(withTitle: "停止").keyEquivalent = "\u{1b}"
        let progressView = NSStackView(); progressView.orientation = .vertical; progressView.alignment = .leading; progressView.spacing = 8
        let progressLabel = label("准备导出…", size: 12)
        let indicator = NSProgressIndicator(); indicator.isIndeterminate = false; indicator.minValue = 0; indicator.maxValue = Double(inputs.count)
        indicator.widthAnchor.constraint(equalToConstant: 380).isActive = true
        progressView.addArrangedSubview(progressLabel); progressView.addArrangedSubview(indicator)
        progressAlert.accessoryView = progressView
        progressAlert.beginSheetModal(for: owner) { response in
            if response == .alertFirstButtonReturn { cancellation.cancel(); self.status.stringValue = "正在停止，等待当前照片导出完成…" }
        }
        let reports = tagStore.fileURL.deletingLastPathComponent().appendingPathComponent("Exports", isDirectory: true)
        fileQueue.async {
            let result = Result { try PhotoBatchExporter.run(inputs, settings: settings, destination: destination, reportsDirectory: reports, cancellation: cancellation) { processed, total in
                DispatchQueue.main.async {
                    progressLabel.stringValue = "已处理 \(processed) / \(total) 张"
                    indicator.doubleValue = Double(processed)
                    self.status.stringValue = "正在批量导出 JPG：\(processed) / \(total)"
                }
            } }
            DispatchQueue.main.async {
                if owner.attachedSheet === progressAlert.window { owner.endSheet(progressAlert.window, returnCode: .abort) }
                self.fileOperationRunning = false; self.batchButton.isEnabled = true; self.updateLookControls()
                switch result {
                case .failure(let error): self.showError("批量导出未能开始", error: error)
                case .success(let (report, reportURL)):
                    if self.currentTag == nil, let folder = self.folder, folder.standardizedFileURL == destination.standardizedFileURL {
                        self.openFolder(folder, select: self.selected)
                    }
                    let summary = "导出\(report.remaining > 0 ? "已停止" : "完成")：成功 \(report.successes.count) 张，失败 \(report.failures.count) 张" + (report.remaining > 0 ? "，未处理 \(report.remaining) 张" : "")
                    self.status.stringValue = summary
                    let alert = NSAlert(); alert.messageText = summary
                    alert.informativeText = "\(settings.look.title) · 强度 \(Int(settings.amount * 100))%\(settings.correctionText)\n输出：\(destination.path)\n记录：\(reportURL.path)"
                    if !report.failures.isEmpty || report.journalError != nil {
                        alert.alertStyle = .warning
                        alert.accessoryView = self.batchDetails(([report.journalError].compactMap { $0 } + report.failures.map { "\($0.source.path)\n\($0.message)" }).joined(separator: "\n\n"))
                    }
                    alert.addButton(withTitle: "完成"); alert.addButton(withTitle: "打开输出文件夹")
                    alert.beginSheetModal(for: owner) { response in
                        if response == .alertSecondButtonReturn { NSWorkspace.shared.open(destination) }
                    }
                }
            }
        }
    }
}
