import AppKit
import ServiceManagement
import SwiftUI

final class SettingsWindow: NSWindow {
    private static var width: CGFloat { AppLocale.shared.language == .english ? 742 : 694 }
    private unowned let controller: BarController

    init(controller: BarController) {
        self.controller = controller
        let initial = CGSize(width: Self.width, height: 502)
        super.init(contentRect: CGRect(origin: .zero, size: initial),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = tr("modaBar 设置")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        toolbarStyle = .unified
        toolbar = NSToolbar(identifier: "modaBar.settings")
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .aqua)
        backgroundColor = NSColor(Theme.canvas)
        let host = NSHostingView(rootView: SettingsView(bar: controller) { [weak self] height in
            self?.resize(to: height)
        }.appLocale())
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        center()
    }

    func refreshLanguage() {
        title = tr("modaBar 设置")
        resize(to: frame.height)
    }

    // 切页时保持标题栏和鼠标下的导航位置稳定。
    private func resize(to height: CGFloat) {
        let limit = (screen ?? NSScreen.main)?.visibleFrame ?? frame
        let height = min(ceil(height), limit.height)
        guard height > 0, abs(height - frame.height) >= 1 || frame.width != Self.width else { return }
        let left = min(max(frame.minX, limit.minX), limit.maxX - Self.width)
        let next = CGRect(x: left, y: max(frame.maxY - height, limit.minY), width: Self.width, height: height)
        setFrame(next, display: true, animate: isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil); return true
            case "q": NSApp.terminate(nil); return true
            case let key?:
                if let index = Int(key), (1...SettingsPage.allCases.count).contains(index) {
                    controller.page = SettingsPage.allCases[index - 1]
                    return true
                }
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

enum SettingsPage: String, CaseIterable {
    case general = "菜单栏"
    case displays = "显示器"
    case keys = "快捷键"
    case updates = "更新"

    var title: String { tr(rawValue) }

    var icon: String {
        switch self {
        case .general: "menubar.rectangle"
        case .displays: "display"
        case .keys: "keyboard"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var bar: BarController
    let resize: (CGFloat) -> Void
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    private let headerHeight: CGFloat = 62

    var body: some View {
        VStack(spacing: 0) {
            SettingsToolbar(bar: bar).frame(height: headerHeight)
            ScrollView {
                VStack(spacing: 14) {
                    switch bar.page {
                    case .general:
                        if bar.editingLayout && bar.access == .full {
                            LayoutEditor(organizer: bar.organizer, quick: bar.quick, choosingShortcut: bar.choosingShortcut,
                                         done: bar.editLayout, bind: bar.bindShortcut)
                        } else {
                            GeneralSettings(bar: bar)
                        }
                    case .displays: DisplaySettings(bar: bar)
                    case .keys: KeySettings(keys: bar.shortcuts, quick: bar.quick, enabled: bar.conflict == nil,
                                            choose: bar.chooseShortcut)
                    case .updates: UpdatePreferences()
                    }
                    if let conflict = bar.conflict, bar.page != .updates {
                        HStack(spacing: 9) {
                            Image(systemName: "pause.circle.fill").foregroundStyle(Theme.warning)
                            Text(tr("%@ 正在管理菜单栏，modaBar 已暂停。", conflict))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            IconAction(title: tr("重新检测"), symbol: "arrow.clockwise", action: bar.checkConflict)
                        }
                        .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Theme.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 18)
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    resize(height + headerHeight)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
            .id(bar.page)
            .transition(reducedMotion ? .identity : .opacity)
        }
        .animation(reducedMotion ? nil : .easeOut(duration: 0.15), value: bar.page)
        .background(Theme.canvas).foregroundStyle(Theme.ink)
        .tint(Theme.tint).preferredColorScheme(.light).ignoresSafeArea()
        .onChange(of: bar.page) { if bar.page != .keys { bar.shortcuts.cancel() } }
    }
}

private struct SettingsToolbar: View {
    @ObservedObject var bar: BarController
    @ObservedObject private var updates = UpdateCenter.shared
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @ViewState private var hover: SettingsPage?

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Image(nsImage: Theme.appIcon).resizable().frame(width: 42, height: 42)
                    .frame(width: 24, height: 18).accessibilityHidden(true)
                BrandName(size: 19)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(SettingsPage.allCases, id: \.self) { page in
                    let current = page == bar.page
                    Button { bar.page = page } label: {
                        HStack(spacing: 6) {
                            Image(systemName: page.icon).font(.system(size: 14, weight: .medium))
                                .frame(width: 18).accessibilityHidden(true)
                            Text(page.title).font(.system(size: 13, weight: current ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(current ? Theme.tint : Theme.quiet)
                        .padding(.horizontal, 10)
                        .frame(minWidth: page == .updates ? 77 : 89, minHeight: 32)
                        .fixedSize()
                        .background {
                            if current {
                                Capsule().fill(.white)
                                    .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: selection)
                            } else if hover == page { Capsule().fill(.white.opacity(0.55)) }
                        }
                        .overlay(alignment: .topTrailing) {
                            if page == .updates, updates.availableVersion != nil {
                                Circle().fill(Theme.tint).frame(width: 6, height: 6).padding(5)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain).onHover { hover = $0 ? page : nil }
                    .accessibilityAddTraits(current ? .isSelected : [])
                    .help(page == .updates ? tr("软件更新") : page.title)
                }
            }
            .padding(3).background(Theme.well, in: Capsule())
            .animation(reducedMotion ? nil : .snappy(duration: 0.24), value: bar.page)
        }
        .padding(.leading, 98).padding(.trailing, 21).padding(.bottom, 8)
    }
}

struct RevealPicker: View {
    @ObservedObject var bar: BarController
    let display: Display

    var body: some View {
        Picker(tr("展开方式"), selection: Binding(get: { bar.mode(for: display) }, set: { bar.setMode($0, for: display) })) {
            ForEach(RevealMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
    }
}

struct DrawerPicker: View {
    @ObservedObject var bar: BarController
    let display: Display

    var body: some View {
        let layout = Binding(get: { bar.drawerLayout(for: display) }, set: { bar.setDrawerLayout($0, for: display) })
        HStack(spacing: 12) {
            Picker(tr("第二栏布局"), selection: layout.multiline) {
                Text(tr("单行")).tag(false)
                Text(tr("多行")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            if layout.wrappedValue.multiline {
                Picker(tr("每行图标数"), selection: layout.count) {
                    ForEach(DrawerLayout.range, id: \.self) { count in
                        Text(tr("每行 %ld 个", count)).tag(count)
                    }
                }.labelsHidden().fixedSize()
            }
        }
    }
}

struct GridModePicker: View {
    @ObservedObject var bar: BarController
    let display: Display

    var body: some View {
        let layout = Binding(get: { bar.drawerLayout(for: display) }, set: { bar.setDrawerLayout($0, for: display) })
        Picker(tr("显示模式"), selection: layout.compact) {
            Text(tr("简洁（仅图标）")).tag(true)
            Text(tr("完整（含名称）")).tag(false)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }
}

struct IconStylePicker: View {
    @ObservedObject var organizer: MenuOrganizer

    var body: some View {
        VStack(spacing: 0) {
            SettingRow(tr("图标样式"), "square.grid.2x2") {
                Picker(tr("图标样式"), selection: $organizer.iconStyle) {
                    Text(tr("菜单栏原图")).tag(MenuIconStyle.menuBar)
                    Text(tr("全彩 App 图标")).tag(MenuIconStyle.application)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .help(tr("用于第二菜单栏和整理图标"))
            }
            if organizer.iconStyle == .menuBar && !organizer.canCapture {
                HStack {
                    Text(tr("读取原图需要屏幕录制权限，当前使用 App 图标。"))
                        .foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(tr("授权…"), action: organizer.requestArtwork).buttonStyle(.link)
                }.font(.system(size: 12)).padding(.leading, 35).padding(.bottom, 12)
            }
        }.onAppear { organizer.refreshCaptureAccess() }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var bar: BarController
    @Bindable private var appLocale = AppLocale.shared

    var body: some View {
        DesktopPreview(bar: bar)
        if bar.editingLayout {
            SettingRow(tr("在设置中拖拽图标"), "hand.draw") {
                Button(tr("授权指引…"), action: bar.showAccessGuide).buttonStyle(ActionStyle())
            }.padding(.horizontal, 9)
        }
        VStack(spacing: 0) {
            if let display = bar.settingsDisplay {
                SettingRow(tr("展开方式"), "menubar.rectangle") {
                    RevealPicker(bar: bar, display: display).fixedSize()
                }
                Divider().padding(.leading, 35)
                SettingRow(tr("第二栏布局"), "rectangle.grid.3x2") {
                    DrawerPicker(bar: bar, display: display)
                }
                Divider().padding(.leading, 35)
                if bar.drawerLayout(for: display).multiline {
                    SettingRow(tr("显示模式"), "text.below.photo") {
                        GridModePicker(bar: bar, display: display)
                    }
                    Divider().padding(.leading, 35)
                }
            }
            IconStylePicker(organizer: bar.organizer)
            Divider().padding(.leading, 35)
            QuickSettings(quick: bar.quick)
            Divider().padding(.leading, 35)
            SettingRow(tr("自动收起"), "timer") {
                Picker(tr("自动收起"), selection: $bar.delay) {
                    ForEach([5, 10, 15, 30, 60, 0], id: \.self) { seconds in
                        Text(seconds == 0 ? tr("从不") : tr("%ld 秒后", seconds)).tag(seconds)
                    }
                }.labelsHidden().fixedSize().controlSize(.regular)
            }
            Divider().padding(.leading, 35)
            SettingRow(tr("悬停展开"), "cursorarrow.rays", value: bar.hover ? tr("%ld 毫秒", bar.hoverDelay) : nil) {
                Button(tr("显示器设置")) { bar.page = .displays }.buttonStyle(.link)
                Toggle(tr("悬停展开"), isOn: $bar.hover).labelsHidden()
                    .help(tr("在显示器设置中选择箭头或屏幕顶部作为入口"))
            }
            Divider().padding(.leading, 35)
            SettingRow(tr("启动时收起图标"), "arrow.right.to.line.compact") {
                Toggle(tr("启动时收起图标"), isOn: $bar.foldAtLaunch).labelsHidden()
            }
            Divider().padding(.leading, 35)
            SettingRow(tr("登录时启动"), "power") {
                if bar.login == .requiresApproval {
                    Button(tr("前往批准")) { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.link)
                }
                Toggle(tr("登录时启动"), isOn: Binding(get: { bar.login == .enabled }, set: bar.setLogin)).labelsHidden()
            }
            if !bar.loginError.isEmpty {
                Text(tr("请将 modaBar 放入「应用程序」后重试。%@", bar.loginError))
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Divider().padding(.leading, 35)
            SettingRow(tr("语言"), "globe") {
                Picker(tr("语言"), selection: $appLocale.preference) {
                    Text(tr("跟随系统")).tag(AppLanguage.system)
                    Text(verbatim: "简体中文").tag(AppLanguage.chinese)
                    Text(verbatim: "English").tag(AppLanguage.english)
                }.labelsHidden().fixedSize()
            }
        }.padding(.horizontal, 9)
    }
}
