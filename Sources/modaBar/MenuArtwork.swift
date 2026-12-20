import AppKit
import ModaPermissions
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

    // 浅色界面只调整亮色的中性笔画，深色界面只提亮暗色的中性笔画。保留透明边缘、彩色通知角标和仪表颜色。
    let onLightSurface: NSImage
    let onDarkSurface: NSImage

    func image(isDark: Bool) -> NSImage {
        isDark ? onDarkSurface : onLightSurface
    }

    private static func recolorNeutral(
        _ source: CGImage,
        original image: NSImage,
        targetRGB: (Int, Int, Int),
        matches: (_ low: Int, _ high: Int, _ alpha: Int) -> Bool
    ) -> NSImage {
        let width = source.width
        let height = source.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            let alpha = Int(bytes[offset + 3])
            guard alpha > 0 else { continue }
            let low = Int(min(bytes[offset], bytes[offset + 1], bytes[offset + 2]))
            let high = Int(max(bytes[offset], bytes[offset + 1], bytes[offset + 2]))
            guard (high - low) * 5 < alpha, matches(low, high, alpha) else { continue }
            bytes[offset] = UInt8(alpha * targetRGB.0 / 255)
            bytes[offset + 1] = UInt8(alpha * targetRGB.1 / 255)
            bytes[offset + 2] = UInt8(alpha * targetRGB.2 / 255)
        }
        guard let output = context.makeImage() else { return image }
        return NSImage(cgImage: output, size: image.size)
    }

    private static func darken(_ source: CGImage, original image: NSImage) -> NSImage {
        recolorNeutral(source, original: image, targetRGB: (37, 41, 57)) { low, _, alpha in
            low * 2 > alpha
        }
    }

    private static func lighten(_ source: CGImage, original image: NSImage) -> NSImage {
        recolorNeutral(source, original: image, targetRGB: (242, 244, 248)) { _, high, alpha in
            high * 2 < alpha
        }
    }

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
        // 菜单栏图标两端有留白。动画中若笔画压到裁片边缘，坐标与画面可能还没同步。
        for x in [0, side - 1] {
            let occupied = (0..<side).filter { bytes[($0 * side + x) * 4 + 3] > 128 }
            if occupied.count >= 2 { return nil }
        }
        lightGlyph = brightness > 2 * alpha
        image = NSImage(cgImage: pixels, size: size)
        onLightSurface = lightGlyph ? Self.darken(pixels, original: image) : image
        onDarkSurface = lightGlyph ? image : Self.lighten(pixels, original: image)
    }

    private static func positions(_ items: [MenuEntry], region: CGRect) async -> [UUID: CGRect] {
        await Task.detached(priority: .userInitiated) {
            var positions: [UUID: CGRect] = [:]
            for item in items {
                guard let rect = item.currentFrame, !rect.isEmpty, region.contains(rect) else { continue }
                positions[item.id] = rect
            }
            return positions
        }.value
    }

    @MainActor static func capture(_ entries: [MenuEntry], in region: CGRect, retry: Bool = true) async -> [UUID: MenuArtwork] {
        // 动态项的图像仅用于行内过渡，第二栏仍按模块读取实时数据。
        let visible = entries.filter { !$0.obscured && !$0.isOverflow }
        guard ScreenCaptureAccess.preflight(), !Task.isCancelled,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: region.midX, y: region.midY)) }),
              !visible.isEmpty else { return [:] }
        let before = await positions(visible, region: region)
        let area = before.values.reduce(CGRect.null) { $0.union($1) }.intersection(region)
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
        let after = await positions(visible, region: region)
        guard !Task.isCancelled else { return [:] }
        var result: [UUID: MenuArtwork] = [:]
        for item in visible {
            // 系统动画与动态读数都可能改变坐标。移动或重叠时使用该项目自身的图标。
            guard let rect = before[item.id], rect == after[item.id], rect.width > 4, rect.height > 4,
                  !before.contains(where: { $0.key != item.id && $0.value.intersects(rect) }) else { continue }
            let crop = CGRect(x: (rect.minX - area.minX) * scale, y: (rect.minY - area.minY) * scale,
                              width: rect.width * scale, height: rect.height * scale)
            if let pixels = image.cropping(to: crop) {
                result[item.id] = MenuArtwork(pixels: pixels, size: rect.size)
            }
        }
        if retry, result.count < before.count, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return [:] }
            let next = await capture(visible, in: region, retry: false)
            if next.count >= result.count { return next }
        }
        return result
    }
}
