import AppKit
import Foundation

/// Explicit finite state machine owning presentation state and global/local event monitor lifecycle.
@MainActor
final class PresentationCoordinator: ObservableObject {
    @Published private(set) var presentation: BarPresentation = .inline(nil)
    @Published private(set) var activeHover: HoverTarget?
    @Published private(set) var pinned = false
    @Published var contextMenuVisible = false

    private var mouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var escapeMonitor: Any?
    private var localEscapeMonitor: Any?

    var folded: Bool { presentation == .folded }
    var panelDisplay: Display? { presentation.panelDisplay }
    var inlineDisplay: Display? { presentation.inlineDisplay }
    var usingDrawer: Bool { presentation.isDrawer }
    var guideOnly: Bool { presentation.isGuide }
    var showsAll: Bool { presentation.showsAll }
    var isActivating: Bool { presentation.isActivating }

    var activePanelMonitorCount: Int {
        [mouseMonitor, localMouseMonitor, escapeMonitor, localEscapeMonitor].compactMap({ $0 }).count
    }

    var anchorCloseTitle: String? {
        switch presentation {
        case .drawer: tr("收起第二菜单栏")
        case .search, .guide: tr("关闭并收起")
        default: nil
        }
    }

    static func shouldDismissOnOutsideClick(
        pinned: Bool,
        contextMenuVisible: Bool,
        awaitingGrant: Bool,
        organizerBusy: Bool = false
    ) -> Bool {
        !pinned && !contextMenuVisible && !awaitingGrant && !organizerBusy
    }

    func setPresentation(_ next: BarPresentation) {
        presentation = next
    }

    func setPinned(_ value: Bool) {
        pinned = value
    }

    func togglePin() {
        pinned.toggle()
    }

    func setHover(_ target: HoverTarget?) {
        activeHover = target
    }

    func transition(
        to next: BarPresentation,
        hover: HoverTarget? = nil,
        cleanup: () -> Void,
        installMonitors: () -> Void
    ) -> Bool {
        let wasGuide = presentation.isGuide
        cleanup()
        removePanelMonitors()
        activeHover = hover
        pinned = false
        presentation = next
        switch next {
        case .folded, .inline(nil):
            break
        default:
            installMonitors()
        }
        return wasGuide && !next.isGuide
    }

    func removePanelMonitors() {
        for monitor in [mouseMonitor, localMouseMonitor, escapeMonitor, localEscapeMonitor].compactMap({ $0 }) {
            NSEvent.removeMonitor(monitor)
        }
        mouseMonitor = nil
        localMouseMonitor = nil
        escapeMonitor = nil
        localEscapeMonitor = nil
    }

    func installPanelMonitors(
        onEscape: @escaping @MainActor () -> Void,
        onOutsideClick: @escaping @MainActor () -> Bool,
        onLocalClick: @escaping @MainActor (NSEvent) -> NSEvent?
    ) {
        removePanelMonitors()
        if panelDisplay == nil || usingDrawer || isActivating {
            escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 {
                    Task { @MainActor in onEscape() }
                }
            }
        }
        if panelDisplay == nil || isActivating {
            localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 && self?.contextMenuVisible == false {
                    onEscape()
                }
                return event
            }
        }
        guard !isActivating else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            _ = onOutsideClick()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { event in
            onLocalClick(event)
        }
    }

    func installMonitorsForTesting(presentation next: BarPresentation) {
        presentation = next
        installPanelMonitors(
            onEscape: {},
            onOutsideClick: { false },
            onLocalClick: { $0 }
        )
    }

    func clearMonitorsForTesting() {
        removePanelMonitors()
    }
}
