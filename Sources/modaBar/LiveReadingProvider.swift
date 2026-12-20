import Foundation

/// Provider-agnostic metadata attached to a `MenuEntry` when a live reading plugin recognizes it.
struct LiveReadingIdentity: Equatable, Hashable, Sendable {
    let providerID: String
    let providerName: String
    let token: String
    let labelKey: String
    let symbol: String
    let displayWidth: CGFloat
    let isCombined: Bool

    var label: String { tr(labelKey) }
}

/// Pluggable interface for apps that expose live numeric readings in their menu bar status items
/// (for example iStat Menus). Keeps `MenuEntry` free of third-party app assumptions.
protocol LiveReadingProvider: Sendable {
    var id: String { get }
    var channels: [String] { get }
    func supports(bundleIdentifier: String) -> Bool
    func identify(bundleIdentifier: String, identifier: String, title: String) -> LiveReadingIdentity?
    func displayName(for identity: LiveReadingIdentity) -> String
    func shortName(for identity: LiveReadingIdentity) -> String
    func reading(for identity: LiveReadingIdentity, from title: String) -> String
    func matchesSearch(identity: LiveReadingIdentity, query: String) -> Bool
    func alternateKey(for key: String) -> String?
    func combinedReading(for entry: MenuEntry, among entries: [MenuEntry], values: [UUID: LiveReading]) -> LiveReading?
}

extension LiveReadingProvider {
    func displayName(for identity: LiveReadingIdentity) -> String {
        identity.providerName + " · " + identity.label
    }

    func shortName(for identity: LiveReadingIdentity) -> String {
        identity.label
    }

    func matchesSearch(identity: LiveReadingIdentity, query: String) -> Bool {
        identity.labelKey.localizedStandardContains(query)
            || AppLocale.englishString(identity.labelKey).localizedStandardContains(query)
    }

    func alternateKey(for key: String) -> String? { nil }

    func combinedReading(for entry: MenuEntry, among entries: [MenuEntry], values: [UUID: LiveReading]) -> LiveReading? { nil }
}

/// Thread-safe registry of live reading providers.
final class LiveReadingRegistry: @unchecked Sendable {
    static let shared = LiveReadingRegistry(providers: [IStatMenusReadingProvider()])

    private let lock = NSLock()
    private var providers: [any LiveReadingProvider]

    init(providers: [any LiveReadingProvider] = []) {
        self.providers = providers
    }

    func register(_ provider: any LiveReadingProvider) {
        lock.withLock {
            providers.removeAll { $0.id == provider.id }
            providers.append(provider)
        }
    }

    func provider(id: String) -> (any LiveReadingProvider)? {
        lock.withLock {
            providers.first { $0.id == id }
        }
    }

    func provider(forBundleIdentifier bundleIdentifier: String) -> (any LiveReadingProvider)? {
        lock.withLock {
            providers.first { $0.supports(bundleIdentifier: bundleIdentifier) }
        }
    }

    func allProviders() -> [any LiveReadingProvider] {
        lock.withLock { providers }
    }

    func identify(bundleIdentifier: String, identifier: String, title: String) -> LiveReadingIdentity? {
        guard let provider = provider(forBundleIdentifier: bundleIdentifier) else { return nil }
        return provider.identify(bundleIdentifier: bundleIdentifier, identifier: identifier, title: title)
    }

    func identityFromKey(_ key: String) -> LiveReadingIdentity? {
        let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let bundle = String(parts[0])
        let token = String(parts[1])
        return identify(bundleIdentifier: bundle, identifier: token, title: "")
    }

    func alternateKey(for key: String) -> String? {
        let list = allProviders()
        for provider in list {
            if let alternate = provider.alternateKey(for: key) {
                return alternate
            }
        }
        return nil
    }

    func displayName(for identity: LiveReadingIdentity) -> String {
        provider(id: identity.providerID)?.displayName(for: identity)
            ?? (identity.providerName + " · " + identity.label)
    }

    func shortName(for identity: LiveReadingIdentity) -> String {
        provider(id: identity.providerID)?.shortName(for: identity) ?? identity.label
    }

    func reading(for identity: LiveReadingIdentity, from title: String) -> String {
        provider(id: identity.providerID)?.reading(for: identity, from: title) ?? ""
    }

    func matchesSearch(identity: LiveReadingIdentity, query: String) -> Bool {
        provider(id: identity.providerID)?.matchesSearch(identity: identity, query: query)
            ?? identity.labelKey.localizedStandardContains(query)
    }

    func combinedReading(for entry: MenuEntry, among entries: [MenuEntry], values: [UUID: LiveReading]) -> LiveReading? {
        guard let identity = entry.reading else { return nil }
        return provider(id: identity.providerID)?.combinedReading(for: entry, among: entries, values: values)
    }
}

/// Built-in plugin implementing live reading identification and formatting for iStat Menus.
struct IStatMenusReadingProvider: LiveReadingProvider {
    static let providerID = "com.bjango.istatmenus"

    let id = Self.providerID
    let channels = StatModule.channels

    func supports(bundleIdentifier: String) -> Bool {
        bundleIdentifier.lowercased().hasPrefix(Self.providerID)
    }

    func identify(bundleIdentifier: String, identifier: String, title: String) -> LiveReadingIdentity? {
        guard supports(bundleIdentifier: bundleIdentifier),
              let module = StatModule.identify(identifier: identifier, title: title) else { return nil }
        return Self.identity(for: module)
    }

    static func identity(for module: StatModule) -> LiveReadingIdentity {
        LiveReadingIdentity(
            providerID: providerID,
            providerName: "iStat Menus",
            token: module.rawValue,
            labelKey: module.labelKey,
            symbol: module.symbol,
            displayWidth: module.displayWidth,
            isCombined: module == .combined
        )
    }

    func shortName(for identity: LiveReadingIdentity) -> String {
        if identity.token == StatModule.memory.rawValue && AppLocale.shared.language == .english {
            return tr("内存")
        }
        return identity.label
    }

    func reading(for identity: LiveReadingIdentity, from title: String) -> String {
        StatModule(rawValue: identity.token)?.reading(from: title) ?? ""
    }

    func alternateKey(for key: String) -> String? {
        StatModule.alternateKey(key)
    }

    func combinedReading(for entry: MenuEntry, among entries: [MenuEntry], values: [UUID: LiveReading]) -> LiveReading? {
        guard entry.reading?.isCombined == true else { return nil }
        func reading(_ module: StatModule) -> String? {
            guard let item = entries.first(where: {
                $0.pid == entry.pid && $0.reading?.providerID == id && $0.reading?.token == module.rawValue
            }) else { return nil }
            return values[item.id]?.value
        }
        if let cpu = reading(.cpu), let memory = reading(.memory), !cpu.isEmpty, !memory.isEmpty {
            return LiveReading(cpu: cpu, memory: memory)
        }
        return nil
    }
}
