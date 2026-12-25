import AppKit

enum MenuSection: String, CaseIterable, Codable {
    case visible, drawer, hidden

    var title: String {
        switch self {
        case .visible: tr("常驻区")
        case .drawer: tr("收纳区")
        case .hidden: tr("始终隐藏")
        }
    }

    var symbol: String {
        switch self {
        case .visible: "pin"
        case .drawer: "tray"
        case .hidden: "eye.slash"
        }
    }

    static func validHidden(_ hidden: CGFloat?, leftOf divider: CGFloat?) -> CGFloat? {
        guard let divider, let hidden, hidden < divider else { return nil }
        return hidden
    }

    static func location(x: CGFloat, divider: CGFloat?, hidden: CGFloat?) -> MenuSection {
        guard let divider, x < divider else { return .visible }
        if let hidden, x < hidden { return .hidden }
        return .drawer
    }
}

enum StatModule: String, CaseIterable {
    case cpu, sensors, disks, battery, memory, network, weather, combined, time, gpu, fans

    var label: String { tr(labelKey) }

    func matchesSearch(_ query: String) -> Bool {
        labelKey.localizedStandardContains(query) || AppLocale.englishString(labelKey).localizedStandardContains(query)
    }

    var labelKey: String {
        switch self {
        case .cpu: "CPU 占用"
        case .sensors: "温度"
        case .disks: "磁盘"
        case .battery: "电池"
        case .memory: "内存压力"
        case .network: "网络"
        case .weather: "天气"
        case .combined: "综合"
        case .time: "时钟"
        case .gpu: "GPU 占用"
        case .fans: "风扇"
        }
    }

    static let channels = ["com.bjango.istatmenus.status", "com.bjango.istatmenus-setapp.status"]

    static func alternateKey(_ key: String) -> String? {
        let parts = key.split(separator: "/")
        guard parts.count == 2, channels.contains(String(parts[0])),
              let other = channels.first(where: { $0 != parts[0] }), StatModule(rawValue: String(parts[1])) != nil else { return nil }
        return other + "/" + parts[1]
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .sensors: "thermometer.medium"
        case .disks: "internaldrive"
        case .battery: "battery.75percent"
        case .memory: "memorychip"
        case .network: "arrow.up.arrow.down"
        case .weather: "cloud.sun"
        case .combined: "chart.bar.xaxis"
        case .time: "clock"
        case .gpu: "display"
        case .fans: "fan"
        }
    }

    static func identify(identifier: String, title: String) -> StatModule? {
        if let token = identifier.lowercased().split(separator: ".").last,
           let module = StatModule(rawValue: String(token)) { return module }
        let text = title.lowercased()
        func matches(_ words: String...) -> Bool { words.contains(where: text.contains) }
        // 天气、传感器与 CPU 都可能含有温度或百分比，先匹配语义再看单位。
        if matches("combined", "综合", "组合", "合并") { return .combined }
        if matches("currently", "weather", "high of", "chance of", "天气", "气温", "降雨") { return .weather }
        if matches("battery", "charging", "电池", "充电") { return .battery }
        if matches("upload", "download", "network", "上传", "下载", "上行", "下行", "网络", "b/s") { return .network }
        if matches("memory", "ram ", "内存", "記憶體") { return .memory }
        if matches("available", "disk", "volume", "free space", "磁盘", "硬盘", "可用") { return .disks }
        if matches("rpm", "fan ", "风扇") { return .fans }
        if matches("°", "℃", "℉", "temp", "sensor", "温度", "传感器") { return .sensors }
        if matches("gpu", "图形处理器") { return .gpu }
        if matches("cpu", "processor", "处理器") { return .cpu }
        if matches("clock", "time", "时钟", "日期") { return .time }
        return nil
    }
}

enum DisplayTopology: String, CaseIterable, Codable, Hashable, Sendable {
    case builtIn
    case external

    var title: String {
        switch self {
        case .builtIn: tr("内建屏布局")
        case .external: tr("外接屏布局")
        }
    }

    var symbol: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .external: "display"
        }
    }

    static func current(for displays: [Display]) -> DisplayTopology {
        displays.contains(where: { !$0.builtIn }) ? .external : .builtIn
    }
}

struct TopologyLayouts: Codable, Equatable {
    var layouts: [DisplayTopology: IconLayout] = [:]

    subscript(_ topology: DisplayTopology) -> IconLayout? {
        get { layouts[topology] }
        set { layouts[topology] = newValue }
    }

    mutating func removeTransientItems() {
        for topology in DisplayTopology.allCases {
            layouts[topology]?.removeTransientItems()
        }
    }
}

struct LayoutMove: Equatable {
    let key: String
    let section: MenuSection
    let before: String?
}

struct IconLayout: Codable, Equatable {
    var order: [MenuSection: [String]] = [:]
    var newItems: MenuSection? = .drawer
    var arranged: Set<String> = []

    func keys(in section: MenuSection) -> [String] { order[section] ?? [] }

    func section(of key: String) -> MenuSection? {
        MenuSection.allCases.first { keys(in: $0).contains(key) }
    }

    // 0.8.7 及更早版本会把系统的溢出按钮和临时胶囊当成普通图标存下来。
    mutating func removeTransientItems() {
        func transient(_ key: String) -> Bool {
            ["menu-bar-overflow-indicator", "live-activity-pill-", "av-module-pill-"].contains {
                key.hasPrefix("com.apple.MenuBarAgent/" + $0)
            }
        }
        order = order.mapValues { $0.filter { !transient($0) } }
        arranged = arranged.filter { !transient($0) }
    }

    // 发行渠道切换只迁移同一模块。两个版本同时运行时仍按各自的进程与完整标识区分。
    mutating func migrateModules(_ entries: [MenuEntry]) {
        let online = Set(entries.map(\.key))
        for item in entries where item.canMove && item.stat != nil {
            guard section(of: item.key) == nil, let old = StatModule.alternateKey(item.key),
                  !online.contains(old), let section = section(of: old),
                  let index = order[section]?.firstIndex(of: old) else { continue }
            order[section]?[index] = item.key
            if arranged.remove(old) != nil { arranged.insert(item.key) }
        }
    }

    // 系统溢出时分隔线本身也可能被折叠。此时优先采用上次确认的分区与次序。
    func resolved(_ entries: [MenuEntry]) -> [MenuEntry] {
        guard entries.contains(where: { $0.isOverflow || $0.obscured }) else { return entries }
        var result = entries
        for i in result.indices {
            guard result[i].canMove, let saved = section(of: result[i].key) else { continue }
            result[i].inDrawer = saved != .visible
            result[i].alwaysHidden = saved == .hidden
        }
        for section in MenuSection.allCases {
            let keys = keys(in: section)
            let slots = result.indices.filter { result[$0].canMove && keys.contains(result[$0].key) }
            let ordered = slots.map { result[$0] }.sorted {
                (keys.firstIndex(of: $0.key) ?? keys.count) < (keys.firstIndex(of: $1.key) ?? keys.count)
            }
            for (i, entry) in zip(slots, ordered) { result[i] = entry }
        }
        return result
    }

    // 27 在空间不足时只放出最靠右的一部分图标，其余图标连辅助功能对象都没有。按上次的布局补回仍在运行的应用。
    // 没有溢出时，缺少的项目说明应用已关闭图标，不能补。
    func omitted(from entries: [MenuEntry], running: [String: pid_t]) -> [MenuEntry] {
        guard entries.contains(where: { $0.isOverflow || $0.obscured }) else { return [] }
        let live = Set(entries.map(\.key))
        return keys(in: .drawer).compactMap { key in
            let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            // 系统代理始终在运行，无法据此判断它的临时项目是否存在。
            guard !live.contains(key), parts.count == 2, let pid = running[parts[0]],
                  !["com.apple.MenuBarAgent", "com.apple.controlcenter"].contains(parts[0]) else { return nil }
            let reading = LiveReadingRegistry.shared.provider(forBundleIdentifier: parts[0])?
                .identify(bundleIdentifier: parts[0], identifier: parts[1], title: "")
            return MenuEntry(id: MenuEntry.stableID(key), pid: pid, name: NSRunningApplication(processIdentifier: pid).flatMap(AppOwner.name(of:)) ?? parts[0],
                             systemSymbol: MenuReader.systemSymbol(bundle: parts[0], identifier: parts[1]) ?? reading?.symbol,
                             frame: .zero, element: AXUIElementCreateApplication(pid), isOverflow: false, inDrawer: true,
                             key: key, canMove: true, reading: reading, omitted: true)
        }
    }

    // 去掉系统溢出按钮，并把略掉的图标按保存的次序插回收纳区。已有项目的次序不变，避免覆盖尚未同步的拖动。
    func completed(_ entries: [MenuEntry], running: [String: pid_t], unseenOmitted: [MenuEntry] = []) -> [MenuEntry] {
        var result = entries.filter { !$0.isOverflow }
        let saved = keys(in: .drawer)
        for item in omitted(from: entries, running: running).reversed() {
            let following = saved.drop { $0 != item.key }.dropFirst()
            let next = following.lazy.compactMap { key in result.firstIndex { $0.key == key && $0.section == .drawer } }.first
            result.insert(item, at: next ?? result.lastIndex { $0.section == .drawer }.map { $0 + 1 } ?? 0)
        }
        if entries.contains(where: { $0.isOverflow || $0.obscured }), newItems != .hidden, !unseenOmitted.isEmpty {
            let presentKeys = Set(result.map(\.key))
            let presentBundles = Set(result.compactMap { $0.key.split(separator: "/").first.map(String.init) })
            let presentPIDs = Set(result.map(\.pid))
            let layoutBundles = Set(order.values.joined().compactMap { $0.split(separator: "/").first.map(String.init) })
            let extras = unseenOmitted.filter { item in
                let bundle = item.key.split(separator: "/").first.map(String.init) ?? ""
                return !presentKeys.contains(item.key)
                    && !presentBundles.contains(bundle)
                    && !layoutBundles.contains(bundle)
                    && !presentPIDs.contains(item.pid)
            }
            if !extras.isEmpty {
                let insertAt = result.lastIndex { $0.section == .drawer }.map { $0 + 1 } ?? 0
                result.insert(contentsOf: extras, at: insertAt)
            }
        }
        return result
    }

    // 保留暂时退出的项目及其相对位置。只有系统回读成功后才保存拖动结果。
    mutating func remember(_ move: LayoutMove) {
        for section in MenuSection.allCases { order[section]?.removeAll { $0 == move.key } }
        var group = keys(in: move.section)
        let index = move.before.flatMap { group.firstIndex(of: $0) } ?? group.count
        group.insert(move.key, at: index)
        order[move.section] = group
    }

    mutating func merge(_ entries: [MenuEntry], applyDefault: Bool) {
        migrateModules(entries)
        let known = Set(order.values.joined())
        for item in entries.reversed() where item.canMove && !known.contains(item.key) {
            let target = applyDefault && !item.isSystem ? newItems ?? item.section : item.section
            let next = entries.first { $0.frame.minX > item.frame.minX && $0.section == target && keys(in: target).contains($0.key) }
            remember(LayoutMove(key: item.key, section: target, before: next?.key))
        }
    }

    func placement(of key: String, available: Set<String>) -> LayoutMove? {
        guard let section = section(of: key) else { return nil }
        let list = keys(in: section)
        guard let index = list.firstIndex(of: key) else { return nil }
        let next = list.dropFirst(index + 1).first(where: available.contains)
        return LayoutMove(key: key, section: section, before: next)
    }

    mutating func adopt(_ entries: [MenuEntry]) {
        for section in MenuSection.allCases {
            let current = entries.filter { $0.canMove && $0.section == section }.map(\.key)
            var next: String?
            for key in current.reversed() {
                remember(LayoutMove(key: key, section: section, before: next))
                next = key
            }
        }
    }
}
