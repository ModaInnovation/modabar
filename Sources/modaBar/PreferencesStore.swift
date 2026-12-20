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
}
