import AppKit

@MainActor
final class DrawerPanel: NSPanel {
    var activate: ((MenuEntry, MenuClickIntent) -> Void)?
    var dismiss: (() -> Void)?
    var search: (() -> Void)?
    var reload: (() -> Void)?
    var togglePin: (() -> Void)?
    private var pin: NSButton?
    private weak var refreshButton: NSButton?
    private var buttons: [DrawerButton] = []
    private var selected: DrawerButton?
    private var grid: DrawerGrid?
    private struct ContentKey: Equatable {
        let display: Display
        let layout: DrawerLayout
        let entries: [UUID]
        let images: [ObjectIdentifier?]
        let favorites: Int
        let recent: Int
        let besideNotch: Bool
        let language: AppLanguage
    }
    private var contentKey: ContentKey?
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
                 favorites: Int = 0, recent: Int = 0, passive: Bool = false, layout: DrawerLayout) {
        let animate = hovering && !isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // 仅复用同一份快照的手动展开视图。悬停、预览、刷新和空状态独立绘制。
        if !hovering && !passive && !entries.isEmpty {
            let key = ContentKey(display: display, layout: layout, entries: entries.map(\.id),
                                 images: entries.map { entry in images[entry.id].map { ObjectIdentifier($0.image) } },
                                 favorites: favorites, recent: recent, besideNotch: besideNotch,
                                 language: AppLocale.shared.language)
            if contentKey == key, let contentView {
                let next = display.panelFrame(size: frame.size, anchorX: anchorX, besideNotch: besideNotch)
                if frame.origin != next.origin { setFrameOrigin(next.origin) }
                for case let scroll as NSScrollView in contentView.subviews {
                    scroll.documentView?.scroll(.zero)
                }
                makeKeyAndOrderFront(nil)
                return
            }
            contentKey = key
        } else { contentKey = nil }
        let artwork = entries.compactMap { images[$0.id] }
        let lightIcons = artwork.filter(\.lightGlyph).count
        appearance = NSAppearance(named: !layout.multiline && lightIcons > artwork.count / 2 ? .darkAqua : .aqua)
        selected = nil
        pin = nil
        grid = nil
        if let columns = layout.columns, !entries.isEmpty {
            let bounds = display.panelFrame(size: display.frame.size, anchorX: anchorX, besideNotch: besideNotch)
            grid = DrawerGrid(count: entries.count, columns: columns, favorites: favorites, bounds: bounds.size, compact: layout.compact)
        }
        let row = NSView()
        let fixed = NSView()
        var x: CGFloat = 0
        var fixedWidth: CGFloat = 0
        buttons = entries.enumerated().map { index, entry in
            let button = DrawerButton(entry: entry, artwork: images[entry.id], grid: grid,
                                      favorite: index < favorites) { [weak self] intent in
                self?.activate?(entry, intent)
            }
            if let grid {
                button.setFrameOrigin(grid.cell(index).origin)
                return button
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
        let controls: CGFloat = hovering ? 122 : 90
        let size = grid?.size ?? CGSize(width: x + fixedWidth + gap + controls, height: 46)
        let placement = display.panelFrame(size: size, anchorX: anchorX,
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
        if grid != nil { background.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.68).cgColor }
        let available = max(1, placement.width - controls - gap)
        let leading = min(fixedWidth, available - min(x, floor(available * 0.4)))
        func addScroll(_ content: NSView, left: CGFloat, width: CGFloat) {
            guard width > 0 else { return }
            let scroll = DrawerScrollView(frame: CGRect(x: left, y: 5, width: width, height: 36))
            scroll.drawsBackground = false
            scroll.documentView = content
            background.addSubview(scroll)
        }
        if let grid {
            addGrid(grid, to: background)
        } else {
            addScroll(fixed, left: 8, width: leading)
            if gap > 0 { background.addSubview(Self.separator(at: 13 + leading, y: 12)) }
            addScroll(row, left: 8 + leading + gap, width: available - leading)
            background.addSubview(Self.separator(at: placement.width - controls + 12, y: 12))
        }
        let find = NSButton(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: tr("搜索菜单栏图标"))!,
                            target: self, action: #selector(findItems))
        find.isBordered = false
        find.contentTintColor = .secondaryLabelColor
        find.frame = CGRect(x: placement.width - 41, y: 5, width: 34, height: 36)
        if grid != nil {
            let iconOnly = grid?.compact == true
            find.title = iconOnly ? "" : tr("搜索图标")
            find.font = .systemFont(ofSize: 12, weight: .medium)
            find.imagePosition = iconOnly ? .imageOnly : .imageLeading
            find.frame = CGRect(x: 10, y: 3, width: iconOnly ? 32 : min(112, placement.width - 58), height: 34)
            find.alignment = .left
        }
        find.toolTip = tr("搜索菜单栏图标")
        background.addSubview(find)
        let refresh = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: tr("刷新图标"))!,
                               target: self, action: #selector(refreshItems))
        refresh.isBordered = false
        refresh.toolTip = tr("刷新图标")
        refresh.contentTintColor = .secondaryLabelColor
        let inset: CGFloat = hovering ? 74 : 42
        refresh.frame = CGRect(x: placement.width - (grid == nil ? 73 : inset), y: grid == nil ? 5 : 2, width: 32, height: 34)
        if grid != nil && refresh.frame.minX < find.frame.maxX {
            find.title = ""
            find.imagePosition = .imageOnly
            find.frame.size.width = 32
        }
        if grid == nil || refresh.frame.minX >= find.frame.maxX {
            background.addSubview(refresh)
            refreshButton = refresh
        }
        if hovering {
            let button = NSButton(frame: CGRect(x: placement.width - 105, y: 5, width: 32, height: 36))
            if grid != nil { button.frame.origin = CGPoint(x: placement.width - 42, y: 2) }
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

    private func addGrid(_ layout: DrawerGrid, to background: NSView) {
        let width = layout.size.width - DrawerGrid.padding * 2
        let fixed = GridDocument()
        let content = GridDocument()
        let pinnedHeight = CGFloat(layout.pinnedRows) * layout.rowHeight
        let top = background.bounds.height - DrawerGrid.padding
        fixed.frame = CGRect(x: DrawerGrid.padding, y: top - pinnedHeight, width: width, height: pinnedHeight)
        content.frame = CGRect(x: 0, y: 0, width: width, height: CGFloat(layout.rows) * layout.rowHeight - pinnedHeight)
        for (index, button) in buttons.enumerated() {
            let document = index < layout.pinnedRows * layout.columns ? fixed : content
            document.addSubview(button)
        }
        background.addSubview(fixed)
        let scroll = NSScrollView(frame: CGRect(x: DrawerGrid.padding, y: DrawerGrid.footer, width: width,
                                               height: top - pinnedHeight - DrawerGrid.footer))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = layout.rows > layout.visibleRows
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = content
        background.addSubview(scroll)
        let line = NSBox(frame: CGRect(x: DrawerGrid.padding, y: DrawerGrid.footer - 1, width: width, height: 1))
        line.boxType = .separator
        background.addSubview(line)
    }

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
        selected = nil
        if contentKey != nil {
            for button in buttons { button.resetInteraction() }
        } else { discardContent() }
    }

    func discardContent() {
        contentKey = nil
        pin = nil
        contentView = nil
        selected = nil
        buttons = []
        grid = nil
    }

    func setRefreshing() {
        contentKey = nil
        refreshButton?.isEnabled = false
        for button in buttons { button.isEnabled = false }
    }

    @objc private func refreshItems() { reload?() }
    @objc private func findItems() { search?() }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { super.sendEvent(event); return }
        switch event.keyCode {
        case 53: dismiss?()
        case 123, 124, 125, 126:
            guard !buttons.isEmpty else { return }
            let index = selected.flatMap { buttons.firstIndex(of: $0) }
            let next: Int
            if let grid, let target = grid.neighbor(index, key: event.keyCode) {
                next = target
            } else {
                guard event.keyCode == 123 || event.keyCode == 124 else { return }
                let step = event.keyCode == 124 ? 1 : -1
                next = ((index ?? (step > 0 ? -1 : 0)) + step + buttons.count) % buttons.count
            }
            selected?.keyboardFocus = false
            selected = buttons[next]
            selected?.keyboardFocus = true
            if let selected { selected.scrollToVisible(selected.bounds) }
        case 36, 76:
            if let selected, selected.isEnabled { activate?(selected.entry, MenuClickIntent(right: false, modifiers: event.modifierFlags)) }
        default: super.sendEvent(event)
        }
    }
}

private final class GridDocument: NSView {
    override var isFlipped: Bool { true }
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

    private let gridMode: Bool
    private let compact: Bool

    init(entry: MenuEntry, artwork: MenuArtwork?, grid: DrawerGrid?, favorite: Bool,
         click: @escaping (MenuClickIntent) -> Void) {
        gridMode = grid != nil
        compact = grid?.compact == true
        self.entry = entry
        self.click = click
        let iconWidth = min(108, max(36, (artwork?.image.size.width ?? 0) + 4))
        let width = entry.stat?.displayWidth ?? (entry.metric == nil ? iconWidth : 118)
        let size = grid?.cell(0).size ?? CGSize(width: width, height: 36)
        super.init(frame: CGRect(origin: .zero, size: size))
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 8
        setButtonType(.momentaryChange)
        focusRingType = .none
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        if entry.stat == nil, entry.metric == nil, let artwork {
            image = gridMode ? artwork.onLightSurface : artwork.image
        } else if let symbol = entry.systemSymbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            symbolConfiguration = NSImage.SymbolConfiguration(pointSize: compact ? 17 : 14, weight: .medium)
        } else {
            image = entry.icon?.copy() as? NSImage
            image?.isTemplate = false
            image?.size = gridMode ? CGSize(width: 29, height: 29) : CGSize(width: 23, height: 23)
        }
        target = self
        action = #selector(press)
        update(LiveReading(entry: entry, title: entry.metric ?? entry.detail))
        if gridMode && !compact {
            let caption = DrawerCaption(labelWithString: entry.shortName)
            caption.alignment = .center
            caption.font = .systemFont(ofSize: 11, weight: .medium)
            caption.textColor = .secondaryLabelColor
            caption.lineBreakMode = .byTruncatingTail
            caption.frame = CGRect(x: 3, y: 39, width: size.width - 6, height: 16)
            caption.setAccessibilityElement(false)
            addSubview(caption)
        }
        if gridMode && favorite {
            let star = DrawerCaption(labelWithString: "★")
            star.font = .systemFont(ofSize: compact ? 8 : 10)
            star.textColor = .systemIndigo
            star.frame = CGRect(x: size.width - (compact ? 11 : 15), y: 2, width: 11, height: 14)
            star.setAccessibilityElement(false)
            addSubview(star)
        }
        setAccessibilityLabel(entry.displayName)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard gridMode else { super.draw(dirtyRect); return }
        guard let cell else { return }
        let width = min(bounds.width - 4, max(32, ceil(cell.cellSize.width) + 2))
        let top = compact ? (bounds.height - 36) / 2 : 3
        cell.draw(withFrame: CGRect(x: round((bounds.width - width) / 2), y: top, width: width, height: 36), in: self)
    }

    func update(_ next: LiveReading) {
        guard next != reading else { return }
        reading = next
        let stacked = next.value.contains("\n")
        if !compact && !next.value.isEmpty {
            imagePosition = stacked || (gridMode && next.value.count > 6) ? .noImage : .imageLeading
            font = .monospacedDigitSystemFont(ofSize: stacked || (gridMode && next.value.count > 8) ? 10 : 11.5, weight: .semibold)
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

    func resetInteraction() {
        pressedModifiers = nil
        if keyboardFocus { keyboardFocus = false }
        if hovered { hovered = false }
        if isHighlighted { highlight(false) }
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
        guard isEnabled else { return }
        pressedModifiers = event.modifierFlags
        highlight(true)
    }
    override func rightMouseUp(with event: NSEvent) {
        defer { pressedModifiers = nil }
        highlight(false)
        if isEnabled, let pressedModifiers, bounds.contains(convert(event.locationInWindow, from: nil)) {
            click(MenuClickIntent(right: true, modifiers: pressedModifiers))
        }
    }
    @objc private func press() {
        click(MenuClickIntent(right: false, modifiers: pressedModifiers ?? NSApp.currentEvent?.modifierFlags ?? []))
    }
}

private final class DrawerCaption: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
