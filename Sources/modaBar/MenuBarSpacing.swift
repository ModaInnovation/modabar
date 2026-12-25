import CoreFoundation
import Foundation

enum MenuBarSpacingKeys {
    static let spacing = "NSStatusItemSpacing"
    static let selectionPadding = "NSStatusItemSelectionPadding"
    static let allowed: Set<String> = [spacing, selectionPadding]
}

enum MenuBarSpacingPreset: String, CaseIterable, Equatable, Sendable {
    case systemDefault
    case compact
    case tight

    var values: (spacing: Int, selectionPadding: Int)? {
        switch self {
        case .systemDefault: nil
        case .compact: (spacing: 8, selectionPadding: 6)
        case .tight: (spacing: 4, selectionPadding: 4)
        }
    }

    var title: String {
        switch self {
        case .systemDefault: tr("默认")
        case .compact: tr("紧凑")
        case .tight: tr("极紧凑")
        }
    }

    static func matching(spacing: Int?, selectionPadding: Int?) -> MenuBarSpacingPreset? {
        switch (spacing, selectionPadding) {
        case (nil, nil): .systemDefault
        case (8, 6): .compact
        case (4, 4): .tight
        default: nil
        }
    }
}

protocol MenuBarSpacingStorage {
    func integer(forKey key: String) -> Int?
    func set(_ value: Int?, forKey key: String)
}

struct GlobalDomainSpacingStorage: MenuBarSpacingStorage {
    func integer(forKey key: String) -> Int? {
        guard MenuBarSpacingKeys.allowed.contains(key),
              let value = CFPreferencesCopyAppValue(key as CFString, kCFPreferencesAnyApplication) as? NSNumber else {
            return nil
        }
        return value.intValue
    }

    func set(_ value: Int?, forKey key: String) {
        guard MenuBarSpacingKeys.allowed.contains(key) else { return }
        CFPreferencesSetAppValue(key as CFString, value.map(NSNumber.init(value:)), kCFPreferencesAnyApplication)
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
    }
}

struct UserDefaultsSpacingStorage: MenuBarSpacingStorage {
    let defaults: UserDefaults

    func integer(forKey key: String) -> Int? {
        guard MenuBarSpacingKeys.allowed.contains(key),
              let value = defaults.object(forKey: key) as? NSNumber else {
            return nil
        }
        return value.intValue
    }

    func set(_ value: Int?, forKey key: String) {
        guard MenuBarSpacingKeys.allowed.contains(key) else { return }
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

@MainActor
final class MenuBarSpacingController: ObservableObject {
    private let storage: any MenuBarSpacingStorage

    @Published private(set) var currentSpacing: Int?
    @Published private(set) var currentSelectionPadding: Int?
    @Published private(set) var hasPendingChanges = false

    var selectedPreset: MenuBarSpacingPreset? {
        MenuBarSpacingPreset.matching(spacing: currentSpacing, selectionPadding: currentSelectionPadding)
    }

    var isCustomOverride: Bool {
        selectedPreset == nil && (currentSpacing != nil || currentSelectionPadding != nil)
    }

    var isSystemDefault: Bool {
        currentSpacing == nil && currentSelectionPadding == nil
    }

    init(storage: any MenuBarSpacingStorage = GlobalDomainSpacingStorage()) {
        self.storage = storage
        refresh()
    }

    func refresh() {
        currentSpacing = storage.integer(forKey: MenuBarSpacingKeys.spacing)
        currentSelectionPadding = storage.integer(forKey: MenuBarSpacingKeys.selectionPadding)
    }

    func apply(_ preset: MenuBarSpacingPreset) {
        let nextSpacing = preset.values?.spacing
        let nextPadding = preset.values?.selectionPadding
        let changed = nextSpacing != currentSpacing || nextPadding != currentSelectionPadding
        storage.set(nextSpacing, forKey: MenuBarSpacingKeys.spacing)
        storage.set(nextPadding, forKey: MenuBarSpacingKeys.selectionPadding)
        currentSpacing = nextSpacing
        currentSelectionPadding = nextPadding
        if changed { hasPendingChanges = true }
    }

    func resetToSystemDefault() {
        apply(.systemDefault)
    }
}
