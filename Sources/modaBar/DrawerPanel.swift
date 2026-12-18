import AppKit

@MainActor
final class DrawerPanel: NSPanel {
    var activate: ((MenuEntry, MenuClickIntent) -> Void)?
    var dismiss: (() -> Void)?
    var search: (() -> Void)?
    var togglePin: (() -> Void)?
    private var pin: NSButton?
    private var buttons: [DrawerButton] = []
    private var selected: DrawerButton?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        appearance = NSAppearance(named: .aqua)
        level = .popUpMenu
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        title = tr("modaBar 第二菜单栏")
        isMovable = false
    }

    func present(on display: Display, anchorX: CGFloat?, entries: [MenuEntry] = [],
                 images: [UUID: MenuArtwork] = [:], message: String = tr("收纳区为空"),
                 besideNotch: Bool = false, hovering: Bool = false, pinned: Bool = false,
                 favorites: Int = 0, recent: Int = 0, passive: Bool = false) {
        let animate = hovering && !isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let lightIcons = images.values.filter(\.lightGlyph).count
        appearance = NSAppearance(named: lightIcons > images.count / 2 ? .darkAqua : .aqua)
        selected = nil
        let row = NSView()
        let fixed = NSView()
        var x: CGFloat = 0
        var fixedWidth: CGFloat = 0
        buttons = entries.map { entry in
            let button = DrawerButton(entry: entry, artwork: images[entry.id]?.image) { [weak self] intent in
                self?.activate?(entry, intent)
            }
            if fixed.subviews.count < favorites {
                button.setFrameOrigin(CGPoint(x: fixedWidth, y: 0))
                fixed.addSubview(button)
                fixedWidth += button.frame.width
                return button
            }
            if recent > 0 && row.subviews.count == recent {
                row.addSubview(Self.separator(at: x + 5))
                x += 11
            }
            button.setFrameOrigin(CGPoint(x: x, y: 0))
            row.addSubview(button)
            x += button.frame.width
            return button
        }
        if buttons.isEmpty {
            let label = NSTextField(labelWithString: message)
            label.textColor = .secondaryLabelColor
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.sizeToFit()
            label.setFrameOrigin(CGPoint(x: 10, y: round((36 - label.frame.height) / 2)))
            row.addSubview(label)
            x = label.frame.maxX + 10
        }
        row.setFrameSize(CGSize(width: x, height: 36))
        fixed.setFrameSize(CGSize(width: fixedWidth, height: 36))
        let gap: CGFloat = fixedWidth > 0 && x > 0 ? 11 : 0
        let controls: CGFloat = hovering ? 90 : 58
        let placement = display.panelFrame(size: CGSize(width: x + fixedWidth + gap + controls, height: 46), anchorX: anchorX,
                                           besideNotch: besideNotch)
        setFrame(placement, display: false)
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: placement.size))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        background.layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        background.layer?.borderWidth = 0.5
        let available = max(1, placement.width - controls - gap)
        let leading = min(fixedWidth, available - min(x, floor(available * 0.4)))
        func addScroll(_ content: NSView, left: CGFloat, width: CGFloat) {
            guard width > 0 else { return }
            let scroll = DrawerScrollView(frame: CGRect(x: left, y: 5, width: width, height: 36))
            scroll.drawsBackground = false
            scroll.documentView = content
            background.addSubview(scroll)
        }
        addScroll(fixed, left: 8, width: leading)
        if gap > 0 { background.addSubview(Self.separator(at: 13 + leading, y: 12)) }
        addScroll(row, left: 8 + leading + gap, width: available - leading)
        background.addSubview(Self.separator(at: placement.width - controls + 12, y: 12))
        let find = NSButton(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: tr("搜索菜单栏图标"))!,
                            target: self, action: #selector(findItems))
        find.isBordered = false
        find.contentTintColor = .secondaryLabelColor
        find.frame = CGRect(x: placement.width - 41, y: 5, width: 34, height: 36)
        find.toolTip = tr("搜索菜单栏图标")
        background.addSubview(find)
        if hovering {
            let button = NSButton(frame: CGRect(x: placement.width - 73, y: 5, width: 32, height: 36))
            button.isBordered = false
            button.target = self
            button.action = #selector(pinClicked)
            pin = button
            updatePin(pinned)
            background.addSubview(button)
        }
        contentView = background
        if animate {
            let slide = CABasicAnimation(keyPath: "position.y")
            slide.fromValue = 8
            slide.toValue = 0
            slide.isAdditive = true
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [slide, fade]
            group.duration = 0.19
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            background.layer?.add(group, forKey: "reveal")
        }
        if passive || (hovering && !pinned) { orderFrontRegardless() } else { makeKeyAndOrderFront(nil) }
    }

    @objc private func pinClicked() { togglePin?() }

    private static func separator(at x: CGFloat, y: CGFloat = 7) -> NSBox {
        let line = NSBox(frame: CGRect(x: x, y: y, width: 1, height: 22))
        line.boxType = .separator
        return line
    }

    func updatePin(_ pinned: Bool) {
        let title = pinned ? tr("取消固定") : tr("固定第二菜单栏")
        pin?.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: title)
        pin?.contentTintColor = pinned ? .systemIndigo : .secondaryLabelColor
        pin?.toolTip = title
        pin?.setAccessibilityLabel(title)
    }

    func refresh(_ readings: [UUID: LiveReading]) {
        for button in buttons {
            if let reading = readings[button.entry.id] { button.update(reading) }
        }
    }

    func hide() {
        orderOut(nil)
        pin = nil
        contentView = nil
        selected = nil
        buttons = []
    }

    @objc private func findItems() { search?() }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { super.sendEvent(event); return }
        switch event.keyCode {
        case 53: dismiss?()
        case 123, 124:
            guard !buttons.isEmpty else { return }
            let step = event.keyCode == 124 ? 1 : -1
            let index = selected.flatMap { buttons.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
            selected?.keyboardFocus = false
            selected = buttons[(index + step + buttons.count) % buttons.count]
            selected?.keyboardFocus = true
            if let selected { selected.scrollToVisible(selected.bounds) }
        case 36, 76:
            if let selected { activate?(selected.entry, MenuClickIntent(right: false, modifiers: event.modifierFlags)) }
        default: super.sendEvent(event)
        }
    }
}

private final class DrawerScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let documentView, documentView.frame.width > contentSize.width else { return }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let destination = contentView.bounds.minX - delta * (event.hasPreciseScrollingDeltas ? 1 : 24)
        contentView.scroll(to: CGPoint(x: min(max(0, destination), documentView.frame.width - contentSize.width), y: 0))
        reflectScrolledClipView(contentView)
    }
}

private final class DrawerButton: NSButton {
    let entry: MenuEntry
    private let click: (MenuClickIntent) -> Void
    private var reading: LiveReading?
    private var pressedModifiers: NSEvent.ModifierFlags?
    var keyboardFocus = false { didSet { drawHighlight() } }
    private var hovered = false { didSet { drawHighlight() } }

    init(entry: MenuEntry, artwork: NSImage?, click: @escaping (MenuClickIntent) -> Void) {
        self.entry = entry
        self.click = click
        let iconWidth = min(108, max(36, (artwork?.size.width ?? 0) + 4))
        let width = entry.stat?.displayWidth ?? (entry.metric == nil ? iconWidth : 118)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 36))
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 8
        setButtonType(.momentaryChange)
        focusRingType = .none
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        if entry.stat == nil, entry.metric == nil, let artwork {
            image = artwork
        } else if let symbol = entry.systemSymbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        } else {
            image = entry.icon?.copy() as? NSImage
            image?.isTemplate = false
            image?.size = CGSize(width: 23, height: 23)
        }
        target = self
        action = #selector(press)
        update(LiveReading(entry: entry, title: entry.metric ?? entry.detail))
        setAccessibilityLabel(entry.displayName)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    func update(_ next: LiveReading) {
        guard next != reading else { return }
        reading = next
        let stacked = next.value.contains("\n")
        if !next.value.isEmpty {
            imagePosition = stacked ? .noImage : .imageLeading
            font = .monospacedDigitSystemFont(ofSize: stacked ? 10 : 11.5, weight: .semibold)
            title = next.value
            cell?.usesSingleLineMode = !stacked
            cell?.wraps = stacked
        } else {
            title = ""
            imagePosition = .imageOnly
        }
        let detail = entry.stat == nil ? next.value : next.title
        toolTip = detail.isEmpty ? entry.displayName : entry.displayName + "\n" + detail
        setAccessibilityValue(next.value)
    }

    private func drawHighlight() {
        layer?.backgroundColor = (keyboardFocus ? NSColor.controlAccentColor.withAlphaComponent(0.17) :
            NSColor.labelColor.withAlphaComponent(hovered ? 0.075 : 0)).cgColor
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {
        pressedModifiers = event.modifierFlags
        defer { pressedModifiers = nil }
        super.mouseDown(with: event)
    }
    override func rightMouseDown(with event: NSEvent) {
        pressedModifiers = event.modifierFlags
        highlight(true)
    }
    override func rightMouseUp(with event: NSEvent) {
        defer { pressedModifiers = nil }
        highlight(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            click(MenuClickIntent(right: true, modifiers: pressedModifiers ?? event.modifierFlags))
        }
    }
    @objc private func press() {
        click(MenuClickIntent(right: false, modifiers: pressedModifiers ?? NSApp.currentEvent?.modifierFlags ?? []))
    }
}
