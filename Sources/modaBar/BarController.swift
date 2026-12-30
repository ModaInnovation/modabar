import AppKit
import Combine
import ModaAppCore
import ModaDesign
import ModaDiagnostics
import ModaHotKey
import ModaPermissions
import ModaUpdate
import ServiceManagement
import SwiftUI

@MainActor
final class BarController: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    let preferences: PreferencesStore
    let repository = MenuBarRepository()
    let coordinator = PresentationCoordinator()

    @Published private(set) var displays = Display.current()
    @Published private var settingsScreen: CGRect?
    var settingsDisplay: Display? {
        displays.first { $0.frame == settingsScreen } ?? displays.first
    }
    var presentation: BarPresentation { coordinator.presentation }
    var folded: Bool { coordinator.folded }
    var panelDisplay: Display? { coordinator.panelDisplay }
    var inlineDisplay: Display? { coordinator.inlineDisplay }
    var usingDrawer: Bool { coordinator.usingDrawer }
    private var guideOnly: Bool { coordinator.guideOnly }
    @Published private(set) var conflict: String?
    @Published var page = SettingsPage.menuBar {
        didSet {
            settings?.isMovableByWindowBackground = (page != .menuBar)
        }
    }
    @Published private(set) var access: MenuAccess
    let accessProvider: () -> MenuAccess
    let loginItem = LoginItemController()
    let spacing = MenuBarSpacingController()
    var delay: Int {
        get { preferences.delay }
        set { preferences.delay = newValue }
    }
    var hover: Bool {
        get { preferences.hover }
        set { preferences.hover = newValue }
    }
    var hoverDelay: Int {
        get { preferences.hoverDelay }
        set { preferences.hoverDelay = newValue }
    }
    var leaveDelay: Int {
        get { preferences.leaveDelay }
        set { preferences.leaveDelay = newValue }
    }
    var pauseFullScreen: Bool {
        get { preferences.pauseFullScreen }
        set { preferences.pauseFullScreen = newValue }
    }
    var foldAtLaunch: Bool {
        get { preferences.foldAtLaunch }
        set { preferences.foldAtLaunch = newValue }
    }
    @Published private(set) var notchApp: String?
    let diagnostics = DiagnosticsCenter.shared
    let shortcuts = Shortcuts.makeModaBar()
    let quick = QuickAccess()
    var shortcutWait: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    lazy var organizer: MenuOrganizer = {
        let org = MenuOrganizer(preferences: preferences, repository: repository, defaults: preferences.defaults, accessProvider: accessProvider)
        org.onAccessRevoked = { [weak self] in self?.refreshAccess() }
        return org
    }()
    var strip: StatusStrip { organizer.strip }
    private var knownProcesses = Set<pid_t>()
    private var pendingProcesses = Set<pid_t>()
    private var processCheck: Task<Void, Never>?
    let permissionMonitor = PermissionMonitor(kinds: [.accessibility, .screenCapture], activateAppOnGrant: true)
    let onboardingStore = OnboardingStore()
    private var onboardingController: OnboardingWindowController?
    let floatingBar = FloatingBarPanel()
    let overflow = SystemOverflow()
    var room = MenuBarRoom.shared
    private var keepsPanel = false
    /// 当前的收起方式，写入诊断报告。
    private(set) var foldMethod = "none"
    private var strays: Set<String> = []
    private var strayCheck: Task<Void, Never>?
    let scanScheduler = ScanScheduler()
    let displayRecoveryController = DisplayRecoveryController()
    let hoverFold = HoverFoldController()
    let clickPipeline = ClickPipeline()
    private var displayRecovery: Task<Void, Never>? {
        get { displayRecoveryController.task }
        set { displayRecoveryController.replace(newValue) }
    }
    private var checkingSpace: Task<Void, Never>? {
        get { scanScheduler.checkingSpace }
        set { scanScheduler.checkingSpace = newValue }
    }
    let inlineReveal = InlineReveal()
    @Published private var crowded: Set<String> = []
    var settings: ModaSettingsWindow?
    var hoverTimer: Timer? {
        get { hoverFold.hoverTimer }
        set { hoverFold.hoverTimer = newValue }
    }
    var hoverTracker: HoverTracker {
        get { hoverFold.hoverTracker }
        set { hoverFold.hoverTracker = newValue }
    }
    let windowSampler = WindowListSampler.shared
    var activeHover: HoverTarget? {
        get { coordinator.activeHover }
        set { coordinator.setHover(newValue) }
    }
    var pinned: Bool {
        get { coordinator.pinned }
        set { coordinator.setPinned(newValue) }
    }
    var fullScreenDisplays: Set<String> {
        get { hoverFold.fullScreenDisplays }
        set { hoverFold.fullScreenDisplays = newValue }
    }
    var menuEnds: [String: CGFloat] {
        get { hoverFold.menuEnds }
        set { hoverFold.menuEnds = newValue }
    }
    private var manualHiddenCheck: Task<Void, Never>?
    private var manualHiddenGeneration: UInt64 = 0
    var foldTimer: Timer? {
        get { hoverFold.foldTimer }
        set { hoverFold.foldTimer = newValue }
    }
    var autoFold: AutoFold {
        get { hoverFold.autoFold }
        set { hoverFold.autoFold = newValue }
    }
    var foldMenuProbe: Task<Void, Never>? {
        get { hoverFold.foldMenuProbe }
        set { hoverFold.foldMenuProbe = newValue }
    }
    var hoverMenuProbe: Task<Void, Never>? {
        get { hoverFold.hoverMenuProbe }
        set { hoverFold.hoverMenuProbe = newValue }
    }
    var pendingHoverMenuApply: [(Bool) -> Void] {
        get { hoverFold.pendingHoverMenuApply }
        set { hoverFold.pendingHoverMenuApply = newValue }
    }
    var environmentCheck: Task<Void, Never>? {
        get { hoverFold.environmentCheck }
        set { hoverFold.environmentCheck = newValue }
    }
    var indicators: [String: TopIndicator] {
        get { hoverFold.indicators }
        set { hoverFold.indicators = newValue }
    }
    var movementMonitor: Any? {
        get { hoverFold.movementMonitor }
        set { hoverFold.movementMonitor = newValue }
    }
    var localMovement: Any? {
        get { hoverFold.localMovement }
        set { hoverFold.localMovement = newValue }
    }
    private var dragMonitor: Any?
    private var commandDragMouseDownLocation: CGPoint?
    private var commandDragPreDrag: StatusStripDragSnapshot?
    private var commandDragTask: Task<Void, Never>?
    private var runningApps: NSKeyValueObservation?
    var launching: Task<Void, Never>?
    var contextMenuVisible: Bool {
        get { coordinator.contextMenuVisible }
        set { coordinator.contextMenuVisible = newValue }
    }
    private var readGeneration: Int {
        get { scanScheduler.readGeneration }
        set { _ = newValue }
    }
    private var cancellables = Set<AnyCancellable>()
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(
        preferences: PreferencesStore? = nil,
        accessProvider: @escaping () -> MenuAccess = { MenuAccess.current() }
    ) {
        self.preferences = preferences ?? PreferencesStore()
        self.accessProvider = accessProvider
        self.access = accessProvider()
        super.init()
        hoverFold.host = self
        clickPipeline.host = self
        // Settings only needs presentation (folded / drawer preview). Hover, pin, and
        // context-menu changes stay on the coordinator so the settings window does not refresh.
        coordinator.$presentation
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        self.preferences.onDelayChanged = { [weak self] in self?.scheduleFold() }
        self.preferences.onHoverChanged = { [weak self] in self?.monitorHover() }
        self.preferences.onLeaveDelayChanged = { [weak self] in self?.syncHoverTimer() }
        self.preferences.onPauseFullScreenChanged = { [weak self] in self?.refreshHoverEnvironment() }
        self.preferences.onModeChanged = { [weak self] displayID, _ in
            guard let self else { return }
            if self.panelDisplay?.id == displayID || self.inlineDisplay?.id == displayID
                || self.displays.first(where: { $0.id == displayID }).map({ self.presentation == .all($0) }) == true {
                self.collapse()
            }
            self.crowded.remove(displayID)
        }
        self.preferences.onDrawerLayoutChanged = { [weak self] displayID, _ in
            guard let self else { return }
            if self.floatingBar.isVisible, self.panelDisplay?.id == displayID { self.collapse() }
        }
        self.preferences.onHoverSettingsChanged = { [weak self] displayID, _ in
            guard let self else { return }
            if self.panelDisplay?.id == displayID, self.usingDrawer { self.collapse() }
            self.hoverTracker = HoverTracker()
            self.refreshHoverEnvironment()
        }
        diagnostics.register(contributor: MenuBarDiagnosticContributor.mainActor { [weak self] in
            (self?.menuBarDiagnosticsSnapshot(), self?.scanDiagnostics())
        })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launch = AppLaunch.current()
        guard launch.claimInstance(onReopenFailure: { error in
            DiagnosticsCenter.shared.recordError(
                error,
                category: "launch",
                event: "reopen_forward_failed",
                level: .warning
            )
            NSLog("modaBar 转交设置窗口请求失败：%@", error.localizedDescription)
        }) else { exit(0) }
        ModaAppearancePreference.shared.applyToApplication()
        UpdateCenter.shared.onEvent = diagnostics.center.updateEventHandler()
        UpdateCenter.shared.start()
        permissionMonitor.onStatusChanged = { [weak self] _, _, _ in
            self?.refreshPermissions()
        }
        strip.onClick = { [weak self] event in self?.clicked(event) }
        strip.onMenuGeometryChanged = { [weak self] in self?.refreshHoverEnvironment() }
        shortcuts.perform = { [weak self] action in
            guard let self else { return }
            switch action {
            case .find: self.togglePanel()
            case .toggle: self.toggle()
            case .item(let key): self.openShortcut(key)
            }
        }
        floatingBar.model.searchEntriesProvider = { [weak self] in
            self?.panelEntries ?? []
        }
        floatingBar.model.search.dismiss = { [weak self] in self?.dismissPanel() }
        floatingBar.model.search.inline = { [weak self] in self?.revealInline() }
        floatingBar.model.search.activate = { [weak self] entry in self?.open(entry) }
        floatingBar.model.search.activateWithAction = { [weak self] entry, action in
            guard let self else { return }
            switch action {
            case .openLeftClick:
                self.open(entry, rightClick: false)
            case .openContextMenu:
                self.open(entry, rightClick: true)
            case .toggleVisibility:
                self.toggleVisibilityFromSearch(entry)
            }
        }
        floatingBar.model.search.reload = { [weak self] in self?.refreshItems() }
        floatingBar.model.search.permission = { [weak self] in self?.requestAccess() }
        floatingBar.model.search.refreshAccess = { [weak self] in self?.refreshAccess() }
        floatingBar.dismissPanelAction = { [weak self] in self?.dismissPanel() }
        floatingBar.reload = { [weak self] in self?.refreshItems() }
        floatingBar.organize = { [weak self] in
            guard let self else { return }
            self.editLayout()
            self.showSettings()
        }
        floatingBar.togglePin = { [weak self] in
            guard let self, self.activeHover != nil else { return }
            self.pinned.toggle()
            self.floatingBar.updatePin(self.pinned)
            self.syncHoverTimer()
        }
        floatingBar.activate = { [weak self] entry, intent in self?.openFromDrawer(entry, intent: intent) }
        floatingBar.model.onToggleFavorite = { [weak self] key in
            guard let self else { return }
            self.quick.toggle(key)
            if self.floatingBar.isVisible, let display = self.panelDisplay, self.floatingBar.model.mode == .icons {
                self.showDrawer(on: display, hoverTarget: self.activeHover)
            }
        }
        floatingBar.model.onMoveEntry = { [weak self] entry, section in
            guard let self else { return }
            guard !entry.omitted else {
                self.floatingBar.model.showNotice(tr("屏幕空间不足，macOS 没有放出这个图标，暂时不能换区。"), tone: .warning, duration: 2.0)
                return
            }
            guard self.accessProvider() == .full else {
                self.refreshAccess(reopenPanel: false)
                self.floatingBar.model.showNotice(tr("需要完整授权才能调整图标分区。"), tone: .warning, duration: 2.0)
                return
            }
            guard entry.canMove else {
                self.floatingBar.model.showNotice(tr("这个图标位置固定或已移动，无法调整分区。"), tone: .warning, duration: 2.0)
                return
            }
            guard !self.organizer.busy else {
                self.floatingBar.model.showNotice(tr("当前正在整理或未授权，请稍后重试。"), tone: .warning, duration: 2.0)
                return
            }
            self.floatingBar.model.showNotice(tr("正在移动「%@」…", entry.shortName), tone: .info, duration: 4.0)
            let display = self.panelDisplay
            self.organizer.moveFromFloatingBar(key: entry.key, to: section) { [weak self] ok, error in
                guard let self else { return }
                if let display { self.refreshFloatingBarInPlace(on: display) }
                if self.floatingBar.isVisible && self.floatingBar.model.mode == .search {
                    let query = self.floatingBar.model.search.query
                    let movedKey = entry.key
                    self.floatingBar.model.search.update(self.panelEntries)
                    self.floatingBar.model.search.query = query
                    if let idx = self.floatingBar.model.search.filtered.firstIndex(where: { $0.entry.key == movedKey }) {
                        self.floatingBar.model.search.selected = idx
                    }
                }
                if ok {
                    self.floatingBar.model.showNotice(tr("已移至%@", section.title), tone: .success, duration: 2.0)
                } else {
                    self.floatingBar.model.showNotice(error ?? tr("无法确认位置，请刷新后重试。"), tone: .warning, duration: 2.5)
                }
            }
        }
        floatingBar.model.onQuickMenuVisibilityChange = { [weak self] visible in
            self?.contextMenuVisible = visible
        }
        floatingBar.model.onModeChanged = { [weak self] nextMode in
            guard let self else { return }
            guard let display = self.panelDisplay else { return }
            if self.presentation.isGuide && nextMode != .guide {
                self.permissionMonitor.stopPolling()
            }
            switch nextMode {
            case .search:
                self.coordinator.setPresentation(.search(display))
                self.strip.panelCloseTitle = tr("关闭并收起")
                if self.activeHover != nil {
                    self.pinned = true
                    self.floatingBar.updatePin(true)
                    self.syncHoverTimer()
                }
                self.foldTimer?.invalidate()
                self.monitorPanel()
            case .icons:
                self.coordinator.setPresentation(.drawer(display))
                // 直接从快捷键进入搜索时，图标栏还没有载入过内容。
                self.refreshFloatingBarInPlace(on: display)
                if !self.scanScheduler.hasPendingScan { self.refreshReadings(self.floatingBar.model.entries) }
                self.strip.panelCloseTitle = tr("收起第二菜单栏")
                self.monitorPanel()
                self.scheduleFold()
            case .guide:
                self.coordinator.setPresentation(.guide(display))
                self.strip.panelCloseTitle = tr("关闭并收起")
                self.foldTimer?.invalidate()
                self.monitorPanel()
            }
        }
        floatingBar.model.iconStyle = preferences.iconStyle
        repository.$snapshotVersion.dropFirst()
            .sink { [weak self] _ in
                guard let self, !self.strip.restricted, self.accessProvider() == .full else { return }
                let entries = self.repository.entries
                Task { await HiddenIcon.shared.learn(entries) }
            }
            .store(in: &cancellables)
        organizer.$syncState.removeDuplicates().dropFirst()
            .filter { $0 == .idle }
            .sink { [weak self] _ in self?.scheduleProcessCheck() }
            .store(in: &cancellables)
        organizer.didChangeArtwork = { [weak self] in
            guard let self else { return }
            self.floatingBar.model.iconStyle = self.preferences.iconStyle
            self.floatingBar.model.images = self.organizer.images
            if self.floatingBar.isVisible { self.floatingBar.model.onSizeInvalidated?() }
        }
        organizer.didChangeUnseenOmitted = { [weak self] in
            guard let self, self.floatingBar.isVisible, self.usingDrawer, let display = self.panelDisplay else { return }
            self.refreshFloatingBarInPlace(on: display)
        }
        organizer.didRestore = { [weak self] entries, _ in
            guard let self else { return }
            guard !entries.contains(where: \.isOverflow) else { return }
            self.migrateLinks(entries)
        }
        organizer.didAddItems = { [weak self] items, images in
            guard let self, self.quick.previewNew, !items.isEmpty, self.folded else { return }
            self.previewTask?.cancel()
            self.previewTask = Task { [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled, self.quick.previewNew, self.folded, self.conflict == nil, self.panelDisplay == nil,
                      self.access == .full, let display = self.targetDisplay,
                      !self.fullScreenDisplays.contains(display.id), !(await self.menuIsOpen()) else { return }
                self.transition(to: .drawer(display), keepPreview: true)
                self.floatingBar.presentIcons(
                    on: display,
                    anchorX: self.anchorX(on: display),
                    entries: items,
                    images: images,
                    besideNotch: self.hoverSettings(for: display).yieldsCenter(otherApp: self.notchApp != nil),
                    favoriteKeys: Set(self.quick.favorites),
                    passive: true,
                    layout: self.drawerLayout(for: display),
                    access: self.access
                )
                self.refreshReadings(items)
                try? await Task.sleep(for: .seconds(15))
                while !Task.isCancelled && self.floatingBar.frame.containsPointer(NSEvent.mouseLocation) {
                    try? await Task.sleep(for: .milliseconds(300))
                }
                if !Task.isCancelled { self.collapse() }
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        knownProcesses = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        // 仅驻留菜单栏的应用可能没有普通应用的启动和退出通知。
        runningApps = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applicationsChanged() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(roomRefused), name: MenuBarRoom.refused, object: nil)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(screenChanged(_:)), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(frontAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPermissions),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(systemLocaleChanged),
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshLanguage),
            name: AppLocale.changed, object: AppLocale.shared)
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, !MenuDrag.isPosting,
                  event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            let location = NSEvent.mouseLocation
            if event.type == .leftMouseDown {
                self.commandDragTask?.cancel()
                self.commandDragTask = nil
                let isCommandDown = self.conflict == nil && event.modifierFlags.contains(.command)
                self.commandDragMouseDownLocation = isCommandDown ? location : nil
                self.commandDragPreDrag = isCommandDown ? self.strip.captureDragSnapshot(displays: self.displays) : nil
                guard self.folded, self.conflict == nil,
                      event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                      let display = self.targetDisplay,
                      display.arrowRegion(anchor: self.strip.anchorFrame, displays: self.displays)?.containsPointer(location) == true,
                      self.resolvedMode(for: display) == .inline,
                      let region = self.revealRegion(on: display), let top = self.displays.first?.frame.maxY else { return }
                self.inlineReveal.prepare(region: region, primaryTop: top)
                return
            }
            let mouseDownLocation = self.commandDragMouseDownLocation
            let preDrag = self.commandDragPreDrag
            self.commandDragMouseDownLocation = nil
            self.commandDragPreDrag = nil
            guard Self.shouldHandleCommandMouseUp(
                commandPressed: event.modifierFlags.contains(.command),
                conflict: self.conflict,
                mouseDownLocation: mouseDownLocation,
                mouseUpLocation: location,
                displays: self.displays
            ) else { return }
            self.scheduleCommandDrag { [weak self] in
                guard let self else { return }
                let action = Self.commandMouseUpAction(
                    conflict: self.conflict,
                    page: self.page,
                    access: self.access,
                    settingsVisible: self.settings?.isVisible == true,
                    settingsMiniaturized: self.settings?.isMiniaturized == true,
                    appHidden: NSApp.isHidden,
                    settingsOnActiveSpace: self.settings?.isOnActiveSpace == true,
                    stripFolded: self.strip.folded,
                    presentation: self.presentation
                )
                guard action != .ignore else { return }
                self.strip.syncOrder()
                await self.recompactAfterCommandDrag(preDrag: preDrag)
                guard !Task.isCancelled else { return }
                switch action {
                case .ignore:
                    return
                case .syncOrderOnly:
                    if let context = self.captureManualHiddenContext() {
                        self.runManualHiddenCheck(context: context)
                    }
                case .refreshOrganizerAdopt:
                    self.organizer.refresh(adopt: true)
                case .evaluateInlineSpace:
                    if let display = self.inlineDisplay {
                        self.evaluateSpace(on: display, refresh: true)
                    }
                }
            }
        }
        notchApp = otherNotchApp()
        conflict = otherManager()
        diagnostics.log(
            category: "lifecycle",
            event: "app_launched",
            fields: [
                "mode": launch == .background ? "background" : "interactive",
                "access": accessDiagnosticName(access),
                "displays": String(displays.count),
                "hasConflict": String(conflict != nil),
                "inApplications": String(DiagnosticRedactor.isInApplications()),
            ]
        )
        if conflict == nil { startStrip(openingSettings: launch == .interactive && onboardingStore.isCompleted) }
        if conflict != nil {
            showSettings()
        } else if !onboardingStore.isCompleted {
            showOnboarding()
        } else if launch == .interactive {
            showSettings()
        }
    }

    @objc private func systemLocaleChanged() { AppLocale.shared.refresh() }

    @objc private func refreshLanguage() {
        if NSApp.activationPolicy() == .regular { buildMainMenu() }
        settings?.title = tr("modaBar 设置")
        strip.refreshLanguage()
        floatingBar.title = floatingBar.model.mode == .search ? tr("modaBar 搜索菜单栏图标") : tr("modaBar 第二菜单栏")
        if floatingBar.isVisible, usingDrawer, let display = panelDisplay { showDrawer(on: display) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onboardingController?.close()
        onboardingController = nil
        runningApps?.invalidate()
        stopStrip()
        if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private func otherManager() -> String? {
        let known: Set<String> = ["com.better365.ibarpro", "com.better365.ibar", "com.surteesstudios.bartender",
            "com.surteesstudios.bartender-setapp", "com.surteesstudios.bartender-setapp5", "com.jordanbaird.ice"]
        return NSWorkspace.shared.runningApplications.first { app in
            guard !app.isTerminated, let id = app.bundleIdentifier?.lowercased() else { return false }
            return known.contains(id) || id.hasPrefix("com.surteesstudios.bartender-")
        }?.localizedName
    }

    private func otherNotchApp() -> String? {
        let app = NSWorkspace.shared.runningApplications.first {
            !$0.isTerminated && NotchApp.matches(bundleID: $0.bundleIdentifier, name: $0.localizedName)
        }
        return app?.localizedName ?? app?.bundleIdentifier
    }

    func checkConflict() {
        let other = otherNotchApp()
        if notchApp != other {
            notchApp = other
            if let display = panelDisplay, usingDrawer, hoverSettings(for: display).policy == .automatic {
                collapse()
            }
            hoverTracker = HoverTracker()
            refreshHoverEnvironment()
        }
        let current = otherManager()
        guard current != conflict else { return }
        conflict = current
        diagnostics.log(
            level: current != nil ? .warning : .info,
            category: "lifecycle",
            event: "conflict_changed",
            fields: ["manager": current ?? "none"]
        )
        if current == nil { startStrip() } else { stopStrip() }
    }

    private func applicationsChanged() {
        checkConflict()
        let live = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let added = live.subtracting(knownProcesses)
        let exited = !knownProcesses.isSubset(of: live)
        if exited, floatingBar.isVisible && floatingBar.model.mode == .search {
            floatingBar.model.search.removeExitedProcesses(live)
        }
        knownProcesses = live
        if !added.isEmpty || exited {
            ScanSession.shared.invalidate(.itemsChanged)
        }
        let removed = repository.removeExitedProcesses(live)
        let prunedUnseen = organizer.handleRunningApplicationsChanged(livePIDs: live, hasAdded: !added.isEmpty)
        if removed, floatingBar.isVisible, usingDrawer, let display = panelDisplay {
            showDrawer(on: display, hoverTarget: activeHover)
        } else if exited || prunedUnseen, floatingBar.isVisible, usingDrawer, let display = panelDisplay {
            refreshFloatingBarInPlace(on: display)
        }
        if exited && !removed && !prunedUnseen && settings?.isVisible == true && page == .menuBar
            && organizer.items.contains(where: { $0.isOverflow || $0.obscured }) {
            organizer.objectWillChange.send()
        }
        guard conflict == nil, access == .full else { return }
        if Self.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: conflict,
            access: access,
            page: page,
            settingsVisible: settings?.isVisible == true,
            settingsMiniaturized: settings?.isMiniaturized == true,
            appHidden: NSApp.isHidden,
            settingsOnActiveSpace: settings?.isOnActiveSpace == true,
            removedExitedItems: removed
        ) {
            organizer.refresh()
        }
        let launched = NSWorkspace.shared.runningApplications.filter {
            added.contains($0.processIdentifier) && $0.activationPolicy != .prohibited && !$0.isTerminated
        }
        guard !launched.isEmpty else { return }
        pendingProcesses.formUnion(launched.map(\.processIdentifier))
        scheduleProcessCheck()
    }

    private func scheduleProcessCheck() {
        pendingProcesses.formIntersection(knownProcesses)
        guard !pendingProcesses.isEmpty else { return }
        processCheck?.cancel()
        processCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.conflict == nil, !self.organizer.batchQueue.isDirty else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            let candidates = self.pendingProcesses.intersection(self.knownProcesses)
            var owners = await AX.runOffMain(timeout: .seconds(3)) {
                Set(candidates.filter { MenuReader.hasMenu(in: $0) })
            } ?? []
            guard !Task.isCancelled else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            // 折叠时系统可能省略状态项。已整理过的应用重启以及原生 LSUIElement 应用新启动时也要重新发现。
            if #available(macOS 27, *) {
                let known = Set(self.organizer.layout.order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
                let menuApps = candidates.filter { pid in
                    guard let app = NSRunningApplication(processIdentifier: pid),
                          let info = RunningAppInfo(app) else { return false }
                    return OverflowAppDiscovery.shouldProbeLaunchedApp(info, knownBundles: known)
                }
                owners.formUnion(menuApps)
            }
            guard !owners.isEmpty else { self.pendingProcesses.subtract(candidates); return }
            while !Task.isCancelled {
                let menuOpen = await self.menuIsOpen()
                let waiting = self.organizer.busy || self.panelDisplay != nil || self.presentation.showsAll
                    || self.contextMenuVisible || NSEvent.pressedMouseButtons != 0 || menuOpen
                guard waiting else { break }
                try? await Task.sleep(for: .milliseconds(400))
            }
            guard !Task.isCancelled, self.conflict == nil, NSEvent.pressedMouseButtons == 0 else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            // 草稿生效或放弃时由 syncState 重新唤起，保留期间新启动的应用。
            guard !self.organizer.batchQueue.isDirty else { return }
            self.pendingProcesses.subtract(candidates)
            owners.formIntersection(self.knownProcesses)
            guard !owners.isEmpty else { return }
            let wasFolded = self.folded
            let restoreOwners = self.organizer.configured || self.quick.previewNew ? owners : nil
            self.organizer.restore(owners: restoreOwners, editing: false) { [weak self] in
                guard let self else { return }
                self.strip.setFolded(wasFolded)
            }
        }
    }

    private func foldAllowance() -> MenuBarAllowance? {
        guard StatusStrip.isModern, access == .full else { return nil }
        var refusal: FoldRefusal?
        defer {
            let method = refusal.map { "divider:" + $0.rawValue } ?? "system"
            if method != foldMethod {
                foldMethod = method
                diagnostics.log(category: "strip", event: "fold_method", fields: ["method": method])
            }
        }
        let running = Dictionary(NSWorkspace.shared.runningApplications.compactMap { app in
            app.isTerminated ? nil : app.bundleIdentifier.map { ($0, app.bundleURL) }
        }, uniquingKeysWith: { first, second in first ?? second })
        do {
            return try .folded(entries: organizer.displayItems, layout: organizer.layout, running: running,
                               own: Bundle.main.bundleIdentifier ?? "", strays: strays)
        } catch {
            refusal = error
            return nil
        }
    }

    /// 刘海屏上长期没放出的图标，可能从未读到过，布局里没有记录。收起后凡是出现在箭头左侧的，都属于收纳区。
    private func hideStrays() {
        strayCheck?.cancel()
        strayCheck = Task { [weak self] in
            // 等收起完成，隐藏的图标退出系统菜单栏的辅助功能对象。
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, self.strip.restricted, !self.strip.room.isHeld else { return }
            let anchor = self.strip.anchorFrame, screens = self.displays
            guard let top = screens.first?.frame.maxY else { return }
            let known = self.strays
            let found = await AX.runOffMain(timeout: .seconds(2)) { () -> Set<String> in
                Set(screens.flatMap { display -> [String] in
                    guard let edge = display.anchorX(anchor, displays: screens) else { return [] }
                    let entries = (try? MenuReader.entries(in: display.quartzBar(primaryTop: top), dividerX: edge, access: .full)) ?? []
                    return entries.filter { !$0.isSystem && !$0.isOverflow && !$0.bundlePrefix.isEmpty && $0.frame.midX < edge }.map(\.bundlePrefix)
                })
            } ?? []
            guard !Task.isCancelled, self.strip.restricted, !self.strip.room.isHeld,
                  !found.subtracting(known).isEmpty else { return }
            self.strays.formUnion(found)
            self.strip.setFolded(true)
        }
    }

    @objc private func roomRefused() { strip.abandonRestriction() }

    private func startStrip(openingSettings: Bool = false) {
        displays = Display.current()
        _ = organizer.switchTopology(to: DisplayTopology.current(for: displays))
        strip.allowance = { [weak self] in self?.foldAllowance() }
        strip.onRestricted = { [weak self] in
            self?.hideStrays()
            // 启动等情形下真正收起比 collapse 晚，胶囊的位置以收起后为准。
            self?.refreshHoverEnvironment()
        }
        strip.prepare(displays: displays)
        let shouldFold = onboardingStore.shouldFoldAtLaunch(foldAtLaunch: foldAtLaunch)
        if shouldFold {
            // 启动读取期间也会收到换屏通知。临时展开只改变分隔项，不能改变恢复后的展示状态。
            coordinator.setPresentation(.folded)
            strip.setFolded(true)
            strip.prepareHidden()
        }
        shortcuts.start()
        monitorHover()
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.onboardingStore.shouldFoldAtLaunch(foldAtLaunch: self.foldAtLaunch) {
                self.collapse()
            } else {
                self.revealInline()
            }
        }
        // 设置页和启动恢复共用一次展开。收起动画中再次展开，系统会把旧坐标和新坐标混在一起。
        if openingSettings, access == .full {
            organizer.restore(owners: nil, editing: true, loadingEditor: true) { [weak self] in
                finish()
                guard let self, StatusStrip.isModern, self.repository.entries.isEmpty else { return }
                let context = self.organizer.scanContext
                self.strip.whenAnchorVisible { [weak self] in
                    guard let self, self.settings?.isVisible == true, self.page == .menuBar,
                          self.conflict == nil, self.repository.entries.isEmpty,
                          self.organizer.isCurrent(context) else { return }
                    self.organizer.prepareCanvas()
                }
            }
            return
        }
        launching = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            // 设置窗口随启动打开时，整理页已在读取图标。先等它完成，否则下面的收起会取消读取，图标一直为空。
            while !Task.isCancelled, self?.organizer.busy == true { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, let self else { return }
            self.strip.syncOrder()
            self.organizer.restore(owners: nil, finished: finish)
        }
    }

    private func stopStrip() {
        shortcutWait?.cancel()
        previewTask?.cancel()
        displayRecovery?.cancel()
        checkingSpace?.cancel()
        repository.clear()
        processCheck?.cancel()
        pendingProcesses.removeAll()
        cancelCommandDrag()
        organizer.clearForStop()
        launching?.cancel()
        transition(to: .inline(nil))
        floatingBar.hide()
        shortcuts.stop()
        strip.remove()
        stopHover()
        cancelMenuProbes()
        environmentCheck?.cancel()
        cancelManualHiddenCheck()
        cancelPendingScan()
        clearIndicators()
        foldTimer?.invalidate()
    }

    enum ScreenChangeTrigger: String, Equatable {
        case wake
        case screenParameters
        case activeSpace
        case unknown

        nonisolated init(notificationName: Notification.Name?) {
            switch notificationName {
            case NSWorkspace.didWakeNotification:
                self = .wake
            case NSApplication.didChangeScreenParametersNotification:
                self = .screenParameters
            case NSWorkspace.activeSpaceDidChangeNotification:
                self = .activeSpace
            default:
                self = .unknown
            }
        }
    }

    nonisolated static func hasDisplayTopologyChanged(previous: [Display], updated: [Display]) -> Bool {
        guard previous.count == updated.count else { return true }
        return zip(previous, updated).contains { old, new in
            old.id != new.id || old.frame != new.frame || old.hasCutout != new.hasCutout
        }
    }

    nonisolated static func shouldLogScreenChanged(
        trigger: ScreenChangeTrigger,
        previousDisplays: [Display],
        updatedDisplays: [Display]
    ) -> Bool {
        guard trigger == .activeSpace else { return true }
        return hasDisplayTopologyChanged(previous: previousDisplays, updated: updatedDisplays)
    }

    enum ScreenChangeAction: Equatable {
        case fullRecovery
        case refreshFullScreenOnly
    }

    nonisolated static func screenChangeAction(
        trigger: ScreenChangeTrigger,
        previousDisplays: [Display],
        updatedDisplays: [Display]
    ) -> ScreenChangeAction {
        if trigger == .activeSpace && !hasDisplayTopologyChanged(previous: previousDisplays, updated: updatedDisplays) {
            return .refreshFullScreenOnly
        }
        return .fullRecovery
    }

    @objc private func screenChanged(_ notification: Notification) {
        let updated = Display.current()
        guard !updated.isEmpty else { return }
        let trigger = ScreenChangeTrigger(notificationName: notification.name)
        if Self.screenChangeAction(trigger: trigger, previousDisplays: displays, updatedDisplays: updated) == .refreshFullScreenOnly {
            displays = updated
            settingsScreen = settings?.screen?.frame
            if conflict == nil {
                strip.prepare(displays: updated)
                refreshHoverEnvironment()
            }
            return
        }
        shortcutWait?.cancel()
        cancelCommandDrag()
        inlineReveal.cancel()
        displayRecovery?.cancel()
        checkingSpace?.cancel()
        crowded.removeAll()
        ScanSession.shared.invalidate(.screenChange)
        let active = inlineDisplay?.id
        let keepGuide = floatingBar.model.search.awaitingGrant && updated.contains { $0 == panelDisplay }
        if !keepGuide && (panelDisplay != nil || presentation.showsAll) { collapse(deferFoldForManualHidden: false) }
        if let active { coordinator.setPresentation(.inline(updated.first { $0.id == active } ?? updated.first)) }
        let wasFolded = folded
        let previousDisplays = displays
        displays = updated
        if Self.shouldLogScreenChanged(trigger: trigger, previousDisplays: previousDisplays, updatedDisplays: updated) {
            diagnostics.log(
                category: "display",
                event: "screen_changed",
                fields: [
                    "source": trigger.rawValue,
                    "displays": String(updated.count),
                    "wasFolded": String(wasFolded),
                ]
            )
        }
        settingsScreen = settings?.screen?.frame
        guard conflict == nil else { return }
        strip.prepare(displays: updated)
        let topologyChanged = organizer.switchTopology(to: DisplayTopology.current(for: updated))
        // 同一套布局下切换空间、分辨率或主屏时，原坐标失效，编辑意图仍然有效。
        if organizer.busy { organizer.cancel(preservingDraft: true) }
        strip.setFolded(wasFolded)
        hoverTracker = HoverTracker()
        refreshHoverEnvironment()
        displayRecovery = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self, self.displays == updated, self.conflict == nil,
                  self.panelDisplay == nil, !self.organizer.busy else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            let finish = { @MainActor [weak self] in
                guard let self else { return }
                self.strip.setFolded(self.folded)
                if !self.folded, let active, let display = updated.first(where: { $0.id == active }) ?? self.targetDisplay {
                    self.evaluateSpace(on: display)
                }
            }
            let canRefreshInSettings = Self.canRefreshOrganizerInSettings(
                page: self.page,
                settingsVisible: self.settings?.isVisible == true,
                settingsMiniaturized: self.settings?.isMiniaturized == true,
                appHidden: NSApp.isHidden,
                settingsOnActiveSpace: self.settings?.isOnActiveSpace == true,
                access: .full
            )
            let hasRestorableKeys = !self.organizer.layout.arranged.isEmpty || self.organizer.needsTopologyRestore
            let menuOpen = await self.menuIsOpen()
            switch Self.displayRecoveryAction(
                canRefreshInSettings: canRefreshInSettings,
                organizerConfigured: self.organizer.configured,
                hasRestorableKeys: hasRestorableKeys,
                topologyChanged: topologyChanged,
                menuOpen: menuOpen,
                pressedMouseButtons: NSEvent.pressedMouseButtons
            ) {
            case .refreshOrganizer:
                self.organizer.refresh()
            case .restoreForSettings(let forceExpand):
                self.organizer.restore(owners: nil, editing: true, forceExpand: forceExpand, finished: finish)
            case .restoreBar(let forceExpand):
                self.organizer.restore(owners: nil, editing: false, forceExpand: forceExpand, finished: finish)
            case .finishOnly:
                finish()
            }
        }
        scheduleFold()
    }

    @objc private func frontAppChanged() {
        crowded.removeAll()
        refreshHoverEnvironment()
        if let display = inlineDisplay { evaluateSpace(on: display) }
    }

    func resolvedMode(for display: Display) -> RevealMode {
        display.resolve(mode(for: display), access: access, crowded: needsSecondBar(on: display))
    }

    func needsSecondBar(on display: Display) -> Bool {
        if crowded.contains(display.id) { return true }
        let arrow = display.arrowRegion(anchor: strip.anchorFrame, displays: displays)
        return display.lacksInlineSpace(arrow: arrow, menuEnd: menuEnds[display.id], entries: repository.entries)
    }

    func evaluateSpace(on display: Display, refresh: Bool = false) {
        checkingSpace?.cancel()
        let automatic = mode(for: display) == .automatic
        guard automatic || refresh, access == .full, let top = displays.first?.frame.maxY else { return }
        guard case .inline(let current) = presentation else { return }
        if current == nil { coordinator.setPresentation(.inline(display)) }
        checkingSpace = Task { [weak self] in
            try? await Task.sleep(for: max(.milliseconds(280), self?.strip.room.settling ?? .zero))
            guard !Task.isCancelled, let self, !self.folded, self.panelDisplay == nil else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            ScanSession.shared.beginCycle()
            defer { ScanSession.shared.endCycle() }
            let region = display.quartzBar(primaryTop: top)
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let boundary = display.anchorX(self.strip.markerFrame, displays: self.displays)
            let scanKey = "evaluateSpace:\(automatic):\(pid ?? 0):\(MenuReader.scanFlightKey(in: region, dividerX: boundary, access: .full))"
            let scanned = await ScanSession.shared.run(key: scanKey, force: refresh) {
                await AX.runOffMain(
                    timeout: .seconds(4),
                    flightKey: scanKey
                ) {
                    let end = automatic ? pid.flatMap { MenuReader.menuEnd(pid: $0, region: region) } : nil
                    var capturedStats: MenuScanStats?
                    let items = try? MenuReader.entries(in: region, dividerX: boundary, access: .full, requireComplete: true) { stats in
                        capturedStats = stats
                        DiagnosticsCenter.shared.recordScan(stats, source: "evaluateSpace")
                    }
                    return (end, items, capturedStats)
                }
            }
            let (end, items, scanStats) = scanned ?? (nil, nil, nil)
            guard !Task.isCancelled, self.inlineDisplay == display else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            if let end { self.strip.updateMenuEnds([display.id: end], on: self.displays) }
            guard let items, !items.isEmpty,
                  !self.folded, self.panelDisplay == nil, !self.organizer.busy, !(await self.menuIsOpen()) else { return }
            self.strip.syncOrder()
            if let bounds = StatusStrip.validatedSplitBoundaries(
                entries: items,
                channel: scanStats?.channel,
                isModern: StatusStrip.isModern,
                stripFolded: self.strip.folded,
                display: display,
                displays: self.displays,
                markerFrame: self.strip.markerFrame,
                anchorFrame: self.strip.anchorFrame,
                markerVisible: self.strip.markerVisible
            ) {
                switch self.strip.observeSplit(bounds, entries: items, layout: self.organizer.layout) {
                case .aligned: break
                case .unstable: return
                case .split(let group, let edge):
                    if await self.strip.align(group, at: edge, displays: self.displays, source: "evaluateSpace"),
                       !Task.isCancelled, self.inlineDisplay == display {
                        self.evaluateSpace(on: display, refresh: true)
                    }
                    return
                }
            }
            let resolved = self.organizer.layout.resolved(items)
            let priorEntries = self.repository.entries
            if RestoreDecision.canUpdateCacheFromInlineScan(
                items,
                channel: scanStats?.channel,
                isModern: StatusStrip.isModern
            ) {
                self.repository.update(entries: resolved, includesHidden: false)
            }
            guard automatic else { return }
            let hasHiddenDivider = self.strip.hasExpandedHiddenDivider
            let expectedCounts: [String: Int]?
            let expectedWidths: [String: CGFloat]
            let visibleHiddenDividerFrame: CGRect?
            if hasHiddenDivider && resolved.contains(where: \.isOverflow) {
                let runningBundles = Set(NSWorkspace.shared.runningApplications.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier })
                expectedCounts = RestoreDecision.expectedNonHiddenCounts(
                    knownEntries: priorEntries,
                    layout: self.organizer.layout,
                    runningBundles: runningBundles
                )
                var widths: [String: CGFloat] = [:]
                for entry in priorEntries where !entry.isOverflow && !entry.alwaysHidden && !entry.key.isEmpty && entry.frame.width > 0 {
                    widths[entry.key] = max(widths[entry.key] ?? 0, entry.frame.width)
                }
                expectedWidths = widths
                visibleHiddenDividerFrame = self.organizer.configured
                    ? self.strip.rightmostVisibleHiddenFrame(on: display, primaryTop: top)
                    : nil
            } else {
                expectedCounts = [:]
                expectedWidths = [:]
                visibleHiddenDividerFrame = nil
            }
            if display.needsPanel(
                primaryTop: top,
                menuEnd: end,
                entries: resolved,
                hasHiddenDivider: hasHiddenDivider,
                expectedNonHiddenCounts: expectedCounts,
                expectedItemWidths: expectedWidths,
                visibleHiddenDividerFrame: visibleHiddenDividerFrame
            ) {
                self.crowded.insert(display.id)
                self.showDrawer(on: display)
            } else { self.crowded.remove(display.id) }
        }
    }

    @objc func refreshPermissions() {
        loginItem.refresh()
        checkConflict()
        refreshAccess()
        organizer.refreshCaptureAccess()
        permissionMonitor.refresh()
    }

    func refreshAccess(reopenPanel: Bool = true) {
        let updated = accessProvider()
        guard updated != access else { return }
        let previous = access
        access = updated
        refreshHoverEnvironment()
        diagnostics.log(
            category: "access",
            event: "access_changed",
            fields: [
                "from": accessDiagnosticName(previous),
                "to": accessDiagnosticName(updated),
            ]
        )
        if updated != .full {
            cancelPendingScan()
            shortcutWait?.cancel()
            shortcutWait = nil
            previewTask?.cancel()
            previewTask = nil
            displayRecovery?.cancel()
            displayRecovery = nil
            checkingSpace?.cancel()
            checkingSpace = nil
            processCheck?.cancel()
            processCheck = nil
            cancelManualHiddenCheck()
            pendingProcesses.removeAll()
            cancelCommandDrag()
            organizer.clearOnAccessRevoked()
        }
        repository.clear()
        if usingDrawer || presentation.isActivating || presentation.showsAll { collapse(deferFoldForManualHidden: false) }
        if updated != .full || organizer.busy || organizer.batchQueue.isDirty || organizer.batchQueue.canUndoLocally {
            organizer.cancel()
            strip.setFolded(folded)
        }
        if updated == .full && (guideOnly || panelDisplay == nil) {
            if guideOnly { dismissPanel() }
            guard conflict == nil else { return }
            // 首次授权时建立快照，以后点第二菜单栏无需临时展开系统菜单栏。
            organizer.restore(owners: nil) { [weak self] in
                guard let self else { return }
                self.strip.setFolded(self.folded)
            }
            return
        }
        guard reopenPanel, let display = panelDisplay else { return }
        if floatingBar.model.mode == .guide && (guideOnly || updated == .basic) {
            floatingBar.model.search.access = updated
            floatingBar.model.search.choices = []
        } else {
            showPanel(on: display, query: floatingBar.model.search.query)
        }
    }

    func showAccessGuide() {
        guard let display = settingsDisplay else { return }
        showPanel(on: display, guideOnly: true)
    }

    private func dismissPanel() {
        if guideOnly {
            transition(to: strip.folded ? .folded : .inline(nil))
            scheduleFold()
        } else {
            collapse()
        }
    }

    private func requestAccess() {
        refreshAccess()
        guard let display = panelDisplay, floatingBar.model.mode == .guide else { return }
        floatingBar.model.search.awaitingGrant = true
        floatingBar.moveBesideSettings(on: display)
        floatingBar.model.search.settingsUnavailable = !MenuAccess.openSettings()
        permissionMonitor.startPolling(for: .accessibility, interval: 0.8, timeout: 120)
    }

    func mode(for display: Display) -> RevealMode {
        preferences.mode(for: display)
    }

    func setMode(_ mode: RevealMode, for display: Display) {
        preferences.setMode(mode, for: display)
    }

    func drawerLayout(for display: Display) -> DrawerLayout {
        preferences.drawerLayout(for: display)
    }

    func setDrawerLayout(_ layout: DrawerLayout, for display: Display) {
        preferences.setDrawerLayout(layout, for: display)
    }

    func hoverSettings(for display: Display) -> HoverSettings {
        preferences.hoverSettings(for: display)
    }

    func setHoverSettings(_ options: HoverSettings, for display: Display) {
        preferences.setHoverSettings(options, for: display)
    }

    var targetDisplay: Display? {
        let point = NSEvent.mouseLocation
        return displays.first { $0.frame.containsPointer(point) } ?? displays.first
    }

    private func anchorX(on display: Display) -> CGFloat? {
        let cursor = NSEvent.mouseLocation
        if display.menuRegion.containsPointer(cursor) { return cursor.x }
        return display.anchorX(strip.anchorFrame, displays: displays)
    }

    func clicked(_ event: NSEvent?) {
        clickPipeline.clicked(event)
    }

    func toggle(on screen: Display? = nil) {
        clickPipeline.toggle(on: screen)
    }

    func expand(on screen: Display? = nil, hoverTarget: HoverTarget? = nil) {
        clickPipeline.expand(on: screen, hoverTarget: hoverTarget)
    }

    func revealRegion(on display: Display) -> CGRect? {
        clickPipeline.revealRegion(on: display)
    }

    func revealInline(animatedOn display: Display? = nil) {
        clickPipeline.revealInline(animatedOn: display)
    }

    func collapse(deferFoldForManualHidden: Bool = true) {
        clickPipeline.collapse(deferFoldForManualHidden: deferFoldForManualHidden)
    }

    func editLayout() {
        guard conflict == nil else { return }
        page = .menuBar
        refreshAccess()
        if access == .full {
            organizer.prepareCanvas()
        }
        showSettings()
    }

    func migrateLinks(_ entries: [MenuEntry]) {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let changes = ItemLink.channelChanges(entries: entries, running: running)
        quick.migrate(changes)
        shortcuts.migrate(changes)
    }

    func bindShortcut(_ key: String) {
        page = .keys
        DispatchQueue.main.async { [weak self] in
            guard let self, self.page == .keys else { return }
            self.shortcuts.begin(.item(key))
        }
    }

    func openShortcut(_ key: String) {
        clickPipeline.openShortcut(key)
    }

    func drawerOpen(on display: Display) -> Bool {
        usingDrawer && panelDisplay?.id == display.id && floatingBar.isVisible
    }

    func toggleDrawer(on display: Display) {
        if drawerOpen(on: display) { collapse() } else { showDrawer(on: display) }
    }

    func showDrawer(on display: Display, hoverTarget: HoverTarget? = nil) {
        guard conflict == nil, !organizer.isSyncing else { return }
        refreshAccess(reopenPanel: false)
        guard access == .full else { showPanel(on: display, guideOnly: true); return }
        if !folded || !strip.folded || organizer.busy { collapse(deferFoldForManualHidden: false) }
        organizer.refreshCaptureAccess()
        transition(to: .drawer(display), hover: hoverTarget)
        let x = hoverTarget?.region.midX ?? anchorX(on: display)
        if let primary = displays.first {
            organizer.refreshVisibleArtwork(in: display.quartzBar(primaryTop: primary.frame.maxY))
        }
        let entries = panelEntries
        presentDrawer(entries, images: organizer.images, on: display, anchorX: x,
                      message: entries.isEmpty ? tr("正在读取菜单栏…") : tr("收纳区为空"))
        // 启动时的读取可能因菜单栏尚未就绪而失败，不能让面板一直为空。
        if repository.entries.isEmpty { refreshItems() }
        syncHoverTimer()
    }

    func clickTargets(on display: Display, retry: Bool = false, all: Bool = false) async -> (entries: [MenuEntry], region: CGRect)? {
        await clickPipeline.clickTargets(on: display, retry: retry, all: all)
    }

    private func drawPanel(on display: Display, anchorX: CGFloat?, entries: [MenuEntry] = [],
                           images: [UUID: MenuArtwork] = [:], message: String, favorites: Int = 0, recent: Int = 0) {
        let beside = hoverSettings(for: display).yieldsCenter(otherApp: notchApp != nil)
        floatingBar.presentIcons(
            on: display,
            anchorX: anchorX,
            entries: entries,
            images: images,
            message: message,
            besideNotch: beside,
            hovering: activeHover != nil,
            pinned: pinned,
            favorites: favorites,
            recent: recent,
            favoriteKeys: Set(quick.favorites),
            layout: drawerLayout(for: display),
            access: access
        )
    }

    private func presentDrawer(_ entries: [MenuEntry], images: [UUID: MenuArtwork], on display: Display,
                               anchorX: CGFloat?, message: String = tr("收纳区为空")) {
        let groups = quick.sections(entries)
        let shown = groups.favorites + groups.recent + groups.other
        drawPanel(on: display, anchorX: anchorX, entries: shown, images: images, message: message,
                  favorites: groups.favorites.count, recent: groups.recent.count)
        scheduleFold()
        refreshReadings(shown)
    }

    private var panelEntries: [MenuEntry] { organizer.displayItems }

    var hasPendingScanForTesting: Bool { scanScheduler.hasPendingScan }

    func cancelPendingScan() {
        scanScheduler.cancelPendingScan()
    }

    func startPendingScan(_ operation: @escaping @MainActor () async -> Void) {
        scanScheduler.startPendingScan(operation)
    }

    private func refreshReadings(_ shown: [MenuEntry]) {
        guard !LiveReadingsRefresh.visibleTargets(shown).isEmpty else { return }
        startPendingScan { [weak self] in
            var previous: [UUID: LiveReading] = [:]
            var unchangedStreak = 0
            while !Task.isCancelled {
                guard let self else { return }
                guard LiveReadingsRefresh.shouldContinue(
                    panelVisible: self.floatingBar.isVisible,
                    mode: self.floatingBar.model.mode
                ) else { return }
                guard self.accessProvider() == .full else { self.refreshAccess(); return }
                let targets = LiveReadingsRefresh.visibleTargets(self.floatingBar.model.entries)
                guard !targets.isEmpty else { return }
                let readings = await AX.runOffMain(timeout: .milliseconds(800)) { LiveReading.sample(targets) } ?? [:]
                guard !Task.isCancelled else { return }
                guard LiveReadingsRefresh.shouldContinue(
                    panelVisible: self.floatingBar.isVisible,
                    mode: self.floatingBar.model.mode
                ) else { return }
                unchangedStreak = LiveReadingsRefresh.unchangedStreak(
                    previous: unchangedStreak,
                    before: previous,
                    after: readings
                )
                previous = readings
                self.floatingBar.refresh(readings)
                try? await Task.sleep(for: LiveReadingsRefresh.interval(unchangedStreak: unchangedStreak))
            }
        }
    }

    func openFromDrawer(_ entry: MenuEntry?, intent: MenuClickIntent, fromSearch: Bool = false,
                                shortcutKey: String? = nil, on screen: Display? = nil) {
        clickPipeline.openFromDrawer(entry, intent: intent, fromSearch: fromSearch, shortcutKey: shortcutKey, on: screen)
    }

    private func refreshFloatingBarInPlace(on display: Display) {
        guard floatingBar.isVisible, usingDrawer, panelDisplay?.id == display.id,
              floatingBar.model.mode == .icons else { return }
        let groups = quick.sections(panelEntries)
        let shown = groups.favorites + groups.recent + groups.other
        floatingBar.model.updateSnapshotInPlace(
            entries: shown,
            images: organizer.images,
            favorites: groups.favorites.count,
            recent: groups.recent.count,
            favoriteKeys: Set(quick.favorites),
            layout: drawerLayout(for: display)
        )
    }

    func silentRefreshSnapshot(on display: Display) {
        guard access == .full, !organizer.busy, conflict == nil else { return }
        organizer.restore(owners: nil, forceExpand: true) { [weak self] in
            self?.refreshFloatingBarInPlace(on: display)
        }
    }

    func togglePanel() {
        guard conflict == nil, let display = panelDisplay ?? targetDisplay else { return }
        if usingDrawer && floatingBar.isVisible {
            floatingBar.model.beginSearch(initialQuery: "", access: access)
            return
        }
        if panelDisplay != nil { collapse() } else { showPanel(on: display) }
    }

    func showPanel(on display: Display, guideOnly: Bool = false, query: String = "", message: String = "") {
        guard conflict == nil else { return }
        refreshAccess(reopenPanel: false)
        guard !guideOnly || access != .full else { return }
        if !guideOnly { collapse(deferFoldForManualHidden: false) }
        transition(to: guideOnly ? .guide(display) : .search(display))
        let beside = hoverSettings(for: display).yieldsCenter(otherApp: notchApp != nil)
        floatingBar.presentSearch(
            on: display,
            anchorX: anchorX(on: display),
            access: access,
            guideOnly: guideOnly,
            query: query,
            message: message,
            cached: access == .full ? panelEntries : [],
            besideNotch: beside
        )
        diagnostics.log(
            category: "search",
            event: "panel_shown",
            fields: [
                "guideOnly": String(guideOnly),
                "showingGuide": String(floatingBar.model.mode == .guide),
                "access": accessDiagnosticName(access),
                "cacheCount": String(repository.entries.count),
                "usedCache": String(floatingBar.model.mode == .search && message.isEmpty && access == .full && !repository.entries.isEmpty),
                "folded": String(strip.folded),
            ]
        )
        if floatingBar.model.search.busy { readPanel(refresh: access == .limited) } else { scheduleFold() }
    }

    // 所有入口共用撤销边界。上一次的读取、悬停、快捷键和延迟回调不能接管新界面。
    // 离开「显示全部」时分隔项还在原位，趁此核对始终隐藏区。
    struct ManualHiddenContext: Equatable {
        let hidden: CGFloat
        let region: CGRect
    }

    static func shouldApplyManualHiddenResult(
        cancelled: Bool,
        generationMatches: Bool,
        hasFullAccess: Bool,
        stripShowingAll: Bool,
        stripFolded: Bool
    ) -> Bool {
        !cancelled && generationMatches && hasFullAccess && stripShowingAll && !stripFolded
    }

    func captureManualHiddenContext() -> ManualHiddenContext? {
        guard case .all(let display) = presentation, accessProvider() == .full,
              strip.showingAll, !strip.folded,
              let top = displays.first?.frame.maxY,
              let hidden = display.anchorX(strip.hiddenFrame, displays: displays),
              let divider = display.anchorX(strip.markerFrame, displays: displays),
              hidden < divider else { return nil }
        return ManualHiddenContext(hidden: hidden, region: display.quartzBar(primaryTop: top))
    }

    private func cancelManualHiddenCheck() {
        manualHiddenGeneration &+= 1
        manualHiddenCheck?.cancel()
        manualHiddenCheck = nil
    }

    func runManualHiddenCheck(
        context: ManualHiddenContext,
        probe: @escaping @Sendable (CGFloat, CGRect) async -> Bool? = { hidden, region in
            await AX.runOffMain(timeout: .milliseconds(250)) {
                MenuReader.hasItem(leftOf: hidden, in: region)
            } ?? nil
        },
        stripShowingAll: (() -> Bool)? = nil,
        stripFolded: (() -> Bool)? = nil,
        completion: (@MainActor () -> Void)? = nil
    ) {
        cancelManualHiddenCheck()
        let generation = manualHiddenGeneration
        manualHiddenCheck = Task { @MainActor [weak self] in
            let present = await probe(context.hidden, context.region)
            guard let self, !Task.isCancelled, self.manualHiddenGeneration == generation else { return }
            self.manualHiddenCheck = nil
            if Self.shouldApplyManualHiddenResult(
                cancelled: Task.isCancelled,
                generationMatches: self.manualHiddenGeneration == generation,
                hasFullAccess: self.accessProvider() == .full,
                stripShowingAll: stripShowingAll?() ?? self.strip.showingAll,
                stripFolded: stripFolded?() ?? self.strip.folded
            ), let present {
                self.organizer.noteManualHidden(present)
            }
            completion?()
        }
    }

    func transitionForTesting(to next: BarPresentation, hover: HoverTarget? = nil) {
        transition(to: next, hover: hover)
    }

    /// 切换状态时不关闭第二菜单栏，避免闪动。
    func keepingPanel(_ body: () -> Void) {
        keepsPanel = true
        body()
        keepsPanel = false
    }

    func transition(to next: BarPresentation, hover: HoverTarget? = nil, keepPreview: Bool = false) {
        let stoppedGuide = coordinator.transition(
            to: next,
            hover: hover,
            cleanup: {
                stopHoverTimer()
                cancelManualHiddenCheck()
                inlineReveal.cancel(keepPrepared: next.inlineDisplay != nil)
                shortcutWait?.cancel()
                if !keepPreview { previewTask?.cancel() }
                checkingSpace?.cancel()
                foldTimer?.invalidate()
                room.release()
                overflow.restore()
                cancelPendingScan()
                _ = scanScheduler.bumpReadGeneration()
                if floatingBar.isVisible, !keepsPanel { floatingBar.hide() }
            },
            installMonitors: { [weak self] in
                self?.monitorPanel()
            }
        )
        if stoppedGuide { permissionMonitor.stopPolling() }
        if hover != nil { syncHoverTimer() }
        strip.panelCloseTitle = coordinator.anchorCloseTitle
    }

    static func shouldDismissOnOutsideClick(
        pinned: Bool,
        contextMenuVisible: Bool,
        awaitingGrant: Bool,
        organizerBusy: Bool = false
    ) -> Bool {
        PresentationCoordinator.shouldDismissOnOutsideClick(
            pinned: pinned,
            contextMenuVisible: contextMenuVisible,
            awaitingGrant: awaitingGrant,
            organizerBusy: organizerBusy
        )
    }

    static func shouldCollapse(onClickAt point: CGPoint, displays: [Display], anchor: CGRect?, panelVisible: Bool,
                               onItemMenu: () -> Bool) -> Bool {
        if let display = displays.first(where: { $0.menuRegion.containsPointer(point) }) {
            // 按钮松开时才执行切换。不要在同一次按下事件中先收起。
            if display.arrowRegion(anchor: anchor, displays: displays)?.containsPointer(point) == true { return false }
            if !panelVisible { return false }
        }
        // 栏内展开时，按下就收起会移走图标，系统随之关闭它的菜单，松开时就选不中菜单项。
        return panelVisible || !onItemMenu()
    }

    private func removePanelMonitors() {
        coordinator.removePanelMonitors()
    }

    var activePanelMonitorCount: Int {
        coordinator.activePanelMonitorCount
    }

    func installMonitorsForTesting(presentation next: BarPresentation) {
        coordinator.installMonitorsForTesting(presentation: next)
    }

    func clearMonitorsForTesting() {
        coordinator.clearMonitorsForTesting()
    }

    private func monitorPanel() {
        coordinator.installPanelMonitors(
            onEscape: { [weak self] in self?.collapse() },
            onOutsideClick: { [weak self] in
                guard let self,
                      Self.shouldDismissOnOutsideClick(
                        pinned: self.pinned,
                        contextMenuVisible: self.contextMenuVisible,
                        awaitingGrant: self.floatingBar.model.search.awaitingGrant,
                        organizerBusy: self.organizer.busy
                      ) else { return false }
                let point = NSEvent.mouseLocation
                let panelVisible = self.panelDisplay != nil
                // 面板可见或点在菜单栏内时，收起判断不依赖窗口列表。
                if panelVisible || self.displays.contains(where: { $0.menuRegion.containsPointer(point) }) {
                    guard Self.shouldCollapse(onClickAt: point, displays: self.displays, anchor: self.strip.anchorFrame,
                                              panelVisible: panelVisible, onItemMenu: { false }) else {
                        if self.displays.contains(where: { $0.menuRegion.containsPointer(point) }) {
                            self.autoFold.reset(now: self.now, delay: self.foldDelay)
                        } else {
                            self.autoFold.refreshIfPending(now: self.now, delay: self.foldDelay)
                        }
                        return false
                    }
                    self.dismissPanel()
                    return true
                }
                // 栏内展开时点在菜单栏外：窗口列表在后台采样后再决定是否收起。
                Task { @MainActor [weak self] in
                    guard let self,
                          Self.shouldDismissOnOutsideClick(
                            pinned: self.pinned,
                            contextMenuVisible: self.contextMenuVisible,
                            awaitingGrant: self.floatingBar.model.search.awaitingGrant,
                            organizerBusy: self.organizer.busy
                          ) else { return }
                    let onItemMenu = await self.clickedItemMenu(at: point)
                    guard Self.shouldCollapse(onClickAt: point, displays: self.displays, anchor: self.strip.anchorFrame,
                                              panelVisible: self.panelDisplay != nil,
                                              onItemMenu: { onItemMenu }) else {
                        self.autoFold.refreshIfPending(now: self.now, delay: self.foldDelay)
                        return
                    }
                    self.dismissPanel()
                }
                return false
            },
            onLocalClick: { [weak self] event in
                guard let self,
                      Self.shouldDismissOnOutsideClick(
                        pinned: self.pinned,
                        contextMenuVisible: self.contextMenuVisible,
                        awaitingGrant: self.floatingBar.model.search.awaitingGrant,
                        organizerBusy: self.organizer.busy
                      ),
                      let settings = self.settings, event.window === settings else { return event }
                let generation = self.readGeneration
                // 等设置页按钮处理本次点击，避免先关闭再被同一个按钮重新打开。
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.readGeneration == generation,
                          Self.shouldDismissOnOutsideClick(
                            pinned: self.pinned,
                            contextMenuVisible: self.contextMenuVisible,
                            awaitingGrant: self.floatingBar.model.search.awaitingGrant,
                            organizerBusy: self.organizer.busy
                          ) else { return }
                    self.dismissPanel()
                }
                return event
            }
        )
    }

    private func refreshItems() {
        guard !guideOnly else { return }
        readPanel(refresh: true)
    }

    private func readPanel(refresh: Bool = false) {
        // 等待右键菜单时面板保持显示，此时刷新会打断点击，并读到残缺的图标。
        guard let display = panelDisplay, let primary = displays.first, floatingBar.isVisible, !organizer.isSyncing,
              !presentation.isActivating else { return }
        let scope = access
        guard scope == accessProvider() else { refreshAccess(); return }
        guard scope != .basic else { return }
        if refresh && organizer.busy { organizer.cancel() }
        cancelPendingScan()
        let generation = scanScheduler.bumpReadGeneration()
        foldTimer?.invalidate()
        if usingDrawer {
            floatingBar.setRefreshing()
        } else {
            floatingBar.model.search.busy = true
            floatingBar.model.search.message = ""
            floatingBar.model.search.choices = []
        }
        startPendingScan { [weak self] in
            guard let self, !Task.isCancelled else { return }
            // 普通搜索始终保持折叠。明确请求重新读取时才让系统提供被省略的项目。
            if refresh {
                // 只读刷新不需要给空的「始终隐藏」区插入落点，否则可能把新图标划到它左侧。
                let revealHidden = scope == .full && (!StatusStrip.isModern || !self.strip.hiddenSectionEmpty)
                self.strip.setFolded(false, revealHidden: revealHidden)
                await self.organizer.waitForBarStabilization(timeout: .milliseconds(360))
            }
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            self.strip.syncOrder()
            let divider = refresh ? self.strip.markerFrame : self.strip.anchorFrame
            let boundary = display.anchorX(divider, displays: self.displays)
            let hidden = refresh ? MenuSection.validHidden(display.anchorX(self.strip.hiddenFrame, displays: self.displays), leftOf: boundary) : nil
            let region = display.quartzBar(primaryTop: primary.frame.maxY)
            let prior = self.repository.entries
            ScanSession.shared.beginCycle()
            defer { ScanSession.shared.endCycle() }
            if refresh { ScanSession.shared.invalidate(.forceRefresh) }
            let scan = await ScanSession.shared.scanResult(
                in: region,
                dividerX: boundary,
                hiddenX: hidden,
                access: scope,
                remembered: prior,
                source: refresh ? "readPanel.refresh" : "readPanel",
                force: refresh
            )
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            let publishesLayout = refresh && scope == .full
            let result = publishesLayout ? scan?.layoutEntries : scan?.entries
            var images: [UUID: MenuArtwork] = [:]
            var finalResult = result
            if publishesLayout, let entries = result, !entries.isEmpty {
                if entries.contains(where: { $0.isOverflow || $0.obscured }) {
                    let expanded = await MenuArtwork.recaptureExpanded(
                        entries,
                        in: region,
                        boundaries: { [weak self] in
                            guard let self else { return (nil, nil) }
                            self.strip.syncOrder()
                            let boundary = display.anchorX(self.strip.markerFrame, displays: self.displays)
                            let hidden = MenuSection.validHidden(display.anchorX(self.strip.hiddenFrame, displays: self.displays), leftOf: boundary)
                            return (boundary, hidden)
                        },
                        probeUnrecorded: true,
                        captureArtwork: self.organizer.usesOriginals,
                        onStats: { stats in
                            DiagnosticsCenter.shared.recordScan(stats, source: "readPanel.refresh.expanded")
                        }
                    )
                    guard !Task.isCancelled, self.readGeneration == generation else { return }
                    finalResult = await self.organizer.supplementFromWidestDisplay(expanded.entries, source: display)
                    images = expanded.images
                } else if self.organizer.usesOriginals {
                    images = await MenuArtwork.capture(entries, in: region)
                    guard !Task.isCancelled, self.readGeneration == generation else { return }
                }
            }
            if refresh { self.strip.setFolded(true) }
            guard scope == self.accessProvider() else { self.refreshAccess(); return }
            if let result = finalResult, !result.isEmpty {
                if publishesLayout && self.organizer.configured && result.contains(where: { $0.isOverflow || $0.obscured }) {
                    self.organizer.persistDiscoveredInOverflow(result, applyDefault: true)
                }
                let items = self.organizer.layout.resolved(result)
                if publishesLayout {
                    self.repository.update(entries: items, images: self.organizer.usesOriginals ? images : [:], includesHidden: true)
                    self.migrateLinks(items)
                }
                if self.usingDrawer {
                    self.showDrawer(on: display, hoverTarget: self.activeHover)
                    return
                }
                self.floatingBar.model.search.update(publishesLayout ? self.panelEntries : items.filter { !$0.alwaysHidden })
            } else if self.usingDrawer {
                self.floatingBar.model.isRefreshing = false
                self.floatingBar.model.showNotice(tr("暂时无法读取图标"), tone: .warning, duration: 2.0)
                if self.repository.entries.isEmpty { self.floatingBar.model.message = tr("暂时无法读取图标") }
                return
            } else if result != nil {
                self.floatingBar.model.search.update([])
            } else if scan != nil {
                self.floatingBar.model.search.update(self.panelEntries)
                self.floatingBar.model.showNotice(tr("暂时无法读取图标"))
            } else {
                self.floatingBar.model.search.busy = false
                self.floatingBar.model.search.message = tr("系统拒绝读取菜单栏。请检查「%@」，然后重新打开 modaBar。", tr(AccessPane.current.rawValue))
            }
            self.scheduleFold()
        }
    }

    private func toggleVisibilityFromSearch(_ entry: MenuEntry) {
        guard accessProvider() == .full else {
            refreshAccess(reopenPanel: false)
            floatingBar.model.showNotice(tr("需要完整授权才能调整图标分区。"), tone: .warning, duration: 2.0)
            return
        }
        shortcutWait?.cancel()
        shortcutWait = Task { [weak self] in
            defer { self?.shortcutWait = nil }
            let released = await InteractionEngine.waitUntilOnMain(timeout: .milliseconds(700), pollInterval: .milliseconds(20)) {
                NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty
            }
            guard released, let self, !Task.isCancelled, self.panelDisplay != nil, self.conflict == nil,
                  NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(reopenPanel: false); return }
            self.floatingBar.model.onMoveEntry?(entry, MenuSearch.toggledSection(for: entry.section))
        }
    }

    func open(_ entry: MenuEntry, rightClick: Bool = false) {
        clickPipeline.open(entry, rightClick: rightClick)
    }

    var foldDelay: Int { presentation.showsAll ? 15 : delay }

    static func canRecompactAfterCommandDrag(
        stripFolded: Bool,
        organizerBusy: Bool,
        menuOpen: Bool,
        pressedMouseButtons: Int
    ) -> Bool {
        !stripFolded && !organizerBusy && !menuOpen && pressedMouseButtons == 0
    }

    var hasPendingCommandDragTaskForTesting: Bool {
        commandDragTask != nil
    }

    func scheduleCommandDrag(delay: Duration = .milliseconds(450), work: @escaping @MainActor () async -> Void) {
        commandDragTask?.cancel()
        commandDragTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await work()
            if !Task.isCancelled { self.commandDragTask = nil }
        }
    }

    func cancelCommandDrag() {
        commandDragTask?.cancel()
        commandDragTask = nil
        commandDragMouseDownLocation = nil
        commandDragPreDrag = nil
    }

    private func recompactAfterCommandDrag(preDrag: StatusStripDragSnapshot?) async {
        let menuOpen = await menuIsOpen()
        guard Self.canRecompactAfterCommandDrag(
            stripFolded: strip.folded,
            organizerBusy: organizer.busy,
            menuOpen: menuOpen,
            pressedMouseButtons: NSEvent.pressedMouseButtons
        ) else { return }
        guard strip.hasTrappedGap() else {
            if strip.hasValidGeometryForSplitCheck() {
                strip.recordObservedSplit(trappedCount: 0, split: false)
            }
            return
        }
        let ref = StatusStrip.recompactReferenceAfterDrag(
            preOffsets: preDrag?.rightEdgeOffsets ?? [:],
            anchorName: strip.anchor?.autosaveName,
            anchorOffset: StatusStrip.rightEdgeOffset(of: strip.anchorFrame, displays: displays),
            markerName: strip.marker?.autosaveName,
            markerOffset: StatusStrip.rightEdgeOffset(of: strip.markerFrame, displays: displays)
        )
        strip.resetRecompactGuard()
        if !StatusStrip.isModern || accessProvider() != .full {
            _ = strip.recreateFromPreferredPositions(around: ref, displays: displays, preDrag: preDrag)
        } else if let edge = ref == .anchor ? strip.anchorFrame?.minX : strip.markerFrame?.maxX {
            _ = await strip.align(.drawer, at: edge, displays: displays, source: "commandDrag")
        }
    }

    enum CommandDragAction: Equatable {
        case ignore
        case syncOrderOnly
        case refreshOrganizerAdopt
        case evaluateInlineSpace
    }

    enum DisplayRecoveryAction: Equatable {
        case refreshOrganizer
        case restoreForSettings(forceExpand: Bool)
        case restoreBar(forceExpand: Bool)
        case finishOnly
    }

    nonisolated static func displayRecoveryAction(
        canRefreshInSettings: Bool,
        organizerConfigured: Bool,
        hasRestorableKeys: Bool,
        topologyChanged: Bool,
        menuOpen: Bool,
        pressedMouseButtons: Int
    ) -> DisplayRecoveryAction {
        if canRefreshInSettings {
            if topologyChanged && organizerConfigured && !menuOpen && pressedMouseButtons == 0 {
                return .restoreForSettings(forceExpand: true)
            }
            return .refreshOrganizer
        }
        guard organizerConfigured, (hasRestorableKeys || topologyChanged),
              !menuOpen, pressedMouseButtons == 0 else {
            return .finishOnly
        }
        return .restoreBar(forceExpand: topologyChanged)
    }

    static func canRefreshOrganizerInSettings(
        page: SettingsPage,
        settingsVisible: Bool,
        settingsMiniaturized: Bool,
        appHidden: Bool = false,
        settingsOnActiveSpace: Bool = true,
        access: MenuAccess = .full
    ) -> Bool {
        page == .menuBar
            && access == .full
            && settingsVisible
            && !settingsMiniaturized
            && !appHidden
            && settingsOnActiveSpace
    }

    static func shouldHandleCommandMouseUp(
        commandPressed: Bool,
        conflict: String?,
        mouseDownLocation: CGPoint?,
        mouseUpLocation: CGPoint,
        displays: [Display]
    ) -> Bool {
        guard commandPressed, conflict == nil else { return false }
        let downInMenuBar = mouseDownLocation.map { down in
            displays.contains { $0.menuRegion.containsPointer(down) }
        } ?? false
        let upInMenuBar = displays.contains { $0.menuRegion.containsPointer(mouseUpLocation) }
        return downInMenuBar || upInMenuBar
    }

    static func commandMouseUpAction(
        conflict: String?,
        page: SettingsPage,
        access: MenuAccess,
        settingsVisible: Bool,
        settingsMiniaturized: Bool,
        appHidden: Bool = false,
        settingsOnActiveSpace: Bool = true,
        stripFolded: Bool,
        presentation: BarPresentation
    ) -> CommandDragAction {
        guard conflict == nil else { return .ignore }
        if canRefreshOrganizerInSettings(
            page: page,
            settingsVisible: settingsVisible,
            settingsMiniaturized: settingsMiniaturized,
            appHidden: appHidden,
            settingsOnActiveSpace: settingsOnActiveSpace,
            access: access
        ) {
            return .refreshOrganizerAdopt
        }
        if !stripFolded, case .inline(let display) = presentation, display != nil {
            return .evaluateInlineSpace
        }
        return .syncOrderOnly
    }

    static func shouldRefreshOrganizerOnApplicationsChanged(
        conflict: String?,
        access: MenuAccess,
        page: SettingsPage,
        settingsVisible: Bool,
        settingsMiniaturized: Bool,
        appHidden: Bool = false,
        settingsOnActiveSpace: Bool = true,
        removedExitedItems: Bool
    ) -> Bool {
        conflict == nil
            && removedExitedItems
            && canRefreshOrganizerInSettings(
                page: page,
                settingsVisible: settingsVisible,
                settingsMiniaturized: settingsMiniaturized,
                appHidden: appHidden,
                settingsOnActiveSpace: settingsOnActiveSpace,
                access: access
            )
    }

    static func isOrganizerEditingActive(
        organizerBusy: Bool,
        hasPendingMoves: Bool,
        settingsVisible: Bool,
        settingsMiniaturized: Bool,
        appHidden: Bool,
        page: SettingsPage
    ) -> Bool {
        if organizerBusy { return true }
        return hasPendingMoves && settingsVisible && !settingsMiniaturized && !appHidden && page == .menuBar
    }

    func foldBusyState() -> (busy: Bool, deferred: Bool) {
        let cursor = NSEvent.mouseLocation
        let editingOrganizer = Self.isOrganizerEditingActive(
            organizerBusy: organizer.busy,
            hasPendingMoves: organizer.batchQueue.isDirty,
            settingsVisible: settings?.isVisible == true,
            settingsMiniaturized: settings?.isMiniaturized == true,
            appHidden: NSApp.isHidden,
            page: page
        )
        let busy = contextMenuVisible || floatingBar.model.mode == .guide
            || editingOrganizer
            || NSEvent.modifierFlags.contains(.command)
            || displays.contains { $0.menuRegion.containsPointer(cursor) }
            || (floatingBar.isVisible && (floatingBar.frame.contains(cursor) || floatingBar.model.mode == .search))
        return (busy, NSEvent.pressedMouseButtons != 0)
    }

    func menuItemOwners() -> Set<pid_t> {
        let running = NSWorkspace.shared.runningApplications.compactMap(RunningAppInfo.init)
        return RestoreDecision.menuItemOwners(
            entries: repository.entries,
            layout: organizer.layout,
            runningApps: running
        )
    }

    func menuIsOpen(maxAge: TimeInterval = 0) async -> Bool {
        let windows = await windowSampler.snapshot(maxAge: maxAge).windows
        return MenuTracking.hasOpenMenu(displays: displays, windows: windows, owners: menuItemOwners())
    }

    func cachedMenuIsOpen() -> Bool? {
        guard let snapshot = windowSampler.cachedSnapshot(maxAge: WindowListSampler.hoverFoldReuseInterval) else {
            return nil
        }
        return MenuTracking.hasOpenMenu(displays: displays, windows: snapshot.windows, owners: menuItemOwners())
    }

    func clickedItemMenu(at point: CGPoint) async -> Bool {
        let windows = await windowSampler.snapshot().windows
        return MenuTracking.menuContains(pointer: point, displays: displays, windows: windows, owners: menuItemOwners())
    }

    nonisolated static func shouldRunHoverTimer(
        hoverEnabled: Bool,
        hasConflict: Bool,
        activeHover: Bool,
        pinned: Bool,
        leaveDelay: Int,
        folded: Bool,
        hasTarget: Bool
    ) -> Bool {
        guard hoverEnabled, !hasConflict else { return false }
        if activeHover {
            return !pinned && leaveDelay > 0
        }
        return folded && hasTarget
    }

    /// 全局 mouseMoved 只在悬停可能生效时继续处理：计时器已在跑、未折叠且无悬停面板、或悬停关闭时直接返回。
    nonisolated static func shouldHandlePointerMovement(
        hoverEnabled: Bool,
        hasConflict: Bool,
        hoverTimerRunning: Bool,
        activeHover: Bool,
        pinned: Bool,
        leaveDelay: Int,
        folded: Bool
    ) -> Bool {
        guard hoverEnabled, !hasConflict, !hoverTimerRunning else { return false }
        if activeHover {
            return !pinned && leaveDelay > 0
        }
        return folded
    }

    var hasActiveHoverTimerForTesting: Bool { hoverFold.hasActiveHoverTimer }

    func scheduleFold() {
        hoverFold.scheduleFold()
    }

    private func checkFold() {
        hoverFold.checkFold()
    }

    private func applyFoldDecision(menuOpen: Bool) {
        hoverFold.applyFoldDecision(menuOpen: menuOpen)
    }

    private func resolveMenuOpenForHover(_ apply: @escaping (Bool) -> Void) {
        hoverFold.resolveMenuOpenForHover(apply)
    }

    func cancelMenuProbes() {
        hoverFold.cancelMenuProbes()
    }

    func stopHoverTimer() {
        hoverFold.stopHoverTimer()
    }

    func stopHover() {
        hoverFold.stopHover()
    }

    private func startHoverTimerIfNeeded() {
        hoverFold.startHoverTimerIfNeeded()
    }

    func syncHoverTimer() {
        hoverFold.syncHoverTimer()
    }

    func monitorHover() {
        hoverFold.monitorHover()
    }

    private func trackPointer() {
        hoverFold.trackPointer()
    }

    func clearIndicators() {
        hoverFold.clearIndicators()
    }

    func updateIndicators() {
        hoverFold.updateIndicators()
    }

    func refreshHoverEnvironment() {
        hoverFold.refreshHoverEnvironment()
    }

    func currentHoverTarget() -> HoverTarget? {
        hoverFold.currentHoverTarget()
    }

    private func checkHover() {
        hoverFold.checkHover()
    }


    func showOnboarding() {
        if onboardingController == nil {
            onboardingController = OnboardingWindowController { [weak self] demo in
                guard let self else { return }
                self.onboardingStore.isCompleted = true
                self.onboardingController = nil
                if demo && self.conflict == nil {
                    if self.foldAtLaunch { self.collapse() }
                    if self.access == .full, let display = self.targetDisplay {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .milliseconds(450))
                            guard let self, self.conflict == nil, self.folded else { return }
                            self.showDrawer(on: display)
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard self?.settings?.isVisible != true else { return }
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
        buildMainMenu()
        onboardingController?.show(bar: self)
    }

    func showSettings() {
        if panelDisplay != nil { dismissPanel() }
        refreshPermissions()
        if settings == nil {
            let window = ModaSettingsWindow(
                title: tr("modaBar 设置"),
                size: CGSize(width: 796, height: 620),
                tabCount: SettingsPage.allCases.count,
                managesActivationPolicy: false,
                onSelectTabIndex: { [weak self] index in
                    guard SettingsPage.allCases.indices.contains(index) else { return }
                    self?.page = SettingsPage.allCases[index]
                },
                onDidBecomeKey: { [weak self] in
                    self?.refreshPermissions()
                }
            ) {
                SettingsView(bar: self).appLocale()
            }
            window.isMovableByWindowBackground = (page != .menuBar)
            window.delegate = self
            settings = window
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            buildMainMenu()
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if settings?.isMiniaturized == true { settings?.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
        settingsScreen = settings?.screen?.frame
    }

    private func buildMainMenu() {
        let main = NSMenu()
        let app = NSMenu(title: "modaBar")
        main.addItem(withTitle: app.title, action: nil, keyEquivalent: "").submenu = app
        app.addItem(withTitle: tr("关于 modaBar"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(withTitle: tr("检测更新…"), action: #selector(checkUpdates), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: tr("设置…"), action: #selector(settingsFromMenu), keyEquivalent: ",").target = self
        app.addItem(withTitle: tr("搜索菜单栏图标…"), action: #selector(findFromMenu), keyEquivalent: "f").target = self
        app.addItem(withTitle: tr("临时显示全部图标"), action: #selector(showAllTemporarily), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: tr("隐藏 modaBar"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: tr("退出 modaBar"), action: #selector(quit), keyEquivalent: "q").target = self
        let edit = NSMenu(title: tr("编辑"))
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit
        for (title, selector, key) in [(tr("剪切"), "cut:", "x"), (tr("复制"), "copy:", "c"),
                                       (tr("粘贴"), "paste:", "v"), (tr("全选"), "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let window = NSMenu(title: tr("窗口"))
        main.addItem(withTitle: window.title, action: nil, keyEquivalent: "").submenu = window
        window.addItem(withTitle: tr("最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: tr("关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = main
    }

    func windowWillClose(_ notification: Notification) {
        shortcuts.cancel()
        organizer.leaveEditor()
        if panelDisplay != nil { collapse() }
        DispatchQueue.main.async { [weak self] in
            guard self?.settings?.isVisible != true else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func windowDidResignKey(_ notification: Notification) { shortcuts.cancel() }

    func windowDidChangeScreen(_ notification: Notification) {
        settingsScreen = settings?.screen?.frame
    }

    func showContextMenu() {
        if panelDisplay != nil { dismissPanel() }
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ selector: Selector, key: String = "") {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        add(folded ? tr("展开收纳区") : tr("收起左侧图标"), folded ? "chevron.left" : "chevron.right", #selector(toggleFromMenu))
        add(tr("第二菜单栏"), "menubar.dock.rectangle", #selector(drawerFromMenu))
        add(tr("临时显示全部图标"), "eye", #selector(showAllTemporarily))
        add(tr("搜索菜单栏图标…"), "magnifyingglass", #selector(findFromMenu))
        add(tr("整理图标…"), "slider.horizontal.3", #selector(editFromMenu))
        menu.addItem(.separator())
        add(tr("modaBar 设置…"), "gearshape", #selector(settingsFromMenu), key: ",")
        let update = UpdateCenter.shared.availableVersion.map { tr("更新至 %@…", $0) } ?? tr("检测更新…")
        add(update, "arrow.triangle.2.circlepath", #selector(checkUpdates))
        menu.addItem(.separator())
        add(tr("退出 modaBar"), "power", #selector(quit), key: "q")
        contextMenuVisible = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        contextMenuVisible = false
    }

    @objc private func showAllTemporarily() {
        guard conflict == nil, let display = targetDisplay else { return }
        launching?.cancel()
        guard !organizer.isSyncing else { return }
        if organizer.busy { organizer.cancel() }
        transition(to: .all(display))
        clearIndicators()
        strip.setFolded(false, revealHidden: true)
        scheduleFold()
    }

    @objc private func toggleFromMenu() { toggle() }
    @objc private func drawerFromMenu() {
        if let display = targetDisplay { showDrawer(on: display) }
    }
    @objc private func findFromMenu() { togglePanel() }
    @objc private func editFromMenu() { editLayout(); showSettings() }
    @objc private func settingsFromMenu() { showSettings() }
    @objc func checkUpdates() {
        page = .updates
        showSettings()
        UpdateCenter.shared.check()
    }
    func menuBarDiagnosticsSnapshot(now: Date = Date()) -> MenuBarDiagnosticsSnapshot {
        var externalIndex = 0
        var displayLabels: [(display: Display, label: String)] = []
        let displaySummaries = displays.map { display -> DisplaySummary in
            if !display.builtIn { externalIndex += 1 }
            let label = DiagnosticRedactor.displayLabel(builtIn: display.builtIn, externalIndex: externalIndex)
            displayLabels.append((display, label))
            let layout = drawerLayout(for: display)
            return DisplaySummary(
                label: label,
                builtIn: display.builtIn,
                width: Int(display.frame.width.rounded()),
                height: Int(display.frame.height.rounded()),
                visibleWidth: Int(display.visibleFrame.width.rounded()),
                visibleHeight: Int(display.visibleFrame.height.rounded()),
                originX: Int(display.frame.minX.rounded()),
                originY: Int(display.frame.minY.rounded()),
                topInset: Int(display.topInset.rounded()),
                hasCutout: display.hasCutout,
                barHeight: Int(display.barHeight.rounded()),
                statusWidth: Int(display.statusWidth.rounded()),
                revealMode: mode(for: display).rawValue,
                drawerMultiline: layout.multiline,
                drawerCount: layout.count,
                drawerCompact: layout.compact
            )
        }
        let stripAnchorDisplay = strip.anchorFrame.flatMap { frame in
            displayLabels.first { $0.display.menuRegion.intersects(frame) }?.label
        }
        let stripMarkerDisplay = strip.markerFrame.flatMap { frame in
            displayLabels.first { $0.display.menuRegion.intersects(frame) }?.label
        }
        let stripMarkerWidth = strip.markerFrame.map { Int($0.width.rounded()) }
        let stripAnchorX = strip.anchorFrame.map { Int($0.midX.rounded()) }
        let stripMarkerX = strip.markerFrame.map { Int($0.midX.rounded()) }
        let stripSplit = strip.folded ? strip.lastObservedSplit : (strip.lastObservedSplit || strip.hasTrappedGap())
        let stripTrappedCount = strip.lastObservedTrappedCount
        let failedActions = shortcuts.failed.map(\.diagnosticKind).sorted()
        let liveReadingCount = repository.entries.filter { $0.reading != nil || $0.metric != nil }.count
        return MenuBarDiagnosticsSnapshot(
            generatedAt: DiagnosticCenter.isoString(now),
            menuAccess: accessDiagnosticName(access),
            screenCaptureAccess: organizer.canCapture,
            loginItemStatus: loginStatusName(loginItem.status),
            conflictManager: conflict,
            hasNotchApp: notchApp != nil,
            organizerConfigured: organizer.configured,
            organizerBusy: organizer.busy,
            organizerItemCount: organizer.items.count,
            organizerSyncState: organizer.diagnosticSyncState,
            organizerPendingCount: organizer.batchQueue.pendingCount,
            organizerLastFailureReason: organizer.lastSnapshotFailureReason,
            stripAnchorDisplay: stripAnchorDisplay,
            stripMarkerDisplay: stripMarkerDisplay,
            stripMarkerWidth: stripMarkerWidth,
            stripAnchorX: stripAnchorX,
            stripMarkerX: stripMarkerX,
            stripTrappedCount: stripTrappedCount,
            stripSplit: stripSplit,
            liveReadingCount: liveReadingCount,
            displays: displaySummaries,
            settings: SettingsSummary(
                foldAtLaunch: foldAtLaunch,
                autoFoldDelay: delay,
                hover: hover,
                hoverDelay: hoverDelay,
                leaveDelay: leaveDelay,
                pauseFullScreen: pauseFullScreen,
                iconStyle: organizer.iconStyle.rawValue,
                usesOriginals: organizer.usesOriginals,
                showRecent: quick.showRecent,
                previewNew: quick.previewNew,
                shortcutFailedActions: failedActions
            )
        )
    }

    func scanDiagnostics(now: Date = Date()) -> ScanDiagnosticsSnapshot {
        let entries = repository.entries
        let sections: [String: Int] = [
            "visible": entries.filter { $0.section == .visible }.count,
            "drawer": entries.filter { $0.section == .drawer }.count,
            "hidden": entries.filter { $0.section == .hidden }.count,
            "obscured": entries.filter(\.obscured).count,
            "overflow": entries.filter(\.isOverflow).count,
        ]
        let history = diagnostics.recentScanHistory()
        return ScanDiagnosticsSnapshot(
            generatedAt: DiagnosticCenter.isoString(now),
            folded: strip.folded,
            showingAll: strip.showingAll,
            presentation: presentationDiagnosticName(presentation),
            cacheCount: entries.count,
            cacheHasCurrentPositions: repository.hasCurrentPositions,
            cacheSections: sections,
            lastScan: history.last,
            recentScans: history
        )
    }

    private func accessDiagnosticName(_ value: MenuAccess) -> String {
        switch value {
        case .basic: "basic"
        case .limited: "limited"
        case .full: "full"
        }
    }

    private func loginStatusName(_ value: SMAppService.Status) -> String {
        switch value {
        case .notRegistered: "notRegistered"
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notFound: "notFound"
        @unknown default: "unknown"
        }
    }

    private func presentationDiagnosticName(_ value: BarPresentation) -> String {
        switch value {
        case .folded: "folded"
        case .inline: "inline"
        case .all: "all"
        case .drawer: "drawer"
        case .search: "search"
        case .guide: "guide"
        case .activating: "activating"
        }
    }

    nonisolated static func shouldTerminateAfterRelaunch(launched: Bool, error: Error?) -> Bool {
        launched && error == nil
    }

    func relaunchSelf() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else { return }
        AppLaunch.markPendingRelaunch()
        AppLaunch.releaseAllLocks()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { [weak self] app, error in
            DispatchQueue.main.async {
                if Self.shouldTerminateAfterRelaunch(launched: app != nil, error: error) {
                    NSApp.terminate(nil)
                } else {
                    _ = AppLaunch.consumePendingRelaunch()
                    _ = AppLaunch.current().claimInstance()
                    self?.diagnostics.log(
                        level: .warning,
                        category: "lifecycle",
                        event: "relaunch_failed",
                        fields: error.map { DiagnosticRedactor.errorFields($0) } ?? [:]
                    )
                    ModaHUD.shared.show(message: tr("重启失败，请手动重新打开 modaBar。"), tone: .warning, duration: 2.5)
                }
            }
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}
