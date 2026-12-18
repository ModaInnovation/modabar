import AppKit
import CoreText

if let font = Bundle.main.url(forResource: "Outfit", withExtension: "ttf") {
    CTFontManagerRegisterFontsForURL(font as CFURL, .process, nil)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { BarController() }
application.delegate = controller
application.run()
