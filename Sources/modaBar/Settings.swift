import AppKit
import ModaAppCore
import ModaDesign
import ModaDiagnostics
import ModaPermissions
import ModaUpdate
import SwiftUI

enum SettingsPage: String, CaseIterable, Hashable {
    case menuBar = "菜单栏整理"
    case expansion = "展开与触发"
    case keys = "快捷键"
    case general = "通用"
    case updates = "更新"

    var title: String { tr(rawValue) }

    var icon: String {
        switch self {
        case .menuBar: "menubar.rectangle"
        case .expansion: "slider.horizontal.3"
        case .keys: "keyboard"
        case .general: "gearshape"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    var group: ModaSettingsNavGroup {
        switch self {
        case .menuBar, .expansion, .keys: .primary
        case .general, .updates: .system
        }
    }
}

struct SettingsView: View {
    @ObservedObject var bar: BarController
    @ObservedObject private var preferences: PreferencesStore
    @ObservedObject private var updates = UpdateCenter.shared

    init(bar: BarController) {
        self.bar = bar
        self.preferences = bar.preferences
    }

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
        let _ = preferences.iconStyle
        ModaSettingsContainer(
            productSuffix: "Bar",
            appIcon: ModaTheme.appIcon,
            items: navItems,
            selection: $bar.page,
            pageTitle: bar.page.title
        ) {
            if let conflict = bar.conflict {
                ConflictBanner(conflict: conflict, retry: bar.checkConflict)
            }
            SettingsPageContent(bar: bar)
        }
        .modaAppearance()
        .onChange(of: bar.page) { previous, next in
            if next != .keys { bar.shortcuts.cancel() }
            if previous == .menuBar && next != .menuBar {
                bar.organizer.discardAndCancel()
            }
        }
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
    }
}

private struct SettingsPageContent: View {
    @ObservedObject var bar: BarController

    var body: some View {
        switch bar.page {
        case .menuBar:
            if bar.access == .full && bar.conflict == nil {
                LayoutEditor(
                    organizer: bar.organizer,
                    quick: bar.quick,
                    preferences: bar.preferences,
                    bind: bar.bindShortcut
                )
                .onAppear { bar.organizer.prepareCanvas() }
            } else {
                MenuBarLockedView(bar: bar)
            }
        case .expansion:
            DisplaySettings(bar: bar, preferences: bar.preferences, quick: bar.quick)
        case .keys:
            KeySettings(bar: bar, keys: bar.shortcuts, quick: bar.quick).disabled(bar.conflict != nil)
        case .general:
            GeneralSettings(bar: bar, preferences: bar.preferences, loginItem: bar.loginItem)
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

private struct MenuBarLockedView: View {
    @ObservedObject var bar: BarController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DesktopPreview(bar: bar)
            if bar.access != .full {
                ModaSettingsCard {
                    ModaSettingRow(
                        tr("直接编排真实菜单栏图标"),
                        "lock.shield",
                        detail: tr("授权「菜单栏访问权限」后，可在这里拖动图标调整常驻区、收纳区和始终隐藏。")
                    ) {
                        Button(tr("授权指引…"), action: bar.showAccessGuide)
                            .buttonStyle(ActionStyle(prominent: true))
                            .disabled(bar.conflict != nil)
                    }
                }
            }
            ModaSettingsSection(tr("外观")) {
                IconStylePicker(preferences: bar.preferences, organizer: bar.organizer)
            }
        }
    }
}

struct RevealPicker: View {
    @ObservedObject var preferences: PreferencesStore
    let display: Display

    var body: some View {
        ModaSegmentedPicker(tr("展开方式"), selection: Binding(
            get: { preferences.mode(for: display) },
            set: { preferences.setMode($0, for: display) }
        ), options: RevealMode.allCases) { $0.title }
    }
}

struct DrawerPicker: View {
    @ObservedObject var preferences: PreferencesStore
    let display: Display

    var body: some View {
        let layout = Binding(
            get: { preferences.drawerLayout(for: display) },
            set: { preferences.setDrawerLayout($0, for: display) }
        )
        HStack(spacing: 12) {
            ModaSegmentedPicker(tr("第二菜单栏布局"), selection: layout.multiline, options: [false, true]) { $0 ? tr("多行") : tr("单行") }
            if layout.wrappedValue.multiline {
                ModaMenuPicker(tr("每行图标数"), selection: layout.count, options: Array(DrawerLayout.range)) { tr("每行 %ld 个", $0) }
            }
        }
    }
}

struct GridModePicker: View {
    @ObservedObject var preferences: PreferencesStore
    let display: Display

    var body: some View {
        let layout = Binding(
            get: { preferences.drawerLayout(for: display) },
            set: { preferences.setDrawerLayout($0, for: display) }
        )
        ModaSegmentedPicker(tr("显示模式"), selection: layout.compact, options: [true, false]) { $0 ? tr("简洁（仅图标）") : tr("完整（含名称）") }
    }
}

struct IconStylePicker: View {
    @ObservedObject var preferences: PreferencesStore
    @ObservedObject var organizer: MenuOrganizer

    var body: some View {
        VStack(spacing: 0) {
            ModaSettingRow(tr("图标样式"), "square.grid.2x2") { IconStyleSegments(preferences: preferences) }
            CaptureAccessHint(preferences: preferences, organizer: organizer).padding(.leading, 35).padding(.bottom, 12)
        }
    }
}

struct IconStyleSegments: View {
    @ObservedObject var preferences: PreferencesStore

    var body: some View {
        ModaSegmentedPicker(tr("图标样式"), selection: $preferences.iconStyle, options: [.menuBar, .monochrome, .application]) { style in
            switch style {
            case .menuBar: tr("菜单栏原图")
            case .monochrome: tr("单色菜单栏图标")
            case .application: tr("全彩 App 图标")
            }
        }
            .help(tr("用于第二菜单栏和整理图标"))
    }
}

struct CaptureAccessHint: View {
    @ObservedObject var preferences: PreferencesStore
    @ObservedObject var organizer: MenuOrganizer

    var body: some View {
        Group {
            if preferences.iconStyle != .application && !organizer.canCapture {
                HStack {
                    Text(tr("读取原图需要屏幕录制权限，当前使用 App 图标。"))
                        .foregroundStyle(ModaTheme.quiet).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(tr("授权…"), action: organizer.requestArtwork).buttonStyle(.link)
                }.font(.system(size: 12))
            }
        }.onAppear { organizer.refreshCaptureAccess() }
    }
}

private struct GeneralSettings: View {
    @ObservedObject var bar: BarController
    @ObservedObject var preferences: PreferencesStore
    let loginItem: LoginItemController

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ModaSettingsSection(tr("启动行为")) {
                ModaSettingRow(tr("启动时收起图标"), "arrow.right.to.line.compact") {
                    Toggle(tr("启动时收起图标"), isOn: $preferences.foldAtLaunch).labelsHidden()
                }
                ModaSettingsDivider()
                ModaLoginItemRow(controller: loginItem, symbol: "power")
            }

            ModaSettingsSection(tr("权限")) {
                ModaPermissionRow(
                    tr("菜单栏访问权限"),
                    kind: .accessibility,
                    monitor: bar.permissionMonitor,
                    symbol: "lock.shield",
                    detail: bar.access == .full ? tr("可以读取、排列并打开菜单栏项目。") : tr("部分功能需要完成系统授权。"),
                    statusLabel: bar.access.menuTitle,
                    actionTitle: tr("授权指引…"),
                    actionDisabled: bar.conflict != nil,
                    onAction: bar.showAccessGuide
                )
            }

            ModaSettingsSection(tr("界面")) {
                ModaAppearanceRow(symbol: "circle.lefthalf.filled")
                ModaSettingsDivider()
                ModaLanguageRow(symbol: "globe")
            }

            MenuBarSpacingSection(spacing: bar.spacing, relaunch: bar.relaunchSelf)

            ModaDiagnosticsSection(
                config: DiagnosticsCenter.feedbackConfig,
                center: bar.diagnostics.center,
                locale: .shared,
                extraSectionsProvider: { bar.diagnostics.diagnosticSections() },
                extraAttachmentsProvider: { bar.diagnostics.diagnosticAttachments() }
            )
        }
        .onAppear { bar.refreshPermissions() }
    }
}

private struct MenuBarSpacingSection: View {
    @ObservedObject var spacing: MenuBarSpacingController
    let relaunch: () -> Void

    var body: some View {
        ModaSettingsSection(tr("菜单栏图标间距")) {
            VStack(alignment: .leading, spacing: 0) {
                ModaSettingRow(tr("间距预设"), "arrow.left.and.right") {
                    ModaSegmentedPicker(
                        tr("间距预设"),
                        selection: Binding<MenuBarSpacingPreset?>(
                            get: { spacing.selectedPreset },
                            set: { if let preset = $0 { spacing.apply(preset) } }
                        ),
                        options: MenuBarSpacingPreset.allCases.map(Optional.some)
                    ) { $0?.title ?? "" }
                }
                if spacing.isCustomOverride {
                    Text(tr("当前使用自定义系统间距值"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(ModaTheme.quiet)
                        .padding(.leading, 35)
                        .padding(.bottom, 8)
                }
                ModaSettingsDivider()
                HStack(alignment: .center, spacing: 10) {
                    Text(tr("macOS 会在新启动或重启的应用中生效；正在运行的应用需重新打开后应用新间距。"))
                        .font(.system(size: 12))
                        .foregroundStyle(ModaTheme.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(tr("恢复系统默认")) {
                        spacing.resetToSystemDefault()
                    }
                    .buttonStyle(ActionStyle())
                    .disabled(spacing.isSystemDefault)
                    if spacing.hasPendingChanges && Bundle.main.bundleURL.pathExtension == "app" {
                        Button(tr("重启 modaBar"), action: relaunch)
                            .buttonStyle(ActionStyle(prominent: true))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .onAppear { spacing.refresh() }
    }
}
