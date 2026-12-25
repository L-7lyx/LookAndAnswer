import CoreGraphics
import Foundation

/// 一张刚截下来的图。只存在于内存里：不写文件、不进缓存、不进入任何历史记录。
struct CapturedImage {
    let cgImage: CGImage
    let source: CaptureSource
}

/// 截图的来源，只用来在界面上告诉用户“这次看的是哪里”。
enum CaptureSource: Equatable {
    case window(appName: String, title: String)
    case region

    var label: String {
        switch self {
        case .window(let appName, let title):
            if title.isEmpty { return appName.isEmpty ? "当前窗口" : appName }
            return appName.isEmpty ? title : "\(appName) · \(title)"
        case .region:
            return "框选区域"
        }
    }
}

/// 本机 Vision OCR 的结果。`text` 只发给已经配置好的模型接口，不落盘。
struct OCRResult: Equatable {
    let text: String
    let lineCount: Int

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 框选出来的区域：已经换算成“相对于所在显示器、左上角为原点、单位为点”的矩形。
struct RegionSelection: Equatable {
    let displayID: CGDirectDisplayID
    let rectInDisplayPoints: CGRect
    let backingScaleFactor: CGFloat
}

/// 面向用户的错误。所有文案都尽量直白，方便在悬浮面板里直接显示。
enum CaptureError: LocalizedError {
    case paused(reason: String)
    case permissionDenied
    case noTargetWindow
    case invalidRegion
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .paused(let reason):
            return "已暂停（\(reason)），不会截图，也不会发送任何内容。"
        case .permissionDenied:
            return "没有“屏幕录制”权限。请到 系统设置 → 隐私与安全性 → 屏幕与系统音频录制 里打开 LookAndAnswer，然后重新打开应用。"
        case .noTargetWindow:
            return "没有找到可捕获的窗口。请先切到目标应用，或改用「框选区域」。"
        case .invalidRegion:
            return "框选区域无效，或对应的显示器已经变化，请重试。"
        case .captureFailed(let message):
            return "截图失败：\(message)"
        }
    }
}