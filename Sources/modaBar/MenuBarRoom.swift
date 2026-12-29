import AppKit

/// 无法用系统限制准确收起的原因，写入诊断日志。
enum FoldRefusal: String, Error {
    case noEntries, unrecognizedApp, sharedApp, unnumberedSystemItem
}

/// 菜单栏限制期间允许显示的内容。
struct MenuBarAllowance: Equatable {
    /// 系统图标的编号由系统固定，名单外的系统图标在限制期间不显示。
    nonisolated static let systemItems: [Substring: Int] = [
        "battery": 0, "bluetooth": 1, "clock": 2, "display": 3, "displays": 3, "keyboardbrightness": 4,
        "sound": 5, "volume": 5, "wifi": 6, "airplay": 7, "screenmirroring": 7, "controlcenter": 8,
    ]
    nonisolated static let everySystemItem = Set(0...8)

    var bundles: Set<String>
    var system = everySystemItem

    /// 收起时要显示的内容：除收纳区和始终隐藏区以外的全部应用。以下情形系统无法准确隐藏，由宽分隔收起：
    /// 常驻图标所在的应用不受系统识别，同一应用同时有常驻和收纳的图标，常驻的系统图标没有编号。
    /// `strays` 是上次收起后仍出现在箭头左侧的应用，它们从未被完整读取过，没有分区记录。
    nonisolated static func folded(entries: [MenuEntry], layout: IconLayout, running: [String: URL?], own: String, strays: Set<String> = [],
                                   owner: (String) -> String? = AppOwner.enclosingBundle) throws(FoldRefusal) -> MenuBarAllowance {
        let entries = entries.filter { !$0.isOverflow }
        guard !entries.isEmpty else { throw .noEntries }
        var shown: Set<String> = [], hidden = Set<String>(), system = everySystemItem
        for entry in entries {
            // 按 ⌘ 拖动后布局可能尚未更新，以实际位置为准，与第二菜单栏列出的图标一致。被挤掉的图标没有可靠位置，才看布局。
            let section = entry.obscured || entry.omitted ? layout.section(of: entry.key) ?? entry.section : entry.section
            let visible = section == .visible
            if entry.isSystem {
                let id = systemItems[entry.key.split(separator: ".").last ?? ""]
                if visible {
                    guard id != nil else { throw .unnumberedSystemItem }
                } else if let id {
                    system.remove(id)
                }
                continue
            }
            let bundle = entry.bundlePrefix
            guard !bundle.isEmpty else { throw .unrecognizedApp }
            if visible {
                guard let url = running[bundle] ?? nil, MenuBarRoom.recognizes(url) else { throw .unrecognizedApp }
                shown.insert(bundle)
            } else {
                hidden.insert(bundle)
            }
        }
        guard shown.isDisjoint(with: hidden) else { throw .sharedApp }
        // 嵌套的辅助程序，系统可能按主应用识别，两者一起处理。
        shown.formUnion(shown.compactMap(owner))
        for section in [MenuSection.drawer, .hidden] {
            hidden.formUnion(layout.keys(in: section).compactMap { $0.split(separator: "/").first.map(String.init) })
        }
        hidden.formUnion(strays)
        hidden.formUnion(hidden.compactMap(owner))
        hidden.subtract(shown)
        // 退出后重新打开的常驻应用也要立即显示。
        let remembered = layout.keys(in: .visible).compactMap { $0.split(separator: "/").first.map(String.init) }
        return MenuBarAllowance(bundles: shown.union(remembered).union(running.keys).subtracting(hidden).union([own]), system: system)
    }
}

/// 27 按宽度从右往左放图标，放不下的连辅助功能对象都没有，无法点击。
/// 系统的菜单栏限制可以只显示指定应用的图标，其他图标直接隐藏，不占位置，也不出现「更多图标」。
/// 收起时用它隐藏收纳区。点击收起的图标时临时改用另一份名单，结束后恢复。
/// 限制随连接存在，modaBar 退出或崩溃时系统会自动恢复。接口未公开，缺失或被拒绝时按原有流程处理。
@MainActor
final class MenuBarRoom {
    static let shared = MenuBarRoom()
    /// 系统拒绝了限制请求，收起需要改用宽分隔。
    nonisolated static let refused = Notification.Name("modaBar.menuBarRoomRefused")
    static let settleTime: TimeInterval = 0.7
    /// 图标到位约 0.8 秒后才收得到点击，过早点击会丢失。
    static let readyTime: TimeInterval = 1.0

    private var lock: NSObject?
    private var current: MenuBarAllowance?
    /// 收起期间一直生效的名单。
    private(set) var base: MenuBarAllowance?
    private(set) var isHeld = false
    private var releasedAt: TimeInterval?
    private var heldAt: TimeInterval = 0
    private let activate: @MainActor (MenuBarAllowance) -> NSObject?
    private let now: () -> TimeInterval

    var allowed: Set<String> { current?.bundles ?? [] }

    /// 释放后图标会陆续回位，此时扫描会漏读，需要先等这么久。
    var settling: Duration {
        guard let releasedAt else { return .zero }
        return .milliseconds(Int(max(0, Self.settleTime - (now() - releasedAt)) * 1000))
    }

    /// 点击前还需要等多久。图标刚放出和刚恢复时都一样。
    var warming: Duration {
        guard let start = isHeld ? heldAt : releasedAt else { return .zero }
        return .milliseconds(Int(max(0, Self.readyTime - (now() - start)) * 1000))
    }

    init(
        activate: @escaping @MainActor (MenuBarAllowance) -> NSObject? = MenuBarRoom.restrict,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.activate = activate
        self.now = now
    }

    func fold(_ allowance: MenuBarAllowance) -> Bool {
        base = allowance
        if isHeld || apply(allowance) { return true }
        base = nil
        return false
    }

    func unfold() {
        guard base != nil else { return }
        base = nil
        if !isHeld { _ = apply(nil) }
    }

    func hold(_ bundles: [String]) -> Bool { hold(MenuBarAllowance(bundles: Set(bundles))) }

    func hold(_ next: MenuBarAllowance) -> Bool {
        if isHeld, current == next { return true }
        guard apply(next) else { return false }
        isHeld = true
        heldAt = now()
        return true
    }

    /// 图标越多，到位越慢，点击等待从真正到位时算起。
    func arrived() { if isHeld { heldAt = now() } }

    func release() {
        guard isHeld else { return }
        isHeld = false
        if !apply(base) {
            base = nil
            _ = apply(nil)
        }
    }

    private func apply(_ next: MenuBarAllowance?) -> Bool {
        guard next != current else { return true }
        let old = lock
        let fresh = next.flatMap(activate)
        guard next == nil || fresh != nil else { return false }
        (lock, current) = (fresh, next)
        releasedAt = next == nil ? now() : nil
        let invalidate = NSSelectorFromString("invalidate")
        if let old, old.responds(to: invalidate) { old.perform(invalidate) }
        return true
    }

    /// 先保留常显图标，减少画面变化。仍放不下时只留目标。
    /// 嵌套在主应用里的辅助程序，系统可能按主应用识别，两者都放行。
    nonisolated static func plans(target: String, visible: [MenuEntry], own: String,
                                  owner: (String) -> String? = AppOwner.enclosingBundle) -> [[String]] {
        guard !target.isEmpty, !["com.apple.MenuBarAgent", "com.apple.controlcenter"].contains(target) else { return [] }
        let strict = Set([own, target] + [owner(target)].compactMap { $0 })
        let shown = Set(visible.filter { $0.section == .visible && !$0.isOverflow }.map(\.bundlePrefix)).subtracting([""])
        let all = strict.union(shown).union(shown.compactMap(owner))
        return all == strict ? [strict.sorted()] : [all.sorted(), strict.sorted()]
    }

    /// 系统只按 Bundle ID 放行正常安装的应用。装在个人资源库里的辅助程序（如 iStat Menus、Setapp）按文件路径登记，
    /// 限制期间反而会被隐藏。
    nonisolated static func honors(_ url: URL?, home: String = NSHomeDirectory()) -> Bool {
        url?.path.hasPrefix(home + "/") != true
    }

    /// 常驻图标不能误藏，只认确定会被识别的位置。
    nonisolated static func recognizes(_ url: URL) -> Bool {
        url.path.hasPrefix("/Applications/") || url.path.hasPrefix("/System/")
    }

    /// 限制刚生效时，辅助功能树里还留着已隐藏图标的旧坐标，不能参与命中和重叠判断。
    func present(_ entries: [MenuEntry]) -> [MenuEntry] {
        guard isHeld else { return entries }
        return entries.filter { $0.isSystem || $0.isOverflow || allowed.contains($0.bundlePrefix) }
    }

    private typealias Allocate = @convention(c) (AnyClass, Selector) -> Unmanaged<NSObject>?
    private typealias Configure = @convention(c) (NSObject, Selector, NSArray, NSArray) -> Unmanaged<NSObject>?
    private typealias Activate = @convention(c) (NSObject, Selector, NSObject, @escaping @convention(block) @Sendable (NSError?) -> Void) -> Void

    static func restrict(_ allowance: MenuBarAllowance) -> NSObject? {
        guard #available(macOS 27, *),
              dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_NOW) != nil,
              let settings = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
              let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type else { return nil }
        let alloc = NSSelectorFromString("alloc")
        let configure = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
        let activate = NSSelectorFromString("activateWithConfiguration:completionHandler:")
        guard settings.instancesRespond(to: configure), assertion.instancesRespond(to: activate),
              assertion.instancesRespond(to: NSSelectorFromString("invalidate")),
              let allocate = settings.method(for: alloc), let configureCall = settings.instanceMethod(for: configure),
              let activateCall = assertion.instanceMethod(for: activate),
              let blank = unsafeBitCast(allocate, to: Allocate.self)(settings, alloc)?.takeUnretainedValue(),
              let configuration = unsafeBitCast(configureCall, to: Configure.self)(
                  blank, configure, allowance.system.sorted() as NSArray, allowance.bundles.sorted() as NSArray)?.takeRetainedValue() else { return nil }
        let lock = assertion.init()
        unsafeBitCast(activateCall, to: Activate.self)(lock, activate, configuration) { @Sendable error in
            guard let error else { return }
            let reason = "\(error.domain) \(error.code)"
            Task { @MainActor in
                DiagnosticsCenter.shared.log(level: .warning, category: "click", event: "menu_bar_room_failed", fields: ["reason": reason])
                NotificationCenter.default.post(name: refused, object: nil)
            }
        }
        return lock
    }
}
