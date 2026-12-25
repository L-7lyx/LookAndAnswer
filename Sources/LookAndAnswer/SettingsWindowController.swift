import AppKit

/// 设置窗口：模型接口、API Key、自动暂停名单、白名单模式。
/// 只有点「保存」才会写入：设置进 UserDefaults，API Key 进本机 0600 权限的 api-key.txt。
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private let settingsStore: SettingsStore

    /// 窗口关闭时回调（用来把焦点还给之前的应用）。
    var onClose: (() -> Void)?

    private let baseURLField = NSTextField()
    private let modelField = NSTextField()
    private let apiKeyField = NSSecureTextField()
    private let keyStatusLabel = NSTextField(labelWithString: "")
    private let clearKeyButton = NSButton(title: "清除已保存的 Key", target: nil, action: nil)

    private let pauseFrontmostTextView = NSTextView()
    private let pauseRunningTextView = NSTextView()
    private let allowListTextView = NSTextView()
    private let whitelistCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let autoAttachCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let stealthCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    private var pendingClearKey = false
    private var hasCenteredWindow = false

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 760),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "LookAndAnswer 设置"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed

        super.init(window: window)
        window.delegate = self

        buildUI()
        loadCurrentSettings()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// 把设置窗口本身也纳入或移出屏幕捕获（由 AppController 在显示前及设置变化时调用）。
    func applyWindowSharingType(_ type: NSWindow.SharingType) {
        window?.sharingType = type
    }

    func present() {
        loadCurrentSettings()
        if !hasCenteredWindow {
            hasCenteredWindow = true
            window?.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 读取 / 保存

    private func loadCurrentSettings() {
        let settings = settingsStore.load()

        baseURLField.stringValue = settings.apiBaseURL
        modelField.stringValue = settings.model
        apiKeyField.stringValue = ""

        pendingClearKey = false
        let hasKey = APIKeyStore.loadAPIKey() != nil
        keyStatusLabel.stringValue = hasKey
            ? "本机文件：已保存 API Key（输入新值可覆盖，留空保持不变）"
            : "本机文件：未保存 API Key（本地模型可留空）"
        clearKeyButton.isEnabled = hasKey

        pauseFrontmostTextView.string = SettingsStore.formatBundleList(settings.pauseWhenFrontmost)
        pauseRunningTextView.string = SettingsStore.formatBundleList(settings.pauseWhenRunning)
        allowListTextView.string = SettingsStore.formatBundleList(settings.allowList)
        whitelistCheckbox.state = settings.whitelistOnly ? .on : .off
        autoAttachCheckbox.state = settings.autoAttachImageWhenOCRShort ? .on : .off
        stealthCheckbox.state = settings.hideFromScreenCapture ? .on : .off
    }

    @objc private func savePressed() {
        let baseURL = baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try AnswerEngine.endpointURL(baseURL: baseURL)
        } catch {
            presentAlert("Base URL 格式不正确。请填写以 http:// 或 https:// 开头、包含主机名的地址，例如 https://api.openai.com/v1。")
            return
        }

        let model = modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            presentAlert("模型名称不能为空。")
            return
        }

        do {
            if pendingClearKey {
                APIKeyStore.deleteAPIKey()
                pendingClearKey = false
            }
            let newKey = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newKey.isEmpty {
                try APIKeyStore.saveAPIKey(newKey)
            }
        } catch {
            presentAlert("保存 API Key 失败：\(error.localizedDescription)")
            return
        }

        let newSettings = AppSettings(
            apiBaseURL: baseURL,
            model: model,
            pauseWhenFrontmost: SettingsStore.parseBundleList(pauseFrontmostTextView.string),
            pauseWhenRunning: SettingsStore.parseBundleList(pauseRunningTextView.string),
            whitelistOnly: whitelistCheckbox.state == .on,
            allowList: SettingsStore.parseBundleList(allowListTextView.string),
            autoAttachImageWhenOCRShort: autoAttachCheckbox.state == .on,
            hideFromScreenCapture: stealthCheckbox.state == .on
        )
        settingsStore.save(newSettings)
        window?.close()
    }

    @objc private func cancelPressed() {
        window?.close()
    }

    @objc private func resetListsPressed() {
        pauseFrontmostTextView.string = SettingsStore.formatBundleList(Defaults.pauseWhenFrontmost)
        pauseRunningTextView.string = SettingsStore.formatBundleList(Defaults.pauseWhenRunning)
        allowListTextView.string = ""
        whitelistCheckbox.state = .off
    }

    @objc private func clearKeyPressed() {
        pendingClearKey = true
        apiKeyField.stringValue = ""
        clearKeyButton.isEnabled = false
        keyStatusLabel.stringValue = "本机文件：保存后清除 API Key"
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === apiKeyField else { return }
        if pendingClearKey && !field.stringValue.isEmpty {
            pendingClearKey = false
        }
        if !field.stringValue.isEmpty {
            keyStatusLabel.stringValue = "本机文件：保存后更新 API Key"
        }
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    private func presentAlert(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法保存设置"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - 界面搭建

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        baseURLField.placeholderString = Defaults.apiBaseURL
        baseURLField.font = .systemFont(ofSize: 12)
        baseURLField.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        modelField.placeholderString = Defaults.model
        modelField.font = .systemFont(ofSize: 12)
        modelField.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        apiKeyField.placeholderString = "留空表示不修改"
        apiKeyField.font = .systemFont(ofSize: 12)
        apiKeyField.delegate = self
        apiKeyField.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        clearKeyButton.bezelStyle = .rounded
        clearKeyButton.font = .systemFont(ofSize: 11)
        clearKeyButton.target = self
        clearKeyButton.action = #selector(clearKeyPressed)

        keyStatusLabel.font = .systemFont(ofSize: 11)
        keyStatusLabel.textColor = .secondaryLabelColor

        let apiKeyRow = NSStackView(views: [apiKeyField, clearKeyButton])
        apiKeyRow.orientation = .horizontal
        apiKeyRow.spacing = 8
        apiKeyRow.alignment = .centerY

        let apiSectionTitle = makeSectionTitle("模型接口（OpenAI 兼容）")
        let baseURLRow = makeFieldRow(label: "Base URL", field: baseURLField)
        let modelRow = makeFieldRow(label: "模型", field: modelField)
        let apiKeyFieldRow = makeFieldRow(label: "API Key", field: apiKeyRow)
        let keyStatusRow = makeIndentedRow(keyStatusLabel)

        let apiHint = makeHintLabel("接口要求：POST {Base URL}/chat/completions，支持多模态 image_url；本地 Ollama / LM Studio 等可留空 Key。API Key 只存本机文件（仅当前用户可读）。")

        let separator = NSBox()
        separator.boxType = .separator

        // 自动暂停名单
        let pauseSectionTitle = makeSectionTitle("自动暂停")
        let pauseHint = makeHintLabel("每行一个 Bundle ID，# 开头为注释。Bundle ID 可以在「活动监视器」里查看，或右键应用 → 显示简介。")

        let frontLabel = makeBodyLabel("以下应用在前台时自动暂停（会议、密码管理器等）：")
        let frontScroll = makeListEditor(textView: pauseFrontmostTextView, height: 104)

        let runningLabel = makeBodyLabel("以下应用只要在运行就暂停（屏幕共享、远程控制）：")
        let runningScroll = makeListEditor(textView: pauseRunningTextView, height: 62)

        whitelistCheckbox.title = "仅允许白名单内的应用（开启后，前台应用不在下面名单里时自动暂停）"
        whitelistCheckbox.font = .systemFont(ofSize: 12)
        let allowScroll = makeListEditor(textView: allowListTextView, height: 52)

        autoAttachCheckbox.title = "OCR 识别到的文字太少（少于 \(Defaults.ocrShortCharacterThreshold) 个字符）时，自动附带截图给模型"
        autoAttachCheckbox.font = .systemFont(ofSize: 12)

        stealthCheckbox.title = "对屏幕共享 / 录屏隐身（悬浮面板、设置窗口、框选遮罩不出现在捕获画面里）"
        stealthCheckbox.font = .systemFont(ofSize: 12)
        let stealthHint = makeHintLabel("做法同 pluely / Electron 的 content protection：NSWindow.sharingType = .none。注意：macOS 15 起基于 ScreenCaptureKit 的录屏、截图和会议共享可能仍会拍到；无法防御摄像头或硬件采集，请遵守所在场合的规则。")

        // 底部按钮
        let resetButton = NSButton(title: "恢复默认名单", target: self, action: #selector(resetListsPressed))
        resetButton.bezelStyle = .rounded

        let cancelButton = NSButton(title: "取消", target: self, action: #selector(cancelPressed))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        let saveButton = NSButton(title: "保存", target: self, action: #selector(savePressed))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"

        let buttonSpacer = NSView()
        buttonSpacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        let buttonRow = NSStackView(views: [resetButton, buttonSpacer, cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.alignment = .centerY

        let footer = makeHintLabel("保存后立即生效。设置写入 UserDefaults，API Key 写入本机文件（仅当前用户可读）；不保存截图和历史。")

        let root = NSStackView(views: [
            apiSectionTitle,
            baseURLRow,
            modelRow,
            apiKeyFieldRow,
            keyStatusRow,
            apiHint,
            separator,
            pauseSectionTitle,
            pauseHint,
            frontLabel,
            frontScroll,
            runningLabel,
            runningScroll,
            whitelistCheckbox,
            allowScroll,
            autoAttachCheckbox,
            stealthCheckbox,
            stealthHint,
            buttonRow,
            footer
        ])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 8
        root.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(root)

        for view in root.arrangedSubviews {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            root.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -16)
        ])
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func makeBodyLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        return label
    }

    private func makeHintLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        return label
    }

    private func makeFieldRow(label: String, field: NSView) -> NSStackView {
        let labelField = NSTextField(labelWithString: label)
        labelField.font = .systemFont(ofSize: 12)
        labelField.alignment = .right
        labelField.translatesAutoresizingMaskIntoConstraints = false
        labelField.widthAnchor.constraint(equalToConstant: 76).isActive = true

        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        let stack = NSStackView(views: [labelField, field])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return stack
    }

    private func makeIndentedRow(_ view: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.widthAnchor.constraint(equalToConstant: 76).isActive = true

        let stack = NSStackView(views: [spacer, view])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return stack
    }

    private func makeListEditor(textView: NSTextView, height: CGFloat) -> NSScrollView {
        let width: CGFloat = 560

        textView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        textView.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 5, height: 5)

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true

        return scroll
    }
}