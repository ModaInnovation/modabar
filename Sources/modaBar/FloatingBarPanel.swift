import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI

enum FloatingBarMode: Equatable {
    case icons
    case search
    case guide
}

enum FloatingBarEscapeAction: Equatable {
    case returnedToIcons
    case dismissed
}

enum FloatingBarControlKind: String, Equatable, CaseIterable, Identifiable {
    case pin
    case organize
    case refresh
    case search

    var id: Self { self }
}

enum FloatingBarClickPolicy {
    /// Ordinary right-click passes through to the original app menu bar item;
    /// Option+Right-click opens modaBar's lightweight quick-management menu.
    static func shouldShowQuickMenu(right: Bool, modifiers: NSEvent.ModifierFlags) -> Bool {
        right && modifiers.contains(.option)
    }

    /// When the user picks "Open Original Menu" from the quick menu, send a plain right-click
    /// without requiring Option to remain held after clicking the NSMenuItem.
    static func originalMenuIntent(origin: CGPoint? = nil) -> MenuClickIntent {
        MenuClickIntent(right: true, modifiers: [], origin: origin)
    }

    static func shouldTriggerTypeToSearch(characters: String?, modifiers: NSEvent.ModifierFlags, keyCode: UInt16) -> Bool {
        guard let characters, !characters.isEmpty else { return false }
        let blocked: Set<UInt16> = [36, 48, 49, 51, 53, 76, 117, 123, 124, 125, 126]
        guard !blocked.contains(keyCode) else { return false }
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return false }
        return characters.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }
}

enum FloatingBarMetrics {
    static let cornerRadius: CGFloat = 16
    static let controlSize: CGFloat = 26
    static let controlSpacing: CGFloat = 2
    static let horizontalPadding: CGFloat = 8
    static let rowHeight: CGFloat = 36
    static let singleRowPanelHeight: CGFloat = 48
    static let searchWidth: CGFloat = 408
    static let guideEnglishWidth: CGFloat = 470
    static let guideChineseWidth: CGFloat = 408
    static let noticeHeight: CGFloat = 56
    static let noticeMinimumWidth: CGFloat = 260

    static func noticeHeight(for message: String?, in panelWidth: CGFloat) -> CGFloat {
        guard let message, !message.isEmpty else { return 0 }
        let textWidth = max(40, panelWidth - 116)
        let rect = (message as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .regular)]
        )
        return max(noticeHeight, ceil(rect.height) + 28)
    }

    static let panelBorderColor = ModaTheme.dynamicColor(
        name: "modaBar.floatingPanelBorder",
        light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10),
        dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14),
        lightHighContrast: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.26),
        darkHighContrast: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.26)
    )

    /// Returns the fixed, ordered control cluster for both single-line and multi-line modes.
    /// Auxiliary buttons are never reversed or silently dropped at narrow widths.
    static func controls(hovering: Bool) -> [FloatingBarControlKind] {
        hovering ? [.pin, .organize, .refresh, .search] : [.organize, .refresh, .search]
    }

    static func controlClusterWidth(hovering: Bool) -> CGFloat {
        let count = CGFloat(controls(hovering: hovering).count)
        return count * controlSize + max(0, count - 1) * controlSpacing + 12
    }

    static func minimumWidth(hovering: Bool) -> CGFloat {
        controlClusterWidth(hovering: hovering) + horizontalPadding * 2 + 64
    }

    static func iconButtonWidth(entry: MenuEntry, artwork: MenuArtwork?) -> CGFloat {
        if let width = entry.reading?.displayWidth { return width }
        if entry.metric != nil { return 118 }
        return min(108, max(36, (artwork?.image.size.width ?? 0) + 8))
    }

    static func iconsSize(
        entries: [MenuEntry],
        images: [UUID: MenuArtwork],
        favorites: Int,
        recent: Int,
        message: String,
        hovering: Bool,
        layout: DrawerLayout,
        bounds: CGSize,
        hasNotice: Bool,
        noticeMessage: String? = nil
    ) -> CGSize {
        let total = rowWidth(entries: entries, images: images, favorites: favorites, recent: recent, message: message, hovering: hovering)
        let layout = layout.fitting(rowWidth: total, in: bounds.width)
        var panelWidth: CGFloat
        let baseHeight: CGFloat
        if let columns = layout.columns, !entries.isEmpty {
            let minGridWidth = minimumWidth(hovering: hovering)
            let grid = DrawerGrid(
                count: entries.count,
                columns: columns,
                favorites: favorites,
                bounds: bounds,
                compact: layout.compact
            )
            panelWidth = max(grid.size.width, minGridWidth)
            baseHeight = grid.size.height
        } else {
            panelWidth = max(minimumWidth(hovering: hovering), total)
            baseHeight = singleRowPanelHeight
        }
        let hasActiveNotice = hasNotice || (noticeMessage.map { !$0.isEmpty } ?? false)
        if hasActiveNotice {
            panelWidth = max(panelWidth, min(bounds.width, noticeMinimumWidth))
        }
        let noticeWidth = min(panelWidth, bounds.width)
        let noticeExtra: CGFloat
        if let noticeMessage, !noticeMessage.isEmpty {
            noticeExtra = noticeHeight(for: noticeMessage, in: noticeWidth)
        } else {
            noticeExtra = hasNotice ? noticeHeight : 0
        }
        return CGSize(width: panelWidth, height: baseHeight + noticeExtra)
    }

    static func rowWidth(
        entries: [MenuEntry],
        images: [UUID: MenuArtwork],
        favorites: Int,
        recent: Int,
        message: String,
        hovering: Bool
    ) -> CGFloat {
        let controls = controlClusterWidth(hovering: hovering)
        var fixedWidth: CGFloat = 0
        var rowWidth: CGFloat = 0
        for (index, entry) in entries.enumerated() {
            let width = iconButtonWidth(entry: entry, artwork: images[entry.id])
            if index < favorites {
                fixedWidth += width
            } else {
                if recent > 0 && index == favorites + recent {
                    rowWidth += 11
                }
                rowWidth += width
            }
        }
        if entries.isEmpty {
            let textWidth = (message as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width
            rowWidth = ceil(textWidth) + 24
        }
        let gap: CGFloat = fixedWidth > 0 && rowWidth > 0 ? 11 : 0
        return fixedWidth + gap + rowWidth + controls + horizontalPadding * 2 + 12
    }
}

struct FloatingBarNotice: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let tone: ModaBannerTone
}

struct FloatingBarSnapshot {
    var mode: FloatingBarMode = .icons
    var entries: [MenuEntry] = []
    var images: [UUID: MenuArtwork] = [:]
    var iconStyle: MenuIconStyle = .menuBar
    var readings: [UUID: LiveReading] = [:]
    var favoritesCount: Int = 0
    var recentCount: Int = 0
    var favoriteKeys: Set<String> = []
    var message: String = tr("收纳区为空")
    var hovering: Bool = false
    var pinned: Bool = false
    var passive: Bool = false
    var isRefreshing: Bool = false
    var layout: DrawerLayout = DrawerLayout(stored: nil)
    var selectedIndex: Int?
    var notice: FloatingBarNotice?
    var focusSearchTrigger: Int = 0
    var isPanelVisible: Bool = false
}

@MainActor
final class FloatingBarModel: ObservableObject {
    let search = MenuSearch()

    @Published private(set) var snapshot = FloatingBarSnapshot()

    var mode: FloatingBarMode {
        get { snapshot.mode }
        set { snapshot.mode = newValue }
    }
    var entries: [MenuEntry] {
        get { snapshot.entries }
        set { snapshot.entries = newValue }
    }
    var images: [UUID: MenuArtwork] {
        get { snapshot.images }
        set { snapshot.images = newValue }
    }
    var iconStyle: MenuIconStyle {
        get { snapshot.iconStyle }
        set { snapshot.iconStyle = newValue }
    }
    var readings: [UUID: LiveReading] {
        get { snapshot.readings }
        set { snapshot.readings = newValue }
    }
    var favoritesCount: Int {
        get { snapshot.favoritesCount }
        set { snapshot.favoritesCount = newValue }
    }
    var recentCount: Int {
        get { snapshot.recentCount }
        set { snapshot.recentCount = newValue }
    }
    var favoriteKeys: Set<String> {
        get { snapshot.favoriteKeys }
        set { snapshot.favoriteKeys = newValue }
    }
    var message: String {
        get { snapshot.message }
        set { snapshot.message = newValue }
    }
    var hovering: Bool {
        get { snapshot.hovering }
        set { snapshot.hovering = newValue }
    }
    var pinned: Bool {
        get { snapshot.pinned }
        set { snapshot.pinned = newValue }
    }
    var passive: Bool {
        get { snapshot.passive }
        set { snapshot.passive = newValue }
    }
    var isRefreshing: Bool {
        get { snapshot.isRefreshing }
        set { snapshot.isRefreshing = newValue }
    }
    var layout: DrawerLayout {
        get { snapshot.layout }
        set { snapshot.layout = newValue }
    }
    var selectedIndex: Int? {
        get { snapshot.selectedIndex }
        set { snapshot.selectedIndex = newValue }
    }
    var notice: FloatingBarNotice? {
        get { snapshot.notice }
        set { snapshot.notice = newValue }
    }
    var focusSearchTrigger: Int {
        get { snapshot.focusSearchTrigger }
        set { snapshot.focusSearchTrigger = newValue }
    }
    var isPanelVisible: Bool {
        get { snapshot.isPanelVisible }
        set { snapshot.isPanelVisible = newValue }
    }

    private func updateSnapshot(_ body: (inout FloatingBarSnapshot) -> Void) {
        var next = snapshot
        body(&next)
        snapshot = next
    }

    var searchEntriesProvider: (() -> [MenuEntry])?
    var onActivate: ((MenuEntry, MenuClickIntent) -> Void)?
    var onDismiss: (() -> Void)?
    var onReload: (() -> Void)?
    var onTogglePin: (() -> Void)?
    var onOrganize: (() -> Void)?
    var onToggleFavorite: ((String) -> Void)?
    var onMoveEntry: ((MenuEntry, MenuSection) -> Void)?
    var onRequestKeyFocus: (() -> Void)?
    var onQuickMenuVisibilityChange: ((Bool) -> Void)?
    var onSizeInvalidated: (() -> Void)?
    var onModeChanged: ((FloatingBarMode) -> Void)?

    private var noticeTask: Task<Void, Never>?
    var availableBounds: CGSize = CGSize(width: 1200, height: 800)

    var grid: DrawerGrid? {
        let width = FloatingBarMetrics.rowWidth(entries: entries, images: images, favorites: favoritesCount,
                                                recent: recentCount, message: message, hovering: hovering)
        let layout = layout.fitting(rowWidth: width, in: availableBounds.width)
        guard let columns = layout.columns, !entries.isEmpty else { return nil }
        return DrawerGrid(
            count: entries.count,
            columns: columns,
            favorites: favoritesCount,
            bounds: availableBounds,
            compact: layout.compact
        )
    }

    var preferredSize: CGSize {
        switch mode {
        case .icons:
            return FloatingBarMetrics.iconsSize(
                entries: entries,
                images: images,
                favorites: favoritesCount,
                recent: recentCount,
                message: message,
                hovering: hovering,
                layout: layout,
                bounds: availableBounds,
                hasNotice: notice != nil,
                noticeMessage: notice?.message
            )
        case .search:
            let extra = FloatingBarMetrics.noticeHeight(
                for: notice?.message,
                in: min(FloatingBarMetrics.searchWidth, availableBounds.width)
            )
            return CGSize(width: FloatingBarMetrics.searchWidth, height: search.panelHeight + extra)
        case .guide:
            let width = AppLocale.shared.language == .english
                ? FloatingBarMetrics.guideEnglishWidth
                : FloatingBarMetrics.guideChineseWidth
            return CGSize(width: width, height: search.guideHeight)
        }
    }

    func presentIcons(
        entries: [MenuEntry],
        images: [UUID: MenuArtwork],
        favorites: Int,
        recent: Int,
        favoriteKeys: Set<String>,
        message: String,
        hovering: Bool,
        pinned: Bool,
        passive: Bool,
        layout: DrawerLayout,
        bounds: CGSize
    ) {
        let previous = mode
        availableBounds = bounds
        updateSnapshot { next in
            next.entries = entries
            next.images = images
            next.favoritesCount = favorites
            next.recentCount = recent
            next.favoriteKeys = favoriteKeys
            next.message = message
            next.hovering = hovering
            next.pinned = pinned
            next.passive = passive
            next.layout = layout
            next.isRefreshing = false
            next.selectedIndex = nil
            next.readings = Dictionary(uniqueKeysWithValues: entries.map { entry in
                (entry.id, LiveReading(entry: entry, title: entry.metric ?? entry.detail))
            })
            next.mode = .icons
        }
        search.showingGuide = false
        search.query = ""
        if previous != .icons { onModeChanged?(.icons) }
        onSizeInvalidated?()
    }

    func presentSearch(access: MenuAccess, query: String = "", message: String = "", cached: [MenuEntry] = []) {
        search.prepare(access: access, guideOnly: false, query: query)
        if !search.showingGuide {
            if !message.isEmpty {
                search.busy = false
                search.message = message
            } else if access == .full && !cached.isEmpty {
                search.update(cached)
            }
        }
        let nextMode: FloatingBarMode = search.showingGuide ? .guide : .search
        let changed = mode != nextMode
        updateSnapshot { next in
            next.mode = nextMode
            next.focusSearchTrigger += 1
        }
        if changed { onModeChanged?(nextMode) }
        onSizeInvalidated?()
    }

    func presentGuide(access: MenuAccess) {
        search.prepare(access: access, guideOnly: true, query: "")
        let changed = mode != .guide
        mode = .guide
        if changed { onModeChanged?(.guide) }
        onSizeInvalidated?()
    }

    func updateSnapshotInPlace(
        entries: [MenuEntry],
        images: [UUID: MenuArtwork],
        favorites: Int,
        recent: Int,
        favoriteKeys: Set<String>,
        layout: DrawerLayout
    ) {
        updateSnapshot { next in
            next.entries = entries
            next.images = images
            next.favoritesCount = favorites
            next.recentCount = recent
            next.favoriteKeys = favoriteKeys
            next.layout = layout
            next.isRefreshing = false
            next.readings = Dictionary(uniqueKeysWithValues: entries.map { entry in
                (entry.id, LiveReading(entry: entry, title: entry.metric ?? entry.detail))
            })
        }
        onSizeInvalidated?()
    }

    func switchToGuide() {
        search.showingGuide = true
        let changed = mode != .guide
        mode = .guide
        if changed { onModeChanged?(.guide) }
        onSizeInvalidated?()
    }

    /// Transitions in-place from the icon bar to the search field inside the same panel.
    func beginSearch(initialQuery: String = "", access: MenuAccess? = nil) {
        let resolvedAccess = access ?? search.access
        let existing = searchEntriesProvider?() ?? entries
        search.access = resolvedAccess
        search.showingGuide = resolvedAccess == .basic
        search.message = ""
        search.query = initialQuery
        if !search.showingGuide {
            if !existing.isEmpty {
                search.update(existing)
            } else {
                search.busy = true
                onReload?()
            }
        }
        onRequestKeyFocus?()
        let nextMode: FloatingBarMode = search.showingGuide ? .guide : .search
        let changed = mode != nextMode
        updateSnapshot { next in
            next.mode = nextMode
            next.focusSearchTrigger += 1
        }
        if changed { onModeChanged?(nextMode) }
        onSizeInvalidated?()
    }

    /// Two-stage Esc:
    /// 1) When in search mode, clears the search query and returns to the icon bar.
    /// 2) When in icon bar (or guide) mode, dismisses the floating panel.
    @discardableResult
    func handleEscape() -> FloatingBarEscapeAction {
        // 图标栏需要完整授权，仅授权部分 App 时没有可返回的图标栏。
        if mode == .search, search.access == .full {
            search.query = ""
            search.selected = 0
            search.showingGuide = false
            updateSnapshot { next in
                next.mode = .icons
                next.selectedIndex = nil
            }
            onModeChanged?(.icons)
            onSizeInvalidated?()
            return .returnedToIcons
        }
        return .dismissed
    }

    func navigateIcons(keyCode: UInt16) {
        guard mode == .icons, !entries.isEmpty else { return }
        if let grid, let target = grid.neighbor(selectedIndex, key: keyCode) {
            selectedIndex = target
            return
        }
        guard keyCode == 123 || keyCode == 124 else { return }
        let step = keyCode == 124 ? 1 : -1
        selectedIndex = ((selectedIndex ?? (step > 0 ? -1 : 0)) + step + entries.count) % entries.count
    }

    func activateSelectedIcon(modifiers: NSEvent.ModifierFlags = []) {
        guard mode == .icons, !isRefreshing,
              let index = selectedIndex, entries.indices.contains(index) else { return }
        onActivate?(entries[index], MenuClickIntent(right: false, modifiers: modifiers))
    }

    func updateReadings(_ next: [UUID: LiveReading]) {
        var merged = readings
        var changed = false
        for (id, reading) in next where merged[id] != reading {
            merged[id] = reading
            changed = true
        }
        guard changed else { return }
        readings = merged
    }

    func showNotice(_ text: String, tone: ModaBannerTone = .warning, duration: TimeInterval = 2.0) {
        noticeTask?.cancel()
        notice = FloatingBarNotice(message: text, tone: tone)
        onSizeInvalidated?()
        guard duration > 0, duration.isFinite else { return }
        let nanos = UInt64(duration * 1_000_000_000)
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.clearNotice()
        }
    }

    func clearNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        guard notice != nil else { return }
        notice = nil
        onSizeInvalidated?()
    }

    func reset() {
        noticeTask?.cancel()
        noticeTask = nil
        updateSnapshot { next in
            next.notice = nil
            next.selectedIndex = nil
            next.isRefreshing = false
            next.hovering = false
            next.pinned = false
            next.passive = false
            next.mode = .icons
        }
        search.choices = []
        search.query = ""
        search.busy = false
        search.awaitingGrant = false
        search.showingGuide = false
        releaseArtworkCache()
    }

    /// 面板隐藏后释放本侧图像与读数缓存；再次弹出时由 `presentIcons` 从整理器快照恢复。
    func releaseArtworkCache() {
        updateSnapshot { next in
            next.images = [:]
            next.readings = [:]
        }
    }
}

@MainActor
final class FloatingBarPanel: ModaFloatingPanel {
    let model = FloatingBarModel()
    private var currentDisplay: Display?
    private var currentAnchorX: CGFloat?
    private var currentBesideNotch: Bool = false
    private var keyMonitor: Any?

    var activate: ((MenuEntry, MenuClickIntent) -> Void)? {
        get { model.onActivate }
        set { model.onActivate = newValue }
    }
    var dismissPanelAction: (() -> Void)? {
        get { model.onDismiss }
        set { model.onDismiss = newValue }
    }
    var reload: (() -> Void)? {
        get { model.onReload }
        set { model.onReload = newValue }
    }
    var togglePin: (() -> Void)? {
        get { model.onTogglePin }
        set { model.onTogglePin = newValue }
    }
    var organize: (() -> Void)? {
        get { model.onOrganize }
        set { model.onOrganize = newValue }
    }

    init() {
        super.init(
            contentSize: CGSize(width: 320, height: FloatingBarMetrics.singleRowPanelHeight),
            cornerRadius: FloatingBarMetrics.cornerRadius,
            style: .adaptive(material: .popover),
            allowsKeyFocus: true,
            dismissOnResignKey: false,
            dismissOnOutsideClick: false
        ) {
            EmptyView()
        }
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        title = tr("modaBar 第二菜单栏")
        isMovable = false
        let host = NSHostingView(rootView: FloatingBarBackdropHost(model: self.model, search: self.model.search) { [weak self] in
            self?.syncFrame(animated: true)
        }.appLocale())
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        followSystemAppearance()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(followSystemAppearance),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil
        )
        self.model.onSizeInvalidated = { [weak self] in
            self?.syncFrame(animated: true)
        }
        self.model.onRequestKeyFocus = { [weak self] in
            self?.makeKey()
        }
        self.model.search.isComposingText = { [weak self] in
            (self?.firstResponder as? NSTextView)?.hasMarkedText() == true
        }
    }

    // 第二菜单栏是系统菜单栏的延伸，深浅色跟随系统，不受设置窗口的外观选项影响。
    @objc private func followSystemAppearance() {
        let dark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }

    private func placement(for size: CGSize) -> CGRect {
        guard let display = currentDisplay else {
            return CGRect(origin: frame.origin, size: size)
        }
        return display.panelFrame(size: size, anchorX: currentAnchorX, besideNotch: currentBesideNotch)
    }

    private func syncFrame(animated: Bool) {
        let target = model.preferredSize
        var next = placement(for: target)
        if model.mode == .guide && model.search.awaitingGrant, let display = currentDisplay {
            next.origin.x = frame.minX
            next.origin.y = max(display.visibleFrame.minY, frame.maxY - next.height)
        }
        guard frame != next else { return }
        contentView?.frame = CGRect(origin: .zero, size: next.size)
        let shouldAnimate = animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setFrame(next, display: true, animate: shouldAnimate)
    }

    func presentIcons(
        on display: Display,
        anchorX: CGFloat?,
        entries: [MenuEntry],
        images: [UUID: MenuArtwork],
        message: String = tr("收纳区为空"),
        besideNotch: Bool = false,
        hovering: Bool = false,
        pinned: Bool = false,
        favorites: Int = 0,
        recent: Int = 0,
        favoriteKeys: Set<String> = [],
        passive: Bool = false,
        layout: DrawerLayout,
        access: MenuAccess = .full
    ) {
        level = .popUpMenu
        isMovable = false
        isMovableByWindowBackground = false
        currentDisplay = display
        currentAnchorX = anchorX
        currentBesideNotch = besideNotch
        model.search.access = access
        let bounds = display.panelFrame(size: display.frame.size, anchorX: anchorX, besideNotch: besideNotch).size
        model.presentIcons(
            entries: entries,
            images: images,
            favorites: favorites,
            recent: recent,
            favoriteKeys: favoriteKeys,
            message: message,
            hovering: hovering,
            pinned: pinned,
            passive: passive,
            layout: layout,
            bounds: bounds
        )
        let size = model.preferredSize
        let target = placement(for: size)
        setFrame(target, display: true)
        contentView?.frame = CGRect(origin: .zero, size: target.size)
        model.isPanelVisible = true
        installKeyMonitorIfNeeded()
        show(makeKey: !(passive || (hovering && !pinned)))
    }

    func presentSearch(
        on display: Display,
        anchorX: CGFloat?,
        access: MenuAccess,
        guideOnly: Bool = false,
        query: String = "",
        message: String = "",
        cached: [MenuEntry] = [],
        besideNotch: Bool = false
    ) {
        level = .popUpMenu
        isMovable = false
        isMovableByWindowBackground = false
        currentDisplay = display
        currentAnchorX = anchorX
        currentBesideNotch = besideNotch
        model.availableBounds = display.panelFrame(size: display.frame.size, anchorX: anchorX, besideNotch: besideNotch).size
        title = guideOnly ? tr("允许访问菜单栏图标") : tr("modaBar 搜索菜单栏图标")
        if guideOnly {
            model.presentGuide(access: access)
        } else {
            model.presentSearch(access: access, query: query, message: message, cached: cached)
        }
        let target = placement(for: model.preferredSize)
        setFrame(target, display: true)
        contentView?.frame = CGRect(origin: .zero, size: target.size)
        model.isPanelVisible = true
        installKeyMonitorIfNeeded()
        show(makeKey: true)
    }

    func updatePin(_ pinned: Bool) {
        model.pinned = pinned
        if pinned { makeKey() }
    }

    func refresh(_ readings: [UUID: LiveReading]) {
        model.updateReadings(readings)
    }

    func setRefreshing() {
        model.isRefreshing = true
    }

    func moveBesideSettings(on display: Display) {
        level = .floating
        isMovable = true
        isMovableByWindowBackground = true
        let bounds = display.visibleFrame.insetBy(dx: 12, dy: 12)
        setFrameTopLeftPoint(NSPoint(x: max(bounds.minX, bounds.maxX - frame.width), y: bounds.maxY))
    }

    func hide() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        model.isPanelVisible = false
        orderOut(nil)
        model.reset()
        model.releaseArtworkCache()
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.isKeyWindow else { return event }
            if let editor = self.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            if event.keyCode == 53 {
                if self.model.handleEscape() == .dismissed {
                    self.dismissPanelAction?()
                }
                return nil
            }
            if event.modifierFlags.intersection([.command, .control, .option]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "f" {
                self.model.beginSearch(initialQuery: self.model.search.query)
                return nil
            }
            switch self.model.mode {
            case .search:
                switch event.keyCode {
                case 36, 76:
                    if let action = SearchReturnAction.resolve(keyCode: event.keyCode, modifiers: event.modifierFlags) {
                        _ = self.model.search.choose(action)
                    }
                    return nil
                case 125: self.model.search.move(by: 1); return nil
                case 126: self.model.search.move(by: -1); return nil
                default: return event
                }
            case .icons:
                switch event.keyCode {
                case 123, 124, 125, 126:
                    self.model.navigateIcons(keyCode: event.keyCode)
                    return nil
                case 36, 76:
                    self.model.activateSelectedIcon(modifiers: event.modifierFlags)
                    return nil
                default:
                    if FloatingBarClickPolicy.shouldTriggerTypeToSearch(
                        characters: event.characters,
                        modifiers: event.modifierFlags,
                        keyCode: event.keyCode
                    ), let chars = event.characters {
                        self.model.beginSearch(initialQuery: chars)
                        return nil
                    }
                    return event
                }
            case .guide:
                return event
            }
        }
    }
}

private struct FloatingBarBackdropHost: View {
    @ObservedObject var model: FloatingBarModel
    @ObservedObject var search: MenuSearch
    let onLayoutChange: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FloatingBarMetrics.cornerRadius, style: .continuous)
        ZStack {
            ModaVisualEffectView(
                material: .popover,
                blendingMode: .behindWindow,
                state: .active,
                cornerRadius: FloatingBarMetrics.cornerRadius
            )
            // 深色毛玻璃叠在白色窗口上会发灰，垫一层底色保证文字对比度。
            ModaTheme.surfaceElevated.opacity(0.8)
            FloatingBarView(model: model, search: search, onLayoutChange: onLayoutChange)
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(FloatingBarMetrics.panelBorderColor, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
        .foregroundStyle(ModaTheme.textPrimary)
        .tint(ModaTheme.accent)
    }
}

private struct FloatingBarView: View {
    @ObservedObject var model: FloatingBarModel
    @ObservedObject var search: MenuSearch
    let onLayoutChange: () -> Void
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 0) {
            switch model.mode {
            case .icons:
                iconsContent
            case .search:
                searchContent
            case .guide:
                AccessGuide(model: search)
                    .overlay(alignment: .topTrailing) {
                        IconAction(title: tr("关闭并收起"), symbol: "xmark") { model.onDismiss?() }
                            .padding(10)
                    }
            }
            if let notice = model.notice {
                Rectangle().fill(ModaTheme.separator).frame(height: 0.75)
                ModaInlineBanner(
                    tone: notice.tone,
                    message: notice.message,
                    onDismiss: { model.clearNotice() }
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .transition(ModaMotion.transition(.opacity.combined(with: .move(edge: .bottom)), reducedMotion: reducedMotion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion), value: model.mode)
        .animation(ModaMotion.animation(ModaMotion.quick, reducedMotion: reducedMotion), value: model.notice?.id)
        .onChange(of: model.focusSearchTrigger) {
            if model.mode == .search { focusSearchAndMoveCaretToEnd() }
        }
        .onChange(of: search.panelHeight) { onLayoutChange() }
        .onChange(of: search.guideHeight) { onLayoutChange() }
        .task(id: model.isPanelVisible && model.mode == .guide) {
            guard model.isPanelVisible && model.mode == .guide else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                search.refreshAccess?()
            }
        }
    }

    private func focusSearchAndMoveCaretToEnd() {
        model.onRequestKeyFocus?()
        searchFocused = true
        DispatchQueue.main.async {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            let end = (editor.string as NSString).length
            editor.setSelectedRange(NSRange(location: end, length: 0))
        }
    }

    @ViewBuilder
    private var iconsContent: some View {
        if let grid = model.grid {
            gridContent(grid)
        } else {
            singleRowContent
        }
    }

    private var singleRowContent: some View {
        HStack(spacing: 0) {
            if model.entries.isEmpty {
                Text(model.message)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ModaTheme.textSecondary)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let favorites = Array(model.entries.prefix(model.favoritesCount))
                let rest = Array(model.entries.dropFirst(model.favoritesCount))
                if !favorites.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(favorites.enumerated()), id: \.element.id) { idx, entry in
                                iconCell(entry, index: idx, grid: nil, isFavorite: true)
                            }
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    if !rest.isEmpty {
                        verticalSeparator
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(rest.enumerated()), id: \.element.id) { offset, entry in
                            if model.recentCount > 0 && offset == model.recentCount {
                                verticalSeparator
                            }
                            iconCell(entry, index: model.favoritesCount + offset, grid: nil, isFavorite: false)
                        }
                    }
                }
            }
            verticalSeparator
            controlCluster
        }
        .padding(.horizontal, FloatingBarMetrics.horizontalPadding)
        .frame(height: FloatingBarMetrics.singleRowPanelHeight)
    }

    private func gridContent(_ grid: DrawerGrid) -> some View {
        VStack(spacing: 0) {
            let pinnedCount = grid.pinnedRows * grid.columns
            if pinnedCount > 0 {
                let pinnedEntries = Array(model.entries.prefix(pinnedCount))
                gridRows(entries: pinnedEntries, startIndex: 0, grid: grid)
                    .padding(.horizontal, DrawerGrid.padding)
                    .padding(.top, DrawerGrid.padding)
            }
            let scrollEntries = Array(model.entries.dropFirst(pinnedCount))
            ScrollView(.vertical, showsIndicators: grid.rows > grid.visibleRows) {
                gridRows(entries: scrollEntries, startIndex: pinnedCount, grid: grid)
                    .padding(.horizontal, DrawerGrid.padding)
                    .padding(.top, pinnedCount > 0 ? 0 : DrawerGrid.padding)
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(ModaTheme.separator).frame(height: 0.75)
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                controlCluster
            }
            .padding(.horizontal, FloatingBarMetrics.horizontalPadding)
            .frame(height: DrawerGrid.footer)
        }
    }

    private func gridRows(entries: [MenuEntry], startIndex: Int, grid: DrawerGrid) -> some View {
        let columns = Array(repeating: GridItem(.fixed(grid.cellWidth), spacing: 0), count: grid.columns)
        return LazyVGrid(columns: columns, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { offset, entry in
                let index = startIndex + offset
                iconCell(entry, index: index, grid: grid, isFavorite: index < model.favoritesCount)
            }
        }
    }

    private var verticalSeparator: some View {
        Rectangle()
            .fill(ModaTheme.separator)
            .frame(width: 0.75, height: 22)
            .padding(.horizontal, 5)
    }

    /// Fixed trailing control cluster shared identically by single-line and multi-line modes.
    private var controlCluster: some View {
        HStack(spacing: FloatingBarMetrics.controlSpacing) {
            ForEach(FloatingBarMetrics.controls(hovering: model.hovering)) { kind in
                switch kind {
                case .pin:
                    let title = model.pinned ? tr("取消固定") : tr("固定第二菜单栏")
                    FloatingBarControlButton(
                        symbol: model.pinned ? "pin.fill" : "pin",
                        title: title,
                        active: model.pinned,
                        disabled: false
                    ) { model.onTogglePin?() }
                case .organize:
                    FloatingBarControlButton(
                        symbol: "slider.horizontal.3",
                        title: tr("整理图标…"),
                        active: false,
                        disabled: false
                    ) { model.onOrganize?() }
                case .refresh:
                    FloatingBarControlButton(
                        symbol: "arrow.clockwise",
                        title: tr("刷新图标"),
                        active: false,
                        disabled: model.isRefreshing
                    ) { model.onReload?() }
                case .search:
                    FloatingBarControlButton(
                        symbol: "magnifyingglass",
                        title: tr("搜索菜单栏图标"),
                        active: model.mode == .search,
                        disabled: false
                    ) { model.beginSearch(initialQuery: "") }
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }

    private func iconCell(_ entry: MenuEntry, index: Int, grid: DrawerGrid?, isFavorite: Bool) -> some View {
        let artwork = model.images[entry.id]
        let reading = model.readings[entry.id]
        let compact = grid?.compact == true
        let width = grid?.cellWidth ?? FloatingBarMetrics.iconButtonWidth(entry: entry, artwork: artwork)
        let height = grid?.rowHeight ?? FloatingBarMetrics.rowHeight
        let selected = model.selectedIndex == index
        return FloatingBarIconCell(
            entry: entry,
            artwork: artwork,
            reading: reading,
            gridMode: grid != nil,
            compact: compact,
            isFavorite: isFavorite,
            iconStyle: model.iconStyle,
            selected: selected,
            disabled: model.isRefreshing,
            size: CGSize(width: width, height: height),
            onActivate: { intent in model.onActivate?(entry, intent) },
            onToggleFavorite: { model.onToggleFavorite?(entry.key) },
            onMove: { section in model.onMoveEntry?(entry, section) },
            onQuickMenuVisibilityChange: { visible in model.onQuickMenuVisibilityChange?(visible) }
        )
    }

    private var searchContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(ModaTheme.textSecondary)
                    .accessibilityHidden(true)
                TextField(tr("搜索菜单栏图标"), text: $search.query)
                    .font(.system(size: 15))
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit {
                        guard (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                              NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return }
                        search.choose()
                    }
                HStack(spacing: 2) {
                    if !search.query.isEmpty {
                        IconAction(title: tr("清空搜索"), symbol: "xmark.circle.fill") {
                            search.query = ""
                            searchFocused = true
                        }
                    }
                    IconAction(title: tr("刷新图标"), symbol: "arrow.clockwise") {
                        model.onReload?()
                        searchFocused = true
                    }
                    .disabled(search.busy)
                    let canReturn = search.access == .full
                    IconAction(title: canReturn ? tr("返回图标栏") : tr("关闭并收起"),
                               symbol: canReturn ? "arrow.uturn.backward" : "xmark") {
                        if model.handleEscape() == .dismissed { model.onDismiss?() }
                    }
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: SearchPanelLayout.fieldHeight)

            Rectangle().fill(ModaTheme.separator).frame(height: 0.75).padding(.horizontal, 12)
            searchResults
            Rectangle().fill(ModaTheme.separator).frame(height: 0.75).padding(.horizontal, 12)

            HStack(spacing: 10) {
                Button { search.inline?() } label: {
                    Label(tr("栏内展开"), systemImage: "menubar.rectangle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(ModaTheme.textSecondary)
                Spacer()
                if search.access == .limited {
                    Button { model.switchToGuide() } label: {
                        Label(tr("仅部分 App"), systemImage: "lock.shield")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ModaTheme.accentText)
                    .help(tr("查看完整授权指引"))
                    Spacer()
                }
                if !search.filtered.isEmpty {
                    let selectedEntry = search.filtered.indices.contains(search.selected)
                        ? search.filtered[search.selected].entry
                        : nil
                    let canToggle = selectedEntry.map { $0.canMove && !$0.omitted } ?? false
                    HStack(spacing: 8) {
                        Button { search.choose(.openLeftClick) } label: {
                            HStack(spacing: 4) {
                                Text(tr("打开"))
                                KeyCap(text: "↩", compact: true)
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(ModaTheme.textPrimary)

                        if search.access == .full {
                            Button { search.choose(.openContextMenu) } label: {
                                HStack(spacing: 4) {
                                    Text(tr("右键"))
                                    KeyCap(text: "⌘↩", compact: true)
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(ModaTheme.textSecondary)

                            Button { search.choose(.toggleVisibility) } label: {
                                HStack(spacing: 4) {
                                    Text(tr("切换区域"))
                                    KeyCap(text: "⌥↩", compact: true)
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(ModaTheme.textSecondary)
                            .disabled(!canToggle)
                            .opacity(canToggle ? 1 : 0.45)
                        }
                    }
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 14)
            .frame(height: SearchPanelLayout.footerHeight)
        }
        .onAppear { focusSearchAndMoveCaretToEnd() }
    }

    @ViewBuilder
    private var searchResults: some View {
        let rows = search.filtered
        if search.busy {
            ProgressView(tr("正在读取菜单栏…"))
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !search.message.isEmpty || rows.isEmpty {
            VStack(spacing: 10) {
                let retry = search.choices.isEmpty || !search.message.isEmpty
                Image(systemName: retry ? "menubar.rectangle" : "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(ModaTheme.textSecondary)
                Text(!search.message.isEmpty ? search.message : retry ? tr("暂未找到可操作的图标") : tr("没有匹配的图标"))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(ModaTheme.textSecondary)
                if retry {
                    Button(tr("重新读取")) { model.onReload?() }
                        .buttonStyle(ActionStyle())
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, choice in
                            VStack(alignment: .leading, spacing: 0) {
                                if index == 0 || rows[index - 1].entry.section != choice.entry.section {
                                    Text(choice.entry.section.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(ModaTheme.textSecondary)
                                        .padding(.horizontal, 10)
                                        .frame(height: SearchPanelLayout.headingHeight)
                                }
                                searchResultRow(choice, at: index)
                            }
                            .id(choice.id)
                        }
                    }
                    .padding(.horizontal, SearchPanelLayout.inset)
                }
                .padding(.vertical, SearchPanelLayout.inset)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: search.selected) { _, index in
                    if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
                }
                .onChange(of: search.query) {
                    if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }

    private func searchResultRow(_ choice: MenuSearch.Choice, at index: Int) -> some View {
        let selected = search.selected == index
        return Button { search.activate?(choice.entry) } label: {
            HStack(spacing: 10) {
                if let icon = choice.icon {
                    Image(nsImage: icon).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                } else {
                    Image(systemName: choice.entry.systemSymbol ?? "app")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(ModaTheme.textSecondary)
                        .accessibilityHidden(true)
                }
                Text(choice.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if choice.entry.isOverflow {
                    Text(tr("系统菜单")).font(.caption).foregroundStyle(ModaTheme.textSecondary)
                }
                Image(systemName: "return")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ModaTheme.accentText)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: SearchPanelLayout.rowHeight)
            .contentShape(Rectangle())
            .background(selected ? ModaTheme.selectedFill : Color.clear, in: RoundedRectangle(cornerRadius: ModaRadius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(ModaMotion.animation(ModaMotion.hover, reducedMotion: reducedMotion), value: selected)
        .onHover { if $0 { search.selected = index } }
    }
}

private struct FloatingBarControlButton: View {
    let symbol: String
    let title: String
    let active: Bool
    let disabled: Bool
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.control, style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(active ? ModaTheme.accentText : hovered ? ModaTheme.textPrimary : ModaTheme.textSecondary)
                .frame(width: FloatingBarMetrics.controlSize, height: FloatingBarMetrics.controlSize)
                .background(active ? ModaTheme.selectedFill : hovered ? ModaTheme.surfaceWell : .clear, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct FloatingBarIconCell: View {
    let entry: MenuEntry
    let artwork: MenuArtwork?
    let reading: LiveReading?
    let gridMode: Bool
    let compact: Bool
    let isFavorite: Bool
    let iconStyle: MenuIconStyle
    let selected: Bool
    let disabled: Bool
    let size: CGSize
    let onActivate: (MenuClickIntent) -> Void
    let onToggleFavorite: () -> Void
    let onMove: (MenuSection) -> Void
    let onQuickMenuVisibilityChange: (Bool) -> Void
    @ViewState private var hovered = false

    private var valueText: String {
        guard !compact else { return "" }
        return reading?.value ?? ""
    }

    private var tooltipText: String {
        let detail = entry.reading == nil ? (reading?.value ?? "") : (reading?.title ?? "")
        let hint = tr("⌥+右键可快速管理")
        let parts = [entry.displayName, detail, hint].filter { !$0.isEmpty }
        return parts.joined(separator: "\n")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ModaRadius.row, style: .continuous)
        ZStack {
            VStack(spacing: 2) {
                iconContent
                    .frame(height: gridMode ? (compact ? 28 : 30) : 26)
                if gridMode && !compact {
                    Text(entry.shortName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ModaTheme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 3)
                }
            }
            if gridMode && isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: compact ? 7 : 8))
                    .foregroundStyle(ModaTheme.accentText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(compact ? 3 : 4)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size.width, height: size.height)
        .background(selected ? ModaTheme.selectedFill : hovered ? ModaTheme.surfaceWell : .clear, in: shape)
        .overlay(
            IconClickOverlay(
                entry: entry,
                isFavorite: isFavorite,
                disabled: disabled,
                onActivate: onActivate,
                onToggleFavorite: onToggleFavorite,
                onMove: onMove,
                onHoverChange: { hovered = $0 },
                onQuickMenuVisibilityChange: onQuickMenuVisibilityChange
            )
        )
        .help(tooltipText)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier(entry.key)
        .accessibilityLabel(entry.displayName)
        .accessibilityValue(valueText)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction { onActivate(MenuClickIntent(right: false)) }
    }

    @ViewBuilder
    private var iconContent: some View {
        let stacked = valueText.contains("\n")
        if !valueText.isEmpty && (stacked || (gridMode && valueText.count > 6)) {
            Text(valueText)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .lineLimit(stacked ? 2 : 1)
                .foregroundStyle(ModaTheme.textPrimary)
        } else {
            HStack(spacing: 3) {
                glyphView
                if !valueText.isEmpty {
                    Text(valueText)
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                        .foregroundStyle(ModaTheme.textPrimary)
                }
            }
        }
    }

    private var glyphView: some View {
        let live = entry.reading != nil || entry.metric != nil
        return MenuGlyph(entry: entry, artwork: live ? nil : artwork, style: iconStyle,
                         width: gridMode ? 36 : 80, height: gridMode ? 26 : 22, symbolSize: compact ? 16 : 14)
            .foregroundStyle(ModaTheme.textPrimary)
    }
}

private struct IconClickOverlay: NSViewRepresentable {
    let entry: MenuEntry
    let isFavorite: Bool
    let disabled: Bool
    let onActivate: (MenuClickIntent) -> Void
    let onToggleFavorite: () -> Void
    let onMove: (MenuSection) -> Void
    let onHoverChange: (Bool) -> Void
    let onQuickMenuVisibilityChange: (Bool) -> Void

    func makeNSView(context: Context) -> IconClickView {
        let view = IconClickView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: IconClickView, context: Context) {
        update(nsView)
    }

    private func update(_ view: IconClickView) {
        view.entry = entry
        view.isFavorite = isFavorite
        view.disabled = disabled
        view.onActivate = onActivate
        view.onToggleFavorite = onToggleFavorite
        view.onMove = onMove
        view.onHoverChange = onHoverChange
        view.onQuickMenuVisibilityChange = onQuickMenuVisibilityChange
    }
}

private final class IconClickView: NSView {
    var entry: MenuEntry?
    var isFavorite = false
    var disabled = false
    var onActivate: ((MenuClickIntent) -> Void)?
    var onToggleFavorite: (() -> Void)?
    var onMove: ((MenuSection) -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    var onQuickMenuVisibilityChange: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }

    override func mouseDown(with event: NSEvent) {
        guard !disabled else { return }
        let mods = event.modifierFlags
        guard let up = window?.nextEvent(matching: .leftMouseUp, until: Date(timeIntervalSinceNow: 2.0), inMode: .eventTracking, dequeue: true) else { return }
        if bounds.contains(convert(up.locationInWindow, from: nil)) {
            onActivate?(MenuClickIntent(right: false, modifiers: mods))
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !disabled else { return }
        let mods = event.modifierFlags
        guard let up = window?.nextEvent(matching: .rightMouseUp, until: Date(timeIntervalSinceNow: 2.0), inMode: .eventTracking, dequeue: true),
              bounds.contains(convert(up.locationInWindow, from: nil)) else { return }
        if FloatingBarClickPolicy.shouldShowQuickMenu(right: true, modifiers: mods) {
            showQuickMenu(at: up)
        } else {
            onActivate?(MenuClickIntent(right: true, modifiers: mods, origin: menuOrigin))
        }
    }

    /// 菜单左上角贴着图标下沿。
    private var menuOrigin: CGPoint? {
        window.map { $0.convertToScreen(convert(bounds, to: nil)) }.map { CGPoint(x: $0.minX, y: $0.minY - 4) }
    }

    private func showQuickMenu(at event: NSEvent) {
        guard let entry else { return }
        let menu = NSMenu()
        if entry.canLink && !entry.alwaysHidden {
            let favTitle = isFavorite ? tr("取消收藏") : tr("加入常用")
            let favItem = menu.addItem(withTitle: favTitle, action: #selector(toggleFav), keyEquivalent: "")
            favItem.image = NSImage(systemSymbolName: isFavorite ? "star.slash" : "star", accessibilityDescription: nil)
            favItem.target = self
        }
        if entry.canMove && !entry.omitted {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for section in MenuSection.allCases {
                let item = menu.addItem(withTitle: tr("移到%@", section.title), action: #selector(moveSection(_:)), keyEquivalent: "")
                item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)
                item.representedObject = section.rawValue
                item.isEnabled = entry.section != section
                item.target = self
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let passItem = menu.addItem(withTitle: tr("打开原菜单"), action: #selector(passThroughOptionRight), keyEquivalent: "")
        passItem.image = NSImage(systemSymbolName: "cursorarrow.click", accessibilityDescription: nil)
        passItem.target = self
        onQuickMenuVisibilityChange?(true)
        defer { onQuickMenuVisibilityChange?(false) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func toggleFav() { onToggleFavorite?() }

    @objc private func moveSection(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let section = MenuSection(rawValue: raw) else { return }
        onMove?(section)
    }

    @objc private func passThroughOptionRight() {
        onActivate?(FloatingBarClickPolicy.originalMenuIntent(origin: menuOrigin))
    }
}
