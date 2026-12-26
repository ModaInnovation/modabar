import AppKit
import Testing
@testable import modaBar

@MainActor
struct InlineRevealTests {
    private struct Activation {
        let key: String
        let intent: MenuClickIntent
    }

    @MainActor
    private final class Session {
        let window: NSWindow
        let row: InlineRow
        let first: MenuEntry
        let second: MenuEntry
        var activations: [Activation] = []

        init() throws {
            first = Self.entry("first", frame: CGRect(x: 10, y: 0, width: 28, height: 24))
            second = Self.entry("second", frame: CGRect(x: 50, y: 0, width: 28, height: 24))
            let artwork = try Self.artwork()
            var snapshot = DrawerSnapshot()
            snapshot.update([first, second], images: [first.id: artwork, second.id: artwork])
            let region = CGRect(x: 0, y: 0, width: 120, height: 24)
            var captured: Session?
            row = InlineRow(region: region, snapshot: snapshot) { entry, intent in
                captured?.activations.append(Activation(key: entry.key, intent: intent))
            }
            window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 160, height: 40),
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            let container = NSView(frame: CGRect(x: 0, y: 0, width: 160, height: 40))
            window.contentView = container
            container.addSubview(row)
            captured = self
        }

        func point(in entry: MenuEntry) -> CGPoint {
            let local = CGPoint(x: entry.frame.midX - row.frame.minX, y: entry.frame.midY - row.frame.minY)
            return row.convert(local, to: nil)
        }

        func outsideIcons() -> CGPoint {
            row.convert(CGPoint(x: row.bounds.maxX - 2, y: row.bounds.midY), to: nil)
        }

        func send(_ type: NSEvent.EventType, at location: CGPoint, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseUp || type == .rightMouseUp ? 0 : 1
            ))
            switch type {
            case .leftMouseDown: row.mouseDown(with: event)
            case .leftMouseUp: row.mouseUp(with: event)
            case .rightMouseDown: row.rightMouseDown(with: event)
            case .rightMouseUp: row.rightMouseUp(with: event)
            default: Issue.record("unexpected event \(type)")
            }
        }

        private static func entry(_ name: String, frame: CGRect) -> MenuEntry {
            MenuEntry(
                pid: getpid(),
                name: name,
                systemSymbol: nil,
                frame: frame,
                element: AXUIElementCreateApplication(getpid()),
                isOverflow: false,
                inDrawer: true,
                key: "test/\(name)",
                canMove: true
            )
        }

        private static func artwork() throws -> MenuArtwork {
            let context = try #require(CGContext(
                data: nil,
                width: 36,
                height: 30,
                bitsPerComponent: 8,
                bytesPerRow: 144,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor.black)
            context.fill(CGRect(x: 12, y: 6, width: 8, height: 18))
            let pixels = try #require(context.makeImage())
            return try #require(MenuArtwork(pixels: pixels, size: CGSize(width: 36, height: 30)))
        }
    }

    @Test func leftClickInsideIconActivatesAfterMouseUpWithoutBlocking() throws {
        let session = try Session()
        #expect(!session.row.isEmpty)
        let point = session.point(in: session.first)
        let started = Date()
        try session.send(.leftMouseDown, at: point)
        #expect(Date().timeIntervalSince(started) < 0.2)
        #expect(session.activations.isEmpty)
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.count == 1)
        #expect(session.activations[0].key == session.first.key)
        #expect(!session.activations[0].intent.right)
        #expect(session.activations[0].intent.flags.isEmpty)
    }

    @Test func releasingOutsideIconCancelsClick() throws {
        let session = try Session()
        try session.send(.leftMouseDown, at: session.point(in: session.first))
        try session.send(.leftMouseUp, at: session.outsideIcons())
        #expect(session.activations.isEmpty)
    }

    @Test func releasingOnAnotherIconDoesNotActivate() throws {
        let session = try Session()
        try session.send(.leftMouseDown, at: session.point(in: session.first))
        try session.send(.leftMouseUp, at: session.point(in: session.second))
        #expect(session.activations.isEmpty)
    }

    @Test func rightClickPassesRightIntent() throws {
        let session = try Session()
        let point = session.point(in: session.second)
        try session.send(.rightMouseDown, at: point)
        #expect(session.activations.isEmpty)
        try session.send(.rightMouseUp, at: point)
        #expect(session.activations.count == 1)
        #expect(session.activations[0].key == session.second.key)
        #expect(session.activations[0].intent.right)
    }

    @Test func optionAndShiftModifiersAreForwardedFromMouseDown() throws {
        let session = try Session()
        let point = session.point(in: session.first)
        try session.send(.leftMouseDown, at: point, modifiers: [.option, .shift])
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.count == 1)
        #expect(!session.activations[0].intent.right)
        #expect(session.activations[0].intent.flags == [.maskAlternate, .maskShift])
    }

    @Test func controlClickIsTreatedAsRightIntent() throws {
        let session = try Session()
        let point = session.point(in: session.first)
        try session.send(.leftMouseDown, at: point, modifiers: .control)
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.count == 1)
        #expect(session.activations[0].intent.right)
    }

    @Test func commandClickIsIgnored() throws {
        let session = try Session()
        let point = session.point(in: session.first)
        try session.send(.leftMouseDown, at: point, modifiers: .command)
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.isEmpty)
    }

    @Test func mismatchedMouseUpDoesNotActivate() throws {
        let session = try Session()
        let point = session.point(in: session.first)
        try session.send(.leftMouseDown, at: point)
        try session.send(.rightMouseUp, at: point)
        #expect(session.activations.isEmpty)
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.count == 1)
        #expect(!session.activations[0].intent.right)
    }

    @Test func clickOutsideIconsDoesNotActivate() throws {
        let session = try Session()
        let point = session.outsideIcons()
        try session.send(.leftMouseDown, at: point)
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.isEmpty)
    }

    @Test func removingRowFromWindowClearsPendingClick() throws {
        let session = try Session()
        let point = session.point(in: session.first)
        try session.send(.leftMouseDown, at: point)
        session.row.removeFromSuperview()
        session.window.contentView?.addSubview(session.row)
        try session.send(.leftMouseUp, at: point)
        #expect(session.activations.isEmpty)
    }
}
