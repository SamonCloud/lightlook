import AppKit

final class RawPairingSetup: NSObject {
    let alert = NSAlert()
    let jpgPath = NSPathControl()
    let rawPath = NSPathControl()
    private let completion: (URL, URL) -> Void
    init(jpg: URL, raw: URL, completion: @escaping (URL, URL) -> Void) {
        self.completion = completion
        super.init()
        alert.messageText = "查找无对应 JPG 的 RAW"
        alert.informativeText = "只扫描下面两个目录的当前层，不递归子目录。按不含扩展名的同名文件配对，忽略大小写，支持 .jpg 和 .jpeg。扫描后还需确认才会添加“待删除”标签。"
        alert.addButton(withTitle: "开始扫描"); alert.addButton(withTitle: "取消")
        jpgPath.url = jpg; rawPath.url = raw
        let stack = NSStackView(); stack.orientation = .vertical; stack.spacing = 12
        for (title, path, action) in [("JPG 目录", jpgPath, #selector(chooseJPG)), ("RAW 目录", rawPath, #selector(chooseRAW))] {
            let row = NSStackView(); row.spacing = 8
            let titleLabel = label(title, size: 12); titleLabel.widthAnchor.constraint(equalToConstant: 68).isActive = true
            path.pathStyle = .standard; path.toolTip = path.url?.path
            path.widthAnchor.constraint(equalToConstant: 370).isActive = true
            row.addArrangedSubview(titleLabel); row.addArrangedSubview(path)
            row.addArrangedSubview(button("选择…", target: self, action: action)); stack.addArrangedSubview(row)
        }
        alert.accessoryView = stack
    }
    func present(for window: NSWindow, onClose: @escaping () -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            onClose()
            if response == .alertFirstButtonReturn, let jpg = jpgPath.url, let raw = rawPath.url { completion(jpg, raw) }
        }
    }
    @objc private func chooseJPG() { choose(jpgPath, title: "选择 JPG 所在目录") }
    @objc private func chooseRAW() { choose(rawPath, title: "选择 RAW 所在目录") }
    private func choose(_ control: NSPathControl, title: String) {
        let panel = NSOpenPanel(); panel.title = title; panel.prompt = "选择此目录"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.directoryURL = control.url
        panel.beginSheetModal(for: alert.window) { response in
            if response == .OK, let url = panel.url { control.url = url; control.toolTip = url.path }
        }
    }
}

extension BrowserController {
    @objc func findOrphanRawFiles() {
        guard !fileOperationRunning, let owner = fullWindow ?? window, owner.attachedSheet == nil else { return }
        let base = (currentTag == nil ? folder : currentItem?.url.deletingLastPathComponent())
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
        let defaults = OrphanRawScanner.defaults(for: base)
        let setup = RawPairingSetup(jpg: defaults.jpg, raw: defaults.raw) { [weak self] jpg, raw in self?.scanOrphanRawFiles(jpg: jpg, raw: raw) }
        rawPairingSetup = setup
        setup.present(for: owner) { [weak self] in self?.rawPairingSetup = nil }
    }

    func scanOrphanRawFiles(jpg: URL, raw: URL) {
        guard !fileOperationRunning else { return }
        fileOperationRunning = true; batchButton.isEnabled = false; updateLookControls()
        status.stringValue = "正在查找无对应 JPG 的 RAW…"
        fileQueue.async {
            let result = Result { try OrphanRawScanner.scan(jpgFolder: jpg, rawFolder: raw) }
            DispatchQueue.main.async {
                self.fileOperationRunning = false; self.batchButton.isEnabled = true; self.updateLookControls()
                switch result {
                case .failure(let error): self.status.stringValue = "RAW 配对扫描未完成"; self.showError("无法完成 RAW 配对扫描", error: error)
                case .success(let plan):
                    self.status.stringValue = "配对扫描完成：\(plan.rawCount) 个 RAW，\(plan.candidates.count) 个无对应 JPG"
                    if plan.candidates.isEmpty {
                        let alert = NSAlert(); alert.messageText = "未找到需要标记的 RAW"
                        alert.informativeText = "JPG：\(plan.jpgFolder.path)（\(plan.jpgCount) 个）\nRAW：\(plan.rawFolder.path)（\(plan.rawCount) 个）\n没有添加或取消任何标签。"
                        alert.beginSheetModal(for: self.fullWindow ?? self.window!)
                    } else {
                        self.makeOrphanRawConfirmation(plan).beginSheetModal(for: self.fullWindow ?? self.window!) { response in
                            self.handleOrphanRawConfirmation(plan, response: response)
                        }
                    }
                }
            }
        }
    }

    func makeOrphanRawConfirmation(_ plan: OrphanRawScan) -> NSAlert {
        let alert = NSAlert(); alert.messageText = "将 \(plan.candidates.count) 个 RAW 标记为“待删除”？"
        alert.informativeText = "JPG：\(plan.jpgFolder.path)（\(plan.jpgCount) 个）\nRAW：\(plan.rawFolder.path)（\(plan.rawCount) 个）\n\n仅按同名配对，不识别改名后的 JPG。仅为下列 RAW 添加标签，保留“已选择”等已有标签；不会移动或删除文件。确认时会再次检查对应 JPG 和 RAW 状态。"
        if plan.jpgCount == 0 {
            alert.alertStyle = .warning
            alert.informativeText += "\n\nJPG 目录没有找到 JPG/JPEG，全部 RAW 都会成为候选，请核对所选目录。"
        }
        alert.addButton(withTitle: "取消").keyEquivalent = "\r"
        alert.addButton(withTitle: "标记为待删除").keyEquivalent = ""
        alert.accessoryView = batchDetails(plan.candidates.map { $0.url.path }.joined(separator: "\n"))
        return alert
    }

    func handleOrphanRawConfirmation(_ plan: OrphanRawScan, response: NSApplication.ModalResponse) {
        guard response == .alertSecondButtonReturn, !fileOperationRunning else { return }
        fileOperationRunning = true; batchButton.isEnabled = false; updateLookControls()
        status.stringValue = "正在复查并标记无对应 JPG 的 RAW…"
        fileQueue.async {
            let result = Result { try OrphanRawScanner.recheck(plan) }
            DispatchQueue.main.async {
                defer { self.fileOperationRunning = false; self.batchButton.isEnabled = true; self.updateLookControls() }
                do {
                    let checked = try result.get()
                    let tagged = try self.tagStore.add(.pendingDelete, to: checked.files)
                    let skipped = checked.skipped + tagged.failures
                    self.updateTagIndicators(); self.reloadCurrentSource()
                    let summary = "新增待删除 \(tagged.added) 个，已标记 \(tagged.alreadyPresent) 个，跳过 \(skipped.count) 个"
                    self.status.stringValue = summary
                    let alert = NSAlert(); alert.messageText = summary
                    alert.informativeText = "RAW 文件保留在原位置，可在左侧“待删除”标签列表中复核。只有另行执行“确认删除”并二次确认后，才会移到系统废纸篓。"
                    if !skipped.isEmpty { alert.accessoryView = self.batchDetails(skipped.map { "\($0.url.path)\n\($0.message)" }.joined(separator: "\n\n")) }
                    alert.addButton(withTitle: "完成"); alert.addButton(withTitle: "查看待删除")
                    alert.beginSheetModal(for: self.fullWindow ?? self.window!) { response in
                        if response == .alertSecondButtonReturn { self.closeFullscreen(); self.showPendingTag() }
                    }
                } catch { self.status.stringValue = "未能完成 RAW 标记"; self.showError("未能保存 RAW 的待删除标签", error: error) }
            }
        }
    }
}
