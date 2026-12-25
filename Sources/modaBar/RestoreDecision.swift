import AppKit

enum RestoreDecision {
    private static func liveMissingKeys(in entries: [MenuEntry], knownEntries: [MenuEntry],
                                        layout: IconLayout, runningBundles: Set<String>) -> Set<String> {
        let expected = Set(knownEntries.filter(\.canMove).map(\.key))
            .union(layout.order.values.joined())
        let current = Set(entries.filter(\.canMove).map(\.key))
        let missing = expected.subtracting(current)
        return missing.filter { key in
            guard let bundle = key.split(separator: "/").first else { return false }
            return runningBundles.contains(String(bundle))
        }
    }

    static func canUpdateCacheFromCollapsed(_ entries: [MenuEntry], knownEntries: [MenuEntry],
                                            layout: IconLayout, runningBundles: Set<String> = []) -> Bool {
        guard !entries.isEmpty else { return false }
        if knownEntries.isEmpty { return true }
        if entries.contains(where: { $0.isOverflow || $0.obscured }) { return false }
        return liveMissingKeys(in: entries, knownEntries: knownEntries, layout: layout,
                               runningBundles: runningBundles).isEmpty
    }

    static func expectedNonHiddenKeys(
        knownEntries: [MenuEntry],
        layout: IconLayout,
        runningBundles: Set<String>
    ) -> Set<String> {
        var keys = Set(knownEntries.compactMap { entry -> String? in
            guard !entry.isOverflow, !entry.alwaysHidden, !entry.isSystem, !entry.key.isEmpty else { return nil }
            return entry.key
        })
        if knownEntries.isEmpty || knownEntries.contains(where: { $0.isOverflow || $0.obscured }) {
            keys.formUnion(layout.keys(in: .visible))
            keys.formUnion(layout.keys(in: .drawer))
        }
        keys.subtract(layout.keys(in: .hidden))
        let systemAgents: Set<String> = ["com.apple.MenuBarAgent", "com.apple.controlcenter"]
        return keys.filter { key in
            guard let bundle = key.split(separator: "/").first.map(String.init),
                  !bundle.isEmpty,
                  !systemAgents.contains(bundle) else { return false }
            return runningBundles.contains(bundle)
        }
    }

    static func canUpdateCacheFromInlineScan(
        _ entries: [MenuEntry],
        channel: MenuScanChannel?,
        isModern: Bool
    ) -> Bool {
        guard !entries.isEmpty, channel != .denied else { return false }
        // macOS 27 正常走 MenuBarAgent，applicationFallback 会漏掉全部系统项；macOS 15 则依赖它读取图标。
        if isModern && channel == .applicationFallback { return false }
        if entries.contains(where: { $0.isOverflow || $0.obscured }) { return false }
        return true
    }

    static func needsRestore(_ entries: [MenuEntry], knownEntries: [MenuEntry], layout: IconLayout,
                             owners: Set<pid_t>?, runningBundles: Set<String> = [],
                             stableCollapsed: Bool = false, forceExpand: Bool = false) -> Bool {
        if forceExpand { return true }
        guard !entries.isEmpty else { return true }
        guard !layout.order.isEmpty || owners != nil else { return true }
        if !stableCollapsed, entries.contains(where: { $0.isOverflow || $0.obscured }) { return true }
        let liveMissing = liveMissingKeys(in: entries, knownEntries: knownEntries, layout: layout,
                                          runningBundles: runningBundles)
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
