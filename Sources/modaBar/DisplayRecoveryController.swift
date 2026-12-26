import AppKit
import Foundation

/// 多屏与刘海恢复：根据屏幕变更类型决定完整恢复或仅刷新全屏状态。
@MainActor
final class DisplayRecoveryController {
    private(set) var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
    }

    func start(_ operation: @escaping @MainActor () async -> Void) {
        cancel()
        task = Task { @MainActor [weak self] in
            await operation()
            if let self, self.task?.isCancelled != true {
                self.task = nil
            }
        }
    }

    func replace(_ newTask: Task<Void, Never>?) {
        cancel()
        task = newTask
    }

    nonisolated static func action(
        trigger: BarController.ScreenChangeTrigger,
        previousDisplays: [Display],
        updatedDisplays: [Display]
    ) -> BarController.ScreenChangeAction {
        BarController.screenChangeAction(
            trigger: trigger,
            previousDisplays: previousDisplays,
            updatedDisplays: updatedDisplays
        )
    }

    nonisolated static func recoveryAction(
        canRefreshInSettings: Bool,
        organizerConfigured: Bool,
        hasRestorableKeys: Bool,
        topologyChanged: Bool,
        menuOpen: Bool,
        pressedMouseButtons: Int
    ) -> BarController.DisplayRecoveryAction {
        BarController.displayRecoveryAction(
            canRefreshInSettings: canRefreshInSettings,
            organizerConfigured: organizerConfigured,
            hasRestorableKeys: hasRestorableKeys,
            topologyChanged: topologyChanged,
            menuOpen: menuOpen,
            pressedMouseButtons: pressedMouseButtons
        )
    }
}
