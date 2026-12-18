import AppKit

@MainActor
final class MenuOrganizer: ObservableObject {
    let strip = StatusStrip()
    @Published private(set) var items: [MenuEntry] = []
    @Published private(set) var images: [UUID: NSImage] = [:]
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var canCapture = CGPreflightScreenCaptureAccess()
    @Published private(set) var layout: IconLayout
    private static let storageKey = "iconLayout.v1"
    private var work: Task<Void, Never>?
    private var generation = 0
    var didRestore: (([MenuEntry]) -> Void)?

    init() {
        let data = UserDefaults.standard.data(forKey: Self.storageKey) ?? Data()
        layout = (try? JSONDecoder().decode(IconLayout.self, from: data)) ?? IconLayout()
    }

    var configured: Bool { !layout.order.isEmpty }
    var newItems: MenuSection? {
        get { layout.newItems }
        set { layout.newItems = newValue; save() }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    func cancel() {
        work?.cancel()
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

    private func snapshot() async -> [MenuEntry]? {
        guard !Task.isCancelled, strip.showingAll, let geometry = geometry(), MenuAccess.current() == .full else { return nil }
        let entries = await Task.detached(priority: .userInitiated) { try? geometry.read() }.value
        guard !Task.isCancelled, let entries, !entries.isEmpty, MenuAccess.current() == .full else { return nil }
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
            if adopt { self.layout.adopt(entries) }
            else { self.layout.merge(entries, applyDefault: false) }
            self.save()
            await self.show(entries)
        }
    }

    private func show(_ entries: [MenuEntry]) async {
        guard !Task.isCancelled else { return }
        items = entries
        images = [:]
        canCapture = CGPreflightScreenCaptureAccess()
        if canCapture, let geometry = geometry() {
            let icons = await MenuArtwork.capture(entries, in: geometry.region)
            guard !Task.isCancelled else { return }
            images = icons
        }
    }

    func requestArtwork() {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            if !CGPreflightScreenCaptureAccess(),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
        refresh()
    }

    func move(_ move: LayoutMove) {
        guard !busy, move.key != move.before, items.contains(where: { $0.canMove && $0.key == move.key }) else { return }
        start { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(160))
            guard let entries = await self.apply(move), !Task.isCancelled else {
                if !Task.isCancelled { self.message = "无法确认位置，请刷新后重试。" }
                return
            }
            if move.matches(entries) {
                self.layout.remember(move)
                self.layout.arranged.insert(move.key)
                self.save()
            } else {
                self.message = "系统未按目标位置排列。已重新读取，可按住 ⌘ 在菜单栏中拖动。"
            }
            await self.show(entries)
        }
    }

    private func apply(_ move: LayoutMove) async -> [MenuEntry]? {
        guard var result = await snapshot() else { return nil }
        for _ in 0..<2 {
            if move.matches(result) { break }
            guard let geometry = geometry(), await MenuDrag.perform(move, entries: result, geometry: geometry) else { break }
            try? await Task.sleep(for: .milliseconds(540))
            guard let updated = await snapshot() else { return nil }
            result = updated
        }
        return result
    }

    // 仅恢复用户明确移动的项目，以及已开启默认归类的新项目。
    func restore(owners: Set<pid_t>?, editing: Bool = false, finished: @escaping @MainActor () -> Void) {
        guard configured, !busy, MenuAccess.current() == .full else { finished(); return }
        strip.setFolded(false, revealHidden: true)
        strip.prepareHidden()
        start { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { finished() } }
            try? await Task.sleep(for: .milliseconds(900))
            guard var entries = await self.snapshot() else { return }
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
            self.didRestore?(entries)
            if editing { await self.show(entries) }
        }
    }
}
