import AppKit

@MainActor
final class StatusStrip: NSObject {
    private var items: [NSStatusItem] = []
    private var plan: DividerPlan?
    private(set) var folded = false
    private(set) var anchor: NSStatusItem?
    private var marker: NSStatusItem?
    var onClick: ((NSEvent?) -> Void)?

    var anchorFrame: CGRect? { anchor?.button?.window?.frame }
    var markerFrame: CGRect? { marker?.button?.window?.frame }

    func prepare(displays: [Display]) {
        let modern: Bool
        if #available(macOS 27, *) { modern = true } else { modern = false }
        let next = DividerPlan(displays: displays, modern: modern)
        guard next != plan else { return }
        plan = next
        let count = next.count + 1
        if items.count > count {
            for item in items.dropFirst(count) { NSStatusBar.system.removeStatusItem(item) }
            items.removeLast(items.count - count)
        }
        while items.count < count {
            let index = items.count
            let name = "modaBar.\(index)"
            let key = "NSStatusItem Preferred Position " + name
            if UserDefaults.standard.object(forKey: key) == nil {
                // 只写本应用首次放置的参考位置。后续 ⌘ 拖动由系统保存。
                let initial = UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position modaBar.0") as? Int
                    ?? (displays.contains(where: \.hasCutout) ? 278 : 405)
                UserDefaults.standard.set(initial + index, forKey: key)
            }
            let item = NSStatusBar.system.statusItem(withLength: index == 0 ? 16 : 2)
            item.autosaveName = name
            item.isVisible = true
            if let button = item.button {
                button.target = self
                button.action = #selector(click)
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.setAccessibilityIdentifier(name)
            }
            items.append(item)
        }
        anchor = items.first
        marker = items.last
        folded = false
        draw()
    }

    func remove() {
        for item in items { NSStatusBar.system.removeStatusItem(item) }
        items.removeAll()
        anchor = nil
        marker = nil
        folded = false
        plan = nil
    }

    // 所有分隔项都可以 ⌘ 拖动，始终保留最右一项作为重新展开的入口。
    func syncOrder() {
        guard !folded, !items.isEmpty else { return }
        let placed = items.compactMap { item -> (NSStatusItem, CGRect)? in
            guard let window = item.button?.window, window.screen != nil, window.frame.width > 0 else { return nil }
            return (item, window.frame)
        }
        guard placed.count == items.count, let first = placed.first,
              placed.allSatisfy({ abs($0.1.midY - first.1.midY) < 3 }) else { return }
        let ordered = placed.sorted { $0.1.midX > $1.1.midX }
        if anchor !== ordered.first?.0 || marker !== ordered.last?.0 {
            anchor = ordered.first?.0
            marker = ordered.last?.0
            draw()
        }
    }

    func setFolded(_ value: Bool) {
        guard !items.isEmpty, value != folded else { return }
        if value { syncOrder() }
        folded = value
        draw()
    }

    private func draw() {
        guard let plan else { return }
        for item in items {
            guard let button = item.button else { continue }
            let title: String
            if item === anchor {
                item.length = 16
                title = folded ? "展开收纳区" : "收起左侧图标"
                let symbol = folded ? "chevron.left" : "chevron.right"
                let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                button.image = image?.withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
                button.toolTip = "modaBar · " + title + "，右键打开菜单"
            } else if folded {
                title = "展开收纳区"
                button.image = nil
                button.toolTip = nil
                item.length = plan.length
            } else {
                let edge = item === marker
                title = edge ? "收纳区分隔线，按住 ⌘ 拖动图标到左边" : "分隔点"
                item.length = edge ? 5 : 2
                button.image = Self.separator(edge: edge)
                button.toolTip = title
            }
            button.setAccessibilityLabel(title)
        }
    }

    private static func separator(edge: Bool) -> NSImage {
        let size = NSSize(width: 2, height: edge ? 14 : 2)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.withAlphaComponent(edge ? 0.75 : 0.45).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    @objc private func click() {
        let event = NSApp.currentEvent
        if event?.modifierFlags.contains(.command) == true { return }
        onClick?(event)
    }
}
