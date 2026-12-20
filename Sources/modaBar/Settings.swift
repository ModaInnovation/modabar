import AppKit
import ModaAppCore
import ModaDesign
import ModaPermissions
import ModaUpdate
import SwiftUI

enum SettingsPage: String, CaseIterable, Hashable {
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

    var group: ModaSettingsNavGroup {
        switch self {
        case .menuBar, .displays, .keys: .primary
        case .general, .updates: .system
        }
    }
}

struct SettingsView: View {
    @ObservedObject var bar: BarController
    @ObservedObject private var updates = UpdateCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var navItems: [ModaSettingsNavItem<SettingsPage>] {
        SettingsPage.allCases.map { page in
            ModaSettingsNavItem(
                id: page,
                title: page.title,
                symbol: page.icon,
                group: page.group,
                hasBadge: page == .updates && updates.availableVersion != nil
            )
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ModaSettingsSidebar(
                productSuffix: "Bar",
                appIcon: ModaTheme.appIcon,
                items: navItems,
                selection: $bar.page
            )
            Rectangle().fill(ModaTheme.line).frame(width: 0.5)
            VStack(spacing: 0) {
                Text(bar.page.title)
                    .font(.system(size: 20, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: ModaSettingsLayout.headingHeight)
                    .padding(.top, ModaSettingsLayout.titleBarHeight)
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
            .padding(.horizontal, ModaSettingsLayout.contentInset)
        }
        .background(ModaTheme.canvas)
        .foregroundStyle(ModaTheme.ink)
        .tint(ModaTheme.accent)
        .preferredColorScheme(.light)
        .ignoresSafeArea()
        .animation(reducedMotion ? nil : .easeOut(duration: 0.15), value: bar.page)
        .onChange(of: bar.page) { if bar.page != .keys { bar.shortcuts.cancel() } }
    }
}

private struct ConflictBanner: View {
    let conflict: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "pause.circle.fill").foregroundStyle(ModaTheme.warning)
            Text(tr("%@ 正在管理菜单栏，modaBar 已暂停。", conflict))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            IconAction(title: tr("重新检测"), symbol: "arrow.clockwise", action: retry)
        }
        .font(.system(size: 12)).foregroundStyle(ModaTheme.quiet)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(ModaTheme.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ModaTheme.warning.opacity(0.18), lineWidth: 0.7))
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
            GeneralSettings(bar: bar, loginItem: bar.loginItem)
        case .updates:
            ModaUpdateView(
                productSuffix: "Bar",
                appIcon: ModaTheme.appIcon,
                repositoryURL: URL(string: "https://github.com/ModaInnovation/modabar")!,
                releasesURL: URL(string: "https://github.com/ModaInnovation/modabar/releases")!
            )
        }
    }
}

private struct MenuBarSettings: View {
    @ObservedObject var bar: BarController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DesktopPreview(bar: bar)
            if bar.editingLayout {
                ModaSettingsCard {
                    ModaSettingRow(tr("在设置中拖拽图标"), "hand.draw") {
                        Button(tr("授权指引…"), action: bar.showAccessGuide).buttonStyle(ActionStyle())
                    }
                }
            }

            ModaSettingsSection(tr("图标管理")) {
                IconStylePicker(organizer: bar.organizer)
                ModaSettingsDivider()
                QuickSettings(quick: bar.quick)
            }

            ModaSettingsSection(tr("展开与收起")) {
                ModaSettingRow(tr("自动收起"), "timer") {
                    Picker(tr("自动收起"), selection: $bar.delay) {
                        ForEach([5, 10, 15, 30, 60, 0], id: \.self) { seconds in
                            Text(seconds == 0 ? tr("从不") : tr("%ld 秒后", seconds)).tag(seconds)
                        }
                    }.labelsHidden().fixedSize().controlSize(.regular)
                }
                ModaSettingsDivider()
                ModaSettingRow(tr("悬停展开"), "cursorarrow.rays") {
                    HStack(spacing: 10) {
                        if bar.hover {
                            Button(tr("配置悬停入口")) { bar.page = .displays }
                                .buttonStyle(.link).foregroundStyle(ModaTheme.tint)
                        }
                        Toggle(tr("悬停展开"), isOn: $bar.hover).labelsHidden()
                    }
                }
                if bar.hover {
                    ModaSettingsDivider()
                    ModaSettingRow(tr("展开延迟"), "cursorarrow.click.2") {
                        Picker(tr("展开延迟"), selection: $bar.hoverDelay) {
                            ForEach([150, 250, 400, 500, 750], id: \.self) {
                                Text(tr("%ld 毫秒", $0)).tag($0)
                            }
                        }.labelsHidden().fixedSize()
                    }
                    ModaSettingsDivider()
                    ModaSettingRow(tr("移开后收起第二菜单栏"), "cursorarrow.motionlines") {
                        Picker(tr("移开后收起第二菜单栏"), selection: $bar.leaveDelay) {
                            ForEach([250, 400, 600, 1000, 0], id: \.self) {
                                Text($0 == 0 ? tr("从不") : tr("%ld 毫秒", $0)).tag($0)
                            }
                        }.labelsHidden().fixedSize()
                    }
                    ModaSettingsDivider()
                    ModaSettingRow(tr("全屏时暂停悬停"), "arrow.up.left.and.arrow.down.right") {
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
            ModaSettingRow(tr("图标样式"), "square.grid.2x2") {
                Picker(tr("图标样式"), selection: $organizer.iconStyle) {
                    Text(tr("菜单栏原图")).tag(MenuIconStyle.menuBar)
                    Text(tr("全彩 App 图标")).tag(MenuIconStyle.application)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .help(tr("用于第二菜单栏和整理图标"))
            }
            if organizer.iconStyle == .menuBar && !organizer.canCapture {
                HStack {
                    Text(tr("读取原图需要屏幕录制权限，当前使用 App 图标。"))
                        .foregroundStyle(ModaTheme.quiet).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(tr("授权…"), action: organizer.requestArtwork).buttonStyle(.link)
                }.font(.system(size: 12)).padding(.leading, 35).padding(.bottom, 12)
            }
        }.onAppear { organizer.refreshCaptureAccess() }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var bar: BarController
    @ObservedObject var loginItem: LoginItemController
    @Bindable private var appLocale = ModaLocale.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ModaSettingsSection(tr("启动行为")) {
                ModaSettingRow(tr("启动时收起图标"), "arrow.right.to.line.compact") {
                    Toggle(tr("启动时收起图标"), isOn: $bar.foldAtLaunch).labelsHidden()
                }
                ModaSettingsDivider()
                ModaSettingRow(tr("登录时启动"), "power") {
                    HStack(spacing: 10) {
                        if loginItem.requiresApproval {
                            Button(tr("前往批准"), action: loginItem.openSystemSettings).buttonStyle(.link)
                        }
                        Toggle(
                            tr("登录时启动"),
                            isOn: Binding(
                                get: { loginItem.isEnabled },
                                set: { enabled in
                                    loginItem.setEnabled(enabled)
                                    if loginItem.requiresApproval {
                                        loginItem.openSystemSettings()
                                    }
                                }
                            )
                        ).labelsHidden()
                    }
                }
                if let error = loginItem.lastError, !error.isEmpty {
                    Text(tr("请将 modaBar 放入「应用程序」后重试。%@", error))
                        .font(.callout).foregroundStyle(ModaTheme.danger).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 35).padding(.bottom, 12)
                }
            }

            ModaSettingsSection(tr("权限")) {
                ModaPermissionRow(
                    tr("菜单栏访问权限"),
                    symbol: "lock.shield",
                    detail: bar.access == .full ? tr("可以读取、排列并打开菜单栏项目。") : tr("部分功能需要完成系统授权。"),
                    status: ModaPermissionStatus(accessibility: bar.access),
                    statusLabel: bar.access.menuTitle,
                    actionTitle: tr("授权指引…"),
                    actionDisabled: bar.conflict != nil,
                    onAction: bar.showAccessGuide,
                    onRefresh: bar.refreshAccess
                )
            }

            ModaSettingsSection(tr("界面")) {
                ModaSettingRow(tr("语言"), "globe") {
                    Picker(tr("语言"), selection: $appLocale.preference) {
                        Text(tr("跟随系统")).tag(ModaLanguage.system)
                        Text(verbatim: "简体中文").tag(ModaLanguage.chinese)
                        Text(verbatim: "English").tag(ModaLanguage.english)
                    }.labelsHidden().fixedSize()
                }
            }

            ModaSettingsSection(tr("诊断与反馈")) {
                ModaSettingRow(tr("诊断报告"), "doc.zipper") {
                    Button(tr("导出诊断报告…"), action: bar.exportDiagnosticsReport)
                        .buttonStyle(ActionStyle())
                }
                ModaSettingsDivider()
                ModaSettingRow(tr("环境摘要"), "doc.on.clipboard") {
                    Button(tr("复制环境摘要"), action: bar.copyEnvironmentSummary)
                        .buttonStyle(ActionStyle())
                }
                if !bar.diagnosticsNotice.isEmpty {
                    Text(bar.diagnosticsNotice)
                        .font(.system(size: 12)).foregroundStyle(ModaTheme.success)
                        .padding(.leading, 35).padding(.bottom, 6)
                }
                if !bar.diagnosticsError.isEmpty {
                    Text(bar.diagnosticsError)
                        .font(.system(size: 12)).foregroundStyle(ModaTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 35).padding(.bottom, 6)
                }
                HStack(spacing: 12) {
                    Text(tr("诊断包仅保存在本机，不含截图、搜索词或菜单栏文本，发送前可自行解压检查。"))
                        .font(.system(size: 12)).foregroundStyle(ModaTheme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Link(destination: DiagnosticsCenter.feedbackURL) {
                        HStack(spacing: 4) {
                            Text(tr("反馈问题"))
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                        .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(ModaTheme.tint)
                }
                .padding(.leading, 35).padding(.bottom, 12)
            }
        }
        .onAppear { bar.refreshPermissions() }
    }
}
