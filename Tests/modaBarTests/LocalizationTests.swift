import Foundation
import Testing
@testable import modaBar

struct LocalizationTests {
    @Test func systemChoosesTheFirstSupportedLanguage() {
        #expect(AppLanguage.system.resolved(preferences: ["zh-Hans-CN", "en"]) == .chinese)
        #expect(AppLanguage.system.resolved(preferences: ["ja", "en-GB", "zh"]) == .english)
        #expect(AppLanguage.system.resolved(preferences: ["de", "zh-Hant"]) == .chinese)
        #expect(AppLanguage.system.resolved(preferences: ["fr"]) == .english)
        #expect(AppLanguage.chinese.resolved(preferences: ["en"]) == .chinese)
    }

    @Test func preferencePersistsAndLoadsPackagedStrings() throws {
        let suite = "modaBar.language." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let locale = AppLocale(defaults: defaults)
        #expect(locale.preference == .system)
        locale.preference = .english
        #expect(locale.string("菜单栏") == "Menu Bar")
        #expect(locale.string("系统与 App 保护覆盖") == "System & App Protection Override")
        #expect(locale.string("CPU %@\n内存 %@") == "CPU %@\nMem %@")
        #expect(String(format: locale.string("%@（%ld）"), "iStat", 2) == "iStat (2)")
        #expect(AppLocale(defaults: defaults).language == .english)
        locale.preference = .chinese
        #expect(locale.string("菜单栏") == "菜单栏")
        #expect(AppLocale(defaults: defaults).language == .chinese)
        locale.preference = .system
        #expect(AppLocale(defaults: defaults).preference == .system)
    }
}
