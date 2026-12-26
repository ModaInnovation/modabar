import CoreGraphics

/// 菜单栏可能提供独立透明窗口，也可能只提供与桌面合成后的不透明图像。
struct MenuIconBitmap {
    let pixels: CGImage
    let bounds: CGRect
    let lightGlyph: Bool

    struct Scan: Equatable {
        var opaque: Bool
        var ink: Int
        var brightness: Int
        var left: Int
        var top: Int
        var right: Int
        var bottom: Int
    }

    init?(_ source: CGImage, composite: Bool, tightEdges: Bool) {
        let width = source.width
        let height = source.height
        guard width > 4, height > 4,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(context) {} }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        var scan = Self.scan(data, width: width, height: height)
        let capturedOpaque = scan.opaque
        if capturedOpaque {
            guard composite else { return nil }
            Self.removeBackground(data, width: width, height: height)
            scan = Self.scan(data, width: width, height: height)
        }

        // 系统电池等图标没有横向留白。拒绝空图、背景块和明显偏向一侧的相邻图标残片。
        guard scan.ink >= 4 * 255, scan.ink < width * height * 190,
              !capturedOpaque || (scan.top > 0 && scan.bottom < height - 1),
              tightEdges || (scan.left > 0 && scan.right < width - 1),
              let output = capturedOpaque ? context.makeImage() : source else { return nil }
        pixels = output
        lightGlyph = scan.brightness > 2 * scan.ink
        // 位图上下文的原点在左下，CGImage 的裁切原点在左上。
        bounds = CGRect(x: scan.left, y: height - 1 - scan.bottom, width: scan.right - scan.left + 1, height: scan.bottom - scan.top + 1)
            .insetBy(dx: -1, dy: -1).intersection(CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// One pass records both full opacity and the visible-ink metrics used for cropping.
    static func scan(_ data: UnsafePointer<UInt8>, width: Int, height: Int) -> Scan {
        var opaque = true
        var left = width, top = height, right = -1, bottom = -1
        var ink = 0
        var brightness = 0
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                let alpha = Int(data[index + 3])
                if alpha < 250 { opaque = false }
                guard alpha > 24 else { continue }
                ink += alpha
                brightness += Int(data[index]) + 2 * Int(data[index + 1]) + Int(data[index + 2])
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        return Scan(opaque: opaque, ink: ink, brightness: brightness, left: left, top: top, right: right, bottom: bottom)
    }

    private typealias RGB = SIMD3<Double>

    private static func removeBackground(_ data: UnsafeMutablePointer<UInt8>, width: Int, height: Int) {
        func color(_ x: Int, _ y: Int) -> RGB {
            let i = (y * width + x) * 4
            return RGB(Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
        }
        // 用上下两条留白估算每列背景。侧边可能碰到电池等满宽图标，不能直接当作背景。
        let first = (0..<width).map { color($0, 0) }
        let last = (0..<width).map { color($0, height - 1) }
        for y in 0..<height {
            let fraction = Double(y) / Double(height - 1)
            for x in 0..<width {
                let background = first[x] + (last[x] - first[x]) * fraction
                let delta = color(x, y) - background
                let contrast = max(delta.max(), -delta.min())
                let index = (y * width + x) * 4
                if contrast < 20 {
                    for channel in 0...3 { data[index + channel] = 0 }
                    continue
                }
                // 反推黑白笔画的覆盖率，避免把壁纸色混入抗锯齿边缘。独立的彩色笔画保留原色。
                let light = delta.sum() > 0
                let target = RGB(repeating: light ? 255 : 0) - background
                let coverage = min(1, max(0, (delta * target).sum() / max(1, (target * target).sum())))
                let residual = delta - target * coverage
                if max(residual.max(), -residual.min()) < 22 {
                    let alpha = UInt8(min(255, (coverage * 280).rounded()))
                    for channel in 0...2 { data[index + channel] = light ? alpha : 0 }
                    data[index + 3] = alpha
                }
            }
        }
    }
}
