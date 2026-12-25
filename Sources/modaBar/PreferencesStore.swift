import Foundation
import ModaPermissions

@MainActor
final class PreferencesStore: ObservableObject {
    enum Keys {
        static let delay = "delay"
        static let hover = "hover"
        static let hoverDelay = "hoverDelay"
        static let leaveDelay = "leaveDelay"
        static let pauseFullScreen = "pauseFullScreen"
        static let foldAtLaunch = "foldAtLaunch"
        static let hoverOptions = "hoverOptions"
        static let modes = "modes"
        static let drawerLayouts = "drawerLayouts"
        static let compactGrids = "compactGrids"
        static let menuIconStyle = "menuIconStyle"
        static let legacyIconLayout = "iconLayout.v1"
        static let legacyPreviousLayout = "previousLayout.v1"
        static let legacyOriginalLayout = "originalLayout.v1"
        static let legacyCheckpointLayout = "confirmedLayout.v1"
        static let topologyLayouts = "iconLayoutsByTopology.v1"
        static let topologyPreviousLayouts = "previousLayoutsByTopology.v1"
        static let topologyOriginalLayouts = "originalLayoutsByTopology.v1"
        static let topologyCheckpointLayouts = "confirmedLayoutsByTopology.v1"
        static let topologyLayoutsMigrated = "iconLayoutsByTopology.migrated.v1"
    }

    enum LayoutSlot {
        case current, previous, original, checkpoint

        var topologyKey: String {
            switch self {
            case .current: Keys.topologyLayouts
            case .previous: Keys.topologyPreviousLayouts
            case .original: Keys.topologyOriginalLayouts
            case .checkpoint: Keys.topologyCheckpointLayouts
            }
        }

        var legacyKey: String {
            switch self {
            case .current: Keys.legacyIconLayout
            case .previous: Keys.legacyPreviousLayout
            case .original: Keys.legacyOriginalLayout
            case .checkpoint: Keys.legacyCheckpointLayout
            }
        }
    }

    private let defaults: UserDefaults

    @Published var delay: Int {
        didSet {
            guard delay != oldValue else { return }
            defaults.set(delay, forKey: Keys.delay)
            onDelayChanged?()
        }
    }

    @Published var hover: Bool {
        didSet {
            guard hover != oldValue else { return }
            defaults.set(hover, forKey: Keys.hover)
            onHoverChanged?()
        }
    }

    @Published var hoverDelay: Int {
        didSet {
            guard hoverDelay != oldValue else { return }
            defaults.set(hoverDelay, forKey: Keys.hoverDelay)
        }
    }

    @Published var leaveDelay: Int {
        didSet {
            guard leaveDelay != oldValue else { return }
            defaults.set(leaveDelay, forKey: Keys.leaveDelay)
            onLeaveDelayChanged?()
        }
    }

    @Published var pauseFullScreen: Bool {
        didSet {
            guard pauseFullScreen != oldValue else { return }
            defaults.set(pauseFullScreen, forKey: Keys.pauseFullScreen)
            onPauseFullScreenChanged?()
        }
    }

    @Published var foldAtLaunch: Bool {
        didSet {
            guard foldAtLaunch != oldValue else { return }
            defaults.set(foldAtLaunch, forKey: Keys.foldAtLaunch)
        }
    }

    @Published var iconStyle: MenuIconStyle {
        didSet {
            guard iconStyle != oldValue else { return }
            defaults.set(iconStyle.rawValue, forKey: Keys.menuIconStyle)
            onIconStyleChanged?(iconStyle)
        }
    }

    @Published private(set) var modes: [String: String]
    @Published private(set) var drawerLayouts: [String: Int]
    @Published private(set) var compactGrids: [String: Bool]
    @Published private(set) var hoverOptions: [String: HoverSettings]

    var onDelayChanged: (() -> Void)?
    var onHoverChanged: (() -> Void)?
    var onLeaveDelayChanged: (() -> Void)?
    var onPauseFullScreenChanged: (() -> Void)?
    var onIconStyleChanged: ((MenuIconStyle) -> Void)?
    var onModeChanged: ((String, RevealMode) -> Void)?
    var onDrawerLayoutChanged: ((String, DrawerLayout) -> Void)?
    var onHoverSettingsChanged: ((String, HoverSettings) -> Void)?

    init(
        defaults: UserDefaults = .standard,
        screenCaptureAvailable: () -> Bool = { ScreenCaptureAccess.preflight() }
    ) {
        self.defaults = defaults
        delay = defaults.object(forKey: Keys.delay) as? Int ?? 15
        hover = defaults.bool(forKey: Keys.hover)
        hoverDelay = defaults.object(forKey: Keys.hoverDelay) as? Int ?? 250
        leaveDelay = defaults.object(forKey: Keys.leaveDelay) as? Int ?? 400
        pauseFullScreen = defaults.object(forKey: Keys.pauseFullScreen) as? Bool ?? true
        foldAtLaunch = defaults.object(forKey: Keys.foldAtLaunch) as? Bool ?? true
        modes = defaults.dictionary(forKey: Keys.modes) as? [String: String] ?? [:]
        drawerLayouts = defaults.dictionary(forKey: Keys.drawerLayouts) as? [String: Int] ?? [:]
        compactGrids = defaults.dictionary(forKey: Keys.compactGrids) as? [String: Bool] ?? [:]
        if let data = defaults.data(forKey: Keys.hoverOptions),
           let decoded = try? JSONDecoder().decode([String: HoverSettings].self, from: data) {
            hoverOptions = decoded
        } else {
            hoverOptions = [:]
        }
        let savedStyle = defaults.string(forKey: Keys.menuIconStyle)
        iconStyle = savedStyle.flatMap(MenuIconStyle.init(rawValue:))
            ?? (screenCaptureAvailable() ? .menuBar : .application)
    }

    func mode(for display: Display) -> RevealMode {
        mode(for: display.id)
    }

    func mode(for displayID: String) -> RevealMode {
        RevealMode(rawValue: modes[displayID] ?? "") ?? .automatic
    }

    func setMode(_ mode: RevealMode, for display: Display) {
        setMode(mode, for: display.id)
    }

    func setMode(_ mode: RevealMode, for displayID: String) {
        modes[displayID] = mode.rawValue
        defaults.set(modes, forKey: Keys.modes)
        onModeChanged?(displayID, mode)
    }

    func drawerLayout(for display: Display) -> DrawerLayout {
        drawerLayout(for: display.id)
    }

    func drawerLayout(for displayID: String) -> DrawerLayout {
        DrawerLayout(stored: drawerLayouts[displayID], compact: compactGrids[displayID] ?? false)
    }

    func setDrawerLayout(_ layout: DrawerLayout, for display: Display) {
        setDrawerLayout(layout, for: display.id)
    }

    func setDrawerLayout(_ layout: DrawerLayout, for displayID: String) {
        drawerLayouts[displayID] = layout.stored
        defaults.set(drawerLayouts, forKey: Keys.drawerLayouts)
        compactGrids[displayID] = layout.compact
        defaults.set(compactGrids, forKey: Keys.compactGrids)
        onDrawerLayoutChanged?(displayID, layout)
    }

    func hoverSettings(for display: Display) -> HoverSettings {
        hoverSettings(for: display.id)
    }

    func hoverSettings(for displayID: String) -> HoverSettings {
        hoverOptions[displayID] ?? HoverSettings()
    }

    func setHoverSettings(_ options: HoverSettings, for display: Display) {
        setHoverSettings(options, for: display.id)
    }

    func setHoverSettings(_ options: HoverSettings, for displayID: String) {
        hoverOptions[displayID] = options
        if let encoded = try? JSONEncoder().encode(hoverOptions) {
            defaults.set(encoded, forKey: Keys.hoverOptions)
        }
        onHoverSettingsChanged?(displayID, options)
    }

    private func cleanAndLoadLegacy(_ key: String) -> IconLayout? {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(IconLayout.self, from: data) else { return nil }
        var cleaned = saved
        cleaned.removeTransientItems()
        if cleaned != saved, let encoded = try? JSONEncoder().encode(cleaned) {
            defaults.set(encoded, forKey: key)
        }
        return cleaned
    }

    private func loadTopologyMap(_ key: String) -> TopologyLayouts {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(TopologyLayouts.self, from: data) else {
            return TopologyLayouts()
        }
        var cleaned = saved
        cleaned.removeTransientItems()
        if cleaned != saved, let encoded = try? JSONEncoder().encode(cleaned) {
            defaults.set(encoded, forKey: key)
        }
        return cleaned
    }

    private func writeTopologyMap(_ map: TopologyLayouts, forKey key: String) {
        if let encoded = try? JSONEncoder().encode(map) {
            defaults.set(encoded, forKey: key)
        }
    }

    @discardableResult
    func migrateLegacyLayoutsIfNeeded() -> Bool {
        let legacyPrev = cleanAndLoadLegacy(Keys.legacyPreviousLayout)
        let legacyOrig = cleanAndLoadLegacy(Keys.legacyOriginalLayout)
        let legacyCheck = cleanAndLoadLegacy(Keys.legacyCheckpointLayout)
        let legacyCur = cleanAndLoadLegacy(Keys.legacyIconLayout)
        guard !defaults.bool(forKey: Keys.topologyLayoutsMigrated) else { return false }
        if defaults.data(forKey: Keys.topologyLayouts) != nil {
            defaults.set(true, forKey: Keys.topologyLayoutsMigrated)
            return false
        }
        let resolvedCurrent = legacyCur ?? legacyPrev ?? legacyOrig
        guard resolvedCurrent != nil || legacyPrev != nil || legacyOrig != nil || legacyCheck != nil else {
            return false
        }
        func seed(_ layout: IconLayout?, into slot: LayoutSlot) {
            guard let layout else { return }
            var map = TopologyLayouts()
            for topology in DisplayTopology.allCases { map[topology] = layout }
            writeTopologyMap(map, forKey: slot.topologyKey)
        }
        seed(resolvedCurrent, into: .current)
        seed(legacyPrev, into: .previous)
        seed(legacyOrig, into: .original)
        seed(legacyCheck, into: .checkpoint)
        defaults.set(true, forKey: Keys.topologyLayoutsMigrated)
        return true
    }

    func iconLayout(for topology: DisplayTopology, slot: LayoutSlot = .current) -> IconLayout? {
        loadTopologyMap(slot.topologyKey)[topology]
    }

    func saveIconLayout(
        _ layout: IconLayout,
        for topology: DisplayTopology,
        slot: LayoutSlot = .current,
        mirrorLegacy: Bool = false
    ) {
        var map = loadTopologyMap(slot.topologyKey)
        map[topology] = layout
        writeTopologyMap(map, forKey: slot.topologyKey)
        defaults.set(true, forKey: Keys.topologyLayoutsMigrated)
        if mirrorLegacy, let encoded = try? JSONEncoder().encode(layout) {
            defaults.set(encoded, forKey: slot.legacyKey)
        }
    }
}
