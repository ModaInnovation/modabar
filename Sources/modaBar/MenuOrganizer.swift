import AppKit
import ModaPermissions

@MainActor
final class MenuOrganizer: ObservableObject {
    let strip = StatusStrip()
    @Published private(set) var items: [MenuEntry] = []
    @Published private(set) var images: [UUID: MenuArtwork] = [:]
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var canCapture = ScreenCaptureAccess.preflight()
    @Published var iconStyle: MenuIconStyle {
        didSet {
            guard iconStyle != oldValue else { return }
            UserDefaults.standard.set(iconStyle.rawValue, forKey: "menuIconStyle")
            artworkChanged()
        }
    }
    var usesOriginals: Bool { iconStyle.usesOriginals(canCapture: canCapture) }
    var didChangeArtwork: (() -> Void)?
    @Published private(set) var layout: IconLayout
    private static let storageKey = "iconLayout.v1"
    private static let previousKey = "previousLayout.v1"
    private static let originalKey = "originalLayout.v1"
    @Published private(set) var previous: IconLayout?
    @Published private(set) var original: IconLayout?
    @Published private(set) var checkpoint: IconLayout?
    private static let checkpointKey = "confirmedLayout.v1"
    var didAddItems: (([MenuEntry], [UUID: MenuArtwork]) -> Void)?
    private let overflow = SystemOverflow()
    private var work: Task<Void, Never>?
    private var generation = 0
    private var restoreGeneration = 0
    private var knownEntries: [MenuEntry] = []
    private var expandedSnapshotReady = false
    private var lastCollapsedSignature: String?
    var didRestore: (([MenuEntry], [UUID: MenuArtwork]) -> Void)?

    init() {
        let preference = UserDefaults.standard.string(forKey: "menuIconStyle")
        iconStyle = preference.flatMap(MenuIconStyle.init(rawValue:))
            ?? (ScreenCaptureAccess.preflight() ? .menuBar : .application)
        func load(_ key: String) -> IconLayout? {
            guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(IconLayout.self, from: data)
        }
        let last = load(Self.previousKey)
        let first = load(Self.originalKey)
        previous = last
        original = first
        checkpoint = load(Self.checkpointKey)
        layout = load(Self.storageKey) ?? last ?? first ?? IconLayout()
    }

    var configured: Bool { !layout.order.isEmpty }
    var newItems: MenuSection? {
        get { layout.newItems }
        set { layout.newItems = newValue; save() }
    }

    private func save(before: IconLayout? = nil) {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        if let before, before != layout, let backup = try? JSONEncoder().encode(before) {
            previous = before
            UserDefaults.standard.set(backup, forKey: Self.previousKey)
        }
        if original == nil, configured {
            original = layout
            UserDefaults.standard.set(data, forKey: Self.originalKey)
        }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    func cancel() {
        restoreGeneration += 1
        lastCollapsedSignature = nil
        work?.cancel()
        overflow.restore()
        generation += 1
        work = nil
        busy = false
        message = ""
        items = []
        images = [:]
    }

    private func geometry() -> MenuGeometry? {
        strip.syncOrder()
        let displays = Display.current()
        guard let top = displays.first?.frame.maxY, let frame = strip.anchorFrame,
              let source = displays.first(where: { $0.menuRegion.intersects(frame) }) else { return nil }
        return MenuGeometry(display: source, primaryTop: top, strip: strip)
    }

    private func snapshot(expanded: Bool = true, owners: Set<pid_t> = []) async -> [MenuEntry]? {
        guard !Task.isCancelled, MenuAccess.current() == .full,
              expanded ? strip.showingAll : !strip.showingAll else { return nil }
        let screens = Display.current()
        guard let primary = screens.first else { return nil }
        let source = strip.anchorFrame.flatMap { rect in screens.first { $0.menuRegion.intersects(rect) } } ?? primary
        let region = source.quartzBar(primaryTop: primary.frame.maxY)
        let geometry = expanded ? geometry() : nil
        let divider = expanded ? nil : source.anchorX(strip.anchorFrame, displays: screens)
        let hidden = expanded ? nil : source.anchorX(strip.hiddenFrame, displays: screens)
        let remembered = expanded ? [] : knownEntries
        let entries = await Task.detached(priority: .userInitiated) { () -> [MenuEntry]? in
            if let geometry { return try? geometry.read() }
            if expanded, MenuReader.overflow(in: region) == nil { return nil }
            return try? MenuReader.entries(in: region, dividerX: divider, hiddenX: hidden,
                                           access: .full, remembered: remembered, probeOwners: owners)
        }.value
        guard !Task.isCancelled, let entries, !entries.isEmpty, MenuAccess.current() == .full else { return nil }
        if expanded {
            expandedSnapshotReady = true
        }
        return entries
    }

    private func start(_ action: @escaping @MainActor () async -> Void) {
        work?.cancel()
        generation += 1
        let revision = generation
        busy = true
        message = ""
        work = Task { [weak self] in
            await action()
            guard let self, self.generation == revision else { return }
            self.busy = false
            self.work = nil
        }
    }

    func refresh(adopt: Bool = false) {
        guard !busy else { return }
        start { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(850))
            guard let entries = await self.snapshot() else {
                if !Task.isCancelled { self.message = "暂时无法读取图标，请展开系统菜单栏后刷新。" }
                return
            }
            let before = self.layout
            if adopt && !entries.contains(where: \.isOverflow) {
                self.layout.adopt(entries)
                let keys = Set(entries.filter(\.canMove).map(\.key))
                for key in keys where self.layout.placement(of: key, available: keys) != before.placement(of: key, available: keys) {
                    self.layout.arranged.insert(key)
                }
            } else { self.layout.merge(entries, applyDefault: false) }
            self.save(before: adopt ? before : nil)
            if adopt || self.checkpoint == nil { self.confirm(entries) }
            await self.show(entries)
        }
    }

    private func show(_ entries: [MenuEntry]) async {
        guard !Task.isCancelled else { return }
        items = layout.resolved(entries)
        images = [:]
        canCapture = ScreenCaptureAccess.preflight()
        if usesOriginals, let geometry = geometry() {
            let icons = await MenuArtwork.capture(entries, in: geometry.region)
            guard !Task.isCancelled, usesOriginals else { return }
            images = icons
        }
    }

    private func confirm(_ entries: [MenuEntry]) {
        guard !entries.isEmpty, !entries.contains(where: { $0.obscured || $0.isOverflow }) else { return }
        var snapshot = layout
        snapshot.adopt(entries)
        snapshot.arranged.formUnion(entries.filter(\.canMove).map(\.key))
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        checkpoint = snapshot
        UserDefaults.standard.set(data, forKey: Self.checkpointKey)
    }

    private func artworkChanged() {
        images = [:]
        didChangeArtwork?()
        if usesOriginals, !items.isEmpty, !busy { refresh() }
    }

    func refreshCaptureAccess() {
        let granted = ScreenCaptureAccess.preflight()
        guard granted != canCapture else { return }
        canCapture = granted
        artworkChanged()
    }

    func requestArtwork() {
        _ = ScreenCaptureAccess.requestOrOpenSettings()
        refreshCaptureAccess()
    }

    func move(_ move: LayoutMove) {
        guard !busy, move.key != move.before, items.contains(where: { $0.canMove && $0.key == move.key }) else { return }
        start { [weak self] in
            guard let self else { return }
            let before = self.layout
            try? await Task.sleep(for: .milliseconds(160))
            guard let entries = await self.apply(move), !Task.isCancelled else {
                if !Task.isCancelled { self.message = "无法确认位置，请刷新后重试。" }
                return
            }
            if move.matches(entries) {
                self.layout.remember(move)
                self.layout.arranged.insert(move.key)
                self.save(before: before)
                self.confirm(entries)
            } else {
                self.message = "系统未按目标位置排列。已重新读取，可按住 ⌘ 在菜单栏中拖动。"
            }
            await self.show(entries)
        }
    }

    /// Moves a single icon from the floating bar's Option+Right-click quick menu:
    /// unfolds, reads live entries, performs the move, refreshes snapshot, and restores folded state.
    func moveFromFloatingBar(
        key: String,
        to section: MenuSection,
        finished: @escaping @MainActor (Bool, String?) -> Void
    ) {
        guard !busy, MenuAccess.current() == .full else {
            finished(false, tr("当前正在整理或未授权，请稍后重试。"))
            return
        }
        start { [weak self] in
            guard let self else { return }
            let wasFolded = self.strip.folded
            self.strip.setFolded(false, revealHidden: true)
            self.strip.prepareHidden()
            defer {
                if !Task.isCancelled && wasFolded {
                    self.strip.setFolded(true)
                }
            }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let live = await self.snapshot() else {
                if !Task.isCancelled {
                    finished(false, tr("无法读取菜单栏，请展开系统菜单栏后重试。"))
                }
                return
            }
            guard let current = live.first(where: { $0.key == key && $0.canMove }) else {
                finished(false, tr("这个图标位置固定或已移动，无法调整分区。"))
                return
            }
            if current.section == section {
                await self.cacheDrawer(live, editing: false)
                finished(true, nil)
                return
            }
            let move = LayoutMove(key: key, section: section, before: nil)
            let before = self.layout
            guard let updated = await self.apply(move), !Task.isCancelled else {
                if !Task.isCancelled {
                    finished(false, tr("无法确认位置，请刷新后重试。"))
                }
                return
            }
            if move.matches(updated) {
                self.layout.remember(move)
                self.layout.arranged.insert(key)
                self.save(before: before)
                self.confirm(updated)
                await self.cacheDrawer(updated, editing: false)
                finished(true, nil)
            } else {
                await self.cacheDrawer(updated, editing: false)
                finished(false, tr("系统未按目标位置排列。已重新读取，可按住 ⌘ 在菜单栏中拖动。"))
            }
        }
    }

    private func apply(_ move: LayoutMove) async -> [MenuEntry]? {
        guard var result = await snapshot() else { return nil }
        defer { if !Task.isCancelled { overflow.restore() } }
        if result.contains(where: { $0.isOverflow && !$0.overflowExpanded }),
           let control = result.first(where: \.isOverflow), let primary = Display.current().first,
           let display = Display.current().first(where: { $0.quartzBar(primaryTop: primary.frame.maxY).intersects(control.frame) }) {
            guard await overflow.reveal(in: display.quartzBar(primaryTop: primary.frame.maxY)),
                  let expanded = await snapshot() else { return nil }
            result = expanded
        }
        for _ in 0..<2 {
            if move.matches(result) { break }
            guard let geometry = geometry(),
                  !result.contains(where: { $0.obscured && ($0.key == move.key || $0.key == move.before) }),
                  await MenuDrag.perform(move, entries: result, geometry: geometry) else { break }
            try? await Task.sleep(for: .milliseconds(540))
            guard let updated = await snapshot() else { return nil }
            result = updated
        }
        return result
    }

    func recover(_ saved: IconLayout) {
        guard !busy, !items.isEmpty else { return }
        start { [weak self] in
            guard let self, var entries = await self.snapshot() else { return }
            let before = self.layout
            var target = saved
            target.migrateModules(entries)
            let affected = before.arranged.union(target.arranged)
            let ordered = MenuSection.allCases.flatMap { target.keys(in: $0).reversed() }
            for key in ordered where affected.contains(key) {
                guard !Task.isCancelled else { return }
                let available = Set(entries.filter(\.canMove).map(\.key))
                guard available.contains(key), let move = target.placement(of: key, available: available) else { continue }
                if !move.matches(entries), let actual = await self.apply(move) { entries = actual }
                guard move.matches(entries) else {
                    self.message = "部分项目暂时无法归位，请展开菜单栏后重试。"
                    await self.show(entries)
                    return
                }
                // 每一步回读后即落盘，切屏中断时仍保留已确认的移动。
                if !Task.isCancelled && !move.matches(self.items) {
                    self.layout.remember(move)
                    self.layout.arranged.insert(key)
                    self.save()
                }
            }
            guard !Task.isCancelled else { return }
            target.merge(entries, applyDefault: false)
            target.newItems = before.newItems
            self.layout = target
            self.save(before: before)
            self.confirm(entries)
            await self.show(entries)
        }
    }

    // 仅恢复用户明确移动的项目，以及已开启默认归类的新项目。
    func restore(owners: Set<pid_t>?, editing: Bool = false, finished: @escaping @MainActor () -> Void) {
        guard !busy, MenuAccess.current() == .full else { finished(); return }
        restoreGeneration += 1
        let restoreRevision = restoreGeneration
        start { [weak self] in
            guard let self else { return }
            let silently = self.strip.folded && !editing
            defer {
                if !Task.isCancelled, self.restoreGeneration == restoreRevision {
                    if silently { self.strip.setFolded(true) }
                    finished()
                }
            }
            guard !Task.isCancelled, self.restoreGeneration == restoreRevision,
                  !silently || self.strip.folded else { return }
            if silently {
                // 折叠时先用 AX 和上次身份缓存核对，只有确有变化才需要让系统提供可拖动的完整坐标。
                self.strip.prepareHidden()
                let probeOwners = self.probeOwners(owners: owners)
                if let entries = await self.snapshot(expanded: false, owners: probeOwners) {
                    let signature = self.collapsedSignature(entries, probeOwners: probeOwners)
                    let stable = self.expandedSnapshotReady && self.lastCollapsedSignature == signature
                    self.lastCollapsedSignature = signature
                    let runningBundles = self.runningBundles(probeOwners: probeOwners)
                    if !self.needsRestore(entries, owners: owners, runningBundles: runningBundles, stable: stable),
                       !self.needsCollapsedCapture(entries, owners: owners) {
                        await self.recordCollapsed(entries)
                        return
                    }
                }
            }
            self.strip.setFolded(false, revealHidden: true)
            self.strip.prepareHidden()
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, self.restoreGeneration == restoreRevision,
                  var entries = await self.snapshot() else { return }
            if entries.contains(where: \.isOverflow) || (!self.configured && owners == nil) {
                await self.cacheDrawer(entries, editing: editing)
                if editing { await self.show(entries) }
                return
            }
            self.layout.migrateModules(entries)
            if self.checkpoint == nil { self.confirm(entries) }
            let fresh = Set(entries.filter { item in
                owners?.contains(item.pid) == true && !item.isSystem && item.canLink && self.layout.section(of: item.key) == nil
            }.map(\.key))
            var desired = self.layout
            desired.merge(entries, applyDefault: true)
            let candidates = entries.filter { $0.canMove && (owners?.contains($0.pid) ?? true) }
            let keys = Set(candidates.map(\.key))
            // 每组从右到左落位，右侧目标已就位时才调整它的前一项。
            let ordered = MenuSection.allCases.flatMap { desired.keys(in: $0).reversed() }
            for key in ordered where keys.contains(key) && !Task.isCancelled {
                let added = self.layout.section(of: key) == nil
                guard added || desired.arranged.contains(key),
                      let current = entries.first(where: { $0.key == key && $0.canMove }),
                      let move = desired.placement(of: key, available: Set(entries.filter(\.canMove).map(\.key))) else { continue }
                let classify = added && self.newItems != nil && !current.isSystem
                if !added || (classify && current.section != move.section) {
                    if !move.matches(entries), let updated = await self.apply(move) { entries = updated }
                }
                if added, let actual = entries.first(where: { $0.key == key && $0.canMove }) {
                    let next = entries.first { $0.section == actual.section && $0.canMove && $0.frame.minX > actual.frame.minX }
                    self.layout.remember(LayoutMove(key: key, section: actual.section, before: next?.key))
                    if classify && actual.section == move.section { self.layout.arranged.insert(key) }
                }
            }
            guard !Task.isCancelled else { return }
            self.save()
            let images = await self.cacheDrawer(entries, editing: editing)
            guard !Task.isCancelled, MenuAccess.current() == .full else { return }
            if !editing && !fresh.isEmpty {
                let added = entries.filter { fresh.contains($0.key) && $0.section == .drawer }
                let ids = Set(added.map(\.id))
                self.didAddItems?(added, images.filter { ids.contains($0.key) })
            }
            if editing { await self.show(entries) }
        }
    }

    private func probeOwners(owners: Set<pid_t>?) -> Set<pid_t> {
        let bundles = Set(layout.order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard !app.isTerminated, let bundle = app.bundleIdentifier,
                  bundles.contains(bundle) || owners?.contains(pid) == true else { return nil }
            return app.processIdentifier
        })
    }

    private func needsRestore(_ entries: [MenuEntry], owners: Set<pid_t>?, runningBundles: Set<String>, stable: Bool) -> Bool {
        RestoreDecision.needsRestore(entries, knownEntries: knownEntries, layout: layout, owners: owners,
                                     runningBundles: runningBundles, stableCollapsed: stable)
    }

    private func collapsedSignature(_ entries: [MenuEntry], probeOwners: Set<pid_t>) -> String {
        let displays = Display.current().map {
            "\($0.id):\(Int($0.frame.minX.rounded())):\(Int($0.frame.minY.rounded())):\(Int($0.frame.width.rounded())):\(Int($0.frame.height.rounded()))"
        }.joined(separator: ",")
        let savedBundles = Set(layout.order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
        let processes = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard let bundle = app.bundleIdentifier,
                  savedBundles.contains(bundle) || probeOwners.contains(app.processIdentifier) else { return nil }
            return "\(bundle):\(app.processIdentifier)"
        }.sorted().joined(separator: ",")
        let savedLayout = MenuSection.allCases.map { section in
            "\(section.rawValue):\(layout.keys(in: section).joined(separator: ","))"
        }.joined(separator: ";") + ":new=\(layout.newItems?.rawValue ?? "none")"
        let items = entries.map {
            "\($0.pid):\($0.key):\($0.section.rawValue):\($0.alwaysHidden):\($0.obscured):\(Int($0.frame.minX.rounded()))"
        }.joined(separator: ",")
        return "\(displays)|\(processes)|\(savedLayout)|\(items)"
    }

    private func runningBundles(probeOwners: Set<pid_t>) -> Set<String> {
        let savedBundles = Set(layout.order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
        return Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bundle = app.bundleIdentifier,
                  savedBundles.contains(bundle) || probeOwners.contains(app.processIdentifier) else { return nil }
            return bundle
        })
    }

    private func needsCollapsedCapture(_ entries: [MenuEntry], owners: Set<pid_t>?) -> Bool {
        guard usesOriginals else { return false }
        return entries.contains { item in
            owners?.contains(item.pid) == true && !item.isSystem && item.canLink && layout.section(of: item.key) == nil
        }
    }

    private func recordCollapsed(_ entries: [MenuEntry]) async {
        let before = layout
        layout.migrateModules(entries)
        if checkpoint == nil { confirm(entries) }
        let newKeys = Set(entries.filter { $0.canMove && layout.section(of: $0.key) == nil }.map(\.key))
        var desired = layout
        desired.merge(entries, applyDefault: true)
        let available = Set(entries.filter(\.canMove).map(\.key))
        for key in newKeys {
            guard let current = entries.first(where: { $0.key == key && $0.canMove }),
                  let move = desired.placement(of: key, available: available) else { continue }
            let classify = newItems != nil && !current.isSystem
            guard !classify || current.section == move.section else { continue }
            let next = entries.first { $0.section == current.section && $0.canMove && $0.frame.minX > current.frame.minX }
            layout.remember(LayoutMove(key: key, section: current.section, before: next?.key))
            if classify { layout.arranged.insert(key) }
        }
        if layout != before { save(before: before) }
        _ = await cacheDrawer(entries, editing: false)
    }

    @discardableResult
    private func cacheDrawer(_ entries: [MenuEntry], editing: Bool) async -> [UUID: MenuArtwork] {
        var images: [UUID: MenuArtwork] = [:]
        if !editing, usesOriginals, let geometry = geometry() {
            images = await MenuArtwork.capture(entries.filter { !$0.alwaysHidden }, in: geometry.region)
        }
        guard !Task.isCancelled, MenuAccess.current() == .full else { return [:] }
        knownEntries = entries
        didRestore?(entries, images)
        return images
    }
}
