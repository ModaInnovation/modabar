import AppKit
import ModaPermissions
import ScreenCaptureKit

enum MenuIconStyle: String {
    case menuBar, monochrome, application

    func usesOriginals(canCapture: Bool) -> Bool {
        self != .application && canCapture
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

    init?(pixels: CGImage, size: CGSize, composite: Bool = false, tightEdges: Bool = false) {
        guard let bitmap = MenuIconBitmap(pixels, composite: composite, tightEdges: tightEdges) else { return nil }
        // 行内过渡仍使用完整状态项。合成菜单栏需要去背景并按实际笔画范围等比显示。
        image = NSImage(cgImage: bitmap.pixels, size: size)
        let glyph = composite ? bitmap.pixels.cropping(to: bitmap.bounds) ?? bitmap.pixels : bitmap.pixels
        let glyphSize = composite ? CGSize(width: size.width * CGFloat(glyph.width) / CGFloat(pixels.width),
                                            height: size.height * CGFloat(glyph.height) / CGFloat(pixels.height)) : size
        let original = NSImage(cgImage: glyph, size: glyphSize)
        lightGlyph = bitmap.lightGlyph
        onLightSurface = lightGlyph ? Self.darken(glyph, original: original) : original
        onDarkSurface = lightGlyph ? original : Self.lighten(glyph, original: original)
    }

    // 只在用户主动刷新时临时打开系统溢出区。重新枚举后按状态项身份回填，保留原有点击目标和顺序。
    @MainActor static func recapture(_ entries: [MenuEntry], in region: CGRect,
                                     revealOverflow: Bool = false) async -> [UUID: MenuArtwork] {
        guard !entries.isEmpty, !Task.isCancelled, ScreenCaptureAccess.preflight(), MenuAccess.current() == .full else { return [:] }
        let overflow = SystemOverflow()
        defer { overflow.restore() }
        if revealOverflow && entries.contains(where: \.obscured) {
            _ = await overflow.reveal(in: region)
        }
        guard !Task.isCancelled, let live = await Task.detached(priority: .userInitiated, operation: {
            try? MenuReader.entries(in: region, dividerX: nil, access: .full)
        }).value, !Task.isCancelled else { return [:] }
        let images = await capture(live, in: region)
        var snapshot = DrawerSnapshot()
        snapshot.update(live, images: images)
        return snapshot.artwork(for: entries)
    }

    static func isFrameInBar(_ rect: CGRect, region: CGRect, tolerance: CGFloat = 2) -> Bool {
        guard rect.width > 4, rect.height > 4 else { return false }
        let expanded = region.insetBy(dx: -tolerance, dy: -tolerance)
        return expanded.contains(rect) && region.contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    @MainActor static func recaptureExpanded(
        _ entries: [MenuEntry],
        in region: CGRect,
        boundaries: (@MainActor () -> (divider: CGFloat?, hidden: CGFloat?))? = nil,
        probeUnrecorded: Bool = false,
        captureArtwork: Bool = true,
        onStats: (@Sendable (MenuScanStats) -> Void)? = nil
    ) async -> (entries: [MenuEntry], images: [UUID: MenuArtwork]) {
        guard !entries.isEmpty, !Task.isCancelled, MenuAccess.current() == .full else { return (entries, [:]) }
        let overflow = SystemOverflow()
        defer { overflow.restore() }
        if entries.contains(where: { $0.isOverflow || $0.obscured }) {
            _ = await overflow.reveal(in: region)
        }
        guard !Task.isCancelled else { return (entries, [:]) }
        let (divider, hidden) = boundaries?() ?? (nil, nil)
        let live = await Task.detached(priority: .userInitiated) {
            try? MenuReader.entries(
                in: region,
                dividerX: divider,
                hiddenX: hidden,
                access: .full,
                remembered: entries,
                probeUnrecordedInOverflow: probeUnrecorded,
                onStats: onStats
            )
        }.value
        guard !Task.isCancelled else { return (entries, [:]) }
        let merged = live.map { MenuReader.mergeExpandedEntries(expanded: $0, fallback: entries) } ?? entries
        guard captureArtwork && ScreenCaptureAccess.preflight() && !Task.isCancelled else {
            return (merged, [:])
        }
        let images = await capture(merged, in: region)
        return (merged, images)
    }

    private static func positions(_ items: [MenuEntry], region: CGRect) async -> [UUID: CGRect] {
        await Task.detached(priority: .userInitiated) {
            var positions: [UUID: CGRect] = [:]
            let overflow = MenuReader.overflow(in: region)
            for item in items {
                guard let rect = item.currentFrame, rect == item.frame,
                      Self.isFrameInBar(rect, region: region) else { continue }
                if let overflow, rect.intersects(overflow.frame) || (!overflow.overflowExpanded && rect.minX < overflow.frame.maxX) {
                    continue
                }
                positions[item.id] = rect
            }
            return positions
        }.value
    }

    static func pixelRect(_ rect: CGRect, in area: CGRect, scale: CGFloat) -> CGRect {
        let x = ((rect.minX - area.minX) * scale).rounded()
        let y = ((rect.minY - area.minY) * scale).rounded()
        return CGRect(x: x, y: y, width: ((rect.maxX - area.minX) * scale).rounded() - x,
                      height: ((rect.maxY - area.minY) * scale).rounded() - y)
    }

    @MainActor static func capture(_ entries: [MenuEntry], in region: CGRect) async -> [UUID: MenuArtwork] {
        let visible = entries.filter { !$0.obscured && !$0.isOverflow && !$0.recovered && $0.systemSymbol != "clock" }
        guard !visible.isEmpty, ScreenCaptureAccess.preflight(), !Task.isCancelled,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: region.midX, y: region.midY)) })
        else { return [:] }
        // 自动隐藏的外屏可能没有 visibleFrame 顶部保留区，按实际菜单栏窗口确定高度。
        let menu = content.windows.first {
            $0.windowLayer == NSWindow.Level.mainMenu.rawValue && abs($0.frame.minY - region.minY) <= 2 &&
                abs($0.frame.minX - display.frame.minX) <= 1 && abs($0.frame.width - display.frame.width) <= 1 &&
                $0.frame.height <= 72
        }
        let bar = menu?.frame ?? region
        let before = await positions(visible, region: bar)
        let captureBounds = bar.insetBy(dx: 0, dy: -2).intersection(display.frame)
        let area = before.values.reduce(CGRect.null) { $0.union($1) }.integral.intersection(captureBounds)
        guard area.width > 1, area.height > 1, area.height <= 72, !Task.isCancelled else { return [:] }
        // 独立状态项窗口保留原生透明度。MenuBarAgent 将整栏合成到主菜单层时只取该层。
        let owners = Set(visible.map(\.pid))
        let statusItems = content.windows.filter {
            $0.windowLayer == NSWindow.Level.statusBar.rawValue && $0.frame.intersects(area) &&
                $0.owningApplication.map { owners.contains($0.processID) } == true
        }
        let composite = visible.contains { $0.artworkGroup != nil } || statusItems.isEmpty
        let windows = composite ? [menu].compactMap { $0 } : statusItems
        let filter = SCContentFilter(display: display, including: windows)
        filter.includeMenuBar = windows.isEmpty
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        let background = CGColor.clear
        defer { withExtendedLifetime(background) {} }
        config.backgroundColor = background
        config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int((area.width * scale).rounded())
        config.height = Int((area.height * scale).rounded())
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              !Task.isCancelled else { return [:] }
        let after = await positions(visible, region: bar)
        guard !Task.isCancelled else { return [:] }
        return await Task.detached(priority: .userInitiated) {
            var result: [UUID: MenuArtwork] = [:]
            for item in visible {
                guard let rect = before[item.id], rect == after[item.id],
                      !before.contains(where: { $0.key != item.id && $0.value.intersects(rect) }) else { continue }
                let cropRect = pixelRect(rect, in: area, scale: scale)
                    .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                guard !cropRect.isEmpty, let pixels = image.cropping(to: cropRect) else { continue }
                result[item.id] = MenuArtwork(pixels: pixels, size: rect.size, composite: composite, tightEdges: item.isSystem)
            }
            return result
        }.value
    }
}
