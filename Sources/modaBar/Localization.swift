import Foundation
import ModaAppCore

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

    private static let englishBundle: Bundle? = appBundle
        .url(forResource: "en", withExtension: "lproj")
        .flatMap(Bundle.init(url:))

    func string(_ key: String) -> String {
        localized(key, bundle: Self.appBundle)
    }

    static func englishString(_ key: String) -> String {
        let sentinel = "\u{0000}MODA_MISSING\u{0000}"
        if let value = englishBundle?.localizedString(forKey: key, value: sentinel, table: nil),
           value != sentinel {
            return value
        }
        return builtInEnglish[key] ?? key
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
