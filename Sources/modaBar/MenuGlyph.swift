import SwiftUI

struct MenuGlyph: View {
    let entry: MenuEntry
    let artwork: MenuArtwork?
    let style: MenuIconStyle
    let width: CGFloat
    let height: CGFloat
    let symbolSize: CGFloat
    var magnification: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if style != .application, let artwork {
                let glyph = artwork.image(isDark: colorScheme == .dark)
                Image(nsImage: glyph)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: min(width, glyph.size.width * magnification),
                           height: min(height, glyph.size.height * magnification))
            } else if let symbol = entry.reading?.symbol ?? entry.systemSymbol {
                Image(systemName: symbol).font(.system(size: symbolSize, weight: .medium))
            } else if let icon = entry.icon {
                Image(nsImage: icon).renderingMode(.original).resizable().interpolation(.high)
                    .scaledToFit().frame(width: height, height: height)
            } else {
                Image(systemName: "app.dashed").font(.system(size: symbolSize))
            }
        }
        // 在显示时去色，原图和带颜色的状态标记仍完整保存在缓存中。
        .saturation(style == .monochrome ? 0 : 1)
    }
}
