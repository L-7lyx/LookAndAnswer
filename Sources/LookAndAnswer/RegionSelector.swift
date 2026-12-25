import AppKit
import CoreGraphics

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
    }
}

/// 全屏框选遮罩：每块屏幕盖一层半透明窗口，拖动出矩形后回调所选区域。
/// 只做选区，不截任何图；按 Esc 或点一下不拖动都会取消。
final class RegionSelector: NSObject {
    private var windows: [SelectionWindow] = []
    private var completion: ((RegionSelection?) -> Void)?
    private var finished = false

    func begin(
        windowSharingType: NSWindow.SharingType,
        completion: @escaping (RegionSelection?) -> Void
    ) {
        self.completion = completion
        finished = false

        // 框选需要键盘（Esc）和鼠标，所以这一次允许本应用临时激活；结束后会把焦点还给原来的应用。
        NSApp.activate(ignoringOtherApps: true)

        for screen in NSScreen.screens {
            let window = SelectionWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.configure(for: screen)
            window.sharingType = windowSharingType

            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.screen = screen
            view.onFinish = { [weak self] selection in
                self?.finish(selection)
            }
            view.onCancel = { [weak self] in
                self?.finish(nil)
            }

            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            windows.append(window)
        }
    }

    private func finish(_ selection: RegionSelection?) {
        guard !finished else { return }
        finished = true

        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()

        let callback = completion
        completion = nil
        DispatchQueue.main.async {
            callback?(selection)
        }
    }
}

final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func configure(for screen: NSScreen) {
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
    }
}

final class SelectionView: NSView {
    var screen: NSScreen?
    var onFinish: ((RegionSelection?) -> Void)?
    var onCancel: (() -> Void)?

    private var startPoint: NSPoint?
    private var currentPoint: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private var selectionRect: NSRect? {
        guard let startPoint, let currentPoint else { return nil }
        return NSRect(
            x: min(startPoint.x, currentPoint.x),
            y: min(startPoint.y, currentPoint.y),
            width: abs(currentPoint.x - startPoint.x),
            height: abs(currentPoint.y - startPoint.y)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        // 整屏压暗，中间挖出选区
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        if let selection = selectionRect, selection.width > 1, selection.height > 1 {
            NSColor.clear.setFill()
            selection.fill(using: .copy)

            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: selection)
            outline.lineWidth = 1.5
            outline.stroke()
        }

        let hint: String
        if let selection = selectionRect, selection.width > 1, selection.height > 1 {
            hint = "松开鼠标完成框选 · \(Int(selection.width)) × \(Int(selection.height)) · Esc 取消"
        } else {
            hint = "拖动框选要提问的区域 · Esc 取消"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = hint.size(withAttributes: attributes)
        let origin = NSPoint(x: bounds.midX - textSize.width / 2, y: bounds.maxY - 64)
        let background = NSRect(
            x: origin.x - 12,
            y: origin.y - 6,
            width: textSize.width + 24,
            height: textSize.height + 12
        )
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: background, xRadius: 8, yRadius: 8).fill()
        hint.draw(at: origin, withAttributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        startPoint = point
        currentPoint = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        currentPoint = convert(event.locationInWindow, from: nil)

        guard let selection = selectionRect,
              selection.width >= 8,
              selection.height >= 8,
              let screen,
              let window else {
            onCancel?()
            return
        }

        let screenRect = window.convertToScreen(selection)
        let displayRect = CGRect(
            x: screenRect.minX - screen.frame.minX,
            y: screen.frame.maxY - screenRect.maxY,
            width: screenRect.width,
            height: screenRect.height
        )
        let result = RegionSelection(
            displayID: screen.displayID,
            rectInDisplayPoints: displayRect,
            backingScaleFactor: screen.backingScaleFactor
        )
        onFinish?(result)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }
}