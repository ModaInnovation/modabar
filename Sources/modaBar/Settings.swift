import AppKit
import ServiceManagement
import SwiftUI

final class SettingsWindow: NSWindow {
    private static let size = CGSize(width: 796, height: 620)
    private unowned let controller: BarController

    init(controller: BarController) {
        self.controller = controller
        super.init(contentRect: CGRect(origin: .zero, size: Self.size),
                   styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = tr("modaBar 设置")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .aqua)
        backgroundColor = NSColor(Theme.canvas)
        let host = NSHostingView(rootView: SettingsView(bar: controller).appLocale())
        host.safeAreaRegions = []
        host.sizingOptions = []
        contentView = host
        center()
    }

    func refreshLanguage() {
        title = tr("modaBar 设置")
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
    case menuBar = "菜单栏"
    case displays = "显示器"
    case keys = "快捷键"
    case general = "通用"
    case updates = "更新"

    var title: String { tr(rawValue) }

    var icon: String {
        switch self {
        case .menuBar: "menubar.rectangle"
        case .displays: "display"
        case .keys: "keyboard"
        case .general: "gearshape"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
}

// 左上方留给原生窗口按钮与系统共享指示器，图标和页面标题共用下一行。
private enum SettingsLayout {
    static let titleBarHeight: CGFloat = 32
    static let headingHeight: CGFloat = 40
    static let contentInset: CGFloat = 22
}

private struct SettingsView: View {
    @ObservedObject var bar: BarController
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(bar: bar)
            Rectangle().fill(Theme.line).frame(width: 0.5)
            VStack(spacing: 0) {
                Text(bar.page.title)
                    .font(.system(size: 20, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: SettingsLayout.headingHeight)
                    .padding(.top, SettingsLayout.titleBarHeight)
                if let conflict = bar.conflict {
                    ConflictBanner(conflict: conflict, retry: bar.checkConflict)
                }
                ScrollView {
                    SettingsPageContent(bar: bar)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.automatic)
                .id(bar.page)
                .transition(reducedMotion ? .identity : .opacity)
                if bar.page == .keys {
                    ShortcutActions(keys: bar.shortcuts, choose: bar.chooseShortcut)
                        .disabled(bar.conflict != nil)
                }
            }
            .padding(.horizontal, SettingsLayout.contentInset)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink)
        .tint(Theme.tint)
        .preferredColorScheme(.light)
        .ignoresSafeArea()
        .animation(reducedMotion ? nil : .easeOut(duration: 0.15), value: bar.page)
        .onChange(of: bar.page) { if bar.page != .keys { bar.shortcuts.cancel() } }
    }
}

private struct SettingsSidebar: View {
    @ObservedObject var bar: BarController
    @ObservedObject private var updates = UpdateCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Image(nsImage: Theme.appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                BrandName(size: 18)
            }
            .frame(height: SettingsLayout.headingHeight)
            .padding(.top, SettingsLayout.titleBarHeight)

            ForEach(SettingsPage.allCases, id: \.self) { page in
                if page == .general {
                    Divider().padding(.horizontal, 10).padding(.vertical, 10)
                }
                SettingsNavigationRow(page: page, selected: page == bar.page,
                                      updateAvailable: page == .updates && updates.availableVersion != nil) {
                    bar.page = page
                }
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(width: 136)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.well.opacity(0.35))
    }
}

private struct SettingsNavigationRow: View {
    let page: SettingsPage
    let selected: Bool
    let updateAvailable: Bool
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: page.icon).font(.system(size: 14, weight: .medium))
                    .frame(width: 18).accessibilityHidden(true)
                Text(page.title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if updateAvailable {
                    Circle().fill(Theme.tint).frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(selected ? Theme.tint : Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(selected ? Theme.tint.opacity(0.11) : hovered ? Theme.well : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.vertical, 1)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ConflictBanner: View {
    let conflict: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "pause.circle.fill").foregroundStyle(Theme.warning)
            Text(tr("%@ 正在管理菜单栏，modaBar 已暂停。", conflict))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            IconAction(title: tr("重新检测"), symbol: "arrow.clockwise", action: retry)
        }
        .font(.system(size: 12)).foregroundStyle(Theme.quiet)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.warning.opacity(0.18), lineWidth: 0.7))
        .padding(.bottom, 12)
    }
}

private struct SettingsPageContent: View {
    @ObservedObject var bar: BarController

    var body: some View {
        switch bar.page {
        case .menuBar:
            if bar.editingLayout && bar.access == .full {
                LayoutEditor(organizer: bar.organizer, quick: bar.quick, choosingShortcut: bar.choosingShortcut,
                             done: bar.editLayout, bind: bar.bindShortcut)
            } else {
                MenuBarSettings(bar: bar)
            }
        case .displays:
            DisplaySettings(bar: bar)
        case .keys:
            KeySettings(keys: bar.shortcuts, quick: bar.quick).disabled(bar.conflict != nil)
        case .general:
            GeneralSettings(bar: bar)
        case .updates:
            UpdatePreferences()
        }
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader).padding(.leading, 2)
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .background(.white, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.7))
        }
    }
}

private struct MenuBarSettings: View {
    @ObservedObject var bar: BarController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DesktopPreview(bar: bar)
            if bar.editingLayout {
                SettingRow(tr("在设置中拖拽图标"), "hand.draw") {
                    Button(tr("授权指引…"), action: bar.showAccessGuide).buttonStyle(ActionStyle())
                }
            }

            SettingsSection(tr("图标管理")) {
                IconStylePicker(organizer: bar.organizer)
                Divider().padding(.leading, 35)
                QuickSettings(quick: bar.quick)
            }

            SettingsSection(tr("展开与收起")) {
                SettingRow(tr("自动收起"), "timer") {
                    Picker(tr("自动收起"), selection: $bar.delay) {
                        ForEach([5, 10, 15, 30, 60, 0], id: \.self) { seconds in
                            Text(seconds == 0 ? tr("从不") : tr("%ld 秒后", seconds)).tag(seconds)
                        }
                    }.labelsHidden().fixedSize().controlSize(.regular)
                }
                Divider().padding(.leading, 35)
                SettingRow(tr("悬停展开"), "cursorarrow.rays") {
                    if bar.hover {
                        Button(tr("配置悬停入口")) { bar.page = .displays }
                            .buttonStyle(.link).foregroundStyle(Theme.tint)
                    }
                    Toggle(tr("悬停展开"), isOn: $bar.hover).labelsHidden()
                }
                if bar.hover {
                    Divider().padding(.leading, 35)
                    SettingRow(tr("展开延迟"), "cursorarrow.click.2") {
                        Picker(tr("展开延迟"), selection: $bar.hoverDelay) {
                            ForEach([150, 250, 400, 500, 750], id: \.self) {
                                Text(tr("%ld 毫秒", $0)).tag($0)
                            }
                        }.labelsHidden().fixedSize()
                    }
                    Divider().padding(.leading, 35)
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
                }
            }
        }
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
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(tr("启动行为")) {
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
                        .padding(.leading, 35).padding(.bottom, 12)
                }
            }

            SettingsSection(tr("权限")) {
                SettingRow(tr("菜单栏访问权限"), "lock.shield") {
                    if bar.access == .full {
                        Label(bar.access.title, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    } else {
                        Text(bar.access.title).foregroundStyle(bar.access == .limited ? Theme.warning : Theme.quiet)
                        Button(tr("授权指引…"), action: bar.showAccessGuide).buttonStyle(ActionStyle())
                            .disabled(bar.conflict != nil)
                    }
                    IconAction(title: tr("重新检测"), symbol: "arrow.clockwise", action: bar.refreshAccess)
                }
                Text(bar.access == .full ? tr("可以读取、排列并打开菜单栏项目。") : tr("部分功能需要完成系统授权。"))
                    .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                    .padding(.leading, 35).padding(.bottom, 12)
            }

            SettingsSection(tr("界面")) {
                SettingRow(tr("语言"), "globe") {
                    Picker(tr("语言"), selection: $appLocale.preference) {
                        Text(tr("跟随系统")).tag(AppLanguage.system)
                        Text(verbatim: "简体中文").tag(AppLanguage.chinese)
                        Text(verbatim: "English").tag(AppLanguage.english)
                    }.labelsHidden().fixedSize()
                }
            }

            SettingsSection(tr("诊断与反馈")) {
                SettingRow(tr("诊断报告"), "doc.zipper") {
                    Button(tr("导出诊断报告…"), action: bar.exportDiagnosticsReport)
                        .buttonStyle(ActionStyle())
                }
                Divider().padding(.leading, 35)
                SettingRow(tr("环境摘要"), "doc.on.clipboard") {
                    Button(tr("复制环境摘要"), action: bar.copyEnvironmentSummary)
                        .buttonStyle(ActionStyle())
                }
                if !bar.diagnosticsNotice.isEmpty {
                    Text(bar.diagnosticsNotice)
                        .font(.system(size: 12)).foregroundStyle(Theme.success)
                        .padding(.leading, 35).padding(.bottom, 6)
                }
                if !bar.diagnosticsError.isEmpty {
                    Text(bar.diagnosticsError)
                        .font(.system(size: 12)).foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 35).padding(.bottom, 6)
                }
                HStack(spacing: 12) {
                    Text(tr("诊断包仅保存在本机，不含截图、搜索词或菜单栏文本，发送前可自行解压检查。"))
                        .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Link(destination: DiagnosticsCenter.feedbackURL) {
                        HStack(spacing: 4) {
                            Text(tr("反馈问题"))
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(Theme.tint)
                }
                .padding(.leading, 35).padding(.bottom, 12)
            }
        }
        .onAppear { bar.refreshAccess() }
    }
}
