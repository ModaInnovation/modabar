import AppKit

// 入口仅负责显示。指针位置由控制器读取，菜单栏的点击和拖动仍交给系统。
@MainActor
final class TopIndicator: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        setAccessibilityElement(false)
    }

    func show(region: CGRect, style: TopStyle) {
        let notch = style == .notch
        let width = notch ? region.width : 44
        let height = notch ? min(32, region.height - 4) : 4
        let rect = CGRect(x: region.midX - width / 2, y: region.maxY - height - (notch ? 0 : 2),
                          width: width, height: height).integral
        guard !isVisible || frame != rect else { return }
        setFrame(rect, display: false)
        let view = NSView(frame: CGRect(origin: .zero, size: rect.size))
        view.wantsLayer = true
        if notch {
            let path = CGMutablePath()
            let radius: CGFloat = 10
            let shoulder: CGFloat = 5
            path.move(to: CGPoint(x: 0, y: height))
            path.addQuadCurve(to: CGPoint(x: shoulder, y: height - shoulder), control: CGPoint(x: shoulder, y: height))
            path.addLine(to: CGPoint(x: shoulder, y: radius))
            path.addQuadCurve(to: CGPoint(x: shoulder + radius, y: 0), control: CGPoint(x: shoulder, y: 0))
            path.addLine(to: CGPoint(x: width - shoulder - radius, y: 0))
            path.addQuadCurve(to: CGPoint(x: width - shoulder, y: radius), control: CGPoint(x: width - shoulder, y: 0))
            path.addLine(to: CGPoint(x: width - shoulder, y: height - shoulder))
            path.addQuadCurve(to: CGPoint(x: width, y: height), control: CGPoint(x: width - shoulder, y: height))
            path.closeSubpath()
            let shape = CAShapeLayer()
            shape.path = path
            shape.fillColor = NSColor.black.cgColor
            view.layer?.addSublayer(shape)
        } else {
            view.layer?.cornerRadius = 2
            view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            view.layer?.borderWidth = 0.5
            view.layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        }
        contentView = view
        orderFrontRegardless()
    }
}

extension Display {
    func coveredByFullScreen(_ windows: [[String: Any]], primaryTop: CGFloat) -> Bool {
        let screen = CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
        for window in windows {
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.intersects(screen), rect.width > 50, rect.height > 50 else { continue }
            // 对比完整屏幕边界，区分最大化窗口和全屏窗口。
            if rect.insetBy(dx: -1, dy: -1).contains(screen) { return true }
        }
        return false
    }
}
