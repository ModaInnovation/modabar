import AppKit
import ServiceManagement
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

enum Theme {
    static let tint = Color(red: 0.32, green: 0.35, blue: 0.86)
    static let ink = Color(red: 0.13, green: 0.15, blue: 0.23)
    static let quiet = Color(red: 0.38, green: 0.41, blue: 0.49)
    static let sidebar = Color(red: 0.956, green: 0.962, blue: 0.982)
    static let line = Color.black.opacity(0.10)
}

final class SettingsWindow: NSWindow {
    init(controller: BarController) {
        let host = NSHostingView(rootView: SettingsView(bar: controller))
        host.safeAreaRegions = []
        host.sizingOptions = []
        super.init(contentRect: CGRect(origin: .zero, size: CGSize(width: 730, height: 538)),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "modaBar 设置"
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .aqua)
        backgroundColor = .white
        contentView = host
        center()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command {
            switch event.charactersIgnoringModifiers {
            case "w": performClose(nil); return true
            case "q": NSApp.terminate(nil); return true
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
    case updates = "软件更新"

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
    @ObservedObject private var updates = UpdateCenter.shared
    @ViewState private var previewFolded = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(bar.page.rawValue).font(.system(size: 23, weight: .semibold))
                    Spacer()
                    if bar.page == .general {
                        Button(bar.editingLayout ? "完成并收起" : "整理图标", action: bar.editLayout)
                            .buttonStyle(.borderedProminent).disabled(bar.conflict != nil)
                    }
                }.frame(height: 30)
                if let conflict = bar.conflict {
                    HStack(spacing: 9) {
                        Image(systemName: "pause.circle.fill").font(.title3).foregroundStyle(Color.orange)
                        Text("\(conflict) 正在管理菜单栏。退出它后，modaBar 会自动接管。")
                            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("重新检测", action: bar.checkConflict).controlSize(.small)
                    }.padding(11).background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
                }
                switch bar.page {
                case .general: general
                case .displays: DisplaySettings(bar: bar)
                case .keys: KeySettings(keys: bar.shortcuts, enabled: bar.conflict == nil)
                case .updates: UpdatePreferences()
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 27).padding(.top, 38).padding(.bottom, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white).foregroundStyle(Theme.ink)
        .tint(Theme.tint).preferredColorScheme(.light).ignoresSafeArea()
        .onChange(of: bar.page) { bar.shortcuts.cancel() }
        .onChange(of: bar.editingLayout) { if bar.editingLayout { previewFolded = false } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(nsImage: NSImage(named: "modaBar") ?? NSApp.applicationIconImage)
                    .resizable().frame(width: 40, height: 40)
                Text("modaBar").font(.system(size: 19, weight: .bold, design: .rounded))
            }.padding(.horizontal, 5).padding(.bottom, 21)
            ForEach(SettingsPage.allCases, id: \.self) { item in
                Button { bar.page = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.icon).frame(width: 21).font(.system(size: 15, weight: .medium))
                        Text(item.rawValue).font(.system(size: 14, weight: bar.page == item ? .semibold : .regular))
                        Spacer()
                        if item == .updates, let version = updates.availableVersion {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.tint)
                                .accessibilityLabel("新版本 \(version)")
                        }
                    }
                    .padding(.horizontal, 11).frame(height: 36)
                    .foregroundStyle(bar.page == item ? Theme.tint : Theme.ink)
                    .background(bar.page == item ? Theme.tint.opacity(0.105) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(bar.page == item ? .isSelected : [])
            }
            Spacer()
            HStack {
                Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    .font(.system(size: 12, design: .rounded)).monospacedDigit()
                Spacer()
                Button(action: bar.quit) { Image(systemName: "power").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).help("退出 modaBar").accessibilityLabel("退出 modaBar")
            }.foregroundStyle(Theme.quiet).padding(.horizontal, 9)
        }.padding(.horizontal, 12).padding(.top, 51).padding(.bottom, 18)
            .frame(width: 166).background(Theme.sidebar)
    }

    @ViewBuilder private var general: some View {
        VStack(alignment: .leading, spacing: 11) {
            BarIllustration(folded: previewFolded) {
                withAnimation(reducedMotion ? nil : .snappy(duration: 0.24)) { previewFolded.toggle() }
            }
            HStack(spacing: 10) {
                Text(bar.editingLayout ? "已暂停自动收起。按住 ⌘ 拖动系统菜单栏中的图标，完成后点右上角。" :
                    "按住 ⌘ 拖动菜单栏图标。放到竖线左侧收纳，放到箭头右侧常驻。右键点箭头打开设置。")
                    .font(.system(size: 12)).foregroundStyle(Theme.quiet).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if bar.conflict == nil && !bar.editingLayout {
                    Button(bar.folded ? "展开收纳区" : "收起图标", action: bar.toggle)
                }
            }
        }
        SectionBox {
            OptionRow("自动收起", icon: "timer") {
                Picker("自动收起", selection: $bar.delay) {
                    ForEach([5, 10, 15, 30, 60, 0], id: \.self) { interval in
                        Text(interval == 0 ? "从不" : "\(interval) 秒后").tag(interval)
                    }
                }.labelsHidden().frame(width: 104)
            }
            Divider()
            OptionRow("悬停 0.5 秒展开", icon: "cursorarrow.motionlines") {
                Toggle("悬停 0.5 秒展开", isOn: $bar.hover).labelsHidden()
            }
            Divider()
            OptionRow("启动时收起图标", icon: "arrow.left.to.line.compact") {
                Toggle("启动时收起图标", isOn: $bar.foldAtLaunch).labelsHidden()
            }
            Divider()
            OptionRow("登录时启动", icon: "power") {
                if bar.login == .requiresApproval {
                    Button("前往批准") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.link)
                }
                Toggle("登录时启动", isOn: Binding(get: { bar.login == .enabled }, set: bar.setLogin)).labelsHidden()
            }
        }
        if !bar.loginError.isEmpty {
            Text(bar.loginError).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
    }
}

private struct BarIllustration: View {
    let folded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 13) {
                Image(systemName: "apple.logo").font(.system(size: 16, weight: .medium))
                Spacer()
                if !folded {
                    HStack(spacing: 14) {
                        ForEach(["scissors", "doc.on.clipboard", "chart.xyaxis.line", "cloud"], id: \.self) {
                            Image(systemName: $0).frame(width: 18)
                        }
                    }.foregroundStyle(Theme.tint).transition(.move(edge: .trailing).combined(with: .opacity))
                }
                Button(action: toggle) {
                    HStack(spacing: 8) {
                        if !folded { Capsule().frame(width: 2, height: 16) }
                        Image(systemName: folded ? "chevron.left" : "chevron.right").font(.system(size: 12, weight: .bold))
                    }.foregroundStyle(.white).frame(width: 38, height: 26)
                        .background(Theme.tint, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityLabel(folded ? "预览展开" : "预览收起").help("切换示意图")
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Image(systemName: "switch.2")
                Text(Date.now, style: .time).font(.system(size: 13, weight: .medium)).monospacedDigit()
            }
            .font(.system(size: 15, weight: .medium)).padding(.horizontal, 16).frame(height: 43)
            .background(.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: Theme.tint.opacity(0.12), radius: 6, y: 3)
            HStack {
                if folded {
                    Text("点击左箭头，展开收纳区")
                } else {
                    Spacer()
                    Label("收纳区", systemImage: "arrow.up").foregroundStyle(Theme.tint).frame(width: 145)
                    Spacer().frame(width: 52)
                    Label("常驻区", systemImage: "arrow.up").frame(width: 156)
                }
            }.font(.system(size: 12, weight: .medium)).frame(height: 20)
        }
        .padding(.horizontal, 16).frame(height: 112)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.91, green: 0.95, blue: 1), Color(red: 0.89, green: 0.88, blue: 1)],
                               startPoint: .leading, endPoint: .trailing)
                GeometryReader { geo in
                    let w = geo.size.width, h = geo.size.height
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h * 0.84))
                        p.addCurve(to: CGPoint(x: w, y: h * 0.27),
                                   control1: CGPoint(x: w * 0.24, y: -h * 0.58), control2: CGPoint(x: w * 0.65, y: 2 * h))
                        p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
                    }.fill(LinearGradient(colors: [.white.opacity(0.24), Theme.tint.opacity(0.09)], startPoint: .top, endPoint: .bottom))
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct DisplaySettings: View {
    @ObservedObject var bar: BarController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("自动模式下，普通屏幕在原位展开，刘海屏在摄像头下方打开图标面板。快捷键跟随鼠标所在的屏幕。")
                    .font(.system(size: 13)).lineSpacing(4).foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(bar.displays) { display in
                    SectionBox {
                        HStack(spacing: 12) {
                            Image(systemName: display.builtIn ? "macbook.gen2" : "display")
                                .font(.system(size: 24)).foregroundStyle(Theme.tint).frame(width: 38)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(display.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                let type = display.hasCutout ? "刘海屏" : display.builtIn ? "内建屏" : "外接屏"
                                Text(verbatim: "\(type) · \(Int(display.frame.width)) × \(Int(display.frame.height)) · \(display.resolve(bar.mode(for: display)).title)")
                                    .font(.caption).foregroundStyle(Theme.quiet)
                            }
                            Spacer()
                            Button("打开面板") { bar.showPanel(on: display) }.disabled(bar.conflict != nil)
                        }.padding(.vertical, 12)
                        Picker("展开方式", selection: Binding(get: { bar.mode(for: display) }, set: { bar.setMode($0, for: display) })) {
                            ForEach(RevealMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).padding(.bottom, 14)
                    }
                }
                SectionBox {
                    OptionRow("辅助功能", icon: "accessibility") {
                        if bar.trusted {
                            Label("已开启", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("打开系统设置", action: bar.requestAccess)
                        }
                    }
                    Text("图标面板通过辅助功能打开真实菜单。按住 ⌥ 点箭头也能唤出面板。")
                        .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.quiet).padding(.bottom, 12)
                }
                Text("所有屏幕共用图标顺序和收起状态。开启悬停后，可停在箭头上，或移到刘海下沿。")
                    .font(.system(size: 12)).lineSpacing(3).foregroundStyle(Theme.quiet)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct KeySettings: View {
    @ObservedObject var keys: Shortcuts
    let enabled: Bool

    var body: some View {
        SectionBox {
            ForEach(Action.allCases, id: \.self) { action in
                if action != .toggle { Divider() }
                OptionRow(action.title, icon: action == .toggle ? "menubar.rectangle" : "magnifyingglass") {
                    if keys.failed.contains(action) { Text("已占用").foregroundStyle(.orange) }
                    let recording = keys.editing == action
                    Button {
                        if recording { keys.cancel() } else { keys.begin(action) }
                    } label: {
                        Text(recording ? "按下组合键" : keys.bindings[action]?.display ?? "设置快捷键")
                            .font(.system(size: 13, weight: .medium)).frame(width: 108, height: 26)
                            .foregroundStyle(recording ? Theme.tint : Theme.ink)
                            .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(recording ? Theme.tint : Theme.line))
                    }.buttonStyle(.plain)
                    Button { keys.assign(nil, to: action) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain).disabled(keys.bindings[action] == nil).accessibilityLabel("清除" + action.title + "快捷键")
                }
            }
        }.disabled(!enabled)
        HStack {
            Text(keys.message.isEmpty ? "点击快捷键即可修改，按 Esc 取消。" : keys.message)
                .font(.system(size: 12)).foregroundStyle(keys.message.isEmpty ? Theme.quiet : Color.orange)
            Spacer()
            Button("恢复默认", action: keys.reset).disabled(!enabled)
        }
    }
}

private struct SectionBox<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 15).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.line))
            .toggleStyle(.switch).controlSize(.small)
    }
}

private struct OptionRow<Control: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let control: Control

    init(_ title: String, icon: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.icon = icon
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 20).font(.system(size: 14)).foregroundStyle(Theme.quiet)
            Text(title).font(.system(size: 13))
            Spacer()
            control
        }.frame(minHeight: 44)
    }
}
