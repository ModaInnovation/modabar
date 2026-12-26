import AppKit
import ModaPermissions
import ScreenCaptureKit

// 系统排列和图标过渡并行。过渡期间只按身份转交点击，不能点到下面正在移动的相邻项。
@MainActor
final class InlineReveal {
    private var transition: Task<Void, Never>?
    private var cover: NSPanel?
    private var prepared: (area: CGRect, capture: Task<CGImage?, Never>)?

    func cancel(keepPrepared: Bool = false) {
        if !keepPrepared {
            prepared?.capture.cancel()
            prepared = nil
        }
        transition?.cancel()
        transition = nil
        cover?.orderOut(nil)
        cover = nil
    }

    // 在入口按下时开始，只复用本次手势的菜单栏背景。拖出按钮取消时也会释放。
    func prepare(region: CGRect, primaryTop: CGFloat) {
        guard #available(macOS 15.2, *), region.width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              ScreenCaptureAccess.preflight() else { return }
        prepared?.capture.cancel()
        let source = CGRect(x: region.minX, y: primaryTop - region.maxY, width: region.width, height: region.height)
        let capture = Task { try? await SCScreenshotManager.captureImage(in: source) }
        prepared = (source, capture)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            if self?.prepared?.capture == capture { self?.prepared = nil }
        }
    }

    func start(region: CGRect, primaryTop: CGFloat, snapshot: DrawerSnapshot,
               activate: @escaping (MenuEntry, MenuClickIntent) -> Void, expand: @escaping @MainActor () -> Void) {
        let pending = prepared
        prepared = nil
        cancel()
        guard #available(macOS 15.2, *), region.width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              ScreenCaptureAccess.preflight() else {
            expand()
            return
        }
        transition = Task { [weak self] in
            let source = CGRect(x: region.minX, y: primaryTop - region.maxY, width: region.width, height: region.height)
            let row = InlineRow(region: source, snapshot: snapshot, activate: activate)
            let image: CGImage?
            if let pending, pending.area == source {
                image = await pending.capture.value
            } else {
                image = try? await SCScreenshotManager.captureImage(in: source)
            }
            guard let self, !Task.isCancelled else { return }
            guard let image else { expand(); return }
            let window = NSPanel(contentRect: region, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.hasShadow = false
            window.backgroundColor = .clear
            window.ignoresMouseEvents = row.isEmpty
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.collectionBehavior = [.stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            window.setAccessibilityElement(false)
            let view = NSImageView(frame: CGRect(origin: .zero, size: region.size))
            view.image = NSImage(cgImage: image, size: region.size)
            view.wantsLayer = true
            if !row.isEmpty { view.addSubview(row) }
            window.contentView = view
            window.setFrame(region, display: true)
            self.cover = window
            window.orderFrontRegardless()
            expand()
            if row.isEmpty {
                // 首次读取或切屏后，等原生图标靠近终点再移开背景。
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                Self.wipe(view, fromRight: false)
                try? await Task.sleep(for: .milliseconds(190))
            } else {
                Self.wipe(row, fromRight: true)
                try? await Task.sleep(for: .milliseconds(390))
            }
            guard !Task.isCancelled else { return }
            self.cancel()
        }
    }

    private static func wipe(_ view: NSView, fromRight: Bool) {
        let width = view.bounds.width
        let mask = CALayer()
        mask.backgroundColor = CGColor.black
        mask.anchorPoint = CGPoint(x: fromRight ? 1 : 0, y: 0)
        mask.position = CGPoint(x: fromRight ? width : 0, y: 0)
        mask.bounds.size = CGSize(width: fromRight ? width : 0, height: view.bounds.height)
        view.layer?.mask = mask
        let reveal = CABasicAnimation(keyPath: "bounds.size.width")
        reveal.fromValue = fromRight ? 0 : width
        reveal.toValue = fromRight ? width : 0
        reveal.duration = 0.18
        reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mask.add(reveal, forKey: "uncover")
    }
}

@MainActor
final class InlineRow: NSView {
    private let icons: [(entry: MenuEntry, rect: CGRect, image: NSImage)]
    private let activate: (MenuEntry, MenuClickIntent) -> Void
    private var pressed: (index: Int, right: Bool, modifiers: NSEvent.ModifierFlags)?
    var isEmpty: Bool { icons.isEmpty }

    init(region: CGRect, snapshot: DrawerSnapshot, activate: @escaping (MenuEntry, MenuClickIntent) -> Void) {
        let items = snapshot.entries.filter { $0.section == .drawer && !$0.isOverflow && !$0.obscured }
        let left = max(region.minX, items.map(\.frame.minX).min() ?? region.minX)
        let bounds = CGRect(x: left, y: region.minY, width: max(0, region.maxX - left), height: region.height)
        let available = items.compactMap { item -> (MenuEntry, CGRect, NSImage)? in
            guard region.contains(item.frame), let pixels = snapshot.images[item.id] else { return nil }
            let rect = item.frame.offsetBy(dx: -left, dy: -region.minY)
            return (item, rect, pixels.image)
        }
        icons = snapshot.hasCurrentPositions && available.count * 2 >= items.count ? available : []
        self.activate = activate
        super.init(frame: bounds.offsetBy(dx: -region.minX, dy: -region.minY))
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        for icon in icons { icon.image.draw(in: icon.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { begin(event, right: false) }
    override func rightMouseDown(with event: NSEvent) { begin(event, right: true) }
    override func mouseUp(with event: NSEvent) { finish(event, right: false) }
    override func rightMouseUp(with event: NSEvent) { finish(event, right: true) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { pressed = nil }
    }

    // 按下只记下命中的图标和修饰键，松开时再决定是否转交。主线程不再进入 eventTracking 等待。
    private func begin(_ event: NSEvent, right: Bool) {
        pressed = nil
        let point = convert(event.locationInWindow, from: nil)
        let revealed = layer?.mask?.presentation()?.frame ?? bounds
        guard revealed.contains(point), !event.modifierFlags.contains(.command),
              let index = icons.firstIndex(where: { $0.rect.contains(point) }) else { return }
        pressed = (index, right, event.modifierFlags)
    }

    private func finish(_ event: NSEvent, right: Bool) {
        guard let pressed, pressed.right == right else { return }
        self.pressed = nil
        let icon = icons[pressed.index]
        guard icon.rect.contains(convert(event.locationInWindow, from: nil)) else { return }
        activate(icon.entry, MenuClickIntent(right: pressed.right, modifiers: pressed.modifiers))
    }
}
