import Foundation

// 展示状态和系统分隔项的宽度分开管理。面板可见时，系统栏仍然可以收起。
enum BarPresentation: Equatable {
    case folded
    case inline(Display?)
    case all(Display)
    case drawer(Display)
    case search(Display)
    case guide(Display)
    case activating(Display)

    var panelDisplay: Display? {
        switch self {
        case .drawer(let display), .search(let display), .guide(let display), .activating(let display): display
        default: nil
        }
    }

    var inlineDisplay: Display? {
        if case .inline(let display) = self { return display }
        return nil
    }

    var isDrawer: Bool {
        if case .drawer = self { return true }
        return false
    }

    var isGuide: Bool {
        if case .guide = self { return true }
        return false
    }

    var showsAll: Bool {
        if case .all = self { return true }
        return false
    }

    var isActivating: Bool {
        if case .activating = self { return true }
        return false
    }

    func shouldExpand(on display: Display) -> Bool {
        if self == .folded { return true }
        guard let panelDisplay, !isActivating else { return false }
        return panelDisplay.id != display.id
    }
}
