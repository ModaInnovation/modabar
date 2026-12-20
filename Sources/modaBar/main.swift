import AppKit
import ModaAppCore
import ModaDesign

ModaTheme.registerBrandFont()
ModaLocale.registerAllModuleLocalizations()

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { BarController() }
application.delegate = controller
application.run()
