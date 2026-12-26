import AppKit
import ModaAppCore
import ModaDesign
import ModaHotKey
import ModaPermissions
import SwiftUI

struct OnboardingStore {
    static let completedKey = "hasCompletedOnboarding.v1"
    static let legacyUserKeys: [String] = [
        "NSStatusItem Preferred Position modaBar.0",
        "foldAtLaunch",
        "delay",
        "hover",
        "modes",
        "drawerLayouts",
        "iconLayout.v1",
        "confirmedLayout.v1",
        "menuIconStyle",
    ]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateExistingUserIfNeeded()
    }

    private func migrateExistingUserIfNeeded() {
        guard defaults.object(forKey: Self.completedKey) == nil else { return }
        if Self.legacyUserKeys.contains(where: { defaults.object(forKey: $0) != nil }) {
            defaults.set(true, forKey: Self.completedKey)
        }
    }

    var isCompleted: Bool {
        get { defaults.bool(forKey: Self.completedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.completedKey) }
    }

    /// Never fold icons automatically on first launch before the user finishes onboarding.
    func shouldFoldAtLaunch(foldAtLaunch: Bool) -> Bool {
        foldAtLaunch && isCompleted
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var permissionMonitor: PermissionMonitor?
    private let onFinish: (Bool) -> Void

    init(permissionMonitor: PermissionMonitor? = nil, onFinish: @escaping (Bool) -> Void) {
        self.permissionMonitor = permissionMonitor
        self.onFinish = onFinish
    }

    deinit {
        let monitor = permissionMonitor
        Task { @MainActor in
            monitor?.stopPolling()
        }
    }

    func show(bar: BarController) {
        permissionMonitor = bar.permissionMonitor
        if window == nil {
            let content = OnboardingView(
                bar: bar,
                onSkip: { [weak self] in self?.complete(demo: false) },
                onComplete: { [weak self] in self?.complete(demo: true) }
            )
            .modaAppearance()
            .appLocale()

            let win = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 620, height: 500),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = tr("欢迎使用 modaBar")
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isMovableByWindowBackground = true
            win.isReleasedWhenClosed = false
            win.backgroundColor = ModaTheme.nsCanvas
            win.delegate = self
            let host = NSHostingView(rootView: content)
            host.safeAreaRegions = []
            win.contentView = host
            win.center()
            window = win
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        permissionMonitor?.stopPolling()
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
    }

    private func complete(demo: Bool) {
        permissionMonitor?.stopPolling()
        let win = window
        window = nil
        win?.delegate = nil
        win?.orderOut(nil)
        onFinish(demo)
    }

    func windowWillClose(_ notification: Notification) {
        permissionMonitor?.stopPolling()
        window = nil
        onFinish(false)
    }
}

private struct OnboardingView: View {
    @ObservedObject var bar: BarController
    @ObservedObject private var preferences: PreferencesStore
    let onSkip: () -> Void
    let onComplete: () -> Void
    @ViewState private var step = 0

    init(bar: BarController, onSkip: @escaping () -> Void, onComplete: @escaping () -> Void) {
        self.bar = bar
        self.preferences = bar.preferences
        self.onSkip = onSkip
        self.onComplete = onComplete
    }

    private var steps: [ModaOnboardingStep] {
        [
            ModaOnboardingStep(
                id: "principle",
                title: tr("告别拥挤的菜单栏"),
                subtitle: tr("先了解分隔线原理，引导完成前所有图标会保持展开。"),
                symbol: "menubar.rectangle"
            ),
            ModaOnboardingStep(
                id: "permissions",
                title: tr("按需开启系统权限"),
                subtitle: tr("基础隐藏零权限可用；完整授权解锁第二菜单栏、搜索与整理。"),
                symbol: "lock.shield"
            ),
            ModaOnboardingStep(
                id: "preferences",
                title: tr("按你的习惯开始"),
                subtitle: tr("可以现在调整快捷键与常用开关，之后随时可在设置修改。"),
                symbol: "slider.horizontal.3"
            ),
        ]
    }

    var body: some View {
        ModaOnboardingFlow(
            productSuffix: "Bar",
            appIcon: ModaTheme.appIcon,
            steps: steps,
            currentStep: $step,
            locale: ModaLocale.shared,
            onSkip: onSkip,
            onComplete: onComplete
        ) { index in
            switch index {
            case 0: principleStep
            case 1: permissionsStep
            default: preferencesStep
            }
        }
        .frame(width: 620, height: 500)
        .onAppear {
            bar.permissionMonitor.refresh()
        }
        .onDisappear {
            bar.permissionMonitor.stopPolling()
        }
        .onChange(of: step) { previous, next in
            if next == 1 {
                bar.permissionMonitor.refresh()
                bar.permissionMonitor.startPolling(for: .accessibility, interval: 0.8, timeout: 120)
            } else if previous == 1 {
                bar.permissionMonitor.stopPolling()
            }
        }
    }

    private var principleStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                Wallpaper()
                HStack(spacing: 10) {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "display")
                        Image(systemName: "moon.fill")
                        Image(systemName: "keyboard")
                    }
                    .foregroundStyle(ModaTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(ModaTheme.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    Capsule()
                        .fill(ModaTheme.accentFill)
                        .frame(width: 24, height: 24)
                        .overlay(
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        )

                    HStack(spacing: 10) {
                        Image(systemName: "wifi")
                        Image(systemName: "battery.75percent")
                        Image(systemName: "clock")
                    }
                    .foregroundStyle(ModaTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(ModaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(ModaTheme.surfaceElevated.opacity(0.86))
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 110)
            .clipShape(RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous)
                    .strokeBorder(ModaTheme.separator, lineWidth: 0.75)
            )
            .accessibilityHidden(true)

            ModaSettingsCard {
                ModaSettingRow(tr("收纳区（分隔线左侧）"), "arrow.left.to.line", detail: tr("按住 ⌘ 拖动不常用的图标到箭头左侧，点箭头即可收起或栏内展开。")) {
                    EmptyView()
                }
                ModaSettingsDivider(hasIcon: true)
                ModaSettingRow(tr("常驻区（分隔线右侧）"), "pin", detail: tr("Wi‑Fi、电池、时间等常用图标始终留在原处。")) {
                    EmptyView()
                }
                ModaSettingsDivider(hasIcon: true)
                ModaSettingRow(tr("零惊吓启动"), "checkmark.shield", detail: tr("点击「开始使用」前，你的菜单栏图标不会自动隐藏。")) {
                    EmptyView()
                }
            }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModaSettingsCard {
                ModaSettingRow(
                    tr("基础隐藏（零权限可用）"),
                    "checkmark.circle.fill",
                    detail: tr("仅需分隔线即可收起图标并栏内展开，无需任何系统授权。")
                ) {
                    Text(tr("已就绪"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ModaTheme.success)
                }
            }

            ModaSettingsCard {
                ModaPermissionRow(
                    tr("完整体验 · 菜单栏访问"),
                    kind: .accessibility,
                    monitor: bar.permissionMonitor,
                    symbol: "lock.shield",
                    detail: tr("解锁第二菜单栏、原位搜索、快捷整理与快速点击。"),
                    prominentAction: true
                )
                ModaSettingsDivider(hasIcon: true)
                ModaPermissionRow(
                    tr("可选 · 屏幕录制"),
                    kind: .screenCapture,
                    monitor: bar.permissionMonitor,
                    symbol: "camera.metering.center.weighted",
                    detail: tr("仅用于在第二菜单栏显示菜单栏原图，未授权时使用全彩 App 图标。")
                )
            }

            HStack(spacing: 8) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(ModaTheme.textSecondary)
                    .accessibilityHidden(true)
                Text(tr("纯本地运行、不读取键盘内容、不联网上传画面。"))
                    .font(ModaTypography.caption)
                    .foregroundStyle(ModaTheme.textSecondary)
            }
            .padding(.horizontal, 4)
        }
    }

    private var preferencesStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModaSettingsSection(tr("全局快捷键")) {
                ModaHotKeyRow(action: .toggle, symbol: Action.toggle.symbol, center: bar.shortcuts)
                ModaSettingsDivider(hasIcon: true)
                ModaHotKeyRow(action: .find, symbol: Action.find.symbol, center: bar.shortcuts)
            }
            ModaSettingsSection(tr("常用偏好")) {
                ModaLoginItemRow(controller: bar.loginItem, locale: ModaLocale.shared, symbol: "power")
                ModaSettingsDivider(hasIcon: true)
                ModaSettingRow(tr("悬停展开"), "cursorarrow.rays", detail: tr("鼠标停在箭头或刘海附近时自动展开第二菜单栏。")) {
                    Toggle(tr("悬停展开"), isOn: $preferences.hover).labelsHidden()
                }
            }
            Text(tr("点击「开始使用」后将为你收起图标，并在已授权时演示展开第二菜单栏。"))
                .font(ModaTypography.caption)
                .foregroundStyle(ModaTheme.textSecondary)
                .padding(.horizontal, 4)
        }
    }
}
