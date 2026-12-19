import AppKit
import ScreenCaptureKit

// 后台读取菜单栏时遮住系统的临时展开，并拦截输入。窗口不参与屏幕截图。
@MainActor
final class StatusBarCover {
    private var panels: [NSPanel] = []
    private var generation = 0

    var isVisible: Bool { !panels.isEmpty }

    func hide() {
        generation += 1
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
    }

    func show(displays: [Display], primaryTop: CGFloat) async {
        hide()
        guard !displays.isEmpty else { return }
        let revision = generation
        var prepared: [(CGRect, CGImage?)] = []
        for display in displays {
            guard !Task.isCancelled, revision == generation else { return }
            let frame = display.menuRegion
            var image: CGImage?
            if #available(macOS 15.2, *), CGPreflightScreenCaptureAccess() {
                let source = CGRect(x: frame.minX, y: primaryTop - frame.maxY,
                                    width: frame.width, height: frame.height)
                image = try? await SCScreenshotManager.captureImage(in: source)
            }
            prepared.append((frame, image))
        }
        guard !Task.isCancelled, revision == generation else { return }
        for (frame, image) in prepared {
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.hasShadow = false
            panel.backgroundColor = .clear
            panel.hidesOnDeactivate = false
            panel.animationBehavior = .none
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            panel.collectionBehavior = [.stationary, .fullScreenAuxiliary, .ignoresCycle]
            panel.ignoresMouseEvents = false
            panel.sharingType = .none
            panel.setAccessibilityElement(false)

            if let image {
                let view = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
                view.image = NSImage(cgImage: image, size: frame.size)
                view.imageScaling = .scaleAxesIndependently
                panel.contentView = view
            } else {
                let view = NSVisualEffectView(frame: CGRect(origin: .zero, size: frame.size))
                view.material = .menu
                view.blendingMode = .withinWindow
                view.state = .active
                panel.contentView = view
            }
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
    }
}
