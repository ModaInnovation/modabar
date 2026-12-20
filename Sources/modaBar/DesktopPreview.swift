import AppKit
import ModaDesign
import SwiftUI

struct DesktopPreview: View {
    @ObservedObject var bar: BarController
    @ViewState private var demoFolded = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque

    private var folded: Bool { bar.conflict == nil ? bar.folded : demoFolded }
    private var hasCutout: Bool { bar.settingsDisplay?.hasCutout == true }
    private var panel: Bool {
        guard let display = bar.settingsDisplay else { return false }
        return bar.drawerOpen(on: display) || bar.resolvedMode(for: display) == .panel
    }

    private var previewIcons: [String] {
        ["display", "moon.fill", "keyboard", "square.stack", "paperplane", "cpu", "lock", "swift", "folder", "link"]
    }
    private var toggleLabel: String {
        if bar.conflict != nil { return folded ? tr("预览展开") : tr("预览收起") }
        return folded ? tr("展开收纳区") : tr("收起图标")
    }

    private func toggle() {
        if bar.conflict != nil { demoFolded.toggle() } else { bar.toggle(on: bar.settingsDisplay) }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Wallpaper()
            VStack(spacing: 0) {
                menuBar
                if panel && !folded, let display = bar.settingsDisplay {
                    let columns = bar.drawerLayout(for: display).columns ?? 8
                    let count = min(previewIcons.count, bar.drawerLayout(for: display).multiline ? columns * 2 : columns)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(16), spacing: 5), count: min(columns, count)), spacing: 4) {
                        ForEach(previewIcons.prefix(count), id: \.self) { icon in
                            Image(systemName: icon).font(.system(size: 10, weight: .medium)).frame(height: 13)
                        }
                    }
                    .frame(width: CGFloat(min(columns, count) * 21 - 5))
                    .padding(.vertical, 5).padding(.horizontal, 8)
                    .background(ModaTheme.surfaceElevated.opacity(0.94), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ModaTheme.separator, lineWidth: 0.5))
                    .padding(.top, 5).accessibilityHidden(true)
                }
                Spacer()
                controls.padding(.bottom, 15)
            }
        }
        .frame(height: 138)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(ModaTheme.separator, lineWidth: 0.75).allowsHitTesting(false))
        .animation(reducedMotion ? nil : .snappy(duration: 0.32), value: folded)
        .animation(reducedMotion ? nil : .easeInOut(duration: 0.22), value: bar.editingLayout)
        .onChange(of: bar.conflict) { demoFolded = false }
    }

    private var menuBar: some View {
        HStack(spacing: 0) {
            if let display = bar.settingsDisplay {
                Button { bar.page = .expansion } label: {
                    HStack(spacing: 8) {
                        Image(systemName: display.builtIn ? "macbook.gen2" : "display")
                        Text(display.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.60)
                    }.frame(maxWidth: 190, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(tr("显示器设置"))
            }
            Spacer()
            HStack(spacing: hasCutout ? 10 : 15) {
                if !hasCutout {
                    Image(systemName: "display")
                    Image(systemName: "moon.fill")
                }
                Image(systemName: "keyboard")
                Image(systemName: "square.stack")
            }
            .frame(width: hasCutout ? 62 : 137, height: 36).accessibilityHidden(true)
            .mask(alignment: .trailing) {
                Rectangle().scaleEffect(x: folded || panel ? 0 : 1, anchor: .trailing)
            }
            .overlay(alignment: .bottom) {
                if bar.editingLayout { zone(tr("收纳区")).offset(y: 37) }
            }
            HStack(spacing: 7) {
                Capsule().frame(width: 1.5, height: 15).opacity(folded || panel ? 0 : 0.55)
                Button(action: toggle) {
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                        .rotationEffect(.degrees(folded ? 180 : panel ? -90 : 0))
                        .frame(width: 25, height: 23)
                        .foregroundStyle(.white).background(Theme.tint, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(toggleLabel).accessibilityLabel(toggleLabel)
            }.padding(.horizontal, hasCutout ? 6 : 12)
            HStack(spacing: hasCutout ? 10 : 14) {
                if !hasCutout { Image(systemName: "battery.75percent").font(.system(size: 16)) }
                Image(systemName: "wifi")
                Image(systemName: "switch.2")
                TimelineView(.everyMinute) { time in
                    Text(time.date, style: .time).font(.system(size: 13, weight: .medium)).monospacedDigit()
                }
            }
            .frame(height: 36).accessibilityHidden(true)
            .overlay(alignment: .bottom) {
                if bar.editingLayout { zone(tr("常驻区")).offset(y: 37) }
            }
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 18).frame(height: 37)
        .background(opaque ? ModaTheme.surfaceElevated : ModaTheme.surfaceElevated.opacity(0.78))
        .foregroundStyle(ModaTheme.textPrimary)
        .overlay(alignment: .top) {
            if hasCutout {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                    .fill(Color.black).frame(width: 76, height: 23).accessibilityHidden(true)
            }
        }
    }

    private func zone(_ name: String) -> some View {
        Label(name, systemImage: "arrow.up").font(.system(size: 12, weight: .semibold)).fixedSize()
            .padding(.horizontal, 11).frame(height: 27)
            .background(ModaTheme.surfaceElevated.opacity(0.96), in: Capsule())
            .overlay(Capsule().strokeBorder(ModaTheme.separator, lineWidth: 0.5))
    }

    private var controls: some View {
        HStack(spacing: 1) {
            if bar.editingLayout {
                Label(tr("整理中"), systemImage: "command").padding(.horizontal, 12)
                    .help(tr("按住 ⌘ 拖动系统菜单栏的图标"))
                Button(tr("完成"), systemImage: "checkmark", action: bar.editLayout)
                    .buttonStyle(ActionStyle(prominent: true)).help(tr("完成整理并收起"))
            } else {
                Button(action: toggle) {
                    Label(toggleLabel, systemImage: folded ? "arrow.left" : "arrow.right.to.line.compact")
                }.buttonStyle(DesktopButton())
                if bar.conflict == nil {
                    Divider().frame(height: 15)
                    Button(action: bar.togglePanel) {
                        Image(systemName: "magnifyingglass")
                    }.buttonStyle(DesktopButton()).help(tr("搜索菜单栏图标")).accessibilityLabel(tr("搜索菜单栏图标"))
                    Divider().frame(height: 15)
                    Button(tr("整理图标"), systemImage: "slider.horizontal.3", action: bar.editLayout)
                        .buttonStyle(DesktopButton())
                        .help(tr("在常驻区、收纳区和始终隐藏区之间拖动图标"))
                }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(4)
        .background {
            if opaque {
                Capsule().fill(ModaTheme.surfaceElevated)
            } else if #available(macOS 26, *) {
                Capsule().fill(ModaTheme.surfaceElevated.opacity(0.82)).glassEffect(.regular, in: Capsule())
            } else {
                Capsule().fill(.regularMaterial).overlay(Capsule().fill(ModaTheme.surfaceElevated.opacity(0.32)))
            }
        }
        .overlay(Capsule().strokeBorder(ModaTheme.separator, lineWidth: 0.5).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }
}

private struct DesktopButton: ButtonStyle {
    @ViewState private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 13).frame(height: 32).contentShape(Capsule())
            .background(ModaTheme.surfaceWell.opacity(configuration.isPressed ? 1.0 : hovered ? 0.85 : 0), in: Capsule())
            .onHover { hovered = $0 }
    }
}
