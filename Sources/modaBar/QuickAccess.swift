import AppKit

enum ItemLink {
    static func channelChanges(entries: [MenuEntry], running: Set<String>) -> [String: String] {
        var changes: [String: String] = [:]
        for item in entries where item.stat != nil && item.canLink {
            guard let old = StatModule.alternateKey(item.key),
                  let original = old.split(separator: "/").first, !running.contains(String(original)),
                  !entries.contains(where: { $0.key == old }) else { continue }
            changes[old] = item.key
        }
        return changes
    }

    static func title(_ key: String) -> String {
        let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = parts.first else { return key }
        let bundle = String(first)
        let identifier = parts.count == 2 ? String(parts[1]) : ""
        if StatModule.channels.contains(bundle), let module = StatModule(rawValue: identifier) {
            return "iStat Menus · " + module.label
        }
        if let title = MenuReader.systemSymbol(bundle: bundle, identifier: identifier).flatMap(MenuReader.systemTitle) { return title }
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first.flatMap(AppOwner.name(of:))
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map(AppOwner.name(of:))
            ?? bundle
        return identifier.isEmpty ? app : app + " · " + identifier
    }

    // 只在原渠道没有运行时迁移，两个渠道同时存在时各用自己的标识。
    static func resolve(_ key: String, in entries: [MenuEntry], running: Set<String>) -> MenuEntry? {
        let matches = entries.filter { $0.key == key }
        if let item = matches.first { return matches.count == 1 && item.canLink ? item : nil }
        guard let other = StatModule.alternateKey(key), let channel = key.split(separator: "/").first,
              !running.contains(String(channel)) else { return nil }
        let alternatives = entries.filter { $0.key == other }
        guard alternatives.count == 1, let item = alternatives.first, item.canLink, item.stat != nil else { return nil }
        return item
    }
}

@MainActor
final class QuickAccess: ObservableObject {
    private let defaults: UserDefaults
    @Published private(set) var favorites: [String] {
        didSet { defaults.set(favorites, forKey: "favorites") }
    }
    @Published private(set) var recent: [String] = []
    @Published var showRecent: Bool {
        didSet {
            defaults.set(showRecent, forKey: "showRecent")
            if !showRecent { recent = [] }
        }
    }
    @Published var previewNew: Bool {
        didSet { defaults.set(previewNew, forKey: "previewNew") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = defaults.stringArray(forKey: "favorites") ?? []
        showRecent = defaults.bool(forKey: "showRecent")
        previewNew = defaults.bool(forKey: "previewNew")
    }

    func toggle(_ key: String) {
        if favorites.contains(key) { favorites.removeAll { $0 == key } }
        else { favorites.append(key) }
    }

    func move(_ key: String, by offset: Int) {
        guard let index = favorites.firstIndex(of: key), favorites.indices.contains(index + offset) else { return }
        favorites.swapAt(index, index + offset)
    }

    func migrate(_ changes: [String: String]) {
        for (old, new) in changes {
            if let index = favorites.firstIndex(of: old), !favorites.contains(new) { favorites[index] = new }
            if let index = recent.firstIndex(of: old), !recent.contains(new) { recent[index] = new }
        }
    }

    func record(_ entry: MenuEntry) {
        guard showRecent, entry.canLink, entry.section == .drawer, !favorites.contains(entry.key) else { return }
        recent = [entry.key] + recent.filter { $0 != entry.key }.prefix(2)
    }

    func sections(_ entries: [MenuEntry]) -> (favorites: [MenuEntry], recent: [MenuEntry], other: [MenuEntry]) {
        if favorites.isEmpty && (!showRecent || recent.isEmpty) {
            return ([], [], entries.filter(\.showsInDrawer))
        }
        let available = entries.filter { !$0.alwaysHidden }
        let running = Set(entries.compactMap { $0.key.split(separator: "/").first.map(String.init) })
            .union(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var included = Set<UUID>()
        func collect(_ keys: [String]) -> [MenuEntry] {
            keys.compactMap { key in
                guard let match = ItemLink.resolve(key, in: available, running: running),
                      included.insert(match.id).inserted else { return nil }
                return match
            }
        }
        let pinned = collect(favorites)
        let last = collect(showRecent ? recent.filter { key in available.contains { $0.key == key && $0.section == .drawer } } : [])
        return (pinned, last, available.filter { $0.showsInDrawer && !included.contains($0.id) })
    }
}
