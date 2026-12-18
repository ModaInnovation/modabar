import AppKit
import SwiftUI

struct DisplaySettings: View {
    @ObservedObject var bar: BarController

    var body: some View {
        VStack(spacing: 0) {
            ForEach(bar.displays) { display in
                let resolved = bar.resolvedMode(for: display)
                HStack(spacing: 22) {
                    ScreenPreview(display: display, mode: resolved)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(display.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                                let type = display.hasCutout ? tr("刘海屏") : display.builtIn ? tr("内建屏") : tr("外接屏")
                                let resolution = "\(Int(display.frame.width)) × \(Int(display.frame.height))"
                                Text(verbatim: "\(type) · \(resolution) · \(resolved.title)")
                                    .font(.system(size: 12)).foregroundStyle(Theme.quiet).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Button(tr("打开第二栏")) { bar.showDrawer(on: display) }
                                .buttonStyle(ActionStyle()).disabled(bar.conflict != nil)
                                .accessibilityLabel(tr("在%@上打开第二菜单栏", display.name))
                        }
                        Picker(tr("展开方式"), selection: Binding(get: { bar.mode(for: display) }, set: { bar.setMode($0, for: display) })) {
                            ForEach(RevealMode.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }.padding(.vertical, 18)
                Divider()
            }
            SettingRow(tr("菜单栏访问权限"), "lock.shield") {
                if bar.access == .full {
                    Label(bar.access.title, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                        .help(AccessPane.current.title)
                } else {
                    Text(bar.access.title).foregroundStyle(bar.access == .limited ? Theme.warning : Theme.quiet)
                    Button(tr("授权指引…"), action: bar.showAccessGuide).buttonStyle(ActionStyle())
                        .disabled(bar.conflict != nil)
                }
            }.font(.system(size: 13, weight: .medium)).padding(.top, 7)
        }.padding(.horizontal, 9)
            .onAppear { bar.refreshAccess() }
    }
}

private struct ScreenPreview: View {
    let display: Display
    let mode: RevealMode
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Wallpaper()
                HStack(spacing: 3) {
                    Image(systemName: "apple.logo").font(.system(size: 6))
                    Spacer()
                    if mode == .inline {
                        ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 3, height: 3) }
                    }
                    Image(systemName: mode == .panel ? "chevron.left" : "chevron.right")
                        .foregroundStyle(Theme.tint)
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                }
                .font(.system(size: 5, weight: .bold))
                .padding(.horizontal, 5).frame(height: 10).background(.white.opacity(0.8))
                if display.hasCutout {
                    UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
                        .fill(Theme.ink).frame(width: 21, height: 7)
                }
                if mode == .panel {
                    HStack(spacing: 4) {
                        Image(systemName: "headphones")
                        Image(systemName: "waveform").foregroundStyle(Theme.tint)
                        Image(systemName: "cloud.sun")
                        Image(systemName: "cpu")
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
                    }.font(.system(size: 6, weight: .semibold))
                        .padding(4).background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                        .offset(x: display.hasCutout ? 0 : 31, y: 13)
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
                }
            }
            .frame(width: display.builtIn ? 134 : 146, height: 83)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.ink, lineWidth: 2.5))
            if display.builtIn {
                Capsule().fill(Color.gray.opacity(0.6)).frame(width: 150, height: 4)
            } else {
                Rectangle().fill(.gray.opacity(0.40)).frame(width: 18, height: 10)
                Capsule().fill(.gray.opacity(0.62)).frame(width: 34, height: 2)
            }
        }
        .frame(width: 150, height: 98)
        .animation(reducedMotion ? nil : .snappy(duration: 0.2), value: mode)
        .accessibilityElement(children: .ignore).accessibilityLabel(tr("当前模式，%@", mode.title))
        .help(tr("当前模式，%@", mode.title))
    }
}
