import Foundation
import ModaAppCore
import ModaDesign
import ModaDiagnostics
import ModaHotKey
import ModaPermissions
import ModaUpdate

typealias AppLanguage = ModaLanguage
typealias AppLocale = ModaLocale

extension ModaLocale {
    static var changed: Notification.Name { changedNotification }

    static let appBundle: Bundle = {
        if Bundle.main.url(forResource: "en", withExtension: "lproj") != nil {
            return .main
        }
        if let url = Bundle.main.resourceURL?.appendingPathComponent("modaBar_modaBar.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return .main
        }
        #if SWIFT_PACKAGE
        return Bundle.module
        #else
        return .main
        #endif
    }()

    func string(_ key: String) -> String {
        localized(key, bundle: Self.appBundle)
    }

    static func registerAllModuleLocalizations() {
        registerModuleLocalizations([
            ModaDesignLocalization.table,
            ModaDiagnosticsLocalization.table,
            ModaHotKeyLocalization.table,
            ModaPermissionsLocalization.table,
            ModaUpdateLocalization.table,
        ])
    }

    static func englishString(_ key: String) -> String {
        registerAllModuleLocalizations()
        let suite = "com.modainnovation.modabar.englishLookup"
        let lookupDefaults = UserDefaults(suiteName: suite) ?? .standard
        if lookupDefaults !== UserDefaults.standard {
            lookupDefaults.removeObject(forKey: defaultsKey)
        }
        let probe = ModaLocale(defaults: lookupDefaults, preferredLanguages: { ["en"] })
        return probe.localized(key, bundle: appBundle)
    }
}

func tr(_ key: String) -> String {
    ModaLocale.shared.localized(key, bundle: ModaLocale.appBundle)
}

func tr(_ key: String, _ argument: String) -> String {
    ModaLocale.shared.format(key, bundle: ModaLocale.appBundle, arguments: [argument])
}

func tr(_ key: String, _ first: CVarArg, _ rest: CVarArg...) -> String {
    ModaLocale.shared.format(key, bundle: ModaLocale.appBundle, arguments: [first] + rest)
}
