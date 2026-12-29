import AppKit

extension CGRect {
    // AppKit 原点在左下，指针推到顶部时 y 恰好等于 maxY。共享边界归下方屏幕。
    func containsPointer(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x < maxX && point.y > minY && point.y <= maxY
    }
}

enum HoverSource: String, CaseIterable, Codable {
    case off, arrow, top, both

    var usesTop: Bool { self == .top || self == .both }
    var usesArrow: Bool { self == .arrow || self == .both }
}

enum TopStyle: String, CaseIterable, Codable {
    case invisible, handle, notch

    var title: String {
        switch self {
        case .invisible: tr("隐形")
        case .handle: tr("极简横条")
        case .notch: tr("虚拟刘海")
        }
    }
}

enum NotchPolicy: String, CaseIterable, Codable {
    case automatic, split, always

    var title: String {
        switch self {
        case .automatic: tr("智能避让")
        case .split: tr("分区共存")
        case .always: tr("始终启用")
        }
    }
}

struct HoverSettings: Codable, Equatable {
    var source: HoverSource = .both
    var style: TopStyle = .handle
    var policy: NotchPolicy = .automatic

    func yieldsCenter(otherApp: Bool) -> Bool {
        policy == .split || (policy == .automatic && otherApp)
    }

    func topRegion(on display: Display, otherApp: Bool) -> CGRect? {
        guard source.usesTop else { return nil }
        if policy == .split { return display.splitRegion }
        return yieldsCenter(otherApp: otherApp) ? nil : display.notchRegion
    }
}

enum NotchApp {
    static func matches(bundleID: String?, name: String?) -> Bool {
        let known = ["theboringteam.boringnotch", "iordv.droppy", "com.henrikruscon.alcove", "com.tweety.mediamate"]
        if let bundleID, known.contains(bundleID.lowercased()) { return true }
        // 其他发行渠道的标识可能不同，只接受完整应用名，排除辅助进程。
        let names = ["boringnotch", "the boring notch", "boring notch", "droppy", "alcove", "mediamate",
                     "onenotch", "notchnook", "dynamiclake", "dynamiclake pro", "notchdrop"]
        return name.map { names.contains($0.lowercased()) } ?? false
    }
}

enum HoverZone: Equatable {
    case arrow, top
}

struct HoverZoneKey: Equatable {
    let displayID: String
    let zone: HoverZone
}

struct HoverTarget: Equatable {
    let displayID: String
    let zone: HoverZone
    let region: CGRect

    var zoneKey: HoverZoneKey { HoverZoneKey(displayID: displayID, zone: zone) }

    func contains(_ point: CGPoint, drawer: CGRect) -> Bool {
        if region.containsPointer(point) || drawer.containsPointer(point) { return true }
        // 只连接入口和面板之间的空隙，避免整个菜单栏都阻止收起。
        let bridge = CGRect(x: min(region.minX, drawer.minX), y: drawer.maxY,
                            width: max(region.maxX, drawer.maxX) - min(region.minX, drawer.minX),
                            height: max(0, region.minY - drawer.maxY))
        return bridge.containsPointer(point)
    }
}

extension Display {
    var notchRegion: CGRect {
        let fallback = min(hasCutout ? 180 : 152, frame.width * 0.3) / 2
        let left = leftArea.flatMap { $0.isEmpty ? nil : $0.maxX } ?? frame.midX - fallback
        let right = rightArea.flatMap { $0.isEmpty ? nil : $0.minX } ?? frame.midX + fallback
        let valid = hasCutout && left < right && left >= frame.minX && right <= frame.maxX
        let height = barHeight + (hasCutout ? 5 : 0)
        return CGRect(x: valid ? left : frame.midX - fallback, y: frame.maxY - height,
                      width: valid ? right - left : fallback * 2, height: height)
    }

    var splitRegion: CGRect {
        CGRect(x: min(notchRegion.maxX + 12, frame.maxX - 96), y: menuRegion.minY, width: 64, height: barHeight)
    }

    // 窄屏的箭头或应用菜单会占到屏幕中央。中央入口挪到两者之间的空位，放不下时不提供顶部入口。
    // 屏幕共享等胶囊排在箭头左侧，同样要避开。
    func freeTopRegion(_ region: CGRect, menuEnd: CGFloat?, arrowX: CGFloat?, transientX: CGFloat? = nil) -> CGRect? {
        if hasCutout && region == notchRegion { return region }
        let left = max(frame.minX, menuEnd.map { $0 + 4 } ?? frame.minX)
        let right = min(frame.maxX, arrowX.map { $0 - 14 } ?? frame.maxX, transientX.map { $0 - 4 } ?? frame.maxX)
        if region.minX >= left && region.maxX <= right { return region }
        let width = min(region.width, right - left)
        // 刘海右侧的分区入口有固定含义，不移动。
        guard !hasCutout, region == notchRegion, width >= 64 else { return nil }
        return CGRect(x: min(max(region.minX, left), right - width), y: region.minY, width: width, height: region.height)
    }

    func arrowRegion(anchor: CGRect?, displays: [Display]) -> CGRect? {
        guard let anchor, let x = anchorX(anchor, displays: displays) else { return nil }
        let width = max(32, anchor.width + 6)
        return CGRect(x: x - width / 2, y: menuRegion.minY, width: width, height: barHeight)
    }

    func hoverTarget(at point: CGPoint, anchor: CGRect?, displays: [Display], settings: HoverSettings,
                     otherApp: Bool, menuEnd: CGFloat? = nil, transientX: CGFloat? = nil) -> HoverTarget? {
        if settings.source.usesArrow, let region = arrowRegion(anchor: anchor, displays: displays) {
            if region.containsPointer(point) { return HoverTarget(displayID: id, zone: .arrow, region: region) }
        }
        guard let region = settings.topRegion(on: self, otherApp: otherApp),
              let top = freeTopRegion(region, menuEnd: menuEnd, arrowX: anchorX(anchor, displays: displays),
                                      transientX: transientX),
              top.containsPointer(point) else { return nil }
        return HoverTarget(displayID: id, zone: .top, region: top)
    }
}

struct HoverTracker {
    private var candidate: HoverZoneKey?
    private var enteredAt: TimeInterval?
    private var leftAt: TimeInterval?

    mutating func shouldOpen(_ target: HoverTarget?, now: TimeInterval, delay: Int) -> Bool {
        let key = target?.zoneKey
        if candidate != key {
            candidate = key
            enteredAt = target == nil ? nil : now
        }
        guard let enteredAt, now - enteredAt >= Double(delay) / 1000 else { return false }
        self.enteredAt = nil
        return true
    }

    mutating func suppress(_ target: HoverTarget?) {
        candidate = target?.zoneKey
        enteredAt = nil
        leftAt = nil
    }

    mutating func shouldClose(inside: Bool, now: TimeInterval, delay: Int) -> Bool {
        if inside || delay == 0 { leftAt = nil; return false }
        if let leftAt { return now - leftAt >= Double(delay) / 1000 }
        leftAt = now
        return false
    }
}
