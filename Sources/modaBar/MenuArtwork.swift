import AppKit
import ScreenCaptureKit

enum MenuArtwork {
    @MainActor static func capture(_ entries: [MenuEntry], in region: CGRect) async -> [UUID: NSImage] {
        let visible = entries.filter { !$0.obscured && !$0.isOverflow }
        guard CGPreflightScreenCaptureAccess(), !Task.isCancelled,
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: region.midX, y: region.midY)) }),
              !visible.isEmpty else { return [:] }
        let area = visible.reduce(CGRect.null) { $0.union($1.frame) }.intersection(region)
        guard area.width > 1, area.height > 1, area.height <= 72 else { return [:] }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        filter.includeMenuBar = true
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
              !Task.isCancelled else { return [:] }
        var result: [UUID: NSImage] = [:]
        for item in visible {
            let rect = item.frame.intersection(area)
            guard rect.width > 4, rect.height > 4 else { continue }
            let crop = CGRect(x: (rect.minX - area.minX) * scale, y: (rect.minY - area.minY) * scale,
                              width: rect.width * scale, height: rect.height * scale)
            if let pixels = image.cropping(to: crop) {
                result[item.id] = NSImage(cgImage: pixels, size: rect.size)
            }
        }
        return result
    }
}
