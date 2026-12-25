import AppKit

extension AppSettings {
    /// 窗口的“屏幕捕获共享类型”。
    ///
    /// 参照 pluely 所用的 Tauri `set_content_protected(true)` / Electron `setContentProtection(true)`：
    /// 它们在 macOS 上最终都是把 `NSWindow.sharingType` 设为 `.none`。
    /// 这里把同一个开关应用到本应用的所有窗口：悬浮面板、设置窗口、框选遮罩。
    ///
    /// 注意（如实说明）：Apple 把 `.none` 标为 legacy，macOS 15 起基于 ScreenCaptureKit
    /// 的录屏 / 会议软件可能仍会拍到窗口；它只对仍然尊重 sharingType 的旧式捕获生效。
    var windowSharingType: NSWindow.SharingType {
        hideFromScreenCapture ? .none : .readOnly
    }
}
