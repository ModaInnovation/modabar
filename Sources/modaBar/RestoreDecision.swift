import AppKit

enum RestoreDecision {
    static func needsRestore(_ entries: [MenuEntry], knownEntries: [MenuEntry], layout: IconLayout,
                             owners: Set<pid_t>?, runningBundles: Set<String> = [],
                             stableCollapsed: Bool = false) -> Bool {
        guard !entries.isEmpty else { return true }
        guard !layout.order.isEmpty || owners != nil else { return true }
        if !stableCollapsed, entries.contains(where: { $0.isOverflow || $0.obscured }) { return true }
        let expected = Set(knownEntries.filter(\.canMove).map(\.key))
            .union(layout.order.values.joined())
        let current = Set(entries.filter(\.canMove).map(\.key))
        let missing = expected.subtracting(current)
        let liveMissing = missing.filter { key in
            guard let bundle = key.split(separator: "/").first else { return false }
            return runningBundles.contains(String(bundle))
        }
        if !stableCollapsed, !liveMissing.isEmpty { return true }
        if stableCollapsed { return false }

        var desired = layout
        desired.migrateModules(entries)
        desired.merge(entries, applyDefault: true)
        let candidates = entries.filter { $0.canMove && (owners?.contains($0.pid) ?? true) }
        let keys = Set(candidates.map(\.key))
        let available = Set(entries.filter(\.canMove).map(\.key))
        let ordered = MenuSection.allCases.flatMap { desired.keys(in: $0).reversed() }
        for key in ordered where keys.contains(key) {
            let added = layout.section(of: key) == nil
            guard added || desired.arranged.contains(key),
                  let current = entries.first(where: { $0.key == key && $0.canMove }),
                  let move = desired.placement(of: key, available: available) else { continue }
            let classify = added && desired.newItems != nil && !current.isSystem
            if (!added || (classify && current.section != move.section)) && !move.matches(entries) {
                return true
            }
        }
        return false
    }
}
