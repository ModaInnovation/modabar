import AppKit
import SwiftUI

typealias ViewState<Value> = SwiftUI.State<Value>

enum Theme {
    static let tint = Color(red: 0x51 / 255, green: 0x5A / 255, blue: 0xDD / 255)
    static let ink = Color(red: 0x25 / 255, green: 0x29 / 255, blue: 0x39 / 255)
    static let quiet = Color(red: 0.36, green: 0.38, blue: 0.43)
    static let canvas = Color(red: 0.977, green: 0.979, blue: 0.985)
    static let well = Color.black.opacity(0.045)
    static let line = Color.black.opacity(0.09)
    static let warning = Color(red: 0.70, green: 0.36, blue: 0.04)
    static let success = Color(red: 0.05, green: 0.48, blue: 0.33)
    static let appIcon: NSImage = NSImage(named: "modaBar") ?? NSApp.applicationIconImage
    static let coast = NSImage(named: "Coast")
}

struct BrandMark: View {
    var body: some View {
        VStack(spacing: 4) {
            Capsule()
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { _ in Circle() }
            }
        }.foregroundStyle(Theme.tint)
    }
}

struct BrandName: View {
    let size: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: "moda").foregroundStyle(Theme.ink)
            Text(verbatim: "Bar").foregroundStyle(Theme.tint)
        }
        .font(.custom("Outfit-Thin_SemiBold", size: size))
        .fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel("modaBar")
    }
}

struct ActionStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
            .padding(.horizontal, 15).frame(height: 31)
            .foregroundStyle(prominent ? Color.white : Theme.ink)
            .background(prominent ? Theme.tint : Color.white, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.6))
            .overlay(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.11 : hovered ? 0.04 : 0)))
            .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !reducedMotion ? 0.975 : 1)
            .opacity(enabled ? 1 : 0.45)
            .onHover { hovered = $0 }
            .animation(reducedMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

struct IconAction: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(hovered ? Theme.ink : Theme.quiet)
                .frame(width: 28, height: 28)
                .background(hovered ? Theme.well : .clear, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title).onHover { hovered = $0 }
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    let symbol: String
    var value: String?
    @ViewBuilder let control: Control

    init(_ title: String, _ symbol: String, value: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.symbol = symbol
        self.value = value
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.quiet)
                .frame(width: 23).accessibilityHidden(true)
            Text(title).font(.system(size: 14, weight: .medium))
            Spacer(minLength: 8)
            if let value {
                Text(value).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.quiet)
            }
            control
        }
        .toggleStyle(.switch).controlSize(.regular)
        .frame(minHeight: 50)
    }
}

struct KeyCap: View {
    let text: String
    var compact = false

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: compact ? 11 : 15, weight: .medium, design: .rounded))
            .foregroundStyle(Theme.ink)
            .lineLimit(1).padding(.horizontal, compact ? 4 : 8)
            .frame(minWidth: compact ? 19 : 33, minHeight: compact ? 18 : 31)
            .background(.white, in: RoundedRectangle(cornerRadius: compact ? 5 : 7))
            .overlay(RoundedRectangle(cornerRadius: compact ? 5 : 7)
                .strokeBorder(Color.black.opacity(0.13), lineWidth: 0.7))
            .shadow(color: .black.opacity(compact ? 0.04 : 0.10), radius: compact ? 0.5 : 1, y: compact ? 0.5 : 1.5)
    }
}

struct Wallpaper: View {
    var body: some View {
        GeometryReader { geo in
            if let image = Theme.coast {
                Image(nsImage: image).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            } else {
                Theme.tint.opacity(0.10)
            }
        }.accessibilityHidden(true)
    }
}
