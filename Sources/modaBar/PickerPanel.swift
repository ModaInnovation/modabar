import AppKit
import ModaAppCore
import ModaDesign
import SwiftUI

struct PhoneticIndex {
    let spelling: String
    let initials: String

    init(_ name: String) {
        let chinese = name.filter { $0.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) } }
        let latin = chinese.isEmpty ? "" : chinese.applyingTransform(.mandarinToLatin, reverse: false) ?? ""
        let words = latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split(separator: " ")
        spelling = words.joined()
        initials = String(words.compactMap(\.first))
    }

    func matches(_ query: String) -> Bool {
        !query.isEmpty && (spelling.contains(query) || initials.hasPrefix(query))
    }
}

@MainActor
final class MenuSearch: ObservableObject {
    struct Choice: Identifiable {
        let entry: MenuEntry
        let icon: NSImage?
        let ordinal: Int?
        let phonetic: PhoneticIndex
        var title: String {
            guard let ordinal else { return entry.displayName }
            return tr("%@（%ld）", entry.displayName, ordinal)
        }
        var id: UUID { entry.id }
    }

    @Published var query = "" { didSet { selected = 0 } }
    @Published var selected = 0
    @Published var busy = false
    @Published var choices: [Choice] = []
    @Published var message = ""
    @Published var access: MenuAccess = .basic
    @Published var showingGuide = false
    @Published var awaitingGrant = false
    @Published var settingsUnavailable = false
    @Published var guideHeight: CGFloat = 362
    var reload: (() -> Void)?
    var activate: ((MenuEntry) -> Void)?
    var dismiss: (() -> Void)?
    var permission: (() -> Void)?
    var refreshAccess: (() -> Void)?
    var inline: (() -> Void)?
    private var phonetics: [String: PhoneticIndex] = [:]

    var filtered: [Choice] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let latin = key.lowercased().filter { !$0.isWhitespace }
        return key.isEmpty ? choices : choices.filter {
            $0.title.localizedStandardContains(key) || $0.entry.stat?.matchesSearch(key) == true || $0.phonetic.matches(latin)
        }
    }

    var panelHeight: CGFloat {
        if showingGuide { return guideHeight }
        let visible = filtered.prefix(6)
        guard !busy, message.isEmpty, !visible.isEmpty else { return 222 }
        let groups = Set(visible.map { $0.entry.section }).count
        return PanelLayout.fixedHeight + CGFloat(visible.count) * PanelLayout.rowHeight
            + CGFloat(groups) * PanelLayout.headingHeight
    }

    func prepare(access: MenuAccess, guideOnly: Bool, query: String) {
        self.access = access
        self.query = query
        showingGuide = guideOnly || access == .basic
        awaitingGrant = false
        settingsUnavailable = false
        message = ""
        busy = !showingGuide
        choices = []
    }

    func update(_ entries: [MenuEntry]) {
        let totals = Dictionary(grouping: entries, by: \.displayName)
        var counts: [String: Int] = [:]
        let ordered = [MenuSection.drawer, .visible, .hidden].flatMap { section in
            entries.filter { $0.section == section }
        }
        choices = ordered.map { entry in
            let name = entry.displayName
            counts[name, default: 0] += 1
            let ordinal = (totals[name]?.count ?? 0) > 1 ? counts[name] : nil
            let icon = entry.systemSymbol == nil ? NSRunningApplication(processIdentifier: entry.pid)?.icon : nil
            let source = entry.stat?.labelKey ?? name
            let phonetic = phonetics[source] ?? PhoneticIndex(source)
            phonetics[source] = phonetic
            return Choice(entry: entry, icon: icon, ordinal: ordinal, phonetic: phonetic)
        }
        if phonetics.count > 256 { phonetics.removeAll(keepingCapacity: true) }
        selected = 0
        busy = false
        if entries.isEmpty && access == .limited { showingGuide = true }
    }

    func removeExitedProcesses(_ running: Set<pid_t>) {
        let previous = filtered
        let id = previous.indices.contains(selected) ? previous[selected].id : nil
        choices.removeAll { !running.contains($0.entry.pid) }
        selected = filtered.firstIndex { $0.id == id } ?? 0
    }

    func move(by offset: Int) {
        let count = filtered.count
        guard count > 0 else { return }
        selected = (selected + count + offset) % count
    }

    func choose() {
        guard !showingGuide, !busy, message.isEmpty else { return }
        let results = filtered
        guard results.indices.contains(selected) else { return }
        activate?(results[selected].entry)
    }
}

private enum PanelLayout {
    static let fieldHeight: CGFloat = 52
    static let footerHeight: CGFloat = 41
    static let rowHeight: CGFloat = 40
    static let headingHeight: CGFloat = 26
    static let inset: CGFloat = 8
    static let fixedHeight = fieldHeight + footerHeight + 2 * inset + 2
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
        title = tr("modaBar 搜索菜单栏图标")
        isMovable = false
    }

    func present(on display: Display, anchorX: CGFloat?) {
        level = .popUpMenu
        isMovable = false
        isMovableByWindowBackground = false
        func placement(_ height: CGFloat) -> CGRect {
            let width: CGFloat = search.showingGuide && AppLocale.shared.language == .english ? 470 : 402
            return display.panelFrame(size: CGSize(width: width, height: height), anchorX: anchorX)
        }
        setFrame(placement(search.panelHeight), display: false)
        let host = NSHostingView(rootView: SearchView(model: search) { [weak self] height in
            guard let self, self.isVisible else { return }
            var next = placement(height)
            if self.search.awaitingGrant {
                next.origin.x = self.frame.minX
                next.origin.y = max(display.visibleFrame.minY, self.frame.maxY - next.height)
            }
            if self.frame != next { self.setFrame(next, display: true) }
        }.appLocale())
        host.sizingOptions = []
        contentView = host
        makeKeyAndOrderFront(nil)
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isKeyWindow else { return event }
                if let editor = self.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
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

    func moveBesideSettings(on display: Display) {
        level = .floating
        isMovable = true
        isMovableByWindowBackground = true
        let bounds = display.visibleFrame.insetBy(dx: 12, dy: 12)
        setFrameTopLeftPoint(NSPoint(x: max(bounds.minX, bounds.maxX - frame.width), y: bounds.maxY))
    }

    func hide() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        orderOut(nil)
        contentView = nil
        search.choices = []
        search.query = ""
        search.busy = false
        search.awaitingGrant = false
        search.showingGuide = false
    }
}

private struct SearchView: View {
    @ObservedObject var model: MenuSearch
    let resize: (CGFloat) -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 0) {
            if model.showingGuide {
                AccessGuide(model: model)
                    .overlay(alignment: .topTrailing) { closeButton.padding(11) }
            } else {
                searchField
                Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 15)
                results
                Rectangle().fill(Theme.line).frame(height: 1).padding(.horizontal, 15)
                HStack {
                    Button { model.inline?() } label: {
                        Label(tr("原位展开"), systemImage: "menubar.rectangle")
                    }.buttonStyle(.plain).foregroundStyle(Theme.quiet)
                    Spacer()
                    if model.access == .limited {
                        Button { model.showingGuide = true } label: {
                            Label(tr("仅部分 App"), systemImage: "lock.shield")
                        }.buttonStyle(.plain).foregroundStyle(Theme.tint).help(tr("查看完整授权指引"))
                        Spacer()
                    }
                    if !model.filtered.isEmpty {
                        Button { model.choose() } label: {
                            HStack(spacing: 7) { Text(tr("打开")); KeyCap(text: "↩", compact: true) }
                        }.buttonStyle(.plain).foregroundStyle(Theme.ink)
                    }
                }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 18).frame(height: PanelLayout.footerHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if opaque {
                Theme.canvas
            } else {
                Rectangle().fill(.regularMaterial).overlay(.white.opacity(0.50))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(Theme.line, lineWidth: 0.6).allowsHitTesting(false))
        .tint(Theme.tint).preferredColorScheme(.light).foregroundStyle(Theme.ink)
        .onAppear { focused = !model.showingGuide }
        .onChange(of: model.panelHeight, initial: true) { _, height in resize(height) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                model.refreshAccess?()
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.quiet)
                .font(.system(size: 17, weight: .medium)).accessibilityHidden(true)
            TextField(tr("搜索菜单栏图标"), text: $model.query)
                .font(.system(size: 16)).textFieldStyle(.plain).focused($focused).onSubmit { model.choose() }
            HStack(spacing: 1) {
                if !model.query.isEmpty {
                    IconAction(title: tr("清空搜索"), symbol: "xmark.circle.fill") { model.query = ""; focused = true }
                }
                IconAction(title: tr("刷新图标"), symbol: "arrow.clockwise") { model.reload?(); focused = true }
                    .disabled(model.busy)
                closeButton
            }
        }.padding(.leading, 18).padding(.trailing, 11).frame(height: PanelLayout.fieldHeight)
    }

    private var closeButton: some View {
        IconAction(title: tr("关闭并收起"), symbol: "xmark") { model.dismiss?() }
    }

    @ViewBuilder private var results: some View {
        let rows = model.filtered
        if model.busy {
            ProgressView(tr("正在读取菜单栏…")).controlSize(.small).frame(maxHeight: .infinity)
        } else if !model.message.isEmpty || rows.isEmpty {
            VStack(spacing: 12) {
                let retry = model.choices.isEmpty || !model.message.isEmpty
                Image(systemName: retry ? "menubar.rectangle" : "magnifyingglass")
                    .font(.title).foregroundStyle(Theme.quiet)
                Text(!model.message.isEmpty ? model.message : retry ? tr("暂未找到可操作的图标") : tr("没有匹配的图标"))
                    .multilineTextAlignment(.center).foregroundStyle(Theme.quiet)
                if retry {
                    Button(tr("重新读取")) { model.reload?() }.buttonStyle(ActionStyle())
                }
            }.padding(16).frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, choice in
                            VStack(alignment: .leading, spacing: 0) {
                                if index == 0 || rows[index - 1].entry.section != choice.entry.section {
                                    Text(choice.entry.section.title)
                                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.quiet)
                                        .padding(.horizontal, 12).frame(height: PanelLayout.headingHeight)
                                }
                                resultRow(choice, at: index)
                            }.id(choice.id)
                        }
                    }.padding(.horizontal, PanelLayout.inset)
                }
                .padding(.vertical, PanelLayout.inset)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: model.selected) { _, index in
                    if rows.indices.contains(index) { proxy.scrollTo(rows[index].id) }
                }
                .onChange(of: model.query) {
                    if let first = rows.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
    }

    private func resultRow(_ choice: MenuSearch.Choice, at index: Int) -> some View {
        let selected = model.selected == index
        return Button { model.activate?(choice.entry) } label: {
            HStack(spacing: 10) {
                if let icon = choice.icon {
                    Image(nsImage: icon).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
                } else {
                    Image(systemName: choice.entry.systemSymbol ?? "app")
                        .font(.system(size: 16, weight: .medium)).frame(width: 26, height: 26)
                        .foregroundStyle(Theme.quiet).accessibilityHidden(true)
                }
                Text(choice.title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 3)
                if choice.entry.isOverflow { Text(tr("系统菜单")).font(.caption).foregroundStyle(Theme.quiet) }
                Image(systemName: "return").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tint).opacity(selected ? 1 : 0).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(height: PanelLayout.rowHeight).contentShape(Rectangle())
            .background(selected ? Theme.tint.opacity(0.105) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .animation(reducedMotion ? nil : .easeOut(duration: 0.10), value: selected)
        .onHover { if $0 { model.selected = index } }
    }
}
