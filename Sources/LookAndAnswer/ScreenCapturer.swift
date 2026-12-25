import AppKit
import CoreGraphics
import ScreenCaptureKit

/// 只做一件事：用 Apple ScreenCaptureKit 截一帧。不录屏、不录音、不持续采集。
enum ScreenCapturer {
    /// 单边最多 4096 像素，避免 5K 屏截图占太多内存，也足够 OCR 使用。
    static let maxPixelDimension: CGFloat = 4096

    /// 捕获指定进程的“主窗口”：该进程当前在屏幕上的、层级为 0 的窗口里面积最大的那个。
    /// 使用 desktopIndependentWindow 过滤器：即使目标窗口被别的窗口挡住，也只截目标窗口自己。
    static func captureFrontWindow(pid: pid_t) async throws -> CapturedImage {
        let content = try await shareableContent()

        let candidates = content.windows.filter { window in
            guard let app = window.owningApplication else { return false }
            return app.processID == pid
                && window.isOnScreen
                && window.windowLayer == 0
                && window.frame.width >= 120
                && window.frame.height >= 80
        }

        guard let window = candidates.max(by: { area($0.frame) < area($1.frame) }) else {
            throw CaptureError.noTargetWindow
        }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = min(
            CGFloat(filter.pointPixelScale),
            maxPixelDimension / max(window.frame.width, window.frame.height)
        )

        let config = SCStreamConfiguration()
        config.width = max(1, Int((window.frame.width * scale).rounded()))
        config.height = max(1, Int((window.frame.height * scale).rounded()))
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.captureResolution = .best

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let appName = window.owningApplication?.applicationName ?? ""
            let title = window.title ?? ""
            return CapturedImage(cgImage: image, source: .window(appName: appName, title: title))
        } catch {
            throw mapCaptureError(error)
        }
    }

    /// 捕获显示器上的一块矩形区域。我们自己的窗口（悬浮面板、框选遮罩）会被排除在截图之外。
    static func captureRegion(_ selection: RegionSelection) async throws -> CapturedImage {
        let content = try await shareableContent()

        guard let display = content.displays.first(where: { $0.displayID == selection.displayID }) else {
            throw CaptureError.invalidRegion
        }

        let displayBounds = CGRect(x: 0, y: 0, width: CGFloat(display.width), height: CGFloat(display.height))
        let rect = selection.rectInDisplayPoints.intersection(displayBounds)
        guard rect.width >= 8, rect.height >= 8 else {
            throw CaptureError.invalidRegion
        }

        let ownWindows = content.windows.filter { $0.owningApplication?.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let scale = min(selection.backingScaleFactor, maxPixelDimension / max(rect.width, rect.height))

        let config = SCStreamConfiguration()
        config.sourceRect = rect
        config.width = max(1, Int((rect.width * scale).rounded()))
        config.height = max(1, Int((rect.height * scale).rounded()))
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsDisplay = true
        config.captureResolution = .best

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return CapturedImage(cgImage: image, source: .region)
        } catch {
            throw mapCaptureError(error)
        }
    }

    // MARK: - 私有工具

    private static func shareableContent() async throws -> SCShareableContent {
        do {
            // 第一次调用会触发系统的“屏幕录制”授权弹窗。
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw mapCaptureError(error)
        }
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        max(0, rect.width) * max(0, rect.height)
    }

    private static func mapCaptureError(_ error: Error) -> CaptureError {
        let nsError = error as NSError
        // SCStreamErrorUserDeclined = -3801（SCError.h）
        let userDeclinedCode = -3801
        if nsError.domain == SCStreamErrorDomain, nsError.code == userDeclinedCode {
            return .permissionDenied
        }
        return .captureFailed(nsError.localizedDescription)
    }
}