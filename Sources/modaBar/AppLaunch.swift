import AppKit

enum AppLaunch {
    case interactive, background

    init(event: NSAppleEventDescriptor?) {
        let source = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        let background = source == keyAELaunchedAsLogInItem || source == keyAELaunchedAsServiceItem
        self = background ? .background : .interactive
    }

    // 启动事件到达后才能区分手动打开和登录项。此时还没有注册菜单栏和快捷键。
    @MainActor func claimInstance() -> Bool {
        guard let id = Bundle.main.bundleIdentifier,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return true }
        let directory = caches.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return claimInstance(at: directory.appendingPathComponent("instance.lock")) { reopenRunningCopy(id) }
    }

    func claimInstance(at url: URL, reopen: () -> Void) -> Bool {
        // 主实例保留文件描述符，锁随进程退出释放，包括异常退出。
        let lock = open(url.path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock < 0, errno == EWOULDBLOCK else { return true }
        if self == .interactive { reopen() }
        return false
    }

    // 同一 App 的不同路径可能被分别启动。按进程发送标准重开事件，旧版也能收到。
    @MainActor private func reopenRunningCopy(_ id: String) {
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
            $0 != .current && !$0.isTerminated && $0.processIdentifier > 0
        }
        guard let running = copies.first(where: \.isFinishedLaunching) ?? copies.first else { return }
        NSApp.yieldActivation(to: running)
        let target = NSAppleEventDescriptor(processIdentifier: running.processIdentifier)
        let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                            eventID: AEEventID(kAEReopenApplication), targetDescriptor: target,
                                            returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
        do {
            try reopen.sendEvent(options: [.noReply, .neverInteract], timeout: 1)
        } catch {
            DiagnosticsCenter.shared.log(
                level: .warning,
                category: "launch",
                event: "reopen_forward_failed",
                fields: DiagnosticRedaction.errorFields(error)
            )
            NSLog("modaBar 转交设置窗口请求失败：%@", error.localizedDescription)
        }
    }
}
