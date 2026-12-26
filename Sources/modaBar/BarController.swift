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
    private var panelDisplay: Display? { coordinator.panelDisplay }
    private var inlineDisplay: Display? { coordinator.inlineDisplay }
    private var usingDrawer: Bool { coordinator.usingDrawer }
    private var guideOnly: Bool { coordinator.guideOnly }
    @Published private(set) var conflict: String?
    @Published var page = SettingsPage.menuBar {
        didSet {
            settings?.isMovableByWindowBackground = (page != .menuBar)
        }
    }
    @Published private(set) var access: MenuAccess
    private let accessProvider: () -> MenuAccess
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
    private var shortcutWait: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    lazy var organizer: MenuOrganizer = {
        let org = MenuOrganizer(preferences: preferences, repository: repository, defaults: preferences.defaults, accessProvider: accessProvider)
        org.onAccessRevoked = { [weak self] in self?.refreshAccess() }
        return org
    }()
    private var strip: StatusStrip { organizer.strip }
    private var knownProcesses = Set<pid_t>()
    private var pendingProcesses = Set<pid_t>()
    private var processCheck: Task<Void, Never>?
    let permissionMonitor = PermissionMonitor(kinds: [.accessibility, .screenCapture], activateAppOnGrant: true)
    let onboardingStore = OnboardingStore()
    private var onboardingController: OnboardingWindowController?
    private let floatingBar = FloatingBarPanel()
    private let overflow = SystemOverflow()
    private var displayRecovery: Task<Void, Never>?
    private var checkingSpace: Task<Void, Never>?
    private let inlineReveal = InlineReveal()
    @Published private var crowded: Set<String> = []
    private var settings: ModaSettingsWindow?
    private var hoverTimer: Timer?
    private var movementMonitor: Any?
    private var localMovement: Any?
    private var hoverTracker = HoverTracker()
    private let windowSampler = WindowListSampler.shared
    private var hoverMenuProbe: Task<Void, Never>?
    private var foldMenuProbe: Task<Void, Never>?
    private var pendingHoverMenuApply: [(Bool) -> Void] = []
    private var activeHover: HoverTarget? {
        get { coordinator.activeHover }
        set { coordinator.setHover(newValue) }
    }
    private var pinned: Bool {
        get { coordinator.pinned }
        set { coordinator.setPinned(newValue) }
    }
    private var fullScreenDisplays = Set<String>()
    private var menuEnds: [String: CGFloat] = [:]
    private var indicators: [String: TopIndicator] = [:]
    private var environmentCheck: Task<Void, Never>?
    private var manualHiddenCheck: Task<Void, Never>?
    private var manualHiddenGeneration: UInt64 = 0
    private var foldTimer: Timer?
    private var autoFold = AutoFold()
    private var pendingScan: Task<Void, Never>?
    private var pendingScanID: UInt64 = 0
    private var dragMonitor: Any?
    private var commandDragMouseDownLocation: CGPoint?
    private var commandDragPreDrag: StatusStripDragSnapshot?
    private var commandDragTask: Task<Void, Never>?
    private var runningApps: NSKeyValueObservation?
    private var launching: Task<Void, Never>?
    private var contextMenuVisible: Bool {
        get { coordinator.contextMenuVisible }
        set { coordinator.contextMenuVisible = newValue }
    }
    private var readGeneration = 0
    private var cancellables = Set<AnyCancellable>()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(
        preferences: PreferencesStore? = nil,
        accessProvider: @escaping () -> MenuAccess = { MenuAccess.current() }
    ) {
        self.preferences = preferences ?? PreferencesStore()
        self.accessProvider = accessProvider
        self.access = accessProvider()
        super.init()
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
                if self.pendingScan == nil { self.refreshReadings(self.floatingBar.model.entries) }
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
            guard let self else { return }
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
                switch Self.commandMouseUpAction(
                    conflict: self.conflict,
                    page: self.page,
                    access: self.access,
                    settingsVisible: self.settings?.isVisible == true,
                    settingsMiniaturized: self.settings?.isMiniaturized == true,
                    appHidden: NSApp.isHidden,
                    settingsOnActiveSpace: self.settings?.isOnActiveSpace == true,
                    stripFolded: self.strip.folded,
                    presentation: self.presentation
                ) {
                case .ignore:
                    return
                case .syncOrderOnly:
                    self.strip.syncOrder()
                    self.recompactAfterCommandDragIfNeeded(preDrag: preDrag)
                    if let context = self.captureManualHiddenContext() {
                        self.runManualHiddenCheck(context: context)
                    }
                case .refreshOrganizerAdopt:
                    self.strip.syncOrder()
                    self.recompactAfterCommandDragIfNeeded(preDrag: preDrag)
                    self.organizer.refresh(adopt: true)
                case .evaluateInlineSpace:
                    self.strip.syncOrder()
                    self.recompactAfterCommandDragIfNeeded(preDrag: preDrag)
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
        if conflict == nil { startStrip() }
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
        processCheck?.cancel()
        processCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.conflict == nil else { return }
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

    private func startStrip() {
        displays = Display.current()
        _ = organizer.switchTopology(to: DisplayTopology.current(for: displays))
        strip.prepare(displays: displays)
        let shouldFold = onboardingStore.shouldFoldAtLaunch(foldAtLaunch: foldAtLaunch)
        if shouldFold {
            strip.setFolded(true)
            strip.prepareHidden()
        }
        shortcuts.start()
        monitorHover()
        launching = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            // 设置窗口随启动打开时，整理页已在读取图标。先等它完成，否则下面的收起会取消读取，图标一直为空。
            while !Task.isCancelled, self?.organizer.busy == true { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, let self else { return }
            self.strip.syncOrder()
            self.organizer.restore(owners: nil) { [weak self] in
                guard let self else { return }
                if self.onboardingStore.shouldFoldAtLaunch(foldAtLaunch: self.foldAtLaunch) {
                    self.collapse()
                } else {
                    self.revealInline()
                }
            }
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
            if conflict == nil { refreshHoverEnvironment() }
            return
        }
        shortcutWait?.cancel()
        cancelCommandDrag()
        inlineReveal.cancel()
        displayRecovery?.cancel()
        checkingSpace?.cancel()
        crowded.removeAll()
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
        if organizer.busy { organizer.cancel() }
        let topologyChanged = organizer.switchTopology(to: DisplayTopology.current(for: updated))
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

    private func needsSecondBar(on display: Display) -> Bool {
        if crowded.contains(display.id) { return true }
        let arrow = display.arrowRegion(anchor: strip.anchorFrame, displays: displays)
        return display.lacksInlineSpace(arrow: arrow, menuEnd: menuEnds[display.id], entries: repository.entries)
    }

    private func evaluateSpace(on display: Display, refresh: Bool = false) {
        checkingSpace?.cancel()
        let automatic = mode(for: display) == .automatic
        guard automatic || refresh, access == .full, let top = displays.first?.frame.maxY else { return }
        guard case .inline(let current) = presentation else { return }
        if current == nil { coordinator.setPresentation(.inline(display)) }
        checkingSpace = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, !self.folded, self.panelDisplay == nil else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            let region = display.quartzBar(primaryTop: top)
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let boundary = display.anchorX(self.strip.markerFrame, displays: self.displays)
            let (end, items, scanStats) = await AX.runOffMain(
                timeout: .seconds(4),
                flightKey: "evaluateSpace:\(automatic):\(pid ?? 0):\(MenuReader.scanFlightKey(in: region, dividerX: boundary, access: .full))"
            ) {
                let end = automatic ? pid.flatMap { MenuReader.menuEnd(pid: $0, region: region) } : nil
                var capturedStats: MenuScanStats?
                let items = try? MenuReader.entries(in: region, dividerX: boundary, access: .full) { stats in
                    capturedStats = stats
                    DiagnosticsCenter.shared.recordScan(stats, source: "evaluateSpace")
                }
                return (end, items, capturedStats)
            } ?? (nil, nil, nil)
            guard !Task.isCancelled, self.inlineDisplay == display else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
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
                let trapped = StatusStrip.trappedItemCount(entries: items, markerX: bounds.markerX, anchorX: bounds.anchorX)
                let split = trapped > 0 || self.strip.hasTrappedGap()
                self.strip.recordObservedSplit(trappedCount: trapped, split: split)
                if split {
                    if self.strip.recompactIfNeeded(around: .anchor, displays: self.displays, now: self.now) {
                        self.diagnostics.log(
                            category: "strip",
                            event: "strip_recompacted",
                            fields: [
                                "reference": RecompactReference.anchor.rawValue,
                                "source": "evaluateSpace",
                                "trappedCount": String(trapped),
                            ]
                        )
                        self.evaluateSpace(on: display, refresh: true)
                        return
                    }
                } else {
                    self.strip.resetRecompactGuard()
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

    private var targetDisplay: Display? {
        let point = NSEvent.mouseLocation
        return displays.first { $0.frame.containsPointer(point) } ?? displays.first
    }

    private func anchorX(on display: Display) -> CGFloat? {
        let cursor = NSEvent.mouseLocation
        if display.menuRegion.containsPointer(cursor) { return cursor.x }
        return display.anchorX(strip.anchorFrame, displays: displays)
    }

    private func clicked(_ event: NSEvent?) {
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu()
        } else if event?.modifierFlags.contains(.option) == true {
            togglePanel()
        } else {
            toggle()
        }
    }

    func toggle(on screen: Display? = nil) {
        guard conflict == nil else { showSettings(); return }
        guard let display = screen ?? targetDisplay else { return }
        if presentation.shouldExpand(on: display) { expand(on: display) } else { collapse() }
    }

    private func expand(on screen: Display? = nil, hoverTarget: HoverTarget? = nil) {
        guard let display = screen ?? targetDisplay else { return }
        refreshAccess()
        if display.resolve(mode(for: display), access: access, crowded: needsSecondBar(on: display),
                           topHover: hoverTarget?.zone == .top) == .panel {
            showDrawer(on: display, hoverTarget: hoverTarget)
        } else {
            revealInline(animatedOn: display)
        }
    }

    private func revealRegion(on display: Display) -> CGRect? {
        guard let arrow = display.arrowRegion(anchor: strip.anchorFrame, displays: displays) else { return nil }
        let left = max(display.frame.maxX - display.statusWidth, menuEnds[display.id] ?? display.frame.minX)
        return CGRect(x: left, y: display.menuRegion.minY, width: max(0, arrow.minX - left), height: display.barHeight).integral
    }

    func revealInline(animatedOn display: Display? = nil) {
        guard conflict == nil else { return }
        launching?.cancel()
        if organizer.busy || organizer.batchQueue.isDirty { organizer.discardAndCancel() }
        let manualHiddenContext = captureManualHiddenContext()
        transition(to: .inline(display))
        clearIndicators()
        scheduleFold()
        guard let display, let top = displays.first?.frame.maxY, strip.folded, let region = revealRegion(on: display) else {
            if let manualHiddenContext {
                runManualHiddenCheck(context: manualHiddenContext, completion: { [weak self] in
                    guard let self, case .inline = self.presentation else { return }
                    self.strip.setFolded(false)
                    if let display { self.evaluateSpace(on: display, refresh: true) }
                })
                return
            }
            strip.setFolded(false)
            if let display { evaluateSpace(on: display, refresh: true) }
            return
        }
        inlineReveal.start(region: region, primaryTop: top, snapshot: repository.snapshot, activate: { [weak self] entry, intent in
            guard let self, self.presentation == .inline(display) else { return }
            self.openFromDrawer(entry, intent: intent, on: display)
        }) { [weak self] in
            guard let self else { return }
            self.strip.setFolded(false)
            self.evaluateSpace(on: display, refresh: true)
        }
    }

    func collapse(deferFoldForManualHidden: Bool = true) {
        guard conflict == nil else { return }
        launching?.cancel()
        if organizer.busy || organizer.batchQueue.isDirty || organizer.batchQueue.canUndoLocally {
            organizer.discardAndCancel()
        }
        let manualHiddenContext = deferFoldForManualHidden ? captureManualHiddenContext() : nil
        transition(to: .folded)
        hoverTracker.suppress(currentHoverTarget())
        updateIndicators()
        if let manualHiddenContext {
            runManualHiddenCheck(context: manualHiddenContext, completion: { [weak self] in
                guard let self, self.folded else { return }
                self.strip.setFolded(true)
            })
        } else {
            strip.setFolded(true)
        }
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

    private func migrateLinks(_ entries: [MenuEntry]) {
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

    private func openShortcut(_ key: String) {
        guard conflict == nil, let display = targetDisplay, !organizer.busy,
              !contextMenuVisible, !presentation.isActivating else { return }
        refreshAccess()
        guard access == .full else { showPanel(on: display, guideOnly: true); return }
        shortcutWait?.cancel()
        shortcutWait = Task { [weak self] in
            // 等组合键释放，避免把快捷键修饰符带到目标菜单。
            let released = await InteractionEngine.waitUntilOnMain(
                timeout: .milliseconds(1200),
                pollInterval: .milliseconds(20)
            ) {
                NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            }
            guard released, let self, !Task.isCancelled, self.targetDisplay == display, self.conflict == nil,
                  NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  NSEvent.pressedMouseButtons == 0, !(await self.menuIsOpen()) else { return }
            guard self.accessProvider() == .full else { self.refreshAccess(); return }
            self.shortcutWait = nil
            self.collapse()
            self.openFromDrawer(nil, intent: MenuClickIntent(right: false), shortcutKey: key, on: display)
        }
    }

    func drawerOpen(on display: Display) -> Bool {
        usingDrawer && panelDisplay?.id == display.id && floatingBar.isVisible
    }

    func toggleDrawer(on display: Display) {
        if drawerOpen(on: display) { collapse() } else { showDrawer(on: display) }
    }

    private func showDrawer(on display: Display, hoverTarget: HoverTarget? = nil) {
        guard conflict == nil else { return }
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

    private func clickTargets(on display: Display, retry: Bool = false, all: Bool = false) async -> (entries: [MenuEntry], region: CGRect)? {
        guard let primary = displays.first, !Task.isCancelled else { return nil }
        guard accessProvider() == .full else { refreshAccess(); return nil }
        strip.setFolded(false, revealHidden: all)
        // Condition-poll until marker AXFrame stabilizes instead of fixed sleep + loop.
        _ = await InteractionEngine.waitUntilStable(
            timeout: .milliseconds(retry ? 280 : 220),
            pollInterval: .milliseconds(25),
            initialDelay: .milliseconds(45),
            requiredMatches: 2
        ) { [weak self] () -> CGRect? in
            guard let self, let frame = self.strip.markerFrame, frame.width < 80 else { return nil }
            return frame
        }
        guard !Task.isCancelled else { return nil }
        strip.syncOrder()
        let region = display.quartzBar(primaryTop: primary.frame.maxY)
        let boundary = display.anchorX(strip.markerFrame, displays: displays)
        let hidden = all ? MenuSection.validHidden(display.anchorX(strip.hiddenFrame, displays: displays), leftOf: boundary) : nil
        let prior = repository.entries
        let result = await AX.runOffMain(
            timeout: .seconds(4),
            flightKey: MenuReader.scanFlightKey(in: region, dividerX: boundary, hiddenX: hidden, access: .full, remembered: prior)
        ) {
            try? MenuReader.entries(in: region, dividerX: boundary, hiddenX: hidden, access: .full, remembered: prior) { stats in
                DiagnosticsCenter.shared.recordScan(stats, source: "clickTargets")
            }
        } ?? nil
        guard !Task.isCancelled else { return nil }
        guard accessProvider() == .full else { refreshAccess(); return nil }
        guard let result, !result.isEmpty else {
            return retry ? nil : await clickTargets(on: display, retry: true, all: all)
        }
        let resolved = organizer.layout.resolved(result)
        if !retry, !resolved.contains(where: \.showsInDrawer),
           prior.contains(where: \.showsInDrawer) || !organizer.layout.keys(in: .drawer).isEmpty {
            return await clickTargets(on: display, retry: true, all: all)
        }
        if !result.contains(where: \.isOverflow) {
            migrateLinks(result)
            repository.update(entries: resolved, includesHidden: all)
        }
        return (resolved, region)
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

    var hasPendingScanForTesting: Bool { pendingScan != nil }

    func cancelPendingScan() {
        pendingScanID &+= 1
        pendingScan?.cancel()
        pendingScan = nil
    }

    func startPendingScan(_ operation: @escaping @MainActor () async -> Void) {
        cancelPendingScan()
        let token = pendingScanID
        pendingScan = Task { @MainActor [weak self] in
            defer {
                if let self, self.pendingScanID == token {
                    self.pendingScan = nil
                }
            }
            await operation()
        }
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

    private func openFromDrawer(_ entry: MenuEntry?, intent: MenuClickIntent, fromSearch: Bool = false,
                                shortcutKey: String? = nil, on screen: Display? = nil) {
        guard let display = screen ?? panelDisplay, let primary = displays.first,
              screen != nil || floatingBar.isVisible else { return }
        let fromFloatingBar = screen == nil && floatingBar.isVisible
        let region = display.quartzBar(primaryTop: primary.frame.maxY)
        if entry?.isOverflow == true {
            revealInline()
            startPendingScan { [weak self] in
                _ = await InteractionEngine.waitUntilOnMain(
                    timeout: .milliseconds(260),
                    pollInterval: .milliseconds(25),
                    initialDelay: .milliseconds(40)
                ) { [weak self] in
                    self?.strip.markerFrame.map { $0.width < 80 } ?? false
                }
                guard let self, !Task.isCancelled else { return }
                _ = await self.overflow.reveal(in: region)
            }
            return
        }
        let savedHover = activeHover
        if organizer.busy { organizer.cancel() }
        transition(to: .activating(display))
        startPendingScan { [weak self] in
            guard let self else { return }
            var sent = false
            var selected: MenuEntry?
            var triedDirectAXPress = false
            // 仅当未折叠且实时 AXFrame 确认位于可见状态栏区域内时，才允许直连 AXPress 并校验弹窗确实出现。
            let statusRegion = display.statusRegion(primaryTop: primary.frame.maxY)
            if let entry, shortcutKey == nil, !self.strip.folded, !entry.obscured, !entry.alwaysHidden,
               NSEvent.pressedMouseButtons == 0, !NSEvent.modifierFlags.contains(.command) {
                let tracking = await MenuTracking.begin(pid: entry.pid, region: region)
                let directOutcome = await AX.runOffMain(timeout: .milliseconds(800)) { () -> (attempted: Bool, result: MenuEntry.AXPressOutcome)? in
                    guard let liveFrame = entry.currentFrame else { return nil }
                    let mid = CGPoint(x: liveFrame.midX, y: liveFrame.midY)
                    let isVisible = statusRegion.contains(mid)
                    guard MenuClickPolicy.preferredPath(
                        intent: intent,
                        hasValidElement: true,
                        isOverflow: entry.isOverflow,
                        isVisibleInStatusBar: isVisible,
                        commandHeld: false
                    ) == .directAXPress else { return nil }
                    guard entry.isAXTargetValid() else { return (false, .failed) }
                    return (true, entry.performAXPress(timeout: 0.45, checkValid: false))
                } ?? nil
                guard !Task.isCancelled else { return }
                if let directOutcome, directOutcome.attempted { triedDirectAXPress = true }
                if let pressResult = directOutcome?.result, pressResult != .failed {
                    let appeared = await tracking.waitForNewMenu(timeout: 0.18)
                    guard !Task.isCancelled else { return }
                    if MenuClickPolicy.didAXPressSucceed(outcome: pressResult, menuAppeared: appeared) {
                        sent = true
                        selected = entry
                    }
                }
            }
            // 带修饰键、右键透传或 AXPress 失败/不支持时，降级走展开 + CGEvent 精确点击兜底。
            var lastFailureReason: String?
            var attemptsRun = 0
            var sawOverflow = false
            var overflowWasExpanded = false
            var axFallbackState = "skipped"
            if !sent {
                for attempt in 0..<3 {
                    guard !Task.isCancelled else { return }
                    attemptsRun = attempt + 1
                    guard let result = await self.clickTargets(on: display, retry: attempt > 0,
                                                             all: fromSearch || shortcutKey != nil || entry?.alwaysHidden == true) else {
                        lastFailureReason = "clickTargetsEmpty"
                        continue
                    }
                    if result.entries.contains(where: \.isOverflow) { sawOverflow = true }
                    if result.entries.contains(where: { $0.isOverflow && $0.overflowExpanded }) { overflowWasExpanded = true }
                    let match: MenuEntry?
                    if let shortcutKey {
                        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                        let resolved = ItemLink.resolve(shortcutKey, in: result.entries, running: running)
                        if let resolved, resolved.key != shortcutKey, self.shortcuts.bindings[.item(shortcutKey)] != nil,
                           self.shortcuts.bindings[.item(resolved.key)] != nil { break }
                        match = resolved
                    } else if let entry, entry.omitted {
                        match = entry.resolveOmittedTarget(in: result.entries)
                    } else if let entry {
                        var resolved = entry.drawerTarget(
                            in: result.entries,
                            section: entry.section,
                            knownLayout: self.organizer.layout,
                            appStatusItemCount: nil
                        )
                        let hasCollapsedOverflow = result.entries.contains { $0.isOverflow && !$0.overflowExpanded }
                        let isTruncated = result.entries.contains { $0.isOverflow || $0.obscured }
                        if resolved == nil, isTruncated, !hasCollapsedOverflow,
                           entry.key.hasSuffix("/"), !entry.isSystem, entry.reading == nil {
                            let count = await AX.runOffMain(timeout: .milliseconds(350)) {
                                MenuReader.extrasItemCount(of: entry.pid)
                            } ?? nil
                            guard !Task.isCancelled else { return }
                            resolved = entry.drawerTarget(
                                in: result.entries,
                                section: entry.section,
                                knownLayout: self.organizer.layout,
                                appStatusItemCount: count
                            )
                        }
                        match = resolved
                    } else {
                        match = nil
                    }
                    if (match == nil || match?.obscured == true),
                       result.entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) {
                        _ = await self.overflow.reveal(in: region)
                        continue
                    }
                    // 展开后仍没有，说明这块屏幕放不下，再试也不会出现。
                    if match == nil, entry?.omitted == true {
                        lastFailureReason = "omittedNotFound"
                        break
                    }
                    guard let target = match else {
                        lastFailureReason = "drawerTargetNil"
                        continue
                    }
                    selected = target
                    if target.recovered, MenuClickPolicy.canFallbackToAXPress(
                        intent: intent,
                        isOverflow: target.isOverflow,
                        triedDirectAXPress: triedDirectAXPress,
                        pressedMouseButtons: NSEvent.pressedMouseButtons,
                        commandHeld: NSEvent.modifierFlags.contains(.command)
                    ) {
                        let tracking = await MenuTracking.begin(pid: target.pid, region: region)
                        sent = await AX.runOffMain(timeout: .seconds(2)) { target.activate() } == true
                        if sent { await tracking.waitForDismissal() }
                        break
                    }
                    guard !target.obscured else {
                        lastFailureReason = "obscured"
                        continue
                    }
                    let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
                    // 系统展开溢出区后，图标会排到刘海左侧。点击前仍会核对命中的目标。
                    let expanded = result.entries.contains { $0.isOverflow && $0.overflowExpanded }
                    guard (expanded ? region : display.statusRegion(primaryTop: primary.frame.maxY)).contains(point) else {
                        lastFailureReason = "outsideRegion"
                        continue
                    }
                    guard !result.entries.contains(where: { $0.id != target.id && !$0.obscured && $0.frame.contains(point) }) else {
                        lastFailureReason = "overlap"
                        continue
                    }
                    let outcome = await MenuClick.perform(target, intent: intent, region: result.region, waitForTarget: expanded)
                    sent = outcome.sent
                    if !sent { lastFailureReason = outcome.failureReason ?? "cgEventRejected" }
                    if sent || !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) { break }
                }
            }
            guard !Task.isCancelled else { return }
            if !sent, let fallbackTarget = selected, !fallbackTarget.recovered,
               MenuClickPolicy.canFallbackToAXPress(
                   intent: intent,
                   isOverflow: fallbackTarget.isOverflow,
                   triedDirectAXPress: triedDirectAXPress,
                   pressedMouseButtons: NSEvent.pressedMouseButtons,
                   commandHeld: NSEvent.modifierFlags.contains(.command)
               ),
               intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) {
                let tracking = await MenuTracking.begin(pid: fallbackTarget.pid, region: region)
                let pressResult = await AX.runOffMain(timeout: .milliseconds(800)) {
                    fallbackTarget.performAXPress(timeout: 0.45, checkValid: true)
                } ?? .failed
                guard !Task.isCancelled else { return }
                if pressResult != .failed {
                    let appeared = await tracking.waitForNewMenu(timeout: 0.25)
                    guard !Task.isCancelled else { return }
                    if MenuClickPolicy.didAXPressSucceed(outcome: pressResult, menuAppeared: appeared) {
                        sent = true
                        axFallbackState = "succeeded"
                        self.diagnostics.log(
                            category: "click",
                            event: "drawer_ax_fallback",
                            fields: [
                                "reason": lastFailureReason ?? "unknown",
                                "attempts": String(attemptsRun),
                                "hasOverflow": String(sawOverflow),
                                "overflowExpanded": String(overflowWasExpanded),
                                "axFallback": "succeeded",
                            ]
                        )
                        await tracking.waitForDismissal()
                    } else {
                        axFallbackState = "failed"
                    }
                } else {
                    axFallbackState = "failed"
                }
            }
            guard !Task.isCancelled else { return }
            if sent {
                self.collapse()
                if let selected { self.quick.record(selected) }
                return
            }
            // 系统没有放出图标时改为打开应用。读数模块属于后台进程，没有可打开的窗口。
            if let entry, entry.omitted, selected == nil, entry.reading == nil,
               let app = NSRunningApplication(processIdentifier: entry.pid), let url = AppOwner.url(of: app) ?? app.bundleURL {
                self.collapse()
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                return
            }
            let resolvedReason = !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState))
                ? "modifiersReleased"
                : (lastFailureReason ?? "unknown")
            self.diagnostics.log(
                level: .warning,
                category: "click",
                event: "drawer_open_failed",
                fields: [
                    "reason": resolvedReason,
                    "attempts": String(attemptsRun),
                    "hasOverflow": String(sawOverflow),
                    "overflowExpanded": String(overflowWasExpanded),
                    "fromFloatingBar": String(fromFloatingBar),
                    "rightClick": String(intent.right),
                    "hasModifiers": String(!intent.flags.isEmpty),
                    "omitted": String(entry?.omitted == true),
                    "recovered": String(selected?.recovered == true),
                    "axFallback": axFallbackState,
                ]
            )
            let message: String
            if !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) {
                message = tr("修饰键已松开，本次点击已取消")
            } else if let shortcutKey {
                message = tr("未能确认「%@」的位置，请确认应用已运行。", ItemLink.title(shortcutKey))
            } else if entry?.omitted == true, selected == nil {
                message = tr("屏幕空间不足，macOS 暂时没有显示这个图标。")
            } else {
                message = tr("这个图标已移动或暂时无法打开，已为你刷新。")
            }
            // 激活失败时使用浮层内联 2 秒提示或 ModaHUD，并静默刷新快照，绝不再突然弹出搜索框报错。
            if fromFloatingBar, self.access == .full {
                self.showDrawer(on: display, hoverTarget: savedHover)
                self.floatingBar.model.showNotice(message, tone: .warning, duration: 2.0)
                if !self.floatingBar.model.isRefreshing {
                    self.silentRefreshSnapshot(on: display)
                }
            } else {
                self.collapse()
                ModaHUD.shared.show(message: message, tone: .warning, duration: 2.2)
                self.silentRefreshSnapshot(on: display)
            }
        }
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

    private func silentRefreshSnapshot(on display: Display) {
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

    private func captureManualHiddenContext() -> ManualHiddenContext? {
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

    private func transition(to next: BarPresentation, hover: HoverTarget? = nil, keepPreview: Bool = false) {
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
                overflow.restore()
                cancelPendingScan()
                readGeneration += 1
                if floatingBar.isVisible { floatingBar.hide() }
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
        guard let display = panelDisplay, let primary = displays.first, floatingBar.isVisible else { return }
        let scope = access
        guard scope == accessProvider() else { refreshAccess(); return }
        guard scope != .basic else { return }
        if refresh && organizer.busy { organizer.cancel() }
        cancelPendingScan()
        readGeneration += 1
        let generation = readGeneration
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
                self.strip.setFolded(false, revealHidden: scope == .full)
                _ = await InteractionEngine.waitUntilStable(
                    timeout: .milliseconds(360),
                    pollInterval: .milliseconds(30),
                    initialDelay: .milliseconds(45),
                    requiredMatches: 2
                ) { [weak self] () -> [CGFloat]? in
                    guard let self, let anchor = self.strip.anchorFrame else { return nil }
                    return [anchor.minX.rounded(), (self.strip.markerFrame?.minX ?? -1).rounded()]
                }
            }
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            self.strip.syncOrder()
            let divider = refresh ? self.strip.markerFrame : self.strip.anchorFrame
            let boundary = display.anchorX(divider, displays: self.displays)
            let hidden = refresh ? MenuSection.validHidden(display.anchorX(self.strip.hiddenFrame, displays: self.displays), leftOf: boundary) : nil
            let region = display.quartzBar(primaryTop: primary.frame.maxY)
            let prior = self.repository.entries
            let result = await AX.runOffMain(
                timeout: .seconds(4),
                flightKey: MenuReader.scanFlightKey(
                    in: region,
                    dividerX: boundary,
                    hiddenX: hidden,
                    access: scope,
                    remembered: prior
                )
            ) {
                try? MenuReader.entries(
                    in: region,
                    dividerX: boundary,
                    hiddenX: hidden,
                    access: scope,
                    remembered: prior,
                    probeUnrecordedInOverflow: false
                ) { stats in
                    DiagnosticsCenter.shared.recordScan(stats, source: refresh ? "readPanel.refresh" : "readPanel")
                }
            } ?? nil
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            var images: [UUID: MenuArtwork] = [:]
            var finalResult = result
            if refresh, scope == .full, let entries = result, !entries.isEmpty {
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
                if scope == .full && refresh && self.organizer.configured && result.contains(where: { $0.isOverflow || $0.obscured }) {
                    self.organizer.persistDiscoveredInOverflow(result, applyDefault: true)
                }
                let items = self.organizer.layout.resolved(result)
                if scope == .full && refresh {
                    self.repository.update(entries: items, images: self.organizer.usesOriginals ? images : [:], includesHidden: true)
                    self.migrateLinks(items)
                }
                if self.usingDrawer {
                    self.showDrawer(on: display, hoverTarget: self.activeHover)
                    return
                }
                self.floatingBar.model.search.update(refresh && scope == .full ? self.panelEntries : items.filter { !$0.alwaysHidden })
            } else if self.usingDrawer {
                self.floatingBar.model.isRefreshing = false
                self.floatingBar.model.showNotice(tr("暂时无法读取图标"), tone: .warning, duration: 2.0)
                if self.repository.entries.isEmpty { self.floatingBar.model.message = tr("暂时无法读取图标") }
                return
            } else if result != nil {
                self.floatingBar.model.search.update([])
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

    private func open(_ entry: MenuEntry, rightClick: Bool = false) {
        guard let display = panelDisplay else { return }
        guard access == accessProvider() else { refreshAccess(); return }
        if access == .full {
            if rightClick {
                shortcutWait?.cancel()
                shortcutWait = Task { [weak self] in
                    defer { self?.shortcutWait = nil }
                    let released = await InteractionEngine.waitUntilOnMain(timeout: .milliseconds(700), pollInterval: .milliseconds(20)) {
                        NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty
                    }
                    guard released, let self, !Task.isCancelled, self.panelDisplay == display, self.conflict == nil,
                          NSEvent.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return }
                    guard self.accessProvider() == .full else { self.refreshAccess(); return }
                    self.openFromDrawer(entry, intent: MenuClickIntent(right: true), fromSearch: true)
                }
            } else {
                openFromDrawer(entry, intent: MenuClickIntent(right: false), fromSearch: true)
            }
            return
        }
        if rightClick {
            floatingBar.model.showNotice(tr("需要完整授权才能打开右键菜单。"), tone: .warning, duration: 2.0)
            return
        }
        transition(to: .activating(display))
        startPendingScan { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.strip.setFolded(false)
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            guard self.access == self.accessProvider() else { self.refreshAccess(); return }
            let success = await AX.runOffMain(timeout: .seconds(2)) { entry.activate() } == true
            guard !Task.isCancelled else { return }
            self.collapse()
            if !success {
                ModaHUD.shared.show(message: tr("这个图标已移动或暂时无法打开，已为你刷新。"), tone: .warning, duration: 2.2)
            }
        }
    }

    private var foldDelay: Int { presentation.showsAll ? 15 : delay }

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

    func scheduleCommandDrag(delay: Duration = .milliseconds(450), work: @escaping @MainActor () -> Void) {
        commandDragTask?.cancel()
        commandDragTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.commandDragTask = nil
            work()
        }
    }

    func cancelCommandDrag() {
        commandDragTask?.cancel()
        commandDragTask = nil
        commandDragMouseDownLocation = nil
        commandDragPreDrag = nil
    }

    private func recompactAfterCommandDragIfNeeded(preDrag: StatusStripDragSnapshot?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.recompactAfterCommandDrag(preDrag: preDrag)
        }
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
                strip.resetRecompactGuard()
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
        if strip.recompactIfNeeded(
            around: ref,
            displays: displays,
            now: now,
            preDrag: preDrag,
            bypassGuard: true
        ) {
            diagnostics.log(
                category: "strip",
                event: "strip_recompacted",
                fields: ["reference": ref.rawValue, "source": "commandDrag"]
            )
        }
    }

    private func scheduleFold() {
        foldTimer?.invalidate()
        foldMenuProbe?.cancel()
        foldMenuProbe = nil
        guard !folded, foldDelay > 0, conflict == nil, activeHover == nil else { return }
        autoFold.reset(now: now, delay: foldDelay)
        windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFold() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        foldTimer = timer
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

    private func foldBusyState() -> (busy: Bool, deferred: Bool) {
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

    private func checkFold() {
        let state = foldBusyState()
        if let menuOpen = cachedMenuIsOpen() {
            if autoFold.isDue(
                now: now,
                delay: foldDelay,
                busy: state.busy,
                deferred: state.deferred,
                menuOpen: menuOpen
            ) {
                collapse()
            }
            return
        }
        // 先按忙碌/截止时间更新折叠计时，窗口列表尚未就绪时不折叠。
        _ = autoFold.isDue(
            now: now,
            delay: foldDelay,
            busy: state.busy,
            deferred: state.deferred,
            menuOpen: true
        )
        guard !state.busy, !state.deferred, let deadline = autoFold.deadline, now >= deadline else { return }
        windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        guard foldMenuProbe == nil else { return }
        foldMenuProbe = Task { @MainActor [weak self] in
            defer { self?.foldMenuProbe = nil }
            guard let self, !Task.isCancelled else { return }
            let menuOpen = await self.menuIsOpen(maxAge: WindowListSampler.hoverFoldReuseInterval)
            guard !Task.isCancelled else { return }
            self.applyFoldDecision(menuOpen: menuOpen)
        }
    }

    private func applyFoldDecision(menuOpen: Bool) {
        let state = foldBusyState()
        if autoFold.isDue(
            now: now,
            delay: foldDelay,
            busy: state.busy,
            deferred: state.deferred,
            menuOpen: menuOpen
        ) {
            collapse()
        }
    }

    private func menuItemOwners() -> Set<pid_t> {
        let running = NSWorkspace.shared.runningApplications.compactMap(RunningAppInfo.init)
        return RestoreDecision.menuItemOwners(
            entries: repository.entries,
            layout: organizer.layout,
            runningApps: running
        )
    }

    private func menuIsOpen(maxAge: TimeInterval = 0) async -> Bool {
        let windows = await windowSampler.snapshot(maxAge: maxAge).windows
        return MenuTracking.hasOpenMenu(displays: displays, windows: windows, owners: menuItemOwners())
    }

    private func cachedMenuIsOpen() -> Bool? {
        guard let snapshot = windowSampler.cachedSnapshot(maxAge: WindowListSampler.hoverFoldReuseInterval) else {
            return nil
        }
        return MenuTracking.hasOpenMenu(displays: displays, windows: snapshot.windows, owners: menuItemOwners())
    }

    private func clickedItemMenu(at point: CGPoint) async -> Bool {
        let windows = await windowSampler.snapshot().windows
        return MenuTracking.menuContains(pointer: point, displays: displays, windows: windows, owners: menuItemOwners())
    }

    private func resolveMenuOpenForHover(_ apply: @escaping (Bool) -> Void) {
        if let menuOpen = cachedMenuIsOpen() {
            apply(menuOpen)
            return
        }
        pendingHoverMenuApply.append(apply)
        guard hoverMenuProbe == nil else { return }
        hoverMenuProbe = Task { @MainActor [weak self] in
            guard let self else { return }
            let menuOpen = await self.menuIsOpen(maxAge: WindowListSampler.hoverFoldReuseInterval)
            let callbacks = self.pendingHoverMenuApply
            self.pendingHoverMenuApply.removeAll()
            self.hoverMenuProbe = nil
            guard !Task.isCancelled else { return }
            for callback in callbacks { callback(menuOpen) }
        }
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

    var hasActiveHoverTimerForTesting: Bool { hoverTimer != nil }

    private func cancelMenuProbes() {
        hoverMenuProbe?.cancel()
        hoverMenuProbe = nil
        pendingHoverMenuApply.removeAll()
        foldMenuProbe?.cancel()
        foldMenuProbe = nil
    }

    private func stopHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverMenuProbe?.cancel()
        hoverMenuProbe = nil
        pendingHoverMenuApply.removeAll()
    }

    private func stopHover() {
        stopHoverTimer()
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        if let localMovement { NSEvent.removeMonitor(localMovement) }
        movementMonitor = nil
        localMovement = nil
    }

    private func startHoverTimerIfNeeded() {
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkHover()
                self.syncHoverTimer()
            }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
        windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
    }

    func syncHoverTimer() {
        let shouldRun = Self.shouldRunHoverTimer(
            hoverEnabled: hover,
            hasConflict: conflict != nil,
            activeHover: activeHover != nil,
            pinned: pinned,
            leaveDelay: leaveDelay,
            folded: folded,
            hasTarget: activeHover != nil ? false : currentHoverTarget() != nil
        )
        if shouldRun {
            startHoverTimerIfNeeded()
        } else {
            stopHoverTimer()
            if activeHover == nil && (!folded || currentHoverTarget() == nil) {
                hoverTracker = HoverTracker()
            }
        }
    }

    private func monitorHover() {
        stopHover()
        if activeHover != nil { collapse() }
        hoverTracker = HoverTracker()
        refreshHoverEnvironment()
        guard hover, conflict == nil else { return }
        movementMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.trackPointer()
        }
        localMovement = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.trackPointer()
            return event
        }
        trackPointer()
    }

    private func trackPointer() {
        guard Self.shouldHandlePointerMovement(
            hoverEnabled: hover,
            hasConflict: conflict != nil,
            hoverTimerRunning: hoverTimer != nil,
            activeHover: activeHover != nil,
            pinned: pinned,
            leaveDelay: leaveDelay,
            folded: folded
        ) else {
            if hoverTimer == nil, activeHover == nil { hoverTracker = HoverTracker() }
            return
        }
        let hasTarget = activeHover == nil ? currentHoverTarget() != nil : false
        guard Self.shouldRunHoverTimer(
            hoverEnabled: hover,
            hasConflict: conflict != nil,
            activeHover: activeHover != nil,
            pinned: pinned,
            leaveDelay: leaveDelay,
            folded: folded,
            hasTarget: hasTarget
        ) else {
            if activeHover == nil { hoverTracker = HoverTracker() }
            return
        }
        windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        checkHover()
        syncHoverTimer()
    }

    private func clearIndicators() {
        for indicator in indicators.values { indicator.orderOut(nil) }
        indicators.removeAll()
    }

    private func updateIndicators() {
        guard hover, conflict == nil, folded || usingDrawer else { clearIndicators(); return }
        var previous = indicators
        for display in displays where !fullScreenDisplays.contains(display.id) {
            let options = hoverSettings(for: display)
            guard let base = options.topRegion(on: display, otherApp: notchApp != nil),
                  let region = display.freeTopRegion(base, menuEnd: menuEnds[display.id],
                                                     arrowX: display.anchorX(strip.anchorFrame, displays: displays))
            else { continue }
            let style: TopStyle = options.policy == .split ? .handle : options.style
            guard style != .invisible, !display.hasCutout || options.policy == .split else { continue }
            let indicator = previous.removeValue(forKey: display.id) ?? TopIndicator()
            indicator.show(region: region, style: style)
            indicators[display.id] = indicator
        }
        for (id, indicator) in previous {
            indicator.orderOut(nil)
            indicators[id] = nil
        }
    }

    private func refreshHoverEnvironment() {
        environmentCheck?.cancel()
        updateIndicators()
        guard conflict == nil, let primary = displays.first else { return }
        let screens = displays
        let pid = access == .full ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let pause = hover && pauseFullScreen
        environmentCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            guard let (full, ends) = await AX.runOffMain(timeout: .seconds(2), {
                let windows = pause ? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                    kCGNullWindowID) as? [[String: Any]] ?? [] : []
                var full = Set<String>()
                var ends: [String: CGFloat] = [:]
                for display in screens {
                    if display.coveredByFullScreen(windows, primaryTop: primary.frame.maxY) { full.insert(display.id) }
                    if let pid { ends[display.id] = MenuReader.menuEnd(pid: pid, region: display.quartzBar(primaryTop: primary.frame.maxY)) }
                }
                return (full, ends)
            }) else { return }
            guard let self, !Task.isCancelled else { return }
            self.fullScreenDisplays = full
            self.menuEnds = ends
            if let active = self.activeHover, full.contains(active.displayID) { self.collapse(); return }
            self.updateIndicators()
        }
    }

    private func currentHoverTarget() -> HoverTarget? {
        let point = NSEvent.mouseLocation
        guard hover, let display = displays.first(where: { $0.frame.containsPointer(point) }),
              !fullScreenDisplays.contains(display.id), point.y >= display.menuRegion.minY - 5 else { return nil }
        return display.hoverTarget(at: point, anchor: strip.anchorFrame, displays: displays,
                                   settings: hoverSettings(for: display), otherApp: notchApp != nil,
                                   menuEnd: menuEnds[display.id])
    }

    private func checkHover() {
        let busy = contextMenuVisible || NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
        if let activeHover {
            let inside = busy || pinned || activeHover.contains(NSEvent.mouseLocation, drawer: floatingBar.frame)
            if hoverTracker.shouldClose(inside: inside, now: now, delay: leaveDelay) {
                resolveMenuOpenForHover { [weak self] menuOpen in
                    guard let self, let activeHover = self.activeHover else { return }
                    let busy = self.contextMenuVisible || NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
                    let inside = busy || self.pinned || activeHover.contains(NSEvent.mouseLocation, drawer: self.floatingBar.frame)
                    if menuOpen {
                        self.hoverTracker.suppress(nil)
                    } else if !inside {
                        self.collapse()
                        // 移到另一块屏幕后，该屏的入口应从头计时。
                        self.hoverTracker = HoverTracker()
                    }
                }
            }
            return
        }
        guard folded, panelDisplay == nil, !organizer.busy else { return }
        let target = currentHoverTarget()
        if target != nil {
            windowSampler.prefetch(maxAge: WindowListSampler.hoverFoldReuseInterval)
        }
        if busy { hoverTracker.suppress(target); return }
        guard hoverTracker.shouldOpen(target, now: now, delay: hoverDelay), let target else { return }
        resolveMenuOpenForHover { [weak self] menuOpen in
            guard let self, !menuOpen, self.folded, self.panelDisplay == nil, !self.organizer.busy else { return }
            guard self.currentHoverTarget()?.zoneKey == target.zoneKey else { return }
            self.expand(hoverTarget: target)
        }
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
        organizer.discardAndCancel()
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

    private func showContextMenu() {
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
        organizer.discardAndCancel()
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
