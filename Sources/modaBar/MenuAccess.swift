import AppKit

enum MenuAccess {
    case basic, limited, full

    var title: String {
        switch self {
        case .basic: tr("基础模式")
        case .limited: tr("仅部分 App")
        case .full: tr("已完整授权")
        }
    }

    // 27.3 起，旧接口返回 true 也可能只获准访问一个 App。
    static func resolve(trusted: Bool, allApps: Bool?) -> MenuAccess {
        if allApps ?? trusted { return .full }
        return trusted ? .limited : .basic
    }

    static func current() -> MenuAccess {
        let trusted = AXIsProcessTrusted()
        guard #available(macOS 27.3, *) else { return resolve(trusted: trusted, allApps: nil) }
        return resolve(trusted: trusted, allApps: check(target: allApplications))
    }

    func permits(_ bundleID: String?) -> Bool {
        switch self {
        case .basic: false
        case .limited: Self.check(target: bundleID)
        case .full: true
        }
    }

    @MainActor static func openSettings() -> Bool {
        if current() != .full {
            if #available(macOS 27.3, *) {
                _ = check(target: allApplications, prompt: true)
            } else {
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            }
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return false
        }
        return NSWorkspace.shared.open(url)
    }

    // 发布流程仍用 Xcode 26。按名称加载 27.3 的公开常量，避免把通配符写死。
    private static let targetKey = constant("kAXTrustedCheckOptionTargetBundleIdentifier")
    private static let allApplications = constant("kAXTrustedCheckTargetAllApplications")

    private static func constant(_ name: String) -> String? {
        guard let handle = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, name) else { return nil }
        return symbol.assumingMemoryBound(to: Unmanaged<CFString>.self).pointee.takeUnretainedValue() as String
    }

    private static func check(target: String?, prompt: Bool = false) -> Bool {
        guard let target, let targetKey else { return false }
        let options: [String: Any] = [targetKey: target, kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

enum AccessPane: String {
    case accessibility = "辅助功能"
    case deviceControl = "设备控制和数据访问"
    case protection = "系统与 App 保护覆盖"

    var title: String { tr(rawValue) }

    static var current: AccessPane {
        if #available(macOS 27.3, *) { return .protection }
        if #available(macOS 27, *) { return .deviceControl }
        return .accessibility
    }

    func steps(for access: MenuAccess) -> [String] {
        guard self == .protection else {
            return [tr("在列表中找到 modaBar。若未列出，点「＋」从「应用程序」添加。"),
                    tr("打开 modaBar 旁的开关，按系统提示确认。")]
        }
        var steps = [String]()
        if access == .limited {
            steps.append(tr("选中 modaBar，点「−」移除原来的单独授权。"))
        }
        steps.append(tr("点「＋」选择 modaBar。若未列出，点「选取 App…」从「应用程序」添加。"))
        steps.append(tr("选择「覆盖系统保护」，逐项阅读并确认。"))
        steps.append(tr("点「允许系统与 App 保护覆盖」，按提示完成身份验证。"))
        return steps
    }
}
