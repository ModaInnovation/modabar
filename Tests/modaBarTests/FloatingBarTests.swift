import AppKit
import ModaDesign
import ModaDiagnostics
import ModaPermissions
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

    @Test func escapeFromSearchClosesWhenThereIsNoIconBarToReturnTo() {
        let model = FloatingBarModel()
        model.hovering = true
        model.pinned = true
        model.reset()
        #expect(!model.hovering && !model.pinned)

        model.beginSearch(access: .limited)
        #expect(model.handleEscape() == .dismissed)
        model.beginSearch(access: .full)
        #expect(model.handleEscape() == .returnedToIcons)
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
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true) == .directAXPress)
        // Collapsed / obscured / off-screen items must NOT take direct AXPress
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: false) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: false, isOverflow: false, isVisibleInStatusBar: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: true, isOverflow: true, isVisibleInStatusBar: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: true), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .option), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .shift), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .control), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true) == .cgEventFallback)

        // Strict AXPress verification: cannotComplete timeout without menu appearing must fall back
        #expect(!MenuClickPolicy.didAXPressSucceed(outcome: .cannotComplete, menuAppeared: false))
        #expect(MenuClickPolicy.didAXPressSucceed(outcome: .cannotComplete, menuAppeared: true))
        #expect(!MenuClickPolicy.didAXPressSucceed(outcome: .succeeded, menuAppeared: false))
        #expect(MenuClickPolicy.didAXPressSucceed(outcome: .succeeded, menuAppeared: true))
        #expect(!MenuClickPolicy.didAXPressSucceed(outcome: .failed, menuAppeared: true))
    }

    @Test func originalMenuIntentUsesPlainRightClickWithoutModifiers() {
        let intent = FloatingBarClickPolicy.originalMenuIntent()
        #expect(intent.right)
        #expect(intent.flags.isEmpty)
        #expect(intent.matchesHeldKeys([]))
    }

    @Test func existingUsersMigrateAsOnboardingCompletedAndFoldNormally() throws {
        for legacyKey in OnboardingStore.legacyUserKeys {
            let suite = "modabar.legacy." + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }

            defaults.set(true, forKey: legacyKey)
            let store = OnboardingStore(defaults: defaults)
            #expect(store.isCompleted)
            #expect(store.shouldFoldAtLaunch(foldAtLaunch: true))
            #expect(!store.shouldFoldAtLaunch(foldAtLaunch: false))
        }
    }

    @Test func inlineBarStaysOpenOnlyForItemMenuClicks() {
        let display = Display(id: "test", name: "Test", builtIn: false,
                              frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                              visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
                              topInset: 0, rightArea: nil, leftArea: nil)
        let anchor = CGRect(x: 1000, y: 876, width: 24, height: 24)
        func collapses(_ point: CGPoint, panel: Bool, menu: Bool) -> Bool {
            BarController.shouldCollapse(onClickAt: point, displays: [display], anchor: anchor,
                                         panelVisible: panel, onItemMenu: { menu })
        }
        let content = CGPoint(x: 300, y: 860), bar = CGPoint(x: 300, y: 888), arrow = CGPoint(x: 1012, y: 888)
        // 栏内展开：点图标的菜单保持展开，点其他位置立即收起。
        #expect(!collapses(content, panel: false, menu: true))
        #expect(collapses(content, panel: false, menu: false))
        // 菜单栏内的点击交给图标自己处理。
        #expect(!collapses(bar, panel: false, menu: false))
        // 第二菜单栏和搜索框沿用原有规则，不受菜单判断影响。
        #expect(collapses(content, panel: true, menu: true))
        #expect(collapses(bar, panel: true, menu: false))
        // 箭头在松开时切换，按下时都不收起。
        #expect(!collapses(arrow, panel: false, menu: false))
        #expect(!collapses(arrow, panel: true, menu: false))
    }

    @Test func pinnedAndContextMenuBlockOutsideClickDismissalAndMonitorsDoNotLeak() {
        #expect(BarController.shouldDismissOnOutsideClick(pinned: false, contextMenuVisible: false, awaitingGrant: false))
        #expect(!BarController.shouldDismissOnOutsideClick(pinned: true, contextMenuVisible: false, awaitingGrant: false))
        #expect(!BarController.shouldDismissOnOutsideClick(pinned: false, contextMenuVisible: true, awaitingGrant: false))
        #expect(!BarController.shouldDismissOnOutsideClick(pinned: false, contextMenuVisible: false, awaitingGrant: true))

        let display = Display(
            id: "test",
            name: "Test",
            builtIn: true,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            topInset: 0,
            rightArea: nil,
            leftArea: nil
        )
        let controller = BarController()
        defer { controller.clearMonitorsForTesting() }

        controller.installMonitorsForTesting(presentation: .drawer(display))
        let firstCount = controller.activePanelMonitorCount
        #expect(firstCount == 3) // escapeMonitor + mouseMonitor + localMouseMonitor

        for _ in 0..<5 {
            controller.installMonitorsForTesting(presentation: .search(display))
            controller.installMonitorsForTesting(presentation: .drawer(display))
        }
        #expect(controller.activePanelMonitorCount == firstCount)
    }

    @Test func onboardingCloseStopsPermissionMonitorPolling() {
        let isolated = PermissionMonitor(
            kinds: [.accessibility],
            checker: { _ in .denied },
            requester: { _ in false },
            settingsOpener: { _ in false }
        )
        isolated.startPolling(for: .accessibility, interval: 0.5, timeout: 60)
        #expect(isolated.isPolling)

        let winController = OnboardingWindowController(permissionMonitor: isolated) { _ in }
        winController.close()
        #expect(!isolated.isPolling)
    }

    @Test func inPlaceSnapshotRefreshPreservesActiveNoticeAndSearchSwitchSyncsMode() {
        let model = FloatingBarModel()
        let first = entry("First")
        let second = entry("Second")
        model.presentIcons(
            entries: [first],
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
        model.showNotice("未能打开", tone: .warning, duration: 0)
        model.updateSnapshotInPlace(
            entries: [first, second],
            images: [:],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            layout: DrawerLayout(stored: -5)
        )
        #expect(model.entries.count == 2)
        #expect(model.notice?.message == "未能打开")

        var reportedModes: [FloatingBarMode] = []
        model.onModeChanged = { reportedModes.append($0) }
        model.switchToGuide()
        #expect(model.mode == .guide)
        #expect(model.search.showingGuide)
        #expect(reportedModes == [.guide])

        // IME composing blocks search.choose()
        model.search.update([first])
        var activated = false
        model.search.activate = { _ in activated = true }
        model.search.showingGuide = false
        model.search.isComposingText = { true }
        model.search.choose()
        #expect(!activated)
        model.search.isComposingText = { false }
        model.search.choose()
        #expect(activated)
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

    @Test func axPressFallbackAllowsOnlyPlainLeftClicksOnNormalItems() {
        #expect(MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false), isOverflow: false))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: true), isOverflow: false))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false, modifiers: .control), isOverflow: false))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false, modifiers: .option), isOverflow: false))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false, modifiers: .shift), isOverflow: false))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false, modifiers: .command), isOverflow: false))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false), isOverflow: false, commandHeld: true))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false), isOverflow: false, triedDirectAXPress: true))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false), isOverflow: false, pressedMouseButtons: 1))
        #expect(!MenuClickPolicy.canFallbackToAXPress(intent: MenuClickIntent(right: false), isOverflow: true))
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false, modifiers: .command), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true) == .cgEventFallback)
        #expect(MenuClickPolicy.preferredPath(intent: MenuClickIntent(right: false), hasValidElement: true, isOverflow: false, isVisibleInStatusBar: true, commandHeld: true) == .cgEventFallback)
    }

    @Test func singleRowDefaultNoticeExpandsWidthAndMeasuresNarrowTextWithoutClipping() {
        let model = FloatingBarModel()
        let singleRow = DrawerLayout(stored: -5)
        model.presentIcons(
            entries: [entry("Orca")],
            images: [:],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: singleRow,
            bounds: CGSize(width: 1200, height: 800)
        )
        #expect(model.preferredSize.width == 174)
        #expect(model.preferredSize.height == FloatingBarMetrics.singleRowPanelHeight)

        let zhWarning = "这个图标已移动或暂时无法打开，已为你刷新。"
        let enWarning = "This icon moved or is temporarily unavailable. Refreshing now."
        for warning in [zhWarning, enWarning] {
            model.showNotice(warning, tone: .warning, duration: 0)
            #expect(model.preferredSize.width >= FloatingBarMetrics.noticeMinimumWidth)
            #expect(model.preferredSize.height == FloatingBarMetrics.singleRowPanelHeight + FloatingBarMetrics.noticeHeight(for: warning, in: model.preferredSize.width))
        }

        let narrowSize = FloatingBarMetrics.iconsSize(
            entries: [entry("Orca")],
            images: [:],
            favorites: 0,
            recent: 0,
            message: "",
            hovering: false,
            layout: singleRow,
            bounds: CGSize(width: 174, height: 800),
            hasNotice: true,
            noticeMessage: zhWarning
        )
        let oldClampedHeight = FloatingBarMetrics.noticeHeight(for: zhWarning, in: 196)
        #expect(narrowSize.width == 174)
        #expect(narrowSize.height - FloatingBarMetrics.singleRowPanelHeight > oldClampedHeight)
    }

    @Test func singleRowGridNoticeReservesFullBannerHeightAndWrapsLongMessages() {
        let model = FloatingBarModel()
        let singleRowGrid = DrawerLayout(stored: 8, compact: false)
        model.presentIcons(
            entries: [entry("Orca")],
            images: [:],
            favorites: 0,
            recent: 0,
            favoriteKeys: [],
            message: "",
            hovering: false,
            pinned: false,
            passive: false,
            layout: singleRowGrid,
            bounds: CGSize(width: 1200, height: 800)
        )
        let baseHeight = model.preferredSize.height
        #expect(baseHeight == 108) // 60pt row + 8pt top padding + 40pt footer
        let warning = "这个图标已移动或暂时无法打开，已为你刷新。"
        model.showNotice(warning, tone: .warning, duration: 0)
        #expect(model.preferredSize.height >= baseHeight + 56)

        let longChinese = "这个图标已移动或暂时无法打开，已为你刷新。请稍后再试或者展开系统菜单栏确认图标位置。"
        let longEnglish = "This icon moved or is unavailable. Refreshing now. Please check the menu bar layout and try again."
        #expect(FloatingBarMetrics.noticeHeight(for: longChinese, in: 200) > FloatingBarMetrics.noticeHeight)
        #expect(FloatingBarMetrics.noticeHeight(for: longEnglish, in: 200) > FloatingBarMetrics.noticeHeight)
        #expect(FloatingBarMetrics.noticeHeight(for: nil, in: 200) == 0)
        #expect(FloatingBarMetrics.noticeHeight(for: "", in: 200) == 0)
    }

    @Test func clickDiagnosticKeysPassRedactionAllowlist() {
        let keys = [
            "reason",
            "attempts",
            "hasOverflow",
            "overflowExpanded",
            "fromFloatingBar",
            "rightClick",
            "hasModifiers",
            "omitted",
            "recovered",
            "axFallback",
        ]
        for key in keys {
            #expect(!DiagnosticRedactor.isSensitiveKey(key), "Unexpected sensitive diagnostic key: \(key)")
        }
    }

    @Test func commandClickOutsideMenuRegionOrWithClosedSettingsDoesNotRefreshOrganizer() {
        let primary = Display(
            id: "primary",
            name: "Primary",
            builtIn: true,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 876),
            topInset: 0,
            rightArea: nil,
            leftArea: nil
        )
        let secondary = Display(
            id: "secondary",
            name: "Secondary",
            builtIn: false,
            frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1056),
            topInset: 0,
            rightArea: nil,
            leftArea: nil
        )
        let displays = [primary, secondary]
        let editorPoint = CGPoint(x: 500, y: 400)
        let primaryBarPoint = CGPoint(x: 1000, y: 888)
        let secondaryBarPoint = CGPoint(x: 2400, y: 1068)

        // Cmd+Click outside every menuRegion (e.g. Xcode/VS Code/Safari/Finder) must be ignored.
        #expect(!BarController.shouldHandleCommandMouseUp(
            commandPressed: true, conflict: nil,
            mouseDownLocation: editorPoint, mouseUpLocation: editorPoint, displays: displays
        ))
        // Missing mouseDown outside menuRegion also must be ignored.
        #expect(!BarController.shouldHandleCommandMouseUp(
            commandPressed: true, conflict: nil,
            mouseDownLocation: nil, mouseUpLocation: editorPoint, displays: displays
        ))
        // Conflict blocks Cmd+Click even inside menuRegion.
        #expect(!BarController.shouldHandleCommandMouseUp(
            commandPressed: true, conflict: "Bartender",
            mouseDownLocation: primaryBarPoint, mouseUpLocation: primaryBarPoint, displays: displays
        ))
        // Plain click without Cmd never triggers drag handling.
        #expect(!BarController.shouldHandleCommandMouseUp(
            commandPressed: false, conflict: nil,
            mouseDownLocation: primaryBarPoint, mouseUpLocation: primaryBarPoint, displays: displays
        ))
        // Cmd+Click or Cmd+Drag with either down or up in any menuRegion is allowed.
        #expect(BarController.shouldHandleCommandMouseUp(
            commandPressed: true, conflict: nil,
            mouseDownLocation: primaryBarPoint, mouseUpLocation: primaryBarPoint, displays: displays
        ))
        #expect(BarController.shouldHandleCommandMouseUp(
            commandPressed: true, conflict: nil,
            mouseDownLocation: primaryBarPoint, mouseUpLocation: editorPoint, displays: displays
        ))
        #expect(BarController.shouldHandleCommandMouseUp(
            commandPressed: true, conflict: nil,
            mouseDownLocation: editorPoint, mouseUpLocation: secondaryBarPoint, displays: displays
        ))

        // Closed or miniaturized Settings never triggers organizer.refresh(adopt: true).
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: true, presentation: .folded
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: true, settingsMiniaturized: true, stripFolded: true, presentation: .folded
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: true, settingsMiniaturized: false, appHidden: true, stripFolded: true, presentation: .folded
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: true, settingsMiniaturized: false, settingsOnActiveSpace: false, stripFolded: true, presentation: .folded
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .inline(primary)
        ) == .evaluateInlineSpace)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .inline(nil)
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .all(primary)
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .drawer(primary)
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .search(primary)
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .guide(primary)
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: false, settingsMiniaturized: false, stripFolded: false, presentation: .activating(primary)
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .general, access: .full,
            settingsVisible: true, settingsMiniaturized: false, stripFolded: true, presentation: .folded
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .limited,
            settingsVisible: true, settingsMiniaturized: false, stripFolded: true, presentation: .folded
        ) == .syncOrderOnly)
        #expect(BarController.commandMouseUpAction(
            conflict: "Bartender", page: .menuBar, access: .full,
            settingsVisible: true, settingsMiniaturized: false, stripFolded: true, presentation: .folded
        ) == .ignore)
        #expect(BarController.commandMouseUpAction(
            conflict: nil, page: .menuBar, access: .full,
            settingsVisible: true, settingsMiniaturized: false, stripFolded: true, presentation: .folded
        ) == .refreshOrganizerAdopt)
    }

    @Test func applicationsChangedWithClosedSettingsDoesNotRefreshOrganizer() {
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .menuBar,
            settingsVisible: false, settingsMiniaturized: false,
            removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: true,
            removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: false,
            appHidden: true, removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: false,
            settingsOnActiveSpace: false, removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .general,
            settingsVisible: true, settingsMiniaturized: false,
            removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .limited, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: false,
            removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: "Bartender", access: .full, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: false,
            removedExitedItems: true
        ))
        #expect(!BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: false,
            removedExitedItems: false
        ))
        #expect(BarController.shouldRefreshOrganizerOnApplicationsChanged(
            conflict: nil, access: .full, page: .menuBar,
            settingsVisible: true, settingsMiniaturized: false,
            removedExitedItems: true
        ))
    }

    @Test func commandDragRecompactGatingAndCancellation() async {
        #expect(BarController.canRecompactAfterCommandDrag(stripFolded: false, organizerBusy: false, menuOpen: false, pressedMouseButtons: 0))
        #expect(!BarController.canRecompactAfterCommandDrag(stripFolded: true, organizerBusy: false, menuOpen: false, pressedMouseButtons: 0))
        #expect(!BarController.canRecompactAfterCommandDrag(stripFolded: false, organizerBusy: true, menuOpen: false, pressedMouseButtons: 0))
        #expect(!BarController.canRecompactAfterCommandDrag(stripFolded: false, organizerBusy: false, menuOpen: true, pressedMouseButtons: 0))
        #expect(!BarController.canRecompactAfterCommandDrag(stripFolded: false, organizerBusy: false, menuOpen: false, pressedMouseButtons: 1))

        let controller = BarController()
        var ran = false
        controller.scheduleCommandDrag(delay: .milliseconds(80)) { ran = true }
        #expect(controller.hasPendingCommandDragTaskForTesting)
        controller.cancelCommandDrag()
        #expect(!controller.hasPendingCommandDragTaskForTesting)
        try? await Task.sleep(for: .milliseconds(120))
        #expect(!ran)
    }
}
