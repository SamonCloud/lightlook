import AppKit
import UniformTypeIdentifiers

extension BrowserController: NSOpenSavePanelDelegate {
    func buildLooksPanel() -> NSStackView {
        let panel = NSStackView(); panel.orientation = .vertical; panel.alignment = .leading; panel.spacing = 7
        panel.addArrangedSubview(label("滤镜", size: 11, color: .secondaryLabelColor))
        configureLookPopup(lookPopup)
        panel.addArrangedSubview(lookPopup)
        lookPopup.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        let strength = NSStackView(); strength.spacing = 8
        strength.addArrangedSubview(label("强度", size: 11, color: .secondaryLabelColor))
        lookAmount.target = self; lookAmount.action = #selector(changeLookAmount); lookAmount.isContinuous = true
        lookAmount.toolTip = "0% 不应用滤镜，100% 为完整滤镜效果"
        strength.addArrangedSubview(lookAmount); strength.addArrangedSubview(lookAmountLabel)
        lookAmountLabel.widthAnchor.constraint(equalToConstant: 38).isActive = true
        panel.addArrangedSubview(strength); strength.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        let correctionRow = NSStackView(); correctionRow.spacing = 8
        removeVignette.target = self; removeVignette.action = #selector(toggleVignette(_:))
        vignetteAmount.target = self; vignetteAmount.action = #selector(changeVignetteAmount); vignetteAmount.isContinuous = true
        vignetteAmount.toolTip = "逐渐提亮边缘和四角；按画面效果手动调节，不使用镜头配置文件"
        vignetteAmountLabel.widthAnchor.constraint(equalToConstant: 38).isActive = true
        for control in [removeVignette, vignetteAmount, vignetteAmountLabel] { correctionRow.addArrangedSubview(control) }
        panel.addArrangedSubview(correctionRow); correctionRow.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        let actions = NSStackView(); actions.spacing = 8
        configureCompare(compareLook); configureExport(exportJPEGButton)
        actions.addArrangedSubview(compareLook); actions.addArrangedSubview(NSView()); actions.addArrangedSubview(exportJPEGButton)
        panel.addArrangedSubview(actions); actions.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        lookDescription.lineBreakMode = .byWordWrapping; lookDescription.maximumNumberOfLines = 2
        panel.addArrangedSubview(lookDescription); lookDescription.widthAnchor.constraint(equalTo: panel.widthAnchor).isActive = true
        lookPopup.toolTip = "参考富士、理光、索尼、徕卡风格调校的模拟预设，非厂商官方算法"
        updateLookControls()
        return panel
    }

    private func configureLookPopup(_ popup: NSPopUpButton) {
        popup.addItems(withTitles: PhotoLook.allCases.map(\.title))
        popup.target = self; popup.action = #selector(changeLook(_:))
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        popup.setAccessibilityLabel("照片滤镜")
        popup.toolTip = "Option + ↑/↓ 切换上一种/下一种滤镜"
    }
    private func configureCompare(_ control: NSButton) { control.target = self; control.action = #selector(compareOriginal(_:)) }
    private func configureExport(_ control: NSButton) { control.bezelStyle = .rounded; control.target = self; control.action = #selector(exportLookJPEG) }

    func configureFullLookBar() {
        if fullLookBar.arrangedSubviews.isEmpty {
            fullLookBar.spacing = 12
            configureLookPopup(fullLookPopup); configureCompare(fullCompareLook); configureExport(fullExportJPEGButton)
            fullLookBar.addArrangedSubview(fullLookPopup)
            fullRemoveVignette.target = self; fullRemoveVignette.action = #selector(toggleVignette(_:))
            fullLookBar.addArrangedSubview(fullRemoveVignette)
            fullLookBar.addArrangedSubview(fullCompareLook)
            fullLookBar.addArrangedSubview(fullExportJPEGButton)
            fullLookPopup.widthAnchor.constraint(equalToConstant: 235).isActive = true
        }
        updateLookControls()
    }

    var canPreviewLook: Bool {
        guard let item = currentItem else { return false }
        return !item.isVideo && !item.isDirectory && isFileAvailable(item)
    }
    var displayedLookSettings: PhotoLookSettings { comparingOriginal ? PhotoLookSettings() : lookSettings }

    func updateLookControls() {
        let available = canPreviewLook
        let batch = exportingMultipleSelection
        let batchAvailable = batch && !selectedPhotos.isEmpty
        lookDescription.toolTip = nil
        for popup in [lookPopup, fullLookPopup] {
            popup.selectItem(at: PhotoLook.allCases.firstIndex(of: lookSettings.look) ?? 0)
            popup.isEnabled = available || (popup === lookPopup && batchAvailable)
        }
        lookAmount.isEnabled = (available || batchAvailable) && lookSettings.look != .original
        lookAmount.doubleValue = lookSettings.amount * 100
        lookAmountLabel.stringValue = "\(Int((lookSettings.amount * 100).rounded()))%"
        let correctionOn = lookSettings.vignetteCorrection > 0
        for control in [removeVignette, fullRemoveVignette] {
            control.state = correctionOn ? .on : .off
            control.isEnabled = available || (control === removeVignette && batchAvailable)
        }
        if correctionOn { vignetteAmount.doubleValue = lookSettings.vignetteCorrection * 100 }
        vignetteAmount.isEnabled = (available || batchAvailable) && correctionOn
        vignetteAmountLabel.stringValue = "\(Int(vignetteAmount.doubleValue.rounded()))%"
        for control in [compareLook, fullCompareLook] {
            control.isEnabled = available && (lookSettings.look != .original || correctionOn)
            control.state = comparingOriginal ? .on : .off
        }
        for control in [exportJPEGButton, fullExportJPEGButton] {
            control.isEnabled = ((control === exportJPEGButton && batch) ? batchAvailable : (available && lookReady)) && !fileOperationRunning
            control.toolTip = "以原分辨率导出 sRGB JPG：\(lookSettings.look.title)，强度 \(Int(lookSettings.amount * 100))%\(lookSettings.correctionText)"
        }
        exportJPEGButton.title = batch ? "导出 \(selectedPhotos.count) 张 JPG…" : "导出 JPG…"
        fullLookBar.isHidden = !available
        lookDescription.stringValue = !available ? "选择一张照片以预览滤镜" : (comparingOriginal ? "原图对比中；导出仍使用所选处理设置" : lookSettings.look.detail)
        if available && !comparingOriginal { lookDescription.stringValue += lookSettings.correctionText }
        if batch { lookDescription.stringValue = "已选 \(selectedItems.count) 项 · 可导出 \(selectedPhotos.count) 张照片\n" + lookSettings.look.detail }
    }

    @objc func changeLook(_ sender: NSPopUpButton) {
        guard PhotoLook.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        lookSettings.look = PhotoLook.allCases[sender.indexOfSelectedItem]
        comparingOriginal = false
        requestLookPreview(); restoreLookFocus()
    }
    @discardableResult
    func handleLookShortcut(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isARepeat: Bool) -> Bool {
        guard modifiers.intersection([.option, .command, .control, .shift]) == .option,
              keyCode == 125 || keyCode == 126,
              canPreviewLook || (exportingMultipleSelection && !selectedPhotos.isEmpty) else { return false }
        // Consume auto-repeat without changing photos or racing through the entire list.
        guard !isARepeat else { return true }
        let choices = PhotoLook.allCases
        let index = choices.firstIndex(of: lookSettings.look) ?? 0
        let step = keyCode == 126 ? -1 : 1
        lookSettings.look = choices[(index + step + choices.count) % choices.count]
        comparingOriginal = false
        requestLookPreview()
        return true
    }
    @objc func toggleVignette(_ sender: NSButton) {
        if sender.state == .on && vignetteAmount.doubleValue == 0 { vignetteAmount.doubleValue = 50 }
        lookSettings.vignetteCorrection = sender.state == .on ? vignetteAmount.doubleValue / 100 : 0
        comparingOriginal = false; requestLookPreview()
    }
    @objc func changeVignetteAmount() {
        lookSettings.vignetteCorrection = vignetteAmount.doubleValue.rounded() / 100
        comparingOriginal = false; requestLookPreview()
    }
    @objc func changeLookAmount() {
        lookSettings.amount = lookAmount.doubleValue.rounded() / 100
        comparingOriginal = false; requestLookPreview()
    }
    @objc func compareOriginal(_ sender: NSButton) {
        comparingOriginal = sender.state == .on
        requestLookPreview(); restoreLookFocus()
    }
    private func restoreLookFocus() { (fullWindow ?? window)?.makeFirstResponder(fullWindow == nil ? collection : fullCanvas) }

    func requestLookPreview() {
        guard let item = currentItem, canPreviewLook else { updateLookControls(); return }
        lookQueue.cancelAllOperations()
        let token = UUID(); lookRequestID = token; fullLookRequestID = UUID()
        fullImage = nil; lookReady = false; updateLookControls()
        if lookSettings.look == .original { lookAmountLabel.stringValue = "—" }
        canvas.message = "正在生成滤镜预览…"; fullCanvas.message = "正在生成滤镜预览…"
        if fullCanvas.actualSize { fullCanvas.image = nil }
        lookDescription.stringValue = item.isRAW ? "正在显影 RAW 并生成预览…" : "正在生成滤镜预览…"
        let pixels = max(2048, min(3840, Int(NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2560)))
        let settings = displayedLookSettings
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, operation?.isCancelled == false else { return }
            let result = autoreleasepool { Result { try self.lookRenderer.preview(item, pixels: pixels, settings: settings) } }
            guard operation?.isCancelled == false else { return }
            DispatchQueue.main.async {
                guard self.lookRequestID == token else { return }
                switch result {
                case .success(let cg):
                    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    self.previewImage = image; self.canvas.image = image
                    if !self.fullCanvas.actualSize { self.fullCanvas.image = image }
                    self.lookReady = true; self.updateLookControls()
                    if self.fullWindow != nil && self.fullCanvas.actualSize { self.requestFullLook() }
                case .failure(let error):
                    self.previewImage = nil; self.canvas.image = nil; self.fullCanvas.image = nil
                    self.canvas.message = "无法生成滤镜预览"; self.fullCanvas.message = "无法生成滤镜预览 · 可按 Esc 返回"
                    self.lookDescription.stringValue = error.localizedDescription
                    self.lookDescription.toolTip = error.localizedDescription
                }
            }
        }
        lookQueue.addOperation(operation)
    }

    func requestFullLook() {
        guard let item = currentItem, canPreviewLook, fullWindow != nil, fullCanvas.actualSize else { return }
        let token = UUID(); fullLookRequestID = token
        let previewToken = lookRequestID, settings = displayedLookSettings
        fullCanvas.image = nil; fullCanvas.message = "正在读取原尺寸并应用滤镜…"
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, operation?.isCancelled == false else { return }
            let result = autoreleasepool { Result { try self.lookRenderer.apply(settings, to: self.lookRenderer.develop(item)) } }
            guard operation?.isCancelled == false else { return }
            DispatchQueue.main.async {
                guard self.lookRequestID == previewToken, self.fullLookRequestID == token, self.fullWindow != nil else { return }
                switch result {
                case .success(let cg):
                    let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    self.fullImage = image
                    if self.fullCanvas.actualSize { self.fullCanvas.image = image }
                case .failure(let error):
                    if self.fullCanvas.actualSize { self.fullCanvas.message = "无法读取原尺寸图片" }
                    self.status.stringValue = error.localizedDescription
                }
            }
        }
        lookQueue.addOperation(operation)
    }

    @objc func exportLookJPEG() {
        if exportingMultipleSelection { chooseBatchExportDestination(); return }
        guard let item = currentItem, canPreviewLook, lookReady, !fileOperationRunning, let owner = fullWindow ?? window else { return }
        let settings = lookSettings // Freeze the chosen look even if browsing continues during export.
        let panel = NSSavePanel(); panel.allowedContentTypes = [.jpeg]; panel.canCreateDirectories = true
        panel.title = "导出滤镜 JPG"; panel.prompt = "导出"; panel.directoryURL = item.url.deletingLastPathComponent()
        panel.nameFieldStringValue = item.url.deletingPathExtension().lastPathComponent + "-" + settings.look.rawValue + ".jpg"
        panel.message = "\(settings.look.title) · 强度 \(Int(settings.amount * 100))%\(settings.correctionText)\n原分辨率 · sRGB · 95% 品质 · 保留拍摄参数与 GPS。请使用新的文件名。"
        panel.delegate = self
        panel.beginSheetModal(for: owner) { [weak self] response in
            guard response == .OK, let destination = panel.url else { return }
            self?.runLookExport(item, settings: settings, destination: destination)
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { throw PhotoLookError.message("目标已有同名文件，请换一个文件名；导出不会覆盖已有照片。") }
    }

    func runLookExport(_ item: MediaItem, settings: PhotoLookSettings, destination: URL) {
        guard !fileOperationRunning else { return }
        fileOperationRunning = true; batchButton.isEnabled = false; updateLookControls()
        status.stringValue = "正在导出 JPG：\(item.name) · \(settings.look.title)…"
        fileQueue.async {
            let result = autoreleasepool { Result { try PhotoJPEGExporter.export(item, settings: settings, to: destination) } }
            DispatchQueue.main.async {
                self.fileOperationRunning = false; self.batchButton.isEnabled = true; self.updateLookControls()
                switch result {
                case .success(let output):
                    if self.currentTag == nil, let folder = self.folder,
                       folder.standardizedFileURL == output.url.deletingLastPathComponent().standardizedFileURL {
                        self.openFolder(folder, select: self.selected)
                    }
                    self.status.stringValue = "已导出：\(output.url.lastPathComponent) · \(output.width) × \(output.height)"
                    let alert = NSAlert(); alert.messageText = "JPG 已导出"
                    alert.informativeText = "\(output.url.path)\n\(output.width) × \(output.height) · sRGB · \(settings.look.title)"
                    alert.addButton(withTitle: "完成"); alert.addButton(withTitle: "在 Finder 显示")
                    alert.beginSheetModal(for: self.fullWindow ?? self.window!) { response in
                        if response == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([output.url]) }
                    }
                case .failure(let error): self.status.stringValue = "JPG 导出失败"; self.showError("JPG 导出失败", error: error)
                }
            }
        }
    }
}
