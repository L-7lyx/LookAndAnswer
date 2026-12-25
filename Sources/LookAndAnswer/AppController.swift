import AppKit
import Carbon.HIToolbox

/// 应用总管：菜单栏总开关、悬浮面板、截图 → OCR → 回答的流程、自动暂停、设置窗口。
/// 只在主线程运行。所有敏感数据（截图、OCR、回答）都只活在一次运行的内存里，
/// 面板隐藏、自动暂停、应用退出时都会取消任务并清空界面。
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let settingsStore = SettingsStore.shared
    private lazy var privacyMonitor = PrivacyMonitor(settingsStore: settingsStore)
    private let panelController = PanelController()
    private let regionSelector = RegionSelector()
    private let hotKey = GlobalHotKey()
    /// 面板显示期间临时注册的 Esc（无修饰键）全局热键，面板隐藏立刻注销。
    private let escapeHotKey = GlobalHotKey(id: 2)

    private var settingsWindowController: SettingsWindowController?
    private var statusItem: NSStatusItem?

    // 一次“看并回答”运行的状态
    private var activeRunID: UUID?
    private var currentTask: Task<Void, Never>?
    private var busy = false
    private var busyStatusText = ""
    private var lastRunStatus: String?

    // 把焦点还给之前的应用
    private var pendingRegionPreviousPID: pid_t?
    private var pendingSettingsPreviousPID: pid_t?

    private var isManuallyPaused = false

    // MARK: - 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        panelController.onCaptureWindow = { [weak self] in self?.startFrontWindowRun() }
        panelController.onCaptureRegion = { [weak self] in self?.startRegionRun() }
        panelController.onStop = { [weak self] in self?.stopRun() }
        panelController.onOpenSettings = { [weak self] in self?.openSettings() }
        panelController.onHide = { [weak self] in self?.hidePanel() }
        panelController.onVisibilityChanged = { [weak self] visible in
            self?.updateEscapeHotKey(visible: visible)
        }
        escapeHotKey.onPressed = { [weak self] in self?.hidePanel() }

        privacyMonitor.onChange = { [weak self] _ in self?.privacyDecisionChanged() }
        privacyMonitor.start()

        setUpStatusItem()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange),
            name: .lookAndAnswerSettingsDidChange,
            object: nil
        )

        hotKey.onPressed = { [weak self] in self?.handleHotKey() }
        // 默认快捷键 ⌃⌥A；被别的应用占用时只影响快捷键，菜单栏仍可用。
        _ = hotKey.register(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(controlKey | optionKey))

        // 参照 pluely 的 content protection：默认让本应用的窗口不出现在屏幕捕获里。
        applyCaptureProtection()
        refreshAll()
    }

    func applicationWillTerminate(_ notification: Notification) {
        currentTask?.cancel()
        escapeHotKey.unregister()
        panelController.hideAndClear()
    }

    /// 面板可见时单独按 Esc 也要能隐藏（哪怕焦点还在别的应用里）。
    /// Carbon 全局热键不需要“辅助功能”权限；面板隐藏后立即注销，不影响其他应用的 Esc。
    private func updateEscapeHotKey(visible: Bool) {
        if visible {
            _ = escapeHotKey.register(keyCode: UInt32(kVK_Escape), modifiers: 0)
        } else {
            escapeHotKey.unregister()
        }
    }

    // MARK: - 总开关（菜单栏图标 + 右键菜单）

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusIcon()
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusMenu()
        } else {
            togglePanel()
        }
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let reason = effectiveDecision.reason {
            let info = NSMenuItem(title: "已暂停：\(reason)", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            menu.addItem(.separator())
        }

        let toggleItem = NSMenuItem(
            title: panelController.isVisible ? "隐藏面板（并清空）" : "显示面板",
            action: #selector(togglePanelAction),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let pauseItem = NSMenuItem(
            title: "手动暂停自动回答",
            action: #selector(toggleManualPauseAction),
            keyEquivalent: ""
        )
        pauseItem.target = self
        pauseItem.state = isManuallyPaused ? .on : .off
        menu.addItem(pauseItem)

        let stealthItem = NSMenuItem(
            title: "对屏幕共享 / 录屏隐身",
            action: #selector(toggleStealthAction),
            keyEquivalent: ""
        )
        stealthItem.target = self
        stealthItem.state = settingsStore.load().hideFromScreenCapture ? .on : .off
        menu.addItem(stealthItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 LookAndAnswer", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        // 把菜单临时挂到 statusItem 上弹出；关闭后立刻摘掉，左键才能继续切换面板。
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func togglePanelAction() { togglePanel() }
    @objc private func openSettingsAction() { openSettings() }
    @objc private func quitAction() { NSApp.terminate(nil) }

    @objc private func toggleManualPauseAction() {
        setManualPaused(!isManuallyPaused)
    }

    /// 右键菜单里快速开关“对屏幕共享 / 录屏隐身”，与设置窗口里的复选框是同一个设置。
    @objc private func toggleStealthAction() {
        var settings = settingsStore.load()
        settings.hideFromScreenCapture.toggle()
        settingsStore.save(settings) // 发通知 → settingsDidChange → 立即应用
    }

    private func setManualPaused(_ paused: Bool) {
        isManuallyPaused = paused
        if paused {
            cancelActiveRun()
            lastRunStatus = nil
            panelController.hideAndClear()
        }
        refreshAll()
    }

    // MARK: - 面板显示 / 隐藏

    private func togglePanel() {
        if panelController.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        privacyMonitor.refresh()
        refreshAll()
        panelController.showPanel()
    }

    private func hidePanel() {
        cancelActiveRun()
        lastRunStatus = nil
        panelController.hideAndClear()
        refreshAll()
    }

    private func handleHotKey() {
        privacyMonitor.refresh()
        guard !effectiveDecision.isPaused else {
            NSSound.beep()
            refreshAll()
            return
        }
        showPanel()
        startFrontWindowRun()
    }

    // MARK: - 暂停状态

    private var effectiveDecision: PauseDecision {
        if isManuallyPaused { return .pause(reason: "已手动暂停") }
        return privacyMonitor.decision
    }

    private func privacyDecisionChanged() {
        if privacyMonitor.decision.isPaused {
            cancelActiveRun()
            lastRunStatus = nil
            panelController.hideAndClear()
        }
        refreshAll()
    }

    /// 每次截图前都重新判断一次，绝不只依赖缓存的状态。
    private func ensureAllowed() -> Bool {
        privacyMonitor.refresh()
        if effectiveDecision.isPaused {
            cancelActiveRun()
            lastRunStatus = nil
            panelController.hideAndClear()
            refreshAll()
            NSSound.beep()
            return false
        }
        return true
    }

    @objc private func settingsDidChange() {
        applyCaptureProtection()
        privacyMonitor.refresh()
        refreshAll()
    }

    /// 参照 pluely（Tauri `set_content_protected`）/ Electron `setContentProtection` 的同一做法：
    /// 把 `NSWindow.sharingType` 在 `.none` 与 `.readOnly` 之间切换，应用到本应用的所有窗口。
    private func applyCaptureProtection() {
        let sharingType = settingsStore.load().windowSharingType
        panelController.applyWindowSharingType(sharingType)
        settingsWindowController?.applyWindowSharingType(sharingType)
    }

    /// 把当前状态同步到面板和菜单栏图标。
    private func refreshAll() {
        if let reason = effectiveDecision.reason {
            panelController.apply(pausedReason: reason, busyStatus: nil, idleText: nil)
        } else if busy {
            panelController.apply(pausedReason: nil, busyStatus: busyStatusText, idleText: nil)
        } else {
            panelController.apply(pausedReason: nil, busyStatus: nil, idleText: lastRunStatus)
        }
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        let symbolName: String
        if effectiveDecision.isPaused {
            symbolName = "eye.slash"
        } else if busy {
            symbolName = "hourglass"
        } else {
            symbolName = "eye"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "LookAndAnswer") ?? NSImage()
        image.isTemplate = true
        statusItem?.button?.image = image

        if let reason = effectiveDecision.reason {
            statusItem?.button?.toolTip = "LookAndAnswer 已暂停：\(reason)"
        } else {
            statusItem?.button?.toolTip = "LookAndAnswer（左键显示/隐藏 · 右键菜单 · ⌃⌥A）"
        }
    }

    // MARK: - “看当前窗口”流程

    private func startFrontWindowRun() {
        guard ensureAllowed() else { return }
        panelController.showPanel()

        guard let pid = privacyMonitor.targetExternalPID() else {
            panelController.showError(CaptureError.noTargetWindow.localizedDescription)
            lastRunStatus = "● 未完成"
            refreshAll()
            return
        }

        let question = panelController.questionText
        let wantsImage = panelController.wantsImage
        let settings = settingsStore.load()

        let runID = beginRun(status: "正在捕获当前窗口…")
        startRun(runID: runID, question: question, wantsImage: wantsImage, settings: settings) {
            try await ScreenCapturer.captureFrontWindow(pid: pid)
        }
    }

    // MARK: - “框选区域”流程

    private func startRegionRun() {
        guard ensureAllowed() else { return }

        let previousPID = privacyMonitor.lastExternalPID
        cancelActiveRun()
        lastRunStatus = nil
        refreshAll()

        pendingRegionPreviousPID = previousPID
        panelController.setPanelVisible(false)

        regionSelector.begin(windowSharingType: settingsStore.load().windowSharingType) { [weak self] selection in
            guard let self else { return }

            // 把焦点还给框选之前的应用
            self.restoreFocus(to: self.pendingRegionPreviousPID)
            self.pendingRegionPreviousPID = nil

            self.privacyMonitor.refresh()
            guard !self.effectiveDecision.isPaused else {
                self.panelController.hideAndClear()
                self.refreshAll()
                return
            }

            self.panelController.showPanel()

            guard let selection else {
                self.lastRunStatus = "● 已取消框选"
                self.refreshAll()
                return
            }

            let question = self.panelController.questionText
            let wantsImage = self.panelController.wantsImage
            let settings = self.settingsStore.load()

            let runID = self.beginRun(status: "正在截取框选区域…")
            self.startRun(runID: runID, question: question, wantsImage: wantsImage, settings: settings) {
                // 等遮罩窗口完全从屏幕上消失再截屏。
                try await Task.sleep(nanoseconds: 180_000_000)
                try Task.checkCancellation()
                return try await ScreenCapturer.captureRegion(selection)
            }
        }
    }

    // MARK: - 运行管理

    @discardableResult
    private func beginRun(status: String) -> UUID {
        currentTask?.cancel()
        currentTask = nil

        let runID = UUID()
        activeRunID = runID
        busy = true
        busyStatusText = status
        lastRunStatus = nil
        refreshAll()
        return runID
    }

    /// 截图 → 本机 OCR →（需要时附带截图）请求模型 → 显示回答。全程不写文件。
    private func startRun(
        runID: UUID,
        question: String,
        wantsImage: Bool,
        settings: AppSettings,
        capture: @escaping () async throws -> CapturedImage
    ) {
        currentTask = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                let captured = try await capture()
                try Task.checkCancellation()

                self.updateBusy("正在本机 OCR（Apple Vision）…", runID: runID)
                let ocr = try await TextRecognizer.recognize(cgImage: captured.cgImage)
                try Task.checkCancellation()

                let result = try await self.askModel(
                    question: question,
                    ocr: ocr,
                    image: captured,
                    settings: settings,
                    wantsImage: wantsImage,
                    runID: runID
                )
                try Task.checkCancellation()
                guard self.activeRunID == runID else { return }

                self.panelController.showAnswer(
                    result.text,
                    meta: self.metaLine(image: captured, ocr: ocr, attachedImage: result.attachedImage)
                )
                self.lastRunStatus = "● 完成 · OCR \(ocr.lineCount) 行"
                self.finishRun(runID: runID)
            } catch {
                self.finishRunWithError(runID: runID, error: error)
            }
        }
    }

    private func askModel(
        question: String,
        ocr: OCRResult,
        image: CapturedImage,
        settings: AppSettings,
        wantsImage: Bool,
        runID: UUID
    ) async throws -> AnswerResult {
        let attach = PromptBuilder.shouldAttachImage(
            userRequested: wantsImage,
            ocrText: ocr.text,
            autoWhenOCRShort: settings.autoAttachImageWhenOCRShort
        )

        if attach {
            if wantsImage {
                updateBusy("正在请求模型（按你的勾选附带截图）…", runID: runID)
            } else {
                let count = ocr.text.trimmingCharacters(in: .whitespacesAndNewlines).count
                updateBusy("OCR 只识别到 \(count) 个字符，本次会附带截图；正在请求模型…", runID: runID)
            }
        } else {
            updateBusy("正在请求模型（只发送 OCR 文字）…", runID: runID)
        }

        let apiKey = APIKeyStore.loadAPIKey() ?? ""
        return try await AnswerEngine.ask(
            settings: settings,
            apiKey: apiKey,
            question: question,
            ocrText: ocr.text,
            cgImage: attach ? image.cgImage : nil,
            attachImage: attach
        )
    }

    private func updateBusy(_ text: String, runID: UUID) {
        guard activeRunID == runID, !Task.isCancelled else { return }
        busyStatusText = text
        refreshAll()
    }

    private func finishRun(runID: UUID) {
        guard activeRunID == runID else { return }
        activeRunID = nil
        currentTask = nil
        busy = false
        busyStatusText = ""
        refreshAll()
    }

    private func finishRunWithError(runID: UUID, error: Error) {
        guard activeRunID == runID else { return }

        if error is CancellationError || Task.isCancelled {
            finishRun(runID: runID)
            return
        }
        if let answerError = error as? AnswerError, answerError == .cancelled {
            finishRun(runID: runID)
            return
        }

        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        panelController.showError(message)
        lastRunStatus = "● 未完成"
        finishRun(runID: runID)
    }

    /// 取消当前任务（不刷新界面，调用方决定后续状态）。
    private func cancelActiveRun(stopMessage: String? = nil) {
        currentTask?.cancel()
        currentTask = nil
        if activeRunID != nil || busy {
            activeRunID = nil
            busy = false
            busyStatusText = ""
            if let stopMessage {
                lastRunStatus = stopMessage
            }
        }
    }

    private func stopRun() {
        guard busy else { return }
        cancelActiveRun(stopMessage: "● 已停止")
        refreshAll()
    }

    private func metaLine(image: CapturedImage, ocr: OCRResult, attachedImage: Bool) -> String {
        let sourceText: String
        switch image.source {
        case .window:
            sourceText = "窗口「\(image.source.label)」"
        case .region:
            sourceText = "框选区域"
        }
        return "来源：\(sourceText) · OCR \(ocr.lineCount) 行 · \(attachedImage ? "已附带截图" : "仅发送 OCR 文字")"
    }

    // MARK: - 设置窗口

    private func openSettings() {
        // 面板层级比普通窗口高，先收起并清空，避免它浮在设置窗口上面。
        hidePanel()

        if settingsWindowController == nil {
            let controller = SettingsWindowController(settingsStore: settingsStore)
            controller.onClose = { [weak self] in self?.settingsWindowClosed() }
            settingsWindowController = controller
        }
        settingsWindowController?.applyWindowSharingType(settingsStore.load().windowSharingType)

        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let frontmostPID, frontmostPID != getpid() {
            pendingSettingsPreviousPID = frontmostPID
        } else if pendingSettingsPreviousPID == nil {
            pendingSettingsPreviousPID = privacyMonitor.lastExternalPID
        }

        settingsWindowController?.present()
    }

    private func settingsWindowClosed() {
        settingsWindowController = nil
        restoreFocus(to: pendingSettingsPreviousPID)
        pendingSettingsPreviousPID = nil
        privacyMonitor.refresh()
        refreshAll()
    }

    private func restoreFocus(to pid: pid_t?) {
        guard let pid, pid != getpid(), let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.activate(options: [])
    }
}