import AppKit
import ScreenCaptureKit

enum MenuIconStyle: String {
    case menuBar, application

    func usesOriginals(canCapture: Bool) -> Bool {
        self == .menuBar && canCapture
    }
}

struct MenuArtwork {
    let image: NSImage
    let lightGlyph: Bool

    init?(pixels: CGImage, size: CGSize) {
        // 用预乘透明度的缩略图估算笔画亮度。跳过溢出或切屏时的空白裁片。
        let side = 12
        guard let sample = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = sample.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(sample) {} }
        sample.interpolationQuality = .high
        sample.draw(pixels, in: CGRect(x: 0, y: 0, width: side, height: side))
        var alpha = 0
        var brightness = 0
        for index in stride(from: 0, to: side * side * 4, by: 4) {
            alpha += Int(bytes[index + 3])
            brightness += Int(bytes[index]) + 2 * Int(bytes[index + 1]) + Int(bytes[index + 2])
        }
        guard alpha > 0 else { return nil }
        lightGlyph = brightness > 2 * alpha
        image = NSImage(cgImage: pixels, size: size)
    }

    @MainActor static func capture(_ entries: [MenuEntry], in region: CGRect) async -> [UUID: MenuArtwork] {
        let visible = entries.filter { !$0.obscured && !$0.isOverflow }
        guard CGPreflightScreenCaptureAccess(), !Task.isCancelled,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: region.midX, y: region.midY)) }),
              !visible.isEmpty else { return [:] }
        let area = visible.reduce(CGRect.null) { $0.union($1.frame) }.intersection(region)
        guard area.width > 1, area.height > 1, area.height <= 72 else { return [:] }
        // 新版系统合成整条菜单栏，旧版还会将状态项列为独立窗口。
        let statusItems = content.windows.filter {
            $0.windowLayer == NSWindow.Level.statusBar.rawValue && $0.frame.intersects(area)
                && $0.owningApplication?.processID != getpid()
        }
        let filter = SCContentFilter(display: display, including: statusItems)
        filter.includeMenuBar = true
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        let background = CGColor.clear
        defer { withExtendedLifetime(background) {} }
        config.backgroundColor = background
        config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              !Task.isCancelled else { return [:] }
        var result: [UUID: MenuArtwork] = [:]
        for item in visible {
            let rect = item.frame.intersection(area)
            guard rect.width > 4, rect.height > 4 else { continue }
            let crop = CGRect(x: (rect.minX - area.minX) * scale, y: (rect.minY - area.minY) * scale,
                              width: rect.width * scale, height: rect.height * scale)
            if let pixels = image.cropping(to: crop) {
                result[item.id] = MenuArtwork(pixels: pixels, size: rect.size)
            }
        }
        return result
    }
}
