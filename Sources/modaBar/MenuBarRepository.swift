import Foundation

/// Single source of truth for scanned menu bar entries, captured artwork, and position freshness.
/// Shared across FloatingBarPanel, search, the organizer canvas, inline reveal, shortcut picker, and diagnostics.
@MainActor
final class MenuBarRepository: ObservableObject {
    @Published private(set) var snapshot = DrawerSnapshot()
    @Published private(set) var snapshotVersion = 0
    @Published private(set) var lastUpdatedAt: Date?

    var entries: [MenuEntry] { snapshot.entries }
    var images: [UUID: MenuArtwork] { snapshot.images }
    var hasCurrentPositions: Bool { snapshot.hasCurrentPositions }

    func entries(in section: MenuSection) -> [MenuEntry] {
        snapshot.entries.filter { $0.section == section }
    }

    func update(
        entries items: [MenuEntry],
        images captured: [UUID: MenuArtwork] = [:],
        includesHidden: Bool = true,
        replaceImages: Bool = false
    ) {
        guard !items.isEmpty else { return }
        if replaceImages {
            snapshot = DrawerSnapshot()
        }
        snapshot.update(items, images: captured, includesHidden: includesHidden)
        snapshotVersion += 1
        lastUpdatedAt = Date()
    }

    /// Replaces the current entry ordering immediately for optimistic drag-and-drop
    /// while preserving existing artwork matched by identity.
    func applyOptimisticEntries(_ ordered: [MenuEntry]) {
        guard !ordered.isEmpty else { return }
        var preserved = snapshot.images
        let liveIDs = Set(ordered.map(\.id))
        if preserved.keys.contains(where: { !liveIDs.contains($0) }) {
            var next: [UUID: MenuArtwork] = [:]
            for item in ordered {
                if let existing = preserved[item.id] {
                    next[item.id] = existing
                } else if let match = snapshot.entries.first(where: { prior in
                    prior.pid == item.pid && prior.key == item.key && prior.reading == item.reading
                }) {
                    next[item.id] = preserved[match.id]
                }
            }
            preserved = next
        }
        snapshot.replace(entries: ordered, images: preserved, hasCurrentPositions: snapshot.hasCurrentPositions)
        snapshotVersion += 1
        lastUpdatedAt = Date()
    }

    func clearImages() {
        snapshot.clearImages()
        snapshotVersion += 1
    }

    func clear() {
        snapshot = DrawerSnapshot()
        snapshotVersion += 1
        lastUpdatedAt = nil
    }

    @discardableResult
    func removeExitedProcesses(_ live: Set<pid_t>) -> Bool {
        guard snapshot.removeExitedProcesses(live) else { return false }
        snapshotVersion += 1
        return true
    }

    func linkableEntries() -> [MenuEntry] {
        var seen = Set<String>()
        return entries.filter { entry in
            entry.canLink && seen.insert(entry.key).inserted
        }
    }
}
