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
    @Published var foldAtLaunch = UserDefaults.standard.object(forKey: "foldAtLaunch") as? Bool ?? true {
        didSet { UserDefaults.standard.set(foldAtLaunch, forKey: "foldAtLaunch") }
    }
    @Published private var modes = UserDefaults.standard.dictionary(forKey: "modes") as? [String: String] ?? [:]
    let shortcuts = Shortcuts()
    let organizer = MenuOrganizer()
    private var strip: StatusStrip { organizer.strip }
    private var knownProcesses = Set<pid_t>()
    private var pendingProcesses = Set<pid_t>()
    private var processCheck: Task<Void, Never>?
    private var returningHidden: Task<Void, Never>?
    private let picker = PickerPanel()
    private var settings: NSWindow?
    private var hoverTimer: Timer?
    private var hoverStart: TimeInterval?
    private var hoverConsumed = false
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
            if action == .find { self.togglePanel() } else { self.toggle() }
        }
        picker.search.dismiss = { [weak self] in self?.dismissPanel() }
        picker.search.inline = { [weak self] in self?.revealInline() }
        picker.search.activate = { [weak self] entry in self?.open(entry) }
        picker.search.reload = { [weak self] in self?.readPanel() }
        picker.search.permission = { [weak self] in self?.requestAccess() }
        picker.search.refreshAccess = { [weak self] in self?.refreshAccess() }
        let workspace = NSWorkspace.shared.notificationCenter
        knownProcesses = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        // 仅驻留菜单栏的应用可能没有普通应用的启动和退出通知。
        runningApps = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.applicationsChanged() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            workspace.addObserver(self, selector: #selector(screenChanged), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPermissions),
            name: NSApplication.didBecomeActiveNotification, object: nil)
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard event.modifierFlags.contains(.command) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard let self else { return }
                self.strip.syncOrder()
                if self.editingLayout && self.access == .full { self.organizer.refresh(adopt: true) }
            }
        }
        conflict = otherManager()
        if conflict == nil { startStrip() }
        if login != .enabled || conflict != nil {
            showSettings()
        }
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

    func checkConflict() {
        let current = otherManager()
        guard current != conflict else { return }
        conflict = current
        if current == nil { startStrip() } else { stopStrip() }
    }

    private func applicationsChanged() {
        checkConflict()
        let live = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        let added = live.subtracting(knownProcesses)
        knownProcesses = live
        guard conflict == nil, organizer.configured, access == .full else { return }
        if editingLayout && organizer.items.contains(where: { !live.contains($0.pid) }) {
            organizer.refresh()
        }
        guard !added.isEmpty else { return }
        pendingProcesses.formUnion(added)
        processCheck?.cancel()
        processCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.conflict == nil, MenuAccess.current() == .full else { return }
            while self.organizer.busy || self.panelDisplay != nil || self.contextMenuVisible || self.menuIsOpen() {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
            }
            let candidates = self.pendingProcesses.intersection(self.knownProcesses)
            let owners = await Task.detached(priority: .utility) {
                Set(candidates.filter { MenuReader.hasMenu(in: $0) })
            }.value
            guard !Task.isCancelled, MenuAccess.current() == .full else { return }
            self.pendingProcesses.subtract(candidates)
            guard !owners.isEmpty, !self.organizer.busy else { return }
            guard self.panelDisplay == nil, !self.menuIsOpen() else { return }
            let wasFolded = self.folded
            self.organizer.restore(owners: owners, editing: self.editingLayout) { [weak self] in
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
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            self.strip.syncOrder()
            self.organizer.restore(owners: nil) { [weak self] in
                guard let self else { return }
                if self.foldAtLaunch { self.collapse() } else { self.revealInline() }
            }
        }
    }

    private func stopStrip() {
        processCheck?.cancel()
        returningHidden?.cancel()
        pendingProcesses.removeAll()
        organizer.cancel()
        launching?.cancel()
        hidePanel()
        shortcuts.stop()
        strip.remove()
        hoverTimer?.invalidate()
        foldTimer?.invalidate()
        folded = false
        editingLayout = false
    }

    @objc private func screenChanged() {
        let updated = Display.current()
        guard !updated.isEmpty else { return }
        let wasFolded = folded
        let keepGuide = picker.search.awaitingGrant && updated.contains { $0 == panelDisplay }
        if panelDisplay != nil && !keepGuide { hidePanel() }
        displays = updated
        settingsScreen = settings?.screen?.frame
        guard conflict == nil else { return }
        strip.prepare(displays: updated)
        if organizer.busy { organizer.cancel() }
        strip.setFolded(wasFolded, revealHidden: editingLayout)
        if editingLayout && access == .full { organizer.refresh() }
        scheduleFold()
    }

    @objc func refreshPermissions() {
        login = SMAppService.mainApp.status
        checkConflict()
        refreshAccess()
        if editingLayout && access == .full && organizer.canCapture != CGPreflightScreenCaptureAccess() {
            organizer.refresh()
        }
    }

    func refreshAccess() {
        let updated = MenuAccess.current()
        guard updated != access else { return }
        access = updated
        if editingLayout || organizer.busy {
            organizer.cancel()
            strip.setFolded(folded, revealHidden: editingLayout)
            if editingLayout && access == .full { organizer.refresh() }
        }
        guard let display = panelDisplay else { return }
        if guideOnly && updated == .full {
            dismissPanel()
        } else if picker.search.showingGuide && (guideOnly || updated == .basic) {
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
        } catch { loginError = "请将 modaBar 放入「应用程序」后重试。\(error.localizedDescription)" }
        login = SMAppService.mainApp.status
        if login == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func mode(for display: Display) -> RevealMode {
        RevealMode(rawValue: modes[display.id] ?? "") ?? .automatic
    }

    func setMode(_ mode: RevealMode, for display: Display) {
        modes[display.id] = mode.rawValue
        UserDefaults.standard.set(modes, forKey: "modes")
    }

    private var targetDisplay: Display? {
        let point = NSEvent.mouseLocation
        return displays.first { $0.frame.contains(point) } ?? displays.first
    }

    private func anchorX(on display: Display) -> CGFloat? {
        if let rect = strip.anchorFrame, rect.intersects(display.menuRegion) { return rect.midX }
        let cursor = NSEvent.mouseLocation
        return display.menuRegion.contains(cursor) ? cursor.x : nil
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

    func toggle() {
        guard conflict == nil else { showSettings(); return }
        if folded { expand() } else { collapse() }
    }

    private func expand() {
        guard let display = targetDisplay else { return }
        refreshAccess()
        if display.resolve(mode(for: display), access: access) == .panel {
            showPanel(on: display, includeHidden: false)
        } else {
            revealInline()
        }
    }

    func revealInline() {
        guard conflict == nil else { return }
        launching?.cancel()
        returningHidden?.cancel()
        if !editingLayout { organizer.cancel() }
        hidePanel()
        strip.setFolded(false, revealHidden: editingLayout)
        folded = false
        scheduleFold()
    }

    func collapse() {
        guard conflict == nil else { return }
        launching?.cancel()
        returningHidden?.cancel()
        organizer.cancel()
        editingLayout = false
        hidePanel()
        foldTimer?.invalidate()
        strip.setFolded(true)
        folded = true
        hoverConsumed = true
    }

    func editLayout() {
        if editingLayout { collapse(); return }
        guard conflict == nil else { return }
        page = .general
        refreshAccess()
        organizer.cancel()
        editingLayout = true
        revealInline()
        strip.prepareHidden()
        if access == .full { organizer.refresh() }
    }

    func togglePanel() {
        guard conflict == nil, let display = targetDisplay else { return }
        if panelDisplay != nil { collapse() } else { showPanel(on: display) }
    }

    func showPanel(on display: Display, guideOnly: Bool = false, query: String = "", includeHidden: Bool = true) {
        guard conflict == nil else { return }
        if editingLayout && !guideOnly { collapse() }
        access = MenuAccess.current()
        guard !guideOnly || access != .full else { return }
        if guideOnly { hidePanel() } else {
            revealInline()
            if includeHidden && access == .full { strip.setFolded(false, revealHidden: true) }
        }
        foldTimer?.invalidate()
        self.guideOnly = guideOnly
        panelDisplay = display
        picker.search.prepare(access: access, guideOnly: guideOnly, query: query)
        picker.present(on: display, anchorX: anchorX(on: display))
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panelDisplay != nil, !self.picker.search.awaitingGrant else { return }
            if !self.guideOnly && self.displays.contains(where: { $0.menuRegion.contains(NSEvent.mouseLocation) }) {
                self.revealInline()
            } else { self.dismissPanel() }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window !== self.picker, event.window === self.settings { self.dismissPanel() }
            return event
        }
        if !picker.search.showingGuide { readPanel(afterExpansion: true) }
    }

    private func hidePanel() {
        pendingScan?.cancel()
        pendingScan = nil
        readGeneration += 1
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        mouseMonitor = nil
        localMouseMonitor = nil
        panelDisplay = nil
        guideOnly = false
        picker.hide()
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
            if afterExpansion { try? await Task.sleep(for: .milliseconds(650)) }
            guard !Task.isCancelled, let self else { return }
            self.strip.syncOrder()
            let boundary = self.strip.markerFrame.flatMap { $0.intersects(display.menuRegion) ? $0.midX : nil }
            let hidden = self.strip.hiddenFrame.flatMap { $0.intersects(display.menuRegion) ? $0.midX : nil }
            let includesHidden = self.strip.showingAll
            let region = display.quartzBar(primaryTop: primary.frame.maxY)
            let result = await Task.detached(priority: .userInitiated) {
                try? MenuReader.entries(in: region, dividerX: boundary, hiddenX: hidden, access: scope)
            }.value
            guard !Task.isCancelled, self.readGeneration == generation else { return }
            guard scope == MenuAccess.current() else { self.refreshAccess(); return }
            if let result {
                self.picker.search.update(includesHidden ? result : result.filter { !$0.alwaysHidden })
            } else {
                self.picker.search.busy = false
                self.picker.search.message = "系统拒绝读取菜单栏。请检查「\(AccessPane.current.rawValue)」，然后重新打开 modaBar。"
            }
            self.scheduleFold()
        }
    }

    private func open(_ entry: MenuEntry) {
        guard let display = panelDisplay else { return }
        guard access == MenuAccess.current() else { refreshAccess(); return }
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
            self.picker.search.message = "这个图标已移动或暂时无法打开，请刷新后重试。"
            self.scheduleFold()
        }
    }

    private func scheduleFold() {
        foldTimer?.invalidate()
        guard !folded, !editingLayout, delay > 0, conflict == nil else { return }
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
            || displays.contains { $0.menuRegion.contains(cursor) }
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

    private func monitorHover() {
        hoverTimer?.invalidate()
        hoverStart = nil
        hoverConsumed = false
        guard hover, conflict == nil else { return }
        let timer = Timer(timeInterval: 0.13, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHover() }
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func checkHover() {
        guard let display = targetDisplay else { return }
        let point = NSEvent.mouseLocation
        guard display.isHoverTarget(point, anchor: strip.anchorFrame, displays: displays) else {
            hoverStart = nil
            hoverConsumed = false
            return
        }
        guard folded, !hoverConsumed, !contextMenuVisible, NSEvent.pressedMouseButtons == 0,
              !NSEvent.modifierFlags.contains(.command) else { hoverStart = nil; return }
        if let hoverStart {
            if now - hoverStart >= 0.5 { hoverConsumed = true; expand() }
        } else { hoverStart = now }
    }

    func showSettings() {
        if panelDisplay != nil { revealInline() }
        refreshPermissions()
        if settings == nil {
            settings = SettingsWindow(controller: self)
            settings?.isMovableByWindowBackground = !editingLayout
            settings?.delegate = self
        }
        settings?.makeKeyAndOrderFront(nil)
        settingsScreen = settings?.screen?.frame
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        shortcuts.cancel()
        if guideOnly { dismissPanel() }
        if editingLayout { collapse() }
    }

    func windowDidResignKey(_ notification: Notification) { shortcuts.cancel() }

    func windowDidChangeScreen(_ notification: Notification) {
        settingsScreen = settings?.screen?.frame
    }

    private func showContextMenu() {
        if panelDisplay != nil { revealInline() }
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ selector: Selector, key: String = "") {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        add(folded ? "展开收纳区" : "收起左侧图标", folded ? "chevron.left" : "chevron.right", #selector(toggleFromMenu))
        add("搜索菜单栏图标…", "magnifyingglass", #selector(findFromMenu))
        add(editingLayout ? "完成整理并收起" : "整理图标…", editingLayout ? "checkmark" : "slider.horizontal.3", #selector(editFromMenu))
        menu.addItem(.separator())
        add("modaBar 设置…", "gearshape", #selector(settingsFromMenu), key: ",")
        let update = UpdateCenter.shared.availableVersion.map { "更新至 \($0)…" } ?? "检测更新…"
        add(update, "arrow.triangle.2.circlepath", #selector(checkUpdates))
        menu.addItem(.separator())
        add("退出 modaBar", "power", #selector(quit), key: "q")
        contextMenuVisible = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        contextMenuVisible = false
    }

    @objc private func toggleFromMenu() { toggle() }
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
