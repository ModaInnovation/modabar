import AppKit
import ModaDesign
import SwiftUI

typealias ViewState<Value> = SwiftUI.State<Value>
typealias Theme = ModaTheme

extension ModaTheme {
    static let appIcon: NSImage = NSImage(named: "modaBarMark") ?? NSApplication.shared.applicationIconImage
    static let coast = NSImage(named: "Coast")
}

struct Wallpaper: View {
    var body: some View {
        GeometryReader { geo in
            if let image = ModaTheme.coast {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            } else {
                ModaTheme.tint.opacity(0.10)
            }
        }.accessibilityHidden(true)
    }
}
