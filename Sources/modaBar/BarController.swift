import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class BarController: NSObject, ObservableObject, NSApplicationDelegate, NSWindowDelegate {
    @Published private(set) var displays = Display.current()
    @Published private var settingsScreen: CGRect?
    var settingsDisplay: Display? {
        displays.first { $0.frame == settingsScreen } ?? displays.first
    }
    @Published private(set) var folded = false
    @Published private(set) var choosingShortcut = false
    @Published private(set) var editingLayout = false {
        didSet { settings?.isMovableByWindowBackground = !editingLayout }
    }
    @Published private(set) var conflict: String?
    @Published var page = SettingsPage.general {
        didSet { if page != .general && editingLayout { collapse() } }
    }
    @Published private(set) var access = MenuAccess.current()
    @Published private(set) var login = SMAppService.mainApp.status
    @Published var loginError = ""
    @Published var delay = UserDefaults.standard.object(forKey: "delay") as? Int ?? 15 {
        didSet { UserDefaults.standard.set(delay, forKey: "delay"); scheduleFold() }
    }
    @Published var hover = UserDefaults.standard.bool(forKey: "hover") {
        didSet { UserDefaults.standard.set(hover, forKey: "hover"); monitorHover() }
    }
    @Published var hoverDelay = UserDefaults.standard.object(forKey: "hoverDelay") as? Int ?? 250 {
        didSet { UserDefaults.standard.set(hoverDelay, forKey: "hoverDelay") }
    }
    @Published var leaveDelay = UserDefaults.standard.object(forKey: "leaveDelay") as? Int ?? 400 {
        didSet { UserDefaults.standard.set(leaveDelay, forKey: "leaveDelay") }
    }
    @Published var pauseFullScreen = UserDefaults.standard.object(forKey: "pauseFullScreen") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pauseFullScreen, forKey: "pauseFullScreen"); refreshHoverEnvironment() }
    }
    @Published private(set) var notchApp: String?
    @Published private var hoverOptions: [String: HoverSettings] = {
        guard let data = UserDefaults.standard.data(forKey: "hoverOptions") else { return [:] }
        return (try? JSONDecoder().decode([String: HoverSettings].self, from: data)) ?? [:]
    }()
    @Published var foldAtLaunch = UserDefaults.standard.object(forKey: "foldAtLaunch") as? Bool ?? true {
        didSet { UserDefaults.standard.set(foldAtLaunch, forKey: "foldAtLaunch") }
    }
    @Published private var modes = UserDefaults.standard.dictionary(forKey: "modes") as? [String: String] ?? [:]
    @Published private var drawerLayouts = UserDefaults.standard.dictionary(forKey: "drawerLayouts") as? [String: Int] ?? [:]
    @Published private var compactGrids = UserDefaults.standard.dictionary(forKey: "compactGrids") as? [String: Bool] ?? [:]
    let shortcuts = Shortcuts()
    let quick = QuickAccess()
    private var shortcutWait: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var lastSnapshot: (display: Display, time: TimeInterval, entries: [MenuEntry])?
    let organizer = MenuOrganizer()
    private var strip: StatusStrip { organizer.strip }
    private var knownProcesses = Set<pid_t>()
    private var pendingProcesses = Set<pid_t>()
    private var processCheck: Task<Void, Never>?
    private var returningHidden: Task<Void, Never>?
    private let picker = PickerPanel()
    private let drawer = DrawerPanel()
    private let overflow = SystemOverflow()
    private var remembered: [MenuEntry] = []
    private var displayRecovery: Task<Void, Never>?
    private var checkingSpace: Task<Void, Never>?
    private let inlineReveal = InlineReveal()
    private var inlineDisplay: Display?
    @Published private var crowded: Set<String> = []
    private var drawerCache = DrawerSnapshot()
    @Published private var usingDrawer = false
    private var settings: SettingsWindow?
    private var hoverTimer: Timer?
    private var movementMonitor: Any?
    private var localMovement: Any?
    private var hoverTracker = HoverTracker()
    private var activeHover: HoverTarget?
    private var pinned = false
    private var fullScreenDisplays = Set<String>()
    private var menuEnds: [String: CGFloat] = [:]
    private var indicators: [String: TopIndicator] = [:]
    private var environmentCheck: Task<Void, Never>?
    private var escapeMonitor: Any?
    private var foldTimer: Timer?
    private var autoFold = AutoFold()
    private var pendingScan: Task<Void, Never>?
    private var panelDisplay: Display?
    private var guideOnly = false
    private var mouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var dragMonitor: Any?
    private var runningApps: NSKeyValueObservation?
    private var launching: Task<Void, Never>?
    private var contextMenuVisible = false
    private var readGeneration = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UpdateCenter.shared.start()
        strip.onClick = { [weak self] event in self?.clicked(event) }
        shortcuts.perform = { [weak self] action in
            guard let self else { return }
            switch action {
            case .find: self.togglePanel()
            case .toggle: self.toggle()
            case .item(let key): self.openShortcut(key)
            }
        }
        picker.search.dismiss = { [weak self] in self?.dismissPanel() }
        picker.search.inline = { [weak self] in self?.revealInline() }
        picker.search.activate = { [weak self] entry in self?.open(entry) }
        picker.search.reload = { [weak self] in self?.readPanel() }
        picker.search.permission = { [weak self] in self?.requestAccess() }
        picker.search.refreshAccess = { [weak self] in self?.refreshAccess() }
        drawer.dismiss = { [weak self] in self?.collapse() }
        drawer.togglePin = { [weak self] in
            guard let self, self.activeHover != nil else { return }
            self.pinned.toggle()
            self.drawer.updatePin(self.pinned)
            if self.pinned { self.drawer.makeKey() }
        }
        drawer.search = { [weak self] in self?.togglePanel() }
        drawer.activate = { [weak self] entry, intent in self?.openFromDrawer(entry, intent: intent) }
        organizer.didChangeArtwork = { [weak self] in
            guard let self else { return }
            if !self.organizer.canCapture { self.drawerCache.clearImages() }
            if self.drawer.isVisible, let display = self.panelDisplay {
                self.showDrawer(on: display, hoverTarget: self.activeHover)
            }
        }
        organizer.didRestore = { [weak self] entries, images in
            guard let self else { return }
            self.drawerCache.update(self.organizer.layout.resolved(entries), images: images)
            guard !entries.contains(where: \.isOverflow) else { return }
            self.migrateLinks(entries)
            self.remembered = entries
            guard !self.editingLayout, let frame = self.strip.anchorFrame,
                  let display = self.displays.first(where: { $0.menuRegion.intersects(frame) }) else { return }
            self.lastSnapshot = (display, self.now, entries)
        }
        organizer.didAddItems = { [weak self] items, images in
            guard let self, self.quick.previewNew, !items.isEmpty, self.folded else { return }
            self.previewTask?.cancel()
            self.previewTask = Task { [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled, self.quick.previewNew, self.folded, self.conflict == nil, self.panelDisplay == nil,
                      self.access == .full, let display = self.targetDisplay,
                      !self.fullScreenDisplays.contains(display.id), !self.menuIsOpen() else { return }
                self.panelDisplay = display
                self.usingDrawer = true
                self.folded = false
                self.strip.drawerVisible = true
                self.monitorPanel()
                self.drawer.present(on: display, anchorX: self.anchorX(on: display), entries: items, images: images,
                                    besideNotch: self.hoverSettings(for: display).yieldsCenter(otherApp: self.notchApp != nil),
                                    passive: true, layout: self.drawerLayout(for: display))
                self.refreshReadings(items)
                try? await Task.sleep(for: .seconds(15))
                while !Task.isCancelled && self.drawer.frame.containsPointer(NSEvent.mouseLocation) {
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
            workspace.addObserver(self, selector: #selector(screenChanged), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(frontAppChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPermissions),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(systemLocaleChanged),
            name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshLanguage),
            name: AppLocale.changed, object: AppLocale.shared)
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard event.modifierFlags.contains(.command) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard let self else { return }
                self.strip.syncOrder()
                self.lastSnapshot = nil
                if self.editingLayout && self.access == .full { self.organizer.refresh(adopt: true) }
                else if !self.strip.folded, let display = self.inlineDisplay ?? self.targetDisplay {
                    self.evaluateSpace(on: display, refresh: true)
                }
            }
        }
        notchApp = otherNotchApp()
        conflict = otherManager()
        if conflict == nil { startStrip() }
        let launch = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        if conflict != nil || (launch != keyAELaunchedAsLogInItem && launch != keyAELaunchedAsServiceItem) {
            showSettings()
        }
    }

    @objc private func systemLocaleChanged() { AppLocale.shared.refresh() }

    @objc private func refreshLanguage() {
        if NSApp.activationPolicy() == .regular { buildMainMenu() }
        settings?.refreshLanguage()
        strip.refreshLanguage()
        picker.title = tr("modaBar 搜索菜单栏图标")
        drawer.title = tr("modaBar 第二菜单栏")
        if drawer.isVisible, let display = panelDisplay { showDrawer(on: display) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        if current == nil { startStrip() } else { stopStrip() }
    }

    private func applicationsChanged() {
        checkConflict()
        let live = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let added = live.subtracting(knownProcesses)
        remembered.removeAll { !live.contains($0.pid) }
        knownProcesses = live
        if lastSnapshot?.entries.contains(where: { !live.contains($0.pid) }) == true { lastSnapshot = nil }
        if drawerCache.removeExitedProcesses(live) {
            if drawer.isVisible, let display = panelDisplay { showDrawer(on: display) }
        }
        guard conflict == nil, access == .full else { return }
        if editingLayout && organizer.items.contains(where: { !live.contains($0.pid) }) {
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
            guard let self, !Task.isCancelled, self.conflict == nil, MenuAccess.current() == .full else { return }
            let candidates = self.pendingProcesses.intersection(self.knownProcesses)
            var owners = await Task.detached(priority: .utility) {
                Set(candidates.filter { MenuReader.hasMenu(in: $0) })
            }.value
            guard !Task.isCancelled, MenuAccess.current() == .full else { return }
            // macOS 27 折叠时可能同时省略应用和 MenuBarAgent 的状态项。预览开启时展开核实一次。
            if #available(macOS 27, *) {
                let menuApps = candidates.filter { pid in
                    guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .accessory,
                          app.bundleURL?.pathExtension == "app", let id = app.bundleIdentifier else { return false }
                    return !id.hasPrefix("com.apple.") && !id.hasSuffix(".helper")
                }
                if !menuApps.isEmpty {
                    self.lastSnapshot = nil
                    if self.quick.previewNew { owners.formUnion(menuApps) }
                }
            }
            guard !owners.isEmpty else { self.pendingProcesses.subtract(candidates); return }
            while !Task.isCancelled && (self.organizer.busy || self.panelDisplay != nil || self.contextMenuVisible || self.menuIsOpen()) {
                try? await Task.sleep(for: .milliseconds(400))
            }
            guard !Task.isCancelled, self.conflict == nil, MenuAccess.current() == .full else { return }
            self.pendingProcesses.subtract(candidates)
            owners.formIntersection(self.knownProcesses)
            guard !owners.isEmpty else { return }
            let wasFolded = self.folded
            self.lastSnapshot = nil
            let restoreOwners = self.organizer.configured || self.quick.previewNew ? owners : nil
            self.organizer.restore(owners: restoreOwners, editing: self.editingLayout) { [weak self] in
                guard let self else { return }
                self.strip.setFolded(wasFolded, revealHidden: self.editingLayout)
            }
        }
    }

    private func startStrip() {
        displays = Display.current()
        strip.prepare(displays: displays)
        shortcuts.start()
        monitorHover()
        launching = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.strip.syncOrder()
            self.organizer.restore(owners: nil) { [weak self] in
                guard let self else { return }
                if self.foldAtLaunch { self.collapse() } else { self.revealInline() }
            }
        }
    }

    private func stopStrip() {
        shortcutWait?.cancel()
        previewTask?.cancel()
        lastSnapshot = nil
        remembered = []
        displayRecovery?.cancel()
        checkingSpace?.cancel()
        inlineDisplay = nil
        drawerCache = DrawerSnapshot()
        processCheck?.cancel()
        returningHidden?.cancel()
        pendingProcesses.removeAll()
        organizer.cancel()
        launching?.cancel()
        hidePanel()
        shortcuts.stop()
        strip.remove()
        stopHover()
        environmentCheck?.cancel()
        clearIndicators()
        foldTimer?.invalidate()
        folded = false
        choosingShortcut = false
        editingLayout = false
    }

    @objc private func screenChanged() {
        lastSnapshot = nil
        shortcutWait?.cancel()
        let updated = Display.current()
        guard !updated.isEmpty else { return }
        inlineReveal.cancel()
        displayRecovery?.cancel()
        checkingSpace?.cancel()
        crowded.removeAll()
        let active = inlineDisplay?.id
        inlineDisplay = active.flatMap { id in updated.first { $0.id == id } ?? updated.first }
        if usingDrawer { collapse() }
        let wasFolded = folded
        let keepGuide = picker.search.awaitingGrant && updated.contains { $0 == panelDisplay }
        if panelDisplay != nil && !keepGuide { hidePanel() }
        displays = updated
        settingsScreen = settings?.screen?.frame
        guard conflict == nil else { return }
        strip.prepare(displays: updated)
        if organizer.busy { organizer.cancel() }
        strip.setFolded(wasFolded, revealHidden: editingLayout)
        hoverTracker = HoverTracker()
        refreshHoverEnvironment()
        displayRecovery = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self, self.displays == updated, self.conflict == nil,
                  self.panelDisplay == nil, !self.organizer.busy, MenuAccess.current() == .full else { return }
            if self.editingLayout { self.organizer.refresh(); return }
            let finish = { @MainActor [weak self] in
                guard let self else { return }
                self.strip.setFolded(self.folded)
                if !self.folded, let active, let display = updated.first(where: { $0.id == active }) ?? self.targetDisplay {
                    self.evaluateSpace(on: display)
                }
            }
            guard self.organizer.configured, !self.organizer.layout.arranged.isEmpty,
                  !self.menuIsOpen(), NSEvent.pressedMouseButtons == 0 else { finish(); return }
            self.organizer.restore(owners: nil, finished: finish)
        }
        scheduleFold()
    }

    @objc private func frontAppChanged() {
        crowded.removeAll()
        refreshHoverEnvironment()
        if let display = inlineDisplay { evaluateSpace(on: display) }
    }

    func resolvedMode(for display: Display) -> RevealMode {
        display.resolve(mode(for: display), access: access, crowded: crowded.contains(display.id))
    }

    private func evaluateSpace(on display: Display, refresh: Bool = false) {
        checkingSpace?.cancel()
        let automatic = mode(for: display) == .automatic
        guard automatic || refresh, access == .full, let top = displays.first?.frame.maxY else { return }
        inlineDisplay = display
        checkingSpace = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, !self.folded, !self.editingLayout, self.panelDisplay == nil,
                  MenuAccess.current() == .full else { return }
            let region = display.quartzBar(primaryTop: top)
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let boundary = display.anchorX(self.strip.markerFrame, displays: self.displays)
            let (end, items) = await Task.detached(priority: .userInitiated) {
                let end = automatic ? pid.flatMap { MenuReader.menuEnd(pid: $0, region: region) } : nil
                let items = try? MenuReader.entries(in: region, dividerX: boundary, access: .full)
                return (end, items)
            }.value
            guard !Task.isCancelled, self.inlineDisplay == display, let items, !items.isEmpty, MenuAccess.current() == .full,
                  !self.folded, self.panelDisplay == nil, !self.organizer.busy, !self.menuIsOpen() else { return }
            self.drawerCache.update(self.organizer.layout.resolved(items))
            guard automatic else { return }
            if display.needsPanel(primaryTop: top, menuEnd: end, entries: items) {
                self.crowded.insert(display.id)
                self.showDrawer(on: display)
            } else { self.crowded.remove(display.id) }
        }
    }

    @objc func refreshPermissions() {
        login = SMAppService.mainApp.status
        checkConflict()
        refreshAccess()
        organizer.refreshCaptureAccess()
    }

    func refreshAccess() {
        let updated = MenuAccess.current()
        guard updated != access else { return }
        access = updated
        lastSnapshot = nil
        remembered = []
        drawerCache = DrawerSnapshot()
        if usingDrawer { collapse() }
        if editingLayout || organizer.busy {
            organizer.cancel()
            strip.setFolded(folded, revealHidden: editingLayout)
            if editingLayout && access == .full { organizer.refresh() }
        }
        if updated == .full && !editingLayout && (guideOnly || panelDisplay == nil) {
            if guideOnly { dismissPanel() }
            guard conflict == nil else { return }
            // 首次授权时建立快照，以后点第二栏无需临时展开系统菜单栏。
            organizer.restore(owners: nil) { [weak self] in
                guard let self else { return }
                self.strip.setFolded(self.folded)
            }
            return
        }
        guard let display = panelDisplay else { return }
        if picker.search.showingGuide && (guideOnly || updated == .basic) {
            picker.search.access = updated
            picker.search.choices = []
        } else {
            showPanel(on: display, query: picker.search.query)
        }
    }

    func showAccessGuide() {
        guard let display = settingsDisplay else { return }
        showPanel(on: display, guideOnly: true)
    }

    private func dismissPanel() {
        if guideOnly {
            hidePanel()
            scheduleFold()
        } else {
            collapse()
        }
    }

    private func requestAccess() {
        refreshAccess()
        guard let display = panelDisplay, picker.search.showingGuide else { return }
        picker.search.awaitingGrant = true
        picker.moveBesideSettings(on: display)
        picker.search.settingsUnavailable = !MenuAccess.openSettings()
    }

    func setLogin(_ enabled: Bool) {
        loginError = ""
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { loginError = error.localizedDescription }
        login = SMAppService.mainApp.status
        if login == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func mode(for display: Display) -> RevealMode {
        RevealMode(rawValue: modes[display.id] ?? "") ?? .automatic
    }

    func setMode(_ mode: RevealMode, for display: Display) {
        if panelDisplay?.id == display.id || inlineDisplay?.id == display.id { collapse() }
        if inlineDisplay?.id == display.id {
            checkingSpace?.cancel()
            inlineDisplay = nil
        }
        crowded.remove(display.id)
        modes[display.id] = mode.rawValue
        UserDefaults.standard.set(modes, forKey: "modes")
    }

    func drawerLayout(for display: Display) -> DrawerLayout {
        DrawerLayout(stored: drawerLayouts[display.id], compact: compactGrids[display.id] ?? false)
    }

    func setDrawerLayout(_ layout: DrawerLayout, for display: Display) {
        drawerLayouts[display.id] = layout.stored
        UserDefaults.standard.set(drawerLayouts, forKey: "drawerLayouts")
        compactGrids[display.id] = layout.compact
        UserDefaults.standard.set(compactGrids, forKey: "compactGrids")
        if drawer.isVisible, panelDisplay?.id == display.id { collapse() }
    }

    func hoverSettings(for display: Display) -> HoverSettings {
        hoverOptions[display.id] ?? HoverSettings()
    }

    func setHoverSettings(_ options: HoverSettings, for display: Display) {
        hoverOptions[display.id] = options
        UserDefaults.standard.set(try? JSONEncoder().encode(hoverOptions), forKey: "hoverOptions")
        if panelDisplay?.id == display.id, usingDrawer { collapse() }
        hoverTracker = HoverTracker()
        refreshHoverEnvironment()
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
        if drawer.isVisible, panelDisplay?.id != display.id {
            collapse()
        }
        if folded { expand(on: display) } else { collapse() }
    }

    private func expand(on screen: Display? = nil, hoverTarget: HoverTarget? = nil) {
        guard let display = screen ?? targetDisplay else { return }
        refreshAccess()
        if display.resolve(mode(for: display), access: access, crowded: crowded.contains(display.id),
                           topHover: hoverTarget?.zone == .top) == .panel {
            showDrawer(on: display, hoverTarget: hoverTarget)
        } else {
            revealInline(animatedOn: display)
        }
    }

    func revealInline(animatedOn display: Display? = nil) {
        guard conflict == nil else { return }
        launching?.cancel()
        returningHidden?.cancel()
        if !editingLayout { organizer.cancel() }
        hidePanel()
        folded = false
        clearIndicators()
        scheduleFold()
        inlineDisplay = display
        guard let display, let top = displays.first?.frame.maxY, strip.folded,
              let arrow = display.arrowRegion(anchor: strip.anchorFrame, displays: displays) else {
            strip.setFolded(false, revealHidden: editingLayout)
            if let display { evaluateSpace(on: display, refresh: true) }
            return
        }
        let left = max(display.frame.maxX - display.statusWidth, menuEnds[display.id] ?? display.frame.minX)
        let region = CGRect(x: left, y: display.menuRegion.minY, width: max(0, arrow.minX - left), height: display.barHeight)
        inlineReveal.start(region: region.integral, primaryTop: top) { [weak self] in
            guard let self else { return }
            self.strip.setFolded(false)
            self.evaluateSpace(on: display, refresh: true)
        }
    }

    func collapse() {
        guard conflict == nil else { return }
        launching?.cancel()
        returningHidden?.cancel()
        if editingLayout, let frame = strip.anchorFrame, let display = displays.first(where: { $0.menuRegion.intersects(frame) }),
           !organizer.busy, !organizer.items.isEmpty, access == .full {
            lastSnapshot = (display, now, organizer.items)
            drawerCache.update(organizer.items, images: organizer.images)
        }
        organizer.cancel()
        choosingShortcut = false
        editingLayout = false
        hidePanel()
        foldTimer?.invalidate()
        strip.setFolded(true)
        folded = true
        hoverTracker.suppress(currentHoverTarget())
        updateIndicators()
    }

    func editLayout() {
        if editingLayout { collapse(); return }
        guard conflict == nil else { return }
        lastSnapshot = nil
        page = .general
        refreshAccess()
        organizer.cancel()
        editingLayout = true
        revealInline()
        strip.prepareHidden()
        if access == .full { organizer.refresh() }
    }

    private func migrateLinks(_ entries: [MenuEntry]) {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let changes = ItemLink.channelChanges(entries: entries, running: running)
        quick.migrate(changes)
        shortcuts.migrate(changes)
    }

    func chooseShortcut() {
        editLayout()
        choosingShortcut = editingLayout && access == .full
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
              !contextMenuVisible, !(usingDrawer && !drawer.isVisible) else { return }
        refreshAccess()
        guard access == .full else { showPanel(on: display, guideOnly: true); return }
        shortcutWait?.cancel()
        shortcutWait = Task { [weak self] in
            // 等组合键释放，避免把快捷键修饰符带到目标菜单。
            for _ in 0..<60 {
                guard !Task.isCancelled else { return }
                if NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let self, !Task.isCancelled, self.targetDisplay == display, self.conflict == nil,
                  NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  NSEvent.pressedMouseButtons == 0, !self.menuIsOpen(), MenuAccess.current() == .full else { return }
            self.collapse()
            self.panelDisplay = display
            self.folded = false
            self.openFromDrawer(nil, intent: MenuClickIntent(right: false), shortcutKey: key)
        }
    }

    func drawerOpen(on display: Display) -> Bool {
        usingDrawer && panelDisplay?.id == display.id && drawer.isVisible
    }

    func toggleDrawer(on display: Display) {
        if drawerOpen(on: display) { collapse() } else { showDrawer(on: display) }
    }

    private func showDrawer(on display: Display, hoverTarget: HoverTarget? = nil) {
        guard conflict == nil else { return }
        access = MenuAccess.current()
        guard access == .full else { showPanel(on: display, guideOnly: true); return }
        collapse()
        organizer.refreshCaptureAccess()
        let originals = organizer.usesOriginals
        activeHover = hoverTarget
        panelDisplay = display
        usingDrawer = true
        folded = false
        strip.drawerVisible = true
        let x = hoverTarget?.region.midX ?? anchorX(on: display)
        monitorPanel()
        // 折叠时系统可能省略整组图标。展示用已有快照，只有操作图标才重新定位。
        let entries = drawerCache.entries.isEmpty ? organizer.layout.resolved(remembered) : drawerCache.entries
        presentDrawer(entries, images: originals ? drawerCache.images : [:], on: display, anchorX: x,
                      message: entries.isEmpty ? tr("暂时无法读取图标") : tr("收纳区为空"))
    }

    private func clickTargets(on display: Display, retry: Bool = false, all: Bool = false) async -> (entries: [MenuEntry], region: CGRect)? {
        guard let primary = displays.first, !Task.isCancelled, MenuAccess.current() == .full else { return nil }
        strip.setFolded(false, revealHidden: all)
        let settle = retry ? 160 : 110
        try? await Task.sleep(for: .milliseconds(settle))
        // 系统可能先更新按钮宽度，再移动分隔线。过渡中的位置不能用于分组或点击。
        for _ in 0..<5 {
            guard !Task.isCancelled else { return nil }
            let previous = strip.markerFrame
            try? await Task.sleep(for: .milliseconds(25))
            if let previous, previous.width < 80, previous == strip.markerFrame { break }
        }
        guard !Task.isCancelled else { return nil }
        strip.syncOrder()
        let region = display.quartzBar(primaryTop: primary.frame.maxY)
        let boundary = display.anchorX(strip.markerFrame, displays: displays)
        let hidden = all ? display.anchorX(strip.hiddenFrame, displays: displays) : nil
        let prior = remembered
        let result = await Task.detached(priority: .userInitiated) {
            try? MenuReader.entries(in: region, dividerX: boundary, hiddenX: hidden, access: .full, remembered: prior)
        }.value
        guard !Task.isCancelled, MenuAccess.current() == .full else { return nil }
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
            drawerCache.update(resolved)
            let seen = Set(result.map(\.key))
            remembered = all ? result : result + prior.filter { $0.alwaysHidden && !seen.contains($0.key) }
        }
        return (resolved, region)
    }

    private func drawPanel(on display: Display, anchorX: CGFloat?, entries: [MenuEntry] = [],
                           images: [UUID: MenuArtwork] = [:], message: String, favorites: Int = 0, recent: Int = 0) {
        let beside = hoverSettings(for: display).yieldsCenter(otherApp: notchApp != nil)
        drawer.present(on: display, anchorX: anchorX, entries: entries, images: images, message: message,
                       besideNotch: beside, hovering: activeHover != nil, pinned: pinned, favorites: favorites, recent: recent,
                       layout: drawerLayout(for: display))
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

    private func refreshReadings(_ shown: [MenuEntry]) {
        guard shown.contains(where: { $0.stat != nil || $0.metric != nil }) else { return }
        pendingScan = Task { [weak self] in
            while !Task.isCancelled {
                guard MenuAccess.current() == .full else { self?.refreshAccess(); return }
                let readings = await Task.detached(priority: .utility) { LiveReading.sample(shown) }.value
                guard !Task.isCancelled else { return }
                self?.drawer.refresh(readings)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func openFromDrawer(_ entry: MenuEntry?, intent: MenuClickIntent, fromSearch: Bool = false, shortcutKey: String? = nil) {
        guard let display = panelDisplay, let primary = displays.first,
              fromSearch || shortcutKey != nil || drawer.isVisible else { return }
        let query = picker.search.query
        let region = display.quartzBar(primaryTop: primary.frame.maxY)
        foldTimer?.invalidate()
        hidePanel()
        if entry?.isOverflow == true {
            revealInline()
            pendingScan = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard let self, !Task.isCancelled else { return }
                _ = await self.overflow.reveal(in: region)
            }
            return
        }
        usingDrawer = true
        panelDisplay = display
        pendingScan = Task { [weak self] in
            guard let self else { return }
            var sent = false
            var selected: MenuEntry?
            // 展开动画或实时读数改变宽度时，重新取位置。事件只发送一次。
            for attempt in 0..<3 {
                guard !Task.isCancelled else { return }
                guard let result = await self.clickTargets(on: display, retry: attempt > 0,
                                                         all: fromSearch || shortcutKey != nil || entry?.alwaysHidden == true) else { continue }
                let match: MenuEntry?
                if let shortcutKey {
                    let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
                    let resolved = ItemLink.resolve(shortcutKey, in: result.entries, running: running)
                    if let resolved, resolved.key != shortcutKey, self.shortcuts.bindings[.item(shortcutKey)] != nil,
                       self.shortcuts.bindings[.item(resolved.key)] != nil { break }
                    match = resolved
                } else {
                    match = entry.flatMap { $0.drawerTarget(in: result.entries, section: $0.section) }
                }
                if (match == nil || match?.obscured == true),
                   result.entries.contains(where: { $0.isOverflow && !$0.overflowExpanded }) {
                    _ = await self.overflow.reveal(in: region)
                    continue
                }
                guard let target = match else { continue }
                selected = target
                if target.recovered, !intent.right, intent.flags.isEmpty {
                    let tracking = MenuTracking(pid: target.pid, region: region)
                    sent = await Task.detached(priority: .userInitiated) { target.activate() }.value
                    if sent { await tracking.waitForDismissal() }
                    break
                }
                guard !target.obscured else { continue }
                let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
                guard display.statusRegion(primaryTop: primary.frame.maxY).contains(point) else { continue }
                guard !result.entries.contains(where: { $0.id != target.id && !$0.obscured && $0.frame.contains(point) }) else { continue }
                sent = await MenuClick.perform(target, intent: intent, region: result.region)
                if sent || !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) { break }
            }
            guard !Task.isCancelled else { return }
            self.collapse()
            if sent, let selected { self.quick.record(selected) }
            if !sent {
                self.lastSnapshot = nil
                if let shortcutKey {
                    self.showPanel(on: display, query: ItemLink.title(shortcutKey))
                    self.pendingScan?.cancel()
                    self.picker.search.busy = false
                    self.picker.search.message = tr("未能确认「%@」的位置，请确认应用已运行。", ItemLink.title(shortcutKey))
                    self.scheduleFold()
                    return
                }
                if !intent.flags.isEmpty && !intent.matchesHeldKeys(CGEventSource.flagsState(.hidSystemState)) {
                    self.drawPanel(on: display, anchorX: self.anchorX(on: display), message: tr("修饰键已松开，本次点击已取消"))
                    self.usingDrawer = true
                    self.panelDisplay = display
                    self.folded = false
                    self.strip.drawerVisible = true
                    self.monitorPanel()
                    self.pendingScan = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }
                        self?.showDrawer(on: display)
                    }
                    return
                }
                if fromSearch { self.showPanel(on: display, query: query) }
                else { self.showDrawer(on: display) }
            }
        }
    }

    func togglePanel() {
        guard conflict == nil, let display = panelDisplay ?? targetDisplay else { return }
        if usingDrawer { showPanel(on: display); return }
        if panelDisplay != nil { collapse() } else { showPanel(on: display) }
    }

    func showPanel(on display: Display, guideOnly: Bool = false, query: String = "") {
        guard conflict == nil else { return }
        if editingLayout && !guideOnly { collapse() }
        access = MenuAccess.current()
        guard !guideOnly || access != .full else { return }
        if guideOnly { hidePanel() } else {
            revealInline()
            if access == .full { strip.setFolded(false, revealHidden: true) }
        }
        foldTimer?.invalidate()
        self.guideOnly = guideOnly
        panelDisplay = display
        picker.search.prepare(access: access, guideOnly: guideOnly, query: query)
        let cached = lastSnapshot.flatMap { $0.display == display && now - $0.time < 30 ? $0.entries : nil }
        if !picker.search.showingGuide, access == .full, let cached { picker.search.update(cached) }
        picker.present(on: display, anchorX: anchorX(on: display))
        monitorPanel()
        if !picker.search.showingGuide {
            if picker.search.busy { readPanel(afterExpansion: true) } else { scheduleFold() }
        }
    }

    private func monitorPanel() {
        if activeHover != nil {
            escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { self?.collapse() }
            }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panelDisplay != nil, !self.picker.search.awaitingGrant else { return }
            // MenuBarAgent 先发全局按下事件，再把松开事件交给状态项。入口点击只由后者处理。
            let point = NSEvent.mouseLocation
            if self.displays.contains(where: {
                $0.arrowRegion(anchor: self.strip.anchorFrame, displays: self.displays)?.containsPointer(point) == true
            }) { return }
            if !self.usingDrawer && !self.guideOnly && self.displays.contains(where: { $0.menuRegion.contains(NSEvent.mouseLocation) }) {
                self.revealInline()
            } else { self.dismissPanel() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] event in
            guard let self, event.window === self.settings else { return event }
            let generation = self.readGeneration
            // 等设置页按钮处理本次点击，避免先关闭再被同一个按钮重新打开。
            DispatchQueue.main.async { [weak self] in
                guard let self, self.readGeneration == generation, self.panelDisplay != nil else { return }
                self.dismissPanel()
            }
            return event
        }
    }

    private func hidePanel() {
        inlineReveal.cancel()
        previewTask?.cancel()
        checkingSpace?.cancel()
        inlineDisplay = nil
        overflow.restore()
        pendingScan?.cancel()
        pendingScan = nil
        readGeneration += 1
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        activeHover = nil
        pinned = false
        mouseMonitor = nil
        localMouseMonitor = nil
        panelDisplay = nil
        guideOnly = false
        picker.hide()
        usingDrawer = false
        strip.drawerVisible = false
        drawer.hide()
    }

    private func readPanel(afterExpansion: Bool = false) {
        guard let display = panelDisplay, let primary = displays.first else { return }
        let scope = access
        guard scope == MenuAccess.current() else { refreshAccess(); return }
        pendingScan?.cancel()
        readGeneration += 1
        let generation = readGeneration
        foldTimer?.invalidate()
        picker.search.busy = true
        picker.search.message = ""
        picker.search.choices = []
        pendingScan = Task { @MainActor [weak self] in
            if afterExpansion { try? await Task.sleep(for: .milliseconds(165)) }
            guard !Task.isCancelled, let self else { return }
            self.strip.syncOrder()
            let boundary = display.anchorX(self.strip.markerFrame, displays: self.displays)
            let hidden = display.anchorX(self.strip.hiddenFrame, displays: self.displays)
            let includesHidden = self.strip.showingAll
            let region = display.quartzBar(primaryTop: primary.frame.maxY)
            let prior = self.remembered
            let result = await Task.detached(priority: .userInitiated) {
                try? MenuReader.entries(in: region, dividerX: boundary, hiddenX: hidden, access: scope, remembered: prior)
            }.value
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            guard scope == MenuAccess.current() else { self.refreshAccess(); return }
            if let result {
                if scope == .full && includesHidden && !result.contains(where: \.isOverflow) { self.remembered = result }
                let items = self.organizer.layout.resolved(result)
                if scope == .full && includesHidden && !items.isEmpty {
                    self.lastSnapshot = (display, self.now, items)
                    self.drawerCache.update(items)
                }
                self.picker.search.update(includesHidden ? items : items.filter { !$0.alwaysHidden })
            } else {
                self.picker.search.busy = false
                self.picker.search.message = tr("系统拒绝读取菜单栏。请检查「%@」，然后重新打开 modaBar。", AccessPane.current.title)
            }
            self.scheduleFold()
        }
    }

    private func open(_ entry: MenuEntry) {
        guard let display = panelDisplay else { return }
        guard access == MenuAccess.current() else { refreshAccess(); return }
        if access == .full {
            openFromDrawer(entry, intent: MenuClickIntent(right: false), fromSearch: true)
            return
        }
        let previousQuery = picker.search.query
        if entry.alwaysHidden {
            hidePanel()
            returningHidden = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                while !Task.isCancelled && self?.menuIsOpen() == true { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { self?.revealInline() }
            }
        } else { revealInline() }
        let generation = readGeneration
        Task { @MainActor [weak self] in
            let success = await Task.detached(priority: .userInitiated) { entry.activate() }.value
            guard let self, !success, self.readGeneration == generation else { return }
            self.showPanel(on: display, query: previousQuery)
            guard self.access == .full else { return }
            self.pendingScan?.cancel()
            self.picker.search.busy = false
            self.picker.search.message = tr("这个图标已移动或暂时无法打开，请刷新后重试。")
            self.scheduleFold()
        }
    }

    private func scheduleFold() {
        foldTimer?.invalidate()
        guard !folded, !editingLayout, delay > 0, conflict == nil, activeHover == nil else { return }
        autoFold.reset(now: now, delay: delay)
        let timer = Timer(timeInterval: 0.45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkFold() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        foldTimer = timer
    }

    private func checkFold() {
        let cursor = NSEvent.mouseLocation
        let busy = contextMenuVisible || picker.search.showingGuide
            || NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
            || displays.contains { $0.menuRegion.containsPointer(cursor) }
            || (drawer.isVisible && drawer.frame.contains(cursor))
            || (picker.isVisible && (picker.frame.contains(cursor) || !picker.search.query.isEmpty))
        if autoFold.isDue(now: now, delay: delay, busy: busy) {
            if menuIsOpen() { autoFold.reset(now: now, delay: delay) } else { collapse() }
        }
    }

    private func menuIsOpen() -> Bool {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard let layer = window[kCGWindowLayer as String] as? Int else { return false }
            return layer == NSWindow.Level.popUpMenu.rawValue && window[kCGWindowOwnerPID as String] as? pid_t != getpid()
        }
    }

    private func stopHover() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        if let movementMonitor { NSEvent.removeMonitor(movementMonitor) }
        if let localMovement { NSEvent.removeMonitor(localMovement) }
        movementMonitor = nil
        localMovement = nil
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
        guard hoverTimer == nil, activeHover != nil || folded else { return }
        guard activeHover != nil || currentHoverTarget() != nil else {
            hoverTracker = HoverTracker()
            return
        }
        checkHover()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkHover()
                if self.activeHover == nil && (!self.folded || self.currentHoverTarget() == nil) {
                    self.hoverTracker = HoverTracker()
                    self.hoverTimer?.invalidate()
                    self.hoverTimer = nil
                }
            }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func clearIndicators() {
        for indicator in indicators.values { indicator.orderOut(nil) }
        indicators.removeAll()
    }

    private func canUseTop(_ region: CGRect, on display: Display) -> Bool {
        if display.hasCutout && region == display.notchRegion { return true }
        if let end = menuEnds[display.id], end + 4 > region.minX { return false }
        if let x = display.anchorX(strip.anchorFrame, displays: displays), x < region.maxX + 14 { return false }
        return true
    }

    private func updateIndicators() {
        guard hover, conflict == nil, folded || usingDrawer else { clearIndicators(); return }
        var previous = indicators
        for display in displays where !fullScreenDisplays.contains(display.id) {
            let options = hoverSettings(for: display)
            guard let region = options.topRegion(on: display, otherApp: notchApp != nil),
                  canUseTop(region, on: display) else { continue }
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
        guard hover, conflict == nil, let primary = displays.first else { return }
        let screens = displays
        let pid = access == .full ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let pause = pauseFullScreen
        environmentCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let (full, ends) = await Task.detached(priority: .utility) {
                let windows = pause ? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                    kCGNullWindowID) as? [[String: Any]] ?? [] : []
                var full = Set<String>()
                var ends: [String: CGFloat] = [:]
                for display in screens {
                    if display.coveredByFullScreen(windows, primaryTop: primary.frame.maxY) { full.insert(display.id) }
                    if let pid { ends[display.id] = MenuReader.menuEnd(pid: pid, region: display.quartzBar(primaryTop: primary.frame.maxY)) }
                }
                return (full, ends)
            }.value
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
        let target = display.hoverTarget(at: point, anchor: strip.anchorFrame, displays: displays,
                                         settings: hoverSettings(for: display), otherApp: notchApp != nil)
        if let target, target.zone == .top, !canUseTop(target.region, on: display) { return nil }
        return target
    }

    private func checkHover() {
        let busy = contextMenuVisible || NSEvent.pressedMouseButtons != 0 || NSEvent.modifierFlags.contains(.command)
        if let activeHover {
            let inside = busy || pinned || activeHover.contains(NSEvent.mouseLocation, drawer: drawer.frame)
            if hoverTracker.shouldClose(inside: inside, now: now, delay: leaveDelay) {
                if menuIsOpen() {
                    hoverTracker.suppress(nil)
                } else {
                    collapse()
                    // 移到另一块屏幕后，该屏的入口应从头计时。
                    hoverTracker = HoverTracker()
                }
            }
            return
        }
        guard folded, panelDisplay == nil, !organizer.busy else { return }
        let target = currentHoverTarget()
        if busy { hoverTracker.suppress(target); return }
        guard hoverTracker.shouldOpen(target, now: now, delay: hoverDelay), let target, !menuIsOpen() else { return }
        expand(hoverTarget: target)
    }

    func showSettings() {
        if usingDrawer { collapse() } else if panelDisplay != nil { revealInline() }
        refreshPermissions()
        if settings == nil {
            settings = SettingsWindow(controller: self)
            settings?.isMovableByWindowBackground = !editingLayout
            settings?.delegate = self
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            buildMainMenu()
        }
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
        window.addItem(withTitle: tr("关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = main
    }

    func windowWillClose(_ notification: Notification) {
        shortcuts.cancel()
        if panelDisplay != nil || editingLayout { collapse() }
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
        if usingDrawer { collapse() } else if panelDisplay != nil { revealInline() }
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ selector: Selector, key: String = "") {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        add(folded ? tr("展开收纳区") : tr("收起左侧图标"), folded ? "chevron.left" : "chevron.right", #selector(toggleFromMenu))
        add(tr("第二菜单栏"), "menubar.dock.rectangle", #selector(drawerFromMenu))
        add(tr("搜索菜单栏图标…"), "magnifyingglass", #selector(findFromMenu))
        add(editingLayout ? tr("完成整理并收起") : tr("整理图标…"), editingLayout ? "checkmark" : "slider.horizontal.3", #selector(editFromMenu))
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
    @objc func quit() { NSApp.terminate(nil) }
}
