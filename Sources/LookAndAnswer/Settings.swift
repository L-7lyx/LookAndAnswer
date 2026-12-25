import Foundation

/// 默认设置。名单里的 Bundle ID 只是“默认值”，用户都可以在设置窗口里改。
enum Defaults {
    static let apiBaseURL = "https://api.openai.com/v1"
    static let model = "gpt-4o-mini"

    /// 本机 OCR 识别出的有效字符少于这个数时，认为“只靠文字答不了”，自动附带截图（可在设置里关闭）。
    static let ocrShortCharacterThreshold = 24

    /// OCR 文本最大长度，防止一次把整屏乱码都发出去（约 12000 字符）。
    static let maxOCRCharactersSent = 12_000

    // 密钥只存在本机 0600 文件（APIKeyStore）里，不写 UserDefaults。

    // 前台时暂停：密码管理器、会议 / 通话、屏幕共享 / 远程控制。
    static let pauseWhenFrontmost: [String] = [
        // 密码管理器
        "com.1password.1password",
        "com.bitwarden.desktop",
        "com.lastpass.LastPass",
        "com.apple.keychainaccess",
        "org.keepassxc.keepassxc",
        "com.dashlane.dashlane",
        "com.apple.SecurityAgent",
        // 会议 / 通话
        "us.zoom.xos",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.apple.FaceTime",
        "com.cisco.webexmeetingsapp",
        "com.tencent.meeting",
        "com.electron.lark",
        "com.bytedance.feishu",
        "com.alibaba.DingTalkMac",
        "com.tencent.xinWeChat",
        "com.tinyspeck.slackmacgap",
        // 屏幕共享 / 远程控制客户端
        "com.apple.ScreenSharing",
        "com.teamviewer.TeamViewer",
        "com.anydesk.AnyDesk",
        "com.realvnc.vncviewer",
        "com.google.chrome.remote_desktop"
    ]

    // 只要在运行就暂停：屏幕共享 / 远程控制。只要它们开着，就认为可能正在被共享或被操控。
    static let pauseWhenRunning: [String] = [
        "com.apple.ScreenSharing",
        "com.teamviewer.TeamViewer",
        "com.anydesk.AnyDesk",
        "com.realvnc.vncviewer",
        "com.google.chrome.remote_desktop"
    ]
}

/// 应用设置（不含 API Key）。全部存 UserDefaults，只有少量普通偏好，不保存任何截图或历史。
struct AppSettings: Equatable {
    var apiBaseURL: String
    var model: String
    var pauseWhenFrontmost: [String]
    var pauseWhenRunning: [String]
    var whitelistOnly: Bool
    var allowList: [String]
    var autoAttachImageWhenOCRShort: Bool
    /// 对屏幕共享 / 录屏隐身：把面板、设置窗口、框选遮罩的 `NSWindow.sharingType` 设为 `.none`。
    /// 做法参照 pluely 所用的 Tauri / Electron “content protection”，默认开启。
    var hideFromScreenCapture: Bool

    static let `default` = AppSettings(
        apiBaseURL: Defaults.apiBaseURL,
        model: Defaults.model,
        pauseWhenFrontmost: Defaults.pauseWhenFrontmost,
        pauseWhenRunning: Defaults.pauseWhenRunning,
        whitelistOnly: false,
        allowList: [],
        autoAttachImageWhenOCRShort: true,
        hideFromScreenCapture: true
    )

    var pausePolicy: PausePolicy {
        PausePolicy(
            pauseWhenFrontmost: Set(pauseWhenFrontmost),
            pauseWhenRunning: Set(pauseWhenRunning),
            whitelistOnly: whitelistOnly,
            allowList: Set(allowList)
        )
    }
}

extension Notification.Name {
    static let lookAndAnswerSettingsDidChange = Notification.Name("LookAndAnswer.settingsDidChange")
}

/// 设置的读写。`UserDefaults` 可注入，便于测试。
final class SettingsStore {
    static let shared = SettingsStore()

    private let defaults: UserDefaults

    private enum Keys {
        static let apiBaseURL = "lookAndAnswer.apiBaseURL"
        static let model = "lookAndAnswer.model"
        static let pauseWhenFrontmost = "lookAndAnswer.pauseWhenFrontmost"
        static let pauseWhenRunning = "lookAndAnswer.pauseWhenRunning"
        static let whitelistOnly = "lookAndAnswer.whitelistOnly"
        static let allowList = "lookAndAnswer.allowList"
        static let autoAttachImageWhenOCRShort = "lookAndAnswer.autoAttachImageWhenOCRShort"
        static let hideFromScreenCapture = "lookAndAnswer.hideFromScreenCapture"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AppSettings {
        AppSettings(
            apiBaseURL: defaults.string(forKey: Keys.apiBaseURL) ?? Defaults.apiBaseURL,
            model: defaults.string(forKey: Keys.model) ?? Defaults.model,
            pauseWhenFrontmost: defaults.stringArray(forKey: Keys.pauseWhenFrontmost) ?? Defaults.pauseWhenFrontmost,
            pauseWhenRunning: defaults.stringArray(forKey: Keys.pauseWhenRunning) ?? Defaults.pauseWhenRunning,
            whitelistOnly: defaults.bool(forKey: Keys.whitelistOnly),
            allowList: defaults.stringArray(forKey: Keys.allowList) ?? [],
            autoAttachImageWhenOCRShort: (defaults.object(forKey: Keys.autoAttachImageWhenOCRShort) as? Bool) ?? true,
            hideFromScreenCapture: (defaults.object(forKey: Keys.hideFromScreenCapture) as? Bool) ?? true
        )
    }

    func save(_ new: AppSettings) {
        defaults.set(new.apiBaseURL, forKey: Keys.apiBaseURL)
        defaults.set(new.model, forKey: Keys.model)
        defaults.set(new.pauseWhenFrontmost, forKey: Keys.pauseWhenFrontmost)
        defaults.set(new.pauseWhenRunning, forKey: Keys.pauseWhenRunning)
        defaults.set(new.whitelistOnly, forKey: Keys.whitelistOnly)
        defaults.set(new.allowList, forKey: Keys.allowList)
        defaults.set(new.autoAttachImageWhenOCRShort, forKey: Keys.autoAttachImageWhenOCRShort)
        defaults.set(new.hideFromScreenCapture, forKey: Keys.hideFromScreenCapture)
        NotificationCenter.default.post(name: .lookAndAnswerSettingsDidChange, object: self)
    }

    /// 把设置窗口里的多行文本解析成 Bundle ID 列表：
    /// - 每行一个 Bundle ID；
    /// - 空行和以 # 开头的行忽略；
    /// - 统一转小写、去重，保持首次出现的顺序。
    static func parseBundleList(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let identifier = line.lowercased()
            if seen.insert(identifier).inserted {
                result.append(identifier)
            }
        }
        return result
    }

    static func formatBundleList(_ identifiers: [String]) -> String {
        identifiers.joined(separator: "\n")
    }
}