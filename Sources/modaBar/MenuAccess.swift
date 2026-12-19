import ModaPermissions

typealias MenuAccess = AccessibilityAccess

extension AccessibilityAccess {
    var menuTitle: String {
        switch self {
        case .basic: tr("基础模式")
        case .limited: tr("仅部分 App")
        case .full: tr("已完整授权")
        }
    }
}
