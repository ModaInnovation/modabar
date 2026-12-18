import AppKit
import ScreenCaptureKit

// MenuBarAgent 会把屏幕左侧的图标向右推。等系统排好位置，再从入口向左露出真实图标。
@MainActor
final class InlineReveal {
    private var transition: Task<Void, Never>?
    private var cover: NSPanel?

    func cancel() {
        transition?.cancel()
        transition = nil
        cover?.orderOut(nil)
        cover = nil
    }

    func start(region: CGRect, primaryTop: CGFloat, expand: @escaping @MainActor () -> Void) {
        cancel()
        guard #available(macOS 15.2, *), region.width > 0, CGPreflightScreenCaptureAccess() else {
            expand()
            return
        }
        transition = Task { [weak self] in
            let source = CGRect(x: region.minX, y: primaryTop - region.maxY, width: region.width, height: region.height)
            let image = try? await SCScreenshotManager.captureImage(in: source)
            guard let self, !Task.isCancelled else { return }
            guard let image else { expand(); return }
            let window = NSPanel(contentRect: region, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.hasShadow = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.collectionBehavior = [.stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            window.setAccessibilityElement(false)
            let view = NSImageView(frame: CGRect(origin: .zero, size: region.size))
            view.image = NSImage(cgImage: image, size: region.size)
            view.wantsLayer = true
            window.contentView = view
            window.setFrame(region, display: true)
            self.cover = window
            window.orderFrontRegardless()
            expand()
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let mask = CALayer()
                mask.backgroundColor = CGColor.black
                mask.anchorPoint = .zero
                mask.bounds.size = CGSize(width: 0, height: region.height)
                view.layer?.mask = mask
                let reveal = CABasicAnimation(keyPath: "bounds.size.width")
                reveal.fromValue = region.width
                reveal.toValue = 0
                reveal.duration = 0.24
                reveal.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                mask.add(reveal, forKey: "uncover")
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            self.cancel()
        }
    }
}
