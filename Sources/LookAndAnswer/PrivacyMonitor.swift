import AppKit

/// 监听前台应用和运行中的应用，判断现在是否应该自动暂停。
/// 只读取 Bundle ID，不读取窗口内容、不读键盘、不联网。
final class PrivacyMonitor: NSObject {
    private let settingsStore: SettingsStore
    private let workspace = NSWorkspace.shared

    private(set) var decision: PauseDecision = .allow
    private(set) var lastExternalPID: pid_t?
    private(set) var lastExternalBundleID: String?

    /// 暂停状态发生变化时回调（在主线程）。
    var onChange: ((PauseDecision) -> Void)?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        super.init()
    }

    func start() {
        rememberCurrentExternalApp()

        let center = workspace.notificationCenter
        center.addObserver(
            self,
            selector: #selector(applicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceApplicationsChanged(_:)),
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceApplicationsChanged(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )

        refresh()
    }

    deinit {
        workspace.notificationCenter.removeObserver(self)
    }

    /// 重新计算暂停状态；只有结果变化时才回调 `onChange`。
    func refresh() {
        let frontmost = workspace.frontmostApplication
        let frontmostBundle: String?

        if let frontmost, frontmost.processIdentifier != getpid() {
            lastExternalPID = frontmost.processIdentifier
            lastExternalBundleID = frontmost.bundleIdentifier
            frontmostBundle = frontmost.bundleIdentifier
        } else {
            // 前台是我们自己（例如刚点过面板或设置窗口）时，用最近一次的外部应用来判断。
            frontmostBundle = lastExternalBundleID
        }

        let running = Set(workspace.runningApplications.compactMap { $0.bundleIdentifier })
        let newDecision = settingsStore.load().pausePolicy.evaluate(
            frontmostBundleID: frontmostBundle,
            runningBundleIDs: running
        )

        if newDecision != decision {
            decision = newDecision
            onChange?(newDecision)
        }
    }

    /// “看当前窗口”要截谁：优先当前前台的外部应用，其次最近一次激活过的外部应用。
    func targetExternalPID() -> pid_t? {
        if let frontmost = workspace.frontmostApplication, frontmost.processIdentifier != getpid() {
            return frontmost.processIdentifier
        }
        return lastExternalPID
    }

    // MARK: - 通知

    @objc private func applicationActivated(_ notification: Notification) {
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           app.processIdentifier != getpid() {
            lastExternalPID = app.processIdentifier
            lastExternalBundleID = app.bundleIdentifier
        }
        refresh()
    }

    @objc private func workspaceApplicationsChanged(_ notification: Notification) {
        refresh()
    }

    private func rememberCurrentExternalApp() {
        if let frontmost = workspace.frontmostApplication, frontmost.processIdentifier != getpid() {
            lastExternalPID = frontmost.processIdentifier
            lastExternalBundleID = frontmost.bundleIdentifier
        }
    }
}