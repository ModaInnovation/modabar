import AppKit
import ModaDesign
import SwiftUI

struct DisplaySettings: View {
    @ObservedObject var bar: BarController
    @ViewState private var selectedID: String?

    private var selectedDisplay: Display? {
        bar.displays.first { $0.id == selectedID } ?? bar.settingsDisplay
    }

    var body: some View {
        Group {
            if let display = selectedDisplay {
                let settings = bar.hoverSettings(for: display)
                let top = bar.hover ? settings.topRegion(on: display, otherApp: bar.notchApp != nil) : nil
                let open = bar.drawerOpen(on: display)
                let mode = open ? RevealMode.panel : bar.resolvedMode(for: display)
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        ScreenPreview(display: display, mode: mode, top: top, settings: settings)
                        VStack(alignment: .leading, spacing: 6) {
                            if bar.displays.count > 1 {
                                Picker(tr("显示器"), selection: Binding(get: { display.id }, set: { selectedID = $0 })) {
                                    ForEach(bar.displays) { screen in
                                        Text(screen.name).tag(screen.id)
                                    }
                                }.labelsHidden().pickerStyle(.menu).help(display.name)
                            } else {
                                Text(display.name).font(.system(size: 17, weight: .semibold)).lineLimit(1).help(display.name)
                            }
                            let type = display.hasCutout ? tr("刘海屏") : display.builtIn ? tr("内建屏") : tr("外接屏")
                            Text(verbatim: "\(type) · \(Int(display.frame.width)) × \(Int(display.frame.height))")
                                .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                            Label(mode.title, systemImage: "menubar.rectangle")
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.tint)
                        }
                        Spacer(minLength: 0)
                        Button(open ? tr("收起第二菜单栏") : tr("打开第二菜单栏")) { bar.toggleDrawer(on: display) }
                            .buttonStyle(ActionStyle()).disabled(bar.conflict != nil)
                            .accessibilityLabel(open ? tr("收起第二菜单栏") : tr("在%@上打开第二菜单栏", display.name))
                    }
                    ModaSettingsSection(tr("展开与布局")) {
                        ModaSettingRow(tr("展开方式"), "menubar.rectangle") {
                            RevealPicker(bar: bar, display: display).fixedSize()
                        }
                        ModaSettingsDivider()
                        ModaSettingRow(tr("第二菜单栏布局"), "rectangle.grid.3x2") {
                            DrawerPicker(bar: bar, display: display)
                        }
                        if bar.drawerLayout(for: display).multiline {
                            ModaSettingsDivider()
                            ModaSettingRow(tr("显示模式"), "text.below.photo") {
                                GridModePicker(bar: bar, display: display)
                            }
                        }
                    }
                    HoverControls(bar: bar, display: display)
                }
            } else {
                Text(tr("没有检测到显示器"))
                    .foregroundStyle(Theme.quiet)
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
        .onAppear { selectedID = selectedDisplay?.id }
        .onChange(of: bar.displays) { selectedID = selectedDisplay?.id }
    }
}

private struct HoverControls: View {
    @ObservedObject var bar: BarController
    let display: Display

    var body: some View {
        let options = Binding(get: { bar.hoverSettings(for: display) }, set: { bar.setHoverSettings($0, for: display) })
        let settings = options.wrappedValue
        ModaSettingsSection(tr("悬停展开")) {
            Group {
                ModaSettingRow(tr("悬停入口"), "cursorarrow.rays") {
                    Picker(tr("悬停入口"), selection: options.source) {
                        Text(tr("关闭")).tag(HoverSource.off)
                        Text(tr("箭头")).tag(HoverSource.arrow)
                        Text(display.hasCutout ? tr("刘海") : tr("顶部中央")).tag(HoverSource.top)
                        Text(tr("两者")).tag(HoverSource.both)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if settings.source.usesTop {
                    if !display.hasCutout {
                        ModaSettingsDivider()
                        ModaSettingRow(tr("入口外观"), "rectangle.topthird.inset.filled") {
                            Picker(tr("入口外观"), selection: options.style) {
                                ForEach(TopStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().fixedSize().disabled(settings.policy == .split)
                        }
                    }
                    ModaSettingsDivider()
                    ModaSettingRow(tr("兼容模式"), "rectangle.split.2x1") {
                        Picker(tr("兼容模式"), selection: options.policy) {
                            ForEach(NotchPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize().help(tr("分区共存将入口和第二菜单栏移到刘海右侧"))
                    }
                }
            }.disabled(!bar.hover)
            Group {
                if !bar.hover {
                    Button(tr("前往「菜单栏」开启悬停展开")) { bar.page = .menuBar }.buttonStyle(.link)
                } else if settings.source.usesTop {
                    if let app = bar.notchApp, settings.policy == .automatic {
                        Label(tr("已为 %@ 暂停顶部入口", app), systemImage: "pause.circle").foregroundStyle(Theme.warning)
                    } else if settings.policy == .split {
                        Label(tr("悬停入口已移到中央右侧的横条"), systemImage: "arrow.up.right").foregroundStyle(Theme.quiet)
                    }
                }
            }.font(.system(size: 12)).padding(.leading, 35).padding(.bottom, 10)
        }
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
                .foregroundStyle(ModaTheme.textPrimary)
                .padding(.horizontal, 5).frame(height: 10).background(ModaTheme.surfaceElevated.opacity(0.84))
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
                        .foregroundStyle(ModaTheme.textPrimary)
                        .padding(4).background(ModaTheme.surfaceElevated.opacity(0.96), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ModaTheme.separator, lineWidth: 0.5))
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
