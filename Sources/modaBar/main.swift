import AppKit
import CoreText

// 登录项与更新程序可能同时拉起应用。文件描述符随进程退出释放，包括异常退出。
if let id = Bundle.main.bundleIdentifier,
   let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
    let directory = caches.appendingPathComponent(id, isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let lock = open(directory.appendingPathComponent("instance.lock").path,
                    O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
    if lock < 0 && errno == EWOULDBLOCK { exit(0) }
}

if let font = Bundle.main.url(forResource: "Outfit", withExtension: "ttf") {
    CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { BarController() }
application.delegate = controller
application.run()
