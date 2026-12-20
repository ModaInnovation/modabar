import AppKit
import ModaDesign
import Testing
@testable import modaBar

@MainActor
struct FloatingBarTests {
    private func entry(_ name: String, key: String? = nil, isOverflow: Bool = false) -> MenuEntry {
        MenuEntry(
            pid: getpid(),
            name: name,
            systemSymbol: "app",
            frame: CGRect(x: 100, y: 0, width: 28, height: 24),
            element: AXUIElementCreateApplication(getpid()),
            isOverflow: isOverflow,
            inDrawer: true,
            key: key ?? "test/\(name)",
            canMove: true
        )
    }

    @Test func typeToSearchFilterAndTwoStageEscapeFlow() {
        let model = FloatingBarModel()
        let paste = entry("Paste")
        let shot = entry("Shot")
        let tile = entry("Tile")

        model.presentIcons(
            entries: [paste, shot, tile],
            images: [:],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: DrawerLayout(stored: -5),
            bounds: CGSize(width: 1200, height: 800)
        )
        #expect(model.mode == .icons)

        // First printable keystroke transitions in-place into search mode with that character
        #expect(FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: "s", modifiers: [], keyCode: 1))
        #expect(!FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: "f", modifiers: [.command], keyCode: 3))
        #expect(!FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: "a", modifiers: [.control], keyCode: 0))
        #expect(!FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: "a", modifiers: [.option], keyCode: 0))
        #expect(!FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: " ", modifiers: [], keyCode: 49))
        #expect(!FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: "\r", modifiers: [], keyCode: 36))
        #expect(!FloatingBarClickPolicy.shouldTriggerTypeToSearch(characters: "\u{1b}", modifiers: [], keyCode: 53))

        model.beginSearch(initialQuery: "s", access: .full)
        #expect(model.mode == .search)
        #expect(model.search.query == "s")
        #expect(model.search.filtered.map(\.entry.name) == ["Paste", "Shot"])

        model.search.query = "shot"
        #expect(model.search.filtered.map(\.entry.name) == ["Shot"])

        // Stage 1 Esc: clears search query and returns to icon bar
        let firstEsc = model.handleEscape()
        #expect(firstEsc == .returnedToIcons)
        #expect(model.mode == .icons)
        #expect(model.search.query.isEmpty)

        // Stage 2 Esc: dismisses the floating panel
        let secondEsc = model.handleEscape()
        #expect(secondEsc == .dismissed)

        // Guide mode dismisses directly on Esc
        model.presentGuide(access: .basic)
        #expect(model.mode == .guide)
        #expect(model.handleEscape() == .dismissed)
    }

    @Test func controlAnchorsStayConsistentAndNeverDropButtonsOnNarrowBounds() {
        #expect(FloatingBarMetrics.controls(hovering: false) == [.organize, .refresh, .search])
        #expect(FloatingBarMetrics.controls(hovering: true) == [.pin, .organize, .refresh, .search])

        let item = entry("One")
        let narrow = CGSize(width: 120, height: 200)
        for hovering in [false, true] {
            let minWidth = FloatingBarMetrics.minimumWidth(hovering: hovering)
            let singleLine = FloatingBarMetrics.iconsSize(
                entries: [item],
                images: [:],
                favorites: 0,
                recent: 0,
                message: "",
                hovering: hovering,
                layout: DrawerLayout(stored: -5),
                bounds: narrow,
                hasNotice: false
            )
            let multiLine = FloatingBarMetrics.iconsSize(
                entries: [item],
                images: [:],
                favorites: 0,
                recent: 0,
                message: "",
                hovering: hovering,
                layout: DrawerLayout(stored: 2, compact: true),
                bounds: narrow,
                hasNotice: false
            )
            #expect(singleLine.width >= minWidth)
            #expect(multiLine.width >= minWidth)
            #expect(minWidth > FloatingBarMetrics.controlClusterWidth(hovering: hovering))
        }
    }

    @Test func optionRightClickOpensQuickMenuWithoutBreakingPassthrough() {
        #expect(FloatingBarClickPolicy.shouldShowQuickMenu(right: true, modifiers: [.option]))
        #expect(!FloatingBarClickPolicy.shouldShowQuickMenu(right: true, modifiers: []))
        #expect(!FloatingBarClickPolicy.shouldShowQuickMenu(right: false, modifiers: [.option]))
        #expect(!FloatingBarClickPolicy.shouldShowQuickMenu(right: false, modifiers: []))
    }

    @Test func clickPolicyPrefersAXPressOnlyForPlainValidLeftClicks() {
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: true, isOverflow: false) == .directAXPress)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: false, isOverflow: false) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: true, isOverflow: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: true), hasValidElement: true, isOverflow: false) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .option), hasValidElement: true, isOverflow: false) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .shift), hasValidElement: true, isOverflow: false) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .control), hasValidElement: true, isOverflow: false) == .cgEventFallback)
    }

    @Test func onboardingPreventsPrematureAutoFoldOnFirstLaunch() throws {
        let suite = "modabar.onboarding." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = OnboardingStore(defaults: defaults)
        #expect(!store.isCompleted)
        #expect(!store.shouldFoldAtLaunch(foldAtLaunch: true))
        #expect(!store.shouldFoldAtLaunch(foldAtLaunch: false))

        store.isCompleted = true
        #expect(store.shouldFoldAtLaunch(foldAtLaunch: true))
        #expect(!store.shouldFoldAtLaunch(foldAtLaunch: false))
    }

    @Test func inlineNoticeExpandsAndRestoresHeight() {
        let model = FloatingBarModel()
        model.presentIcons(
            entries: [entry("App")],
            images: [:],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: DrawerLayout(stored: -5),
            bounds: CGSize(width: 1200, height: 800)
        )
        let baseHeight = model.preferredSize.height
        model.showNotice("无法打开", tone: .warning, duration: 0)
        #expect(model.notice != nil)
        #expect(model.preferredSize.height == baseHeight + FloatingBarMetrics.noticeHeight)
        model.clearNotice()
        #expect(model.notice == nil)
        #expect(model.preferredSize.height == baseHeight)
    }

    @Test func artworkAdaptsDarkAndLightNeutralGlyphsWhilePreservingColor() throws {
        func makeIcon(color: CGColor) throws -> MenuArtwork {
            let ctx = try #require(CGContext(
                data: nil,
                width: 24,
                height: 24,
                bitsPerComponent: 8,
                bytesPerRow: 96,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: 8, y: 6, width: 8, height: 12))
            let img = try #require(ctx.makeImage())
            return try #require(MenuArtwork(pixels: img, size: CGSize(width: 24, height: 24)))
        }

        func centerPixelBrightness(_ nsImage: NSImage) -> Int? {
            var rect = CGRect(origin: .zero, size: nsImage.size)
            guard let cg = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let ctx = CGContext(
                      data: nil,
                      width: cg.width,
                      height: cg.height,
                      bitsPerComponent: 8,
                      bytesPerRow: cg.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ),
                  let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            let offset = (12 * cg.width + 12) * 4
            return Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])
        }

        let darkArt = try makeIcon(color: CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1))
        #expect(!darkArt.lightGlyph)
        let lightSurfaceBrightness = try #require(centerPixelBrightness(darkArt.image(isDark: false)))
        let darkSurfaceBrightness = try #require(centerPixelBrightness(darkArt.image(isDark: true)))
        #expect(darkSurfaceBrightness > lightSurfaceBrightness + 300)

        let lightArt = try makeIcon(color: CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1))
        #expect(lightArt.lightGlyph)
        let onLight = try #require(centerPixelBrightness(lightArt.image(isDark: false)))
        let onDark = try #require(centerPixelBrightness(lightArt.image(isDark: true)))
        #expect(onDark > onLight + 300)
    }
}
