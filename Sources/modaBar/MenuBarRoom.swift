import AppKit

/// 27 按宽度从右往左放图标，放不下的连辅助功能对象都没有，无法点击。
/// 系统的菜单栏限制可以临时只显示指定应用的图标，目标会在原来的次序中出现，不需要移动任何图标。
/// 限制随连接存在，modaBar 退出或崩溃时系统会自动恢复。接口未公开，缺失或被拒绝时按原有流程处理。
@MainActor
final class MenuBarRoom {
    static let shared = MenuBarRoom()
    static let settleTime: TimeInterval = 0.7
    /// 辅助功能很快就报告图标到位，但图标约 0.8 秒后才收得到点击，过早点击会丢失。
    static let readyTime: TimeInterval = 1.0

    private var lock: NSObject?
    private var releasedAt: TimeInterval?
    private var heldAt: TimeInterval = 0
    private let activate: @MainActor ([String]) -> NSObject?
    private let now: () -> TimeInterval
    private(set) var allowed: Set<String> = []

    var isHeld: Bool { lock != nil }

    /// 释放后图标会陆续回位，此时扫描会漏读，需要先等这么久。
    var settling: Duration {
        guard let releasedAt else { return .zero }
        return .milliseconds(Int(max(0, Self.settleTime - (now() - releasedAt)) * 1000))
    }

    /// 点击前还需要等多久。
    var warming: Duration {
        guard isHeld else { return .zero }
        return .milliseconds(Int(max(0, Self.readyTime - (now() - heldAt)) * 1000))
    }

    init(
        activate: @escaping @MainActor ([String]) -> NSObject? = MenuBarRoom.restrict,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.activate = activate
        self.now = now
    }

    func hold(_ bundles: [String]) -> Bool {
        if isHeld, allowed == Set(bundles) { return true }
        release()
        guard let lock = activate(bundles) else { return false }
        self.lock = lock
        allowed = Set(bundles)
        releasedAt = nil
        heldAt = now()
        return true
    }

    func release() {
        guard let lock else { return }
        self.lock = nil
        allowed = []
        releasedAt = now()
        let invalidate = NSSelectorFromString("invalidate")
        if lock.responds(to: invalidate) { lock.perform(invalidate) }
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

    /// 限制刚生效时，辅助功能树里还留着已隐藏图标的旧坐标，不能参与命中和重叠判断。
    func present(_ entries: [MenuEntry]) -> [MenuEntry] {
        guard isHeld else { return entries }
        return entries.filter { $0.isSystem || $0.isOverflow || allowed.contains($0.bundlePrefix) }
    }

    private typealias Allocate = @convention(c) (AnyClass, Selector) -> Unmanaged<NSObject>?
    private typealias Configure = @convention(c) (NSObject, Selector, NSArray, NSArray) -> Unmanaged<NSObject>?
    private typealias Activate = @convention(c) (NSObject, Selector, NSObject, @escaping @convention(block) @Sendable (NSError?) -> Void) -> Void

    static func restrict(_ bundles: [String]) -> NSObject? {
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
              // 时钟、控制中心等系统图标按编号放行，未使用的编号会被忽略。
              let blank = unsafeBitCast(allocate, to: Allocate.self)(settings, alloc)?.takeUnretainedValue(),
              let configuration = unsafeBitCast(configureCall, to: Configure.self)(
                  blank, configure, Array(0..<32) as NSArray, bundles as NSArray)?.takeRetainedValue() else { return nil }
        let lock = assertion.init()
        unsafeBitCast(activateCall, to: Activate.self)(lock, activate, configuration) { @Sendable error in
            guard let error else { return }
            let reason = "\(error.domain) \(error.code)"
            Task { @MainActor in
                DiagnosticsCenter.shared.log(level: .warning, category: "click", event: "menu_bar_room_failed", fields: ["reason": reason])
            }
        }
        return lock
    }
}
