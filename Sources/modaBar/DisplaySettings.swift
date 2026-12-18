import AppKit
import SwiftUI

struct DisplaySettings: View {
    @ObservedObject var bar: BarController

    var body: some View {
        VStack(spacing: 0) {
            ForEach(bar.displays) { display in
                let resolved = bar.resolvedMode(for: display)
                let options = Binding(get: { bar.hoverSettings(for: display) },
                                      set: { bar.setHoverSettings($0, for: display) })
                let settings = options.wrappedValue
                let top = bar.hover ? settings.topRegion(on: display, otherApp: bar.notchApp != nil) : nil
                HStack(spacing: 22) {
                    ScreenPreview(display: display, mode: resolved, top: top, settings: settings)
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
                            let open = bar.drawerOpen(on: display)
                            Button(open ? tr("收起第二菜单栏") : tr("打开第二栏")) { bar.toggleDrawer(on: display) }
                                .buttonStyle(ActionStyle()).disabled(bar.conflict != nil)
                                .accessibilityLabel(open ? tr("收起第二菜单栏") : tr("在%@上打开第二菜单栏", display.name))
                        }
                        RevealPicker(bar: bar, display: display)
                        HStack {
                            Text(tr("第二栏布局"))
                            Spacer()
                            DrawerPicker(bar: bar, display: display)
                        }
                        if bar.drawerLayout(for: display).multiline {
                            HStack {
                                Text(tr("显示模式"))
                                Spacer()
                                GridModePicker(bar: bar, display: display)
                            }
                        }
                        if bar.hover {
                            HStack(spacing: 10) {
                                Text(tr("悬停入口"))
                                Picker(tr("悬停入口"), selection: options.source) {
                                    Text(tr("关闭")).tag(HoverSource.off)
                                    Text(tr("箭头")).tag(HoverSource.arrow)
                                    Text(display.hasCutout ? tr("刘海") : tr("顶部中央")).tag(HoverSource.top)
                                    Text(tr("两者")).tag(HoverSource.both)
                                }.pickerStyle(.segmented).labelsHidden()
                            }
                            if settings.source.usesTop {
                                HStack(spacing: 10) {
                                    if !display.hasCutout {
                                        Picker(tr("入口外观"), selection: options.style) {
                                            ForEach(TopStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                                        }.disabled(settings.policy == .split)
                                    }
                                    Picker(tr("兼容模式"), selection: options.policy) {
                                        ForEach(NotchPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                                    }.help(tr("分区共存将入口和第二菜单栏移到刘海右侧"))
                                }
                                if let app = bar.notchApp, settings.policy == .automatic {
                                    Label(tr("已为 %@ 暂停顶部入口", app), systemImage: "pause.circle")
                                        .font(.system(size: 12)).foregroundStyle(Theme.warning)
                                } else if settings.policy == .split {
                                    Label(tr("悬停入口已移到中央右侧的横条"), systemImage: "arrow.up.right")
                                        .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                                }
                            }
                        }
                    }
                }.padding(.vertical, 18)
                Divider()
            }
            SettingRow(tr("悬停展开"), "cursorarrow.rays") {
                if bar.hover {
                    Picker(tr("展开延迟"), selection: $bar.hoverDelay) {
                        ForEach([150, 250, 400, 500, 750], id: \.self) { Text(tr("%ld 毫秒", $0)).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Toggle(tr("悬停展开"), isOn: $bar.hover).labelsHidden()
            }
            Divider().padding(.leading, 35)
            if bar.hover {
                SettingRow(tr("移开后收起第二菜单栏"), "cursorarrow.motionlines") {
                    Picker(tr("移开后收起第二菜单栏"), selection: $bar.leaveDelay) {
                        ForEach([250, 400, 600, 1000, 0], id: \.self) {
                            Text($0 == 0 ? tr("从不") : tr("%ld 毫秒", $0)).tag($0)
                        }
                    }.labelsHidden().fixedSize()
                }
                Divider().padding(.leading, 35)
                SettingRow(tr("全屏时暂停悬停"), "arrow.up.left.and.arrow.down.right") {
                    Toggle(tr("全屏时暂停悬停"), isOn: $bar.pauseFullScreen).labelsHidden()
                }
                Divider().padding(.leading, 35)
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
    let top: CGRect?
    let settings: HoverSettings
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
                if display.hasCutout || (top != nil && settings.style == .notch && settings.policy != .split) {
                    UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
                        .fill(.black).frame(width: display.hasCutout ? 18 : 15, height: 6)
                }
                if top != nil && (settings.policy == .split || (!display.hasCutout && settings.style == .handle)) {
                    Capsule().fill(Theme.ink).frame(width: 12, height: 2)
                        .offset(x: settings.policy == .split ? 20 : 0, y: 3)
                }
                if mode == .panel {
                    HStack(spacing: 4) {
                        Image(systemName: "moon.fill").foregroundStyle(Theme.tint)
                        Image(systemName: "display")
                        Image(systemName: "keyboard")
                        Image(systemName: "pin")
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
                    }.font(.system(size: 6, weight: .semibold))
                        .padding(4).background(.white.opacity(0.96), in: RoundedRectangle(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                        .offset(x: top != nil && settings.policy == .split ? 36 : (top != nil || display.hasCutout ? 0 : 31), y: 13)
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
        .animation(reducedMotion ? nil : .snappy(duration: 0.2), value: settings)
        .accessibilityElement(children: .ignore).accessibilityLabel(tr("当前模式，%@", mode.title))
        .help(tr("当前模式，%@", mode.title))
    }
}
