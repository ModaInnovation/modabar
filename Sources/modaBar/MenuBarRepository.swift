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
        let preserved = snapshot.artwork(for: ordered)
        snapshot.replace(entries: ordered, images: preserved, hasCurrentPositions: snapshot.hasCurrentPositions)
        snapshotVersion += 1
        lastUpdatedAt = Date()
    }

    func mergeArtwork(_ images: [UUID: MenuArtwork]) {
        guard !images.isEmpty else { return }
        let merged = snapshot.images.merging(images) { _, fresh in fresh }
        snapshot.replace(entries: entries, images: merged, hasCurrentPositions: hasCurrentPositions)
        snapshotVersion += 1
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
