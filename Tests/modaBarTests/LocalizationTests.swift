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

    @Test func wave3BLocalizationsHaveEnglishAndChineseParity() throws {
        let suite = "modaBar.language.wave3b." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let locale = AppLocale(defaults: defaults)

        let expected: [(String, String)] = [
            ("菜单栏图标间距", "Menu Bar Icon Spacing"),
            ("间距预设", "Spacing preset"),
            ("默认", "Default"),
            ("紧凑", "Compact"),
            ("极紧凑", "Tight"),
            ("恢复系统默认", "Reset to System Default"),
            ("重启 modaBar", "Relaunch modaBar"),
            ("当前使用自定义系统间距值", "Using custom system spacing values"),
            ("macOS 会在新启动或重启的应用中生效；正在运行的应用需重新打开后应用新间距。", "macOS applies spacing changes to newly launched or restarted apps. Reopen running apps to apply the new spacing."),
            ("右键", "Menu"),
            ("切换区域", "Toggle"),
            ("需要完整授权才能打开右键菜单。", "Full Menu Bar Access is required to open context menus."),
            ("内建屏布局", "Built-in Layout"),
            ("外接屏布局", "External Layout"),
            ("需要完整授权才能调整图标分区。", "Full Menu Bar Access is required to change icon sections."),
            ("重启失败，请手动重新打开 modaBar。", "Couldn’t relaunch automatically. Please reopen modaBar manually."),
        ]

        locale.preference = .english
        for (zh, en) in expected {
            let resolved = locale.string(zh)
            #expect(!resolved.isEmpty)
            #expect(resolved == en)
            #expect(resolved != zh)
        }
        locale.preference = .chinese
        for (zh, _) in expected {
            #expect(locale.string(zh) == zh)
        }
    }
}
