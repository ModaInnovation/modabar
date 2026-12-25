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

    private static func bundlePrefix(of key: String) -> String? {
        key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init)
    }

    static func expectedNonHiddenCounts(
        knownEntries: [MenuEntry],
        layout: IconLayout,
        runningBundles: Set<String>
    ) -> [String: Int]? {
        let hiddenKeys = Set(layout.keys(in: .hidden))
        let cachedNonHidden = knownEntries.filter { !$0.isOverflow && !$0.alwaysHidden && !$0.key.isEmpty }
        var counts: [String: Int] = [:]

        if !cachedNonHidden.isEmpty {
            for entry in cachedNonHidden {
                guard !entry.isSystem || entry.canMove else { continue }
                guard !hiddenKeys.contains(entry.key) else { continue }
                guard let bundle = bundlePrefix(of: entry.key),
                      !bundle.isEmpty,
                      runningBundles.contains(bundle) else { continue }
                counts[entry.key, default: 0] += 1
            }
            return counts
        }

        guard !layout.order.isEmpty else { return nil }
        let systemAgents: Set<String> = ["com.apple.MenuBarAgent", "com.apple.controlcenter"]
        for key in layout.keys(in: .visible) + layout.keys(in: .drawer) {
            guard !key.isEmpty, !hiddenKeys.contains(key) else { continue }
            guard let bundle = bundlePrefix(of: key),
                  !bundle.isEmpty,
                  !systemAgents.contains(bundle),
                  runningBundles.contains(bundle) else { continue }
            counts[key, default: 0] += 1
        }
        return counts
    }

    static func canUpdateCacheFromInlineScan(
        _ entries: [MenuEntry],
        channel: MenuScanChannel?,
        isModern: Bool
    ) -> Bool {
        guard !entries.isEmpty, channel != .denied else { return false }
        // macOS 27 正常走 MenuBarAgent，其他通道或未知来源可能漏掉全部系统项；macOS 15 则依赖它们读取图标。
        if isModern && channel != .menuBarAgent { return false }
        if entries.contains(where: { $0.isOverflow || $0.obscured }) { return false }
        return true
    }

    static func needsRestore(_ entries: [MenuEntry], knownEntries: [MenuEntry], layout: IconLayout,
                             owners: Set<pid_t>?, runningBundles: Set<String> = [],
                             stableCollapsed: Bool = false, forceExpand: Bool = false,
                             forcedKeys: Set<String> = []) -> Bool {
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
            guard added || desired.arranged.contains(key) || forcedKeys.contains(key),
                  let current = entries.first(where: { $0.key == key && $0.canMove }),
                  let move = desired.placement(of: key, available: available) else { continue }
            let classify = added && desired.newItems != nil && !current.isSystem
            if (!added || (classify && current.section != move.section)) && !move.matches(entries) {
                return true
            }
        }
        return false
    }

    static let systemMenuOwnerBundles: Set<String> = [
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.MenuBarAgent",
        "com.apple.TextInputMenuAgent",
    ]

    static func menuItemOwners(
        entries: [MenuEntry],
        layout: IconLayout,
        runningApps: [RunningAppInfo],
        selfPID: pid_t = getpid(),
        isLSUIElement: (URL?) -> Bool = { OverflowAppDiscovery.isLSUIElement(bundleURL: $0) },
        isLSBackgroundOnly: (URL?) -> Bool = { OverflowAppDiscovery.isLSBackgroundOnly(bundleURL: $0) }
    ) -> Set<pid_t> {
        var owners = Set<pid_t>()
        for entry in entries where entry.pid != selfPID {
            owners.insert(entry.pid)
        }

        let layoutBundles = Set(
            layout.order.values.joined().compactMap { key -> String? in
                guard let bundle = bundlePrefix(of: key), !bundle.isEmpty else { return nil }
                return bundle
            }
        )
        let needsLSUIElementFallback = entries.isEmpty || entries.contains(where: { $0.isOverflow || $0.obscured })

        for app in runningApps {
            guard !app.isTerminated, app.pid != selfPID else { continue }
            if systemMenuOwnerBundles.contains(app.bundleIdentifier) {
                owners.insert(app.pid)
                continue
            }
            guard app.bundleIdentifier != "com.modainnovation.modabar" else { continue }
            if layoutBundles.contains(app.bundleIdentifier) {
                owners.insert(app.pid)
                continue
            }
            guard needsLSUIElementFallback,
                  !app.bundleIdentifier.hasPrefix("com.apple."),
                  app.activationPolicy != .prohibited,
                  !isLSBackgroundOnly(app.bundleURL) else { continue }
            let isAppBundle = app.bundleURL.map { $0.pathExtension.lowercased() == "app" } ?? false
            if isLSUIElement(app.bundleURL) || (app.activationPolicy == .accessory && isAppBundle) {
                owners.insert(app.pid)
            }
        }
        return owners
    }
}
