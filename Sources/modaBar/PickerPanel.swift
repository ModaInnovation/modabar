import AppKit
import SwiftUI

@MainActor
final class MenuSearch: ObservableObject {
    struct Choice: Identifiable {
        let entry: MenuEntry
        let icon: NSImage?
        let title: String
        var id: UUID { entry.id }
    }

    @Published var query = "" { didSet { selected = 0 } }
    @Published var selected = 0
    @Published var busy = false
    @Published var choices: [Choice] = []
    @Published var message = ""
    @Published var trusted = AXIsProcessTrusted()
    var reload: (() -> Void)?
    var activate: ((MenuEntry) -> Void)?
    var dismiss: (() -> Void)?
    var permission: (() -> Void)?
    var inline: (() -> Void)?

    var filtered: [Choice] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? choices : choices.filter { $0.title.localizedStandardContains(key) }
    }

    func update(_ entries: [MenuEntry]) {
        let totals = Dictionary(grouping: entries, by: \.name)
        var counts: [String: Int] = [:]
        let ordered = entries.filter(\.inDrawer) + entries.filter { !$0.inDrawer }
        choices = ordered.map { entry in
            counts[entry.name, default: 0] += 1
            var title = entry.name
            if (totals[entry.name]?.count ?? 0) > 1 {
                title += "（\(counts[entry.name] ?? 1)）"
            }
            let icon = entry.systemSymbol == nil ? NSRunningApplication(processIdentifier: entry.pid)?.icon : nil
            return Choice(entry: entry, icon: icon, title: title)
        }
        selected = 0
        busy = false
    }

    func move(by offset: Int) {
        let count = filtered.count
        guard count > 0 else { return }
        selected = (selected + count + offset) % count
    }

    func choose() {
        let results = filtered
        guard results.indices.contains(selected) else { return }
        activate?(results[selected].entry)
    }
}

@MainActor
final class PickerPanel: NSPanel {
    let search = MenuSearch()
    private var keyMonitor: Any?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = true
        backgroundColor = .clear
        appearance = NSAppearance(named: .aqua)
        level = .popUpMenu
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        title = "modaBar 图标面板"
        isMovable = false
    }

    func present(on display: Display, anchorX: CGFloat?) {
        search.trusted = AXIsProcessTrusted()
        search.query = ""
        search.message = ""
        search.busy = search.trusted
        search.choices = []
        let size = CGSize(width: 402, height: search.trusted ? 364 : 200)
        setFrame(display.panelFrame(size: size, anchorX: anchorX), display: false)
        let host = NSHostingView(rootView: SearchView(model: search))
        host.sizingOptions = []
        contentView = host
        makeKeyAndOrderFront(nil)
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isKeyWindow else { return event }
                switch event.keyCode {
                case 53: self.search.dismiss?()
                case 125: self.search.move(by: 1)
                case 126: self.search.move(by: -1)
                default: return event
                }
                return nil
            }
        }
    }

    func hide() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        orderOut(nil)
        contentView = nil
        search.choices = []
        search.query = ""
        search.busy = false
    }
}

private struct SearchView: View {
    @ObservedObject var model: MenuSearch
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.tint).font(.system(size: 16, weight: .medium))
                if model.trusted {
                    TextField("搜索菜单栏图标", text: $model.query)
                        .font(.system(size: 15)).textFieldStyle(.plain).focused($focused).onSubmit { model.choose() }
                    if !model.query.isEmpty {
                        Button { model.query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空搜索")
                    }
                    Button { model.reload?() } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(model.busy).help("刷新图标").accessibilityLabel("刷新图标")
                } else {
                    Text("搜索菜单栏图标").font(.headline)
                    Spacer()
                }
                Button { model.dismiss?() } label: { Image(systemName: "xmark") }.help("关闭并收起").accessibilityLabel("关闭并收起")
            }
            .buttonStyle(.plain).padding(.horizontal, 17).frame(height: 48)
            Divider()
            if !model.trusted {
                VStack(spacing: 14) {
                    Text("允许 modaBar 使用「辅助功能」后，就能从这里查找并打开原菜单。也可以直接在菜单栏操作。")
                        .lineSpacing(4).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("原位展开") { model.inline?() }
                        Spacer()
                        Button("打开辅助功能设置") { model.permission?() }.buttonStyle(.borderedProminent)
                    }
                }.padding(20).frame(maxHeight: .infinity)
            } else {
                results
                Divider()
                HStack {
                    Text("↑ ↓ 选择　↩ 打开").foregroundStyle(.secondary)
                    Spacer()
                    Button("原位展开") { model.inline?() }.buttonStyle(.link)
                }.font(.system(size: 12)).padding(.horizontal, 16).frame(height: 33)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white).clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line))
        .tint(Theme.tint).preferredColorScheme(.light).onAppear { focused = true }
    }

    @ViewBuilder private var results: some View {
        let rows = model.filtered
        if model.busy {
            ProgressView("正在读取菜单栏…").controlSize(.small).frame(maxHeight: .infinity)
        } else if !model.message.isEmpty || rows.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "menubar.rectangle").font(.title).foregroundStyle(.secondary)
                Text(!model.message.isEmpty ? model.message : model.choices.isEmpty ? "暂未找到可操作的图标" : "没有匹配的图标")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                if model.choices.isEmpty || !model.message.isEmpty {
                    Button("重新读取") { model.reload?() }
                }
            }.padding(16).frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, choice in
                            Button { model.activate?(choice.entry) } label: {
                                HStack(spacing: 10) {
                                    if let icon = choice.icon {
                                        Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                                    } else {
                                        Image(systemName: choice.entry.systemSymbol ?? "app")
                                            .font(.system(size: 16)).frame(width: 24, height: 24).foregroundStyle(Theme.tint)
                                    }
                                    Text(choice.title).lineLimit(1)
                                    Spacer()
                                    if choice.entry.isOverflow {
                                        Text("系统溢出菜单").font(.caption).foregroundStyle(.secondary)
                                    } else if choice.entry.inDrawer {
                                        Text("收纳区").font(.caption).foregroundStyle(Theme.tint)
                                    }
                                    Image(systemName: "return").font(.caption).opacity(i == model.selected ? 0.65 : 0)
                                }
                                .padding(.horizontal, 10).frame(height: 37).contentShape(Rectangle())
                                .background(i == model.selected ? Theme.tint.opacity(0.1) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 9))
                            }
                            .id(i).buttonStyle(.plain).onHover { if $0 { model.selected = i } }
                        }
                    }.padding(7)
                }
                .onChange(of: model.selected) { _, index in proxy.scrollTo(index) }
                .onChange(of: model.query) { proxy.scrollTo(0, anchor: .top) }
            }
        }
    }
}
