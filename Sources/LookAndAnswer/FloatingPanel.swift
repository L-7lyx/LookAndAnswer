import AppKit
import Carbon.HIToolbox

/// 半透明、小尺寸、浮在其他窗口上面的回答面板。
/// 关键点：
/// - `.nonactivatingPanel`：点它不会激活我们的 App，也不会把焦点从当前应用抢走；
/// - `becomesKeyOnlyIfNeeded = true`：只是显示出来时不会成为键盘焦点，只有点了回答文字/输入框才接收键盘；
/// - `.statusBar` 层级 + `.canJoinAllSpaces` + `.fullScreenAuxiliary`：全屏应用上也看得到；
/// - `canBecomeMain = false`：永远不会成为主窗口；
/// - `isMovableByWindowBackground = true`：没有标题栏，拖面板空白处就能移动。
final class FloatingPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = false // 拖动交给面板空白处的 DragAreaView
        animationBehavior = .utilityWindow
        appearance = NSAppearance(named: .darkAqua)
        alphaValue = 0.9 // 整体半透明，配合 HUD 材质
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// 输入框：左键照常输入；右键（或点右上角 ⋯ 按钮）弹出自定义菜单（框选区域、附带截图、停止、退出等）。
final class ContextMenuTextField: NSTextField {
    var menuProvider: (() -> NSMenu?)?
    /// 自定义右键处理：右键时先把面板设为 key 再弹菜单，避免非激活面板弹不出菜单。
    var onRightClick: ((NSEvent) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        menuProvider?() ?? super.menu(for: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick(event)
        } else {
            super.rightMouseDown(with: event)
        }
    }
}

/// 面板空白处（背景）：按在文字区域以外的地方可以直接拖动整个面板。
final class DragAreaView: NSVisualEffectView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

/// 悬浮面板的界面和状态。只负责显示，不碰截图和网络。
/// 界面：顶部细状态行 + 三个小图标（⋯ 菜单 / ⚙ 设置 / ✕ 隐藏）、半透明回答框（可选中复制）、底部输入框。
final class PanelController: NSObject, NSTextFieldDelegate, NSMenuDelegate {
    let panel: FloatingPanel

    private let statusLabel = NSTextField(labelWithString: "")
    private let moreButton = NSButton()
    private let settingsButton = NSButton()
    private let hideButton = NSButton()
    private let answerTextView = NSTextView()
    private let answerScrollView = NSScrollView()
    private let resultMetaLabel = NSTextField(labelWithString: "")
    private let questionField = ContextMenuTextField()
    private let questionMenu = NSMenu()

    private var hasPositionedPanel = false
    private var escapeMonitor: Any?

    /// 输入框右键菜单里的“附带截图”，对应以前面板上的复选框。
    private var wantsImageState = false
    private var isPausedNow = false
    private var isBusyNow = false

    var onCaptureWindow: (() -> Void)?
    var onCaptureRegion: (() -> Void)?
    var onStop: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onHide: (() -> Void)?
    /// 面板显示/隐藏时回调（AppController 用它开关“面板可见期间的 Esc 全局热键”）。
    var onVisibilityChanged: ((Bool) -> Void)?

    private static let panelSize = NSSize(width: 380, height: 210)

    override init() {
        panel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: PanelController.panelSize)
        )
        super.init()
        buildUI()
        panel.onEscape = { [weak self] in self?.onHide?() }
        // 面板自己是键盘焦点时（点了回答文字/输入框），Esc 直接隐藏并清空。
        // 用本地事件监听，避免焦点在输入框里时 Esc 被字段编辑器吃掉。
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == UInt16(kVK_Escape),
                  self.panel.isKeyWindow else { return event }
            self.onHide?()
            return nil
        }
        showPlaceholder()
    }

    deinit {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
    }

    // MARK: - 对外状态

    var isVisible: Bool { panel.isVisible }

    /// 参照 pluely / Electron 的 content protection：把面板加入或移出屏幕捕获。
    func applyWindowSharingType(_ type: NSWindow.SharingType) {
        panel.sharingType = type
    }

    var questionText: String {
        questionField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var wantsImage: Bool {
        wantsImageState
    }

    /// 更新面板状态：
    /// - `pausedReason` 非空 → 暂停状态，禁用输入框；
    /// - `busyStatus` 非空 → 处理中，右键菜单里的「停止」可用；
    /// - 都为空 → 就绪/上次结果状态。
    func apply(pausedReason: String?, busyStatus: String?, idleText: String?) {
        let paused = pausedReason != nil
        let busy = !paused && busyStatus != nil
        isPausedNow = paused
        isBusyNow = busy
        questionField.isEnabled = !paused

        if let pausedReason {
            statusLabel.stringValue = "● 已暂停：\(pausedReason)"
            statusLabel.textColor = .systemOrange
            statusLabel.toolTip = "已暂停：\(pausedReason)。此状态下不会截图，也不会发送任何内容。"
            statusLabel.isHidden = false
        } else if let busyStatus {
            statusLabel.stringValue = "● \(busyStatus)"
            statusLabel.textColor = NSColor(calibratedRed: 0.45, green: 0.72, blue: 1.0, alpha: 1.0)
            statusLabel.toolTip = busyStatus
            statusLabel.isHidden = false
        } else if let idleText {
            statusLabel.stringValue = idleText
            statusLabel.textColor = NSColor.white.withAlphaComponent(0.66)
            statusLabel.toolTip = nil
            statusLabel.isHidden = false
        } else {
            statusLabel.stringValue = ""
            statusLabel.toolTip = nil
            statusLabel.isHidden = true
        }
    }

    func showAnswer(_ text: String, meta: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.white.withAlphaComponent(0.93),
            .paragraphStyle: paragraph
        ]
        answerTextView.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: attributes)
        )
        answerTextView.scrollToBeginningOfDocument(nil)

        resultMetaLabel.stringValue = meta
        resultMetaLabel.isHidden = meta.isEmpty
    }

    func showError(_ message: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.systemOrange,
            .paragraphStyle: paragraph
        ]
        answerTextView.textStorage?.setAttributedString(
            NSAttributedString(string: "⚠️ " + message, attributes: attributes)
        )
        answerTextView.scrollToBeginningOfDocument(nil)
        resultMetaLabel.stringValue = ""
        resultMetaLabel.isHidden = true
    }

    func showPlaceholder() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let text = """
        按 ⌃⌥A 看当前窗口，或在下方输入题目后回车。

        • 右上角 ⚙ 打开设置；⋯ 或右键输入框打开操作菜单（框选区域、附带截图、停止、退出）
        • 文字识别（OCR）在本机用 Apple Vision 完成
        • 默认只发 OCR 文字，勾选“附带截图”才把截图发给模型
        • 截图、OCR 结果、回答都只放在内存里，隐藏即清空
        • 回答文字可选中复制 · Esc 隐藏 · 拖空白处移动面板
        """
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.white.withAlphaComponent(0.5),
            .paragraphStyle: paragraph
        ]
        answerTextView.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: attributes)
        )
        answerTextView.scrollToBeginningOfDocument(nil)
        resultMetaLabel.stringValue = ""
        resultMetaLabel.isHidden = true
    }

    // MARK: - 显示 / 隐藏

    /// 显示面板但不激活 App、不抢焦点。
    func showPanel() {
        positionPanelIfNeeded()
        panel.orderFrontRegardless()
        onVisibilityChanged?(true)
    }

    /// 只是临时藏起来（框选时用），不清空内容。
    func setPanelVisible(_ visible: Bool) {
        if visible {
            showPanel()
        } else {
            panel.orderOut(nil)
            onVisibilityChanged?(false)
        }
    }

    /// 隐藏并清空：问题、回答、来源说明全部从内存里去掉。
    func hideAndClear() {
        panel.orderOut(nil)
        questionField.stringValue = ""
        wantsImageState = false
        showPlaceholder()
        onVisibilityChanged?(false)
    }

    // MARK: - 界面搭建

    private func positionPanelIfNeeded() {
        guard !hasPositionedPanel else { return }
        hasPositionedPanel = true

        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }
        let size = PanelController.panelSize
        let origin = NSPoint(
            x: visibleFrame.maxX - size.width - 16,
            y: visibleFrame.maxY - size.height - 16
        )
        panel.setFrameOrigin(origin)
    }

    private func buildUI() {
        // 背景：HUD 毛玻璃 + 圆角；按在空白处可拖动面板（文字区/输入框自己处理鼠标）。
        let effect = DragAreaView(frame: NSRect(origin: .zero, size: PanelController.panelSize))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        panel.contentView = effect

        // 顶部细状态行：只在有内容（正在…/已暂停/上次结果）时显示
        statusLabel.font = .systemFont(ofSize: 10, weight: .medium)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.isHidden = true

        // 右上角小按钮：⋯ 操作菜单 / ⚙ 设置 / ✕ 隐藏并清空
        setupIconButton(moreButton, symbol: "ellipsis", tooltip: "操作菜单（框选区域、附带截图、停止、退出）", action: #selector(morePressed))
        setupIconButton(settingsButton, symbol: "gearshape", tooltip: "设置", action: #selector(settingsPressed))
        setupIconButton(hideButton, symbol: "xmark", tooltip: "隐藏并清空（Esc）", action: #selector(hidePressed))

        let statusSpacer = NSView()
        statusSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let statusRow = NSStackView(views: [statusLabel, statusSpacer, moreButton, settingsButton, hideButton])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 4
        statusRow.detachesHiddenViews = true
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        // 回答区（可选中、可复制）
        configureAnswerViews()

        // 结果来源行（默认隐藏）
        resultMetaLabel.font = .systemFont(ofSize: 9.5)
        resultMetaLabel.textColor = NSColor.white.withAlphaComponent(0.5)
        resultMetaLabel.lineBreakMode = .byTruncatingTail
        resultMetaLabel.maximumNumberOfLines = 1
        resultMetaLabel.isHidden = true

        // 底部输入框：回车 = 看当前窗口；右键 = 菜单（设置等）
        questionField.placeholderString = "输入题目，回车看当前窗口；右键设置"
        questionField.font = .systemFont(ofSize: 12)
        questionField.bezelStyle = .roundedBezel
        questionField.focusRingType = .none
        questionField.target = self
        questionField.action = #selector(windowButtonPressed)
        questionField.delegate = self
        questionField.menu = questionMenu
        questionField.menuProvider = { [weak self] in self?.questionMenu }
        questionField.onRightClick = { [weak self] event in self?.showQuestionMenu(event: event) }

        questionMenu.delegate = self
        questionMenu.autoenablesItems = false

        let root = NSStackView(views: [
            statusRow,
            answerScrollView,
            resultMetaLabel,
            questionField
        ])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 6
        root.detachesHiddenViews = true
        root.translatesAutoresizingMaskIntoConstraints = false

        effect.addSubview(root)

        for view in [statusRow, answerScrollView, resultMetaLabel, questionField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            root.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
            root.topAnchor.constraint(equalTo: effect.topAnchor, constant: 10),
            root.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -10)
        ])

        answerScrollView.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        answerScrollView.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        answerScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
    }

    private func configureAnswerViews() {
        answerTextView.frame = NSRect(x: 0, y: 0, width: 350, height: 140)
        answerTextView.autoresizingMask = [.width]
        answerTextView.isVerticallyResizable = true
        answerTextView.isHorizontallyResizable = false
        answerTextView.minSize = NSSize(width: 0, height: 0)
        answerTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        answerTextView.textContainer?.widthTracksTextView = true
        answerTextView.textContainer?.containerSize = NSSize(width: 350, height: CGFloat.greatestFiniteMagnitude)
        answerTextView.isEditable = false
        answerTextView.isSelectable = true
        answerTextView.drawsBackground = false
        answerTextView.font = .systemFont(ofSize: 13)
        answerTextView.textColor = NSColor.white.withAlphaComponent(0.92)
        answerTextView.textContainerInset = NSSize(width: 4, height: 6)
        answerTextView.isRichText = false
        answerTextView.usesFindBar = false
        answerTextView.isAutomaticLinkDetectionEnabled = false
        answerTextView.isAutomaticDataDetectionEnabled = false
        answerTextView.allowsUndo = false

        answerScrollView.documentView = answerTextView
        answerScrollView.hasVerticalScroller = true
        answerScrollView.hasHorizontalScroller = false
        answerScrollView.autohidesScrollers = true
        answerScrollView.drawsBackground = true
        answerScrollView.backgroundColor = NSColor.black.withAlphaComponent(0.18)
        answerScrollView.borderType = .noBorder
        answerScrollView.wantsLayer = true
        answerScrollView.layer?.cornerRadius = 8
        answerScrollView.layer?.masksToBounds = true
    }

    private func setupIconButton(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) ?? NSImage()
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.isBordered = false
        button.bezelStyle = .inline
        button.contentTintColor = NSColor.white.withAlphaComponent(0.72)
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 20).isActive = true
        button.heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    // MARK: - 输入框右键菜单 / ⋯ 菜单

    /// 右键输入框：先把面板设为 key 再弹菜单（非激活面板直接弹 NSMenu 可能弹不出来）。
    private func showQuestionMenu(event: NSEvent) {
        refreshQuestionMenu()
        panel.makeKey()
        let point = questionField.convert(event.locationInWindow, from: nil)
        questionMenu.popUp(positioning: nil, at: point, in: questionField)
    }

    /// 点右上角 ⋯：在按钮下方弹同一份菜单。
    @objc private func morePressed() {
        refreshQuestionMenu()
        panel.makeKey()
        let point = NSPoint(x: moreButton.bounds.minX, y: moreButton.bounds.minY - 4)
        questionMenu.popUp(positioning: nil, at: point, in: moreButton)
    }

    private func refreshQuestionMenu() {
        menuNeedsUpdate(questionMenu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === questionMenu else { return }
        menu.removeAllItems()

        let canRun = !isPausedNow && !isBusyNow
        menu.addItem(makeMenuItem("看当前窗口", #selector(windowButtonPressed), enabled: canRun))
        menu.addItem(makeMenuItem("框选区域", #selector(regionButtonPressed), enabled: canRun))

        let attachItem = makeMenuItem("附带截图（需要看图时发给模型）", #selector(toggleAttachAction), enabled: canRun)
        attachItem.state = wantsImageState ? .on : .off
        menu.addItem(attachItem)

        menu.addItem(.separator())
        menu.addItem(makeMenuItem("停止", #selector(stopButtonPressed), enabled: isBusyNow))
        menu.addItem(makeMenuItem("隐藏并清空（Esc）", #selector(hidePressed), enabled: true))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("设置…", #selector(settingsPressed), enabled: true))
        menu.addItem(makeMenuItem("退出 LookAndAnswer", #selector(quitPressed), enabled: true))
    }

    private func makeMenuItem(_ title: String, _ action: Selector, enabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        return item
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        // 正在输入时右键由字段编辑器（NSTextView）处理，让它也弹同一个菜单。
        (questionField.currentEditor() as? NSTextView)?.menu = questionMenu
    }

    // MARK: - 菜单 / 输入框动作

    @objc private func windowButtonPressed() { onCaptureWindow?() }
    @objc private func regionButtonPressed() { onCaptureRegion?() }
    @objc private func stopButtonPressed() { onStop?() }
    @objc private func settingsPressed() { onOpenSettings?() }
    @objc private func hidePressed() { onHide?() }
    @objc private func quitPressed() { NSApp.terminate(nil) }
    @objc private func toggleAttachAction() { wantsImageState.toggle() }
}