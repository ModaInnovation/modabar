import AppKit
import ModaDesign
import ModaHotKey
import SwiftUI

struct QuickSettings: View {
    @ObservedObject var quick: QuickAccess

    var body: some View {
        ModaSettingRow(tr("第二菜单栏显示最近使用"), "clock.arrow.circlepath") {
            Toggle(tr("第二菜单栏显示最近使用"), isOn: $quick.showRecent).labelsHidden()
        }
        ModaSettingsDivider()
        ModaSettingRow(tr("新图标先显示 15 秒"), "sparkle") {
            Toggle(tr("新图标先显示 15 秒"), isOn: $quick.previewNew).labelsHidden()
        }
    }
}

/// Pure, testable filter model powering the in-place shortcut icon picker popover.
struct ShortcutIconPickerModel {
    let entries: [MenuEntry]
    let boundKeys: Set<String>
    private var phonetics: [String: PhoneticIndex] = [:]

    init(entries: [MenuEntry], boundKeys: Set<String> = []) {
        var seen = Set<String>()
        self.entries = entries.filter { entry in
            entry.canLink && seen.insert(entry.key).inserted
        }
        self.boundKeys = boundKeys
        for entry in self.entries {
            let source = entry.reading?.labelKey ?? entry.displayName
            phonetics[entry.key] = PhoneticIndex(source)
        }
    }

    func filtered(query: String) -> [MenuEntry] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return entries }
        let latin = key.lowercased().filter { !$0.isWhitespace }
        return entries.filter { entry in
            entry.displayName.localizedStandardContains(key)
                || entry.shortName.localizedStandardContains(key)
                || entry.key.localizedStandardContains(key)
                || entry.reading.map { LiveReadingRegistry.shared.matchesSearch(identity: $0, query: key) } == true
                || (phonetics[entry.key]?.matches(latin) ?? false)
        }
    }

    func isBound(_ key: String) -> Bool {
        boundKeys.contains(key)
    }
}

struct KeySettings: View {
    @ObservedObject var keys: Shortcuts
    @ObservedObject var quick: QuickAccess

    private var iconActions: [Action] {
        var result = quick.favorites.map(Action.item)
        for action in keys.bindings.keys.sorted(by: { $0.title < $1.title }) {
            if case .item = action, !result.contains(action) { result.append(action) }
        }
        if let editing = keys.editing, case .item = editing, !result.contains(editing) { result.append(editing) }
        return result
    }

    var body: some View {
        let icons = iconActions
        VStack(alignment: .leading, spacing: 16) {
            ModaSettingsSection(tr("全局操作")) { rows(Action.builtins) }
            ModaSettingsSection(tr("图标快捷键")) {
                if icons.isEmpty {
                    Text(tr("点「选择图标」为菜单栏图标设置快捷键。"))
                        .font(.system(size: 13))
                        .foregroundStyle(ModaTheme.quiet)
                        .padding(.vertical, 16)
                } else {
                    rows(icons)
                }
            }
        }
    }

    private func rows(_ actions: [Action]) -> some View {
        ForEach(actions, id: \.self) { action in
            if action != actions.first { ModaSettingsDivider() }
            ModaHotKeyRow(action: action, symbol: action.symbol, center: keys)
        }
    }
}

struct ShortcutActions: View {
    @ObservedObject var keys: Shortcuts
    @ObservedObject var repository: MenuBarRepository
    @ObservedObject var organizer: MenuOrganizer
    let access: MenuAccess
    let onRequestAccess: () -> Void
    @ViewState private var showingPicker = false

    var body: some View {
        Divider()
        HStack(spacing: 12) {
            Button(tr("选择图标…"), systemImage: "plus") {
                showingPicker.toggle()
            }
            .buttonStyle(ActionStyle())
            .popover(isPresented: $showingPicker, arrowEdge: .top) {
                ShortcutIconPickerPopover(
                    repository: repository,
                    organizer: organizer,
                    keys: keys,
                    access: access,
                    onEnsureLoaded: {
                        organizer.prepareCanvas()
                    },
                    onRequestAccess: {
                        showingPicker = false
                        onRequestAccess()
                    },
                    onSelect: { key in
                        showingPicker = false
                        DispatchQueue.main.async {
                            keys.begin(.item(key))
                        }
                    }
                )
            }
            if !keys.message.isEmpty {
                Label(keys.message, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(ModaTheme.warning)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(tr("恢复默认"), action: keys.resetBuiltins).buttonStyle(ActionStyle())
        }
        .padding(.vertical, 14)
    }
}

private struct ShortcutIconPickerPopover: View {
    @ObservedObject var repository: MenuBarRepository
    @ObservedObject var organizer: MenuOrganizer
    @ObservedObject var keys: Shortcuts
    let access: MenuAccess
    let onEnsureLoaded: () -> Void
    let onRequestAccess: () -> Void
    let onSelect: (String) -> Void
    @ViewState private var query = ""
    @FocusState private var searchFocused: Bool

    private var boundKeys: Set<String> {
        Set(keys.bindings.keys.compactMap { action in
            if case .item(let key) = action { return key }
            return nil
        })
    }

    private var model: ShortcutIconPickerModel {
        ShortcutIconPickerModel(entries: repository.entries, boundKeys: boundKeys)
    }

    var body: some View {
        let filtered = model.filtered(query: query)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ModaTheme.quiet)
                    .accessibilityHidden(true)
                TextField(tr("搜索菜单栏图标"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(ModaTheme.quiet)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("清除搜索"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 38)

            Divider()

            if access != .full {
                VStack(spacing: 10) {
                    Text(tr("授权「菜单栏访问权限」后可在此选择图标。"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(ModaTheme.quiet)
                        .multilineTextAlignment(.center)
                    Button(tr("授权指引…"), action: onRequestAccess)
                        .buttonStyle(ActionStyle(prominent: true))
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 160)
            } else if filtered.isEmpty && organizer.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tr("正在读取菜单栏图标…"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(ModaTheme.quiet)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if filtered.isEmpty {
                Text(query.isEmpty ? tr("暂无可选的菜单栏图标") : tr("未找到匹配的图标"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ModaTheme.quiet)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { entry in
                            ShortcutIconRow(
                                entry: entry,
                                isBound: model.isBound(entry.key),
                                action: { onSelect(entry.key) }
                            )
                        }
                    }
                    .padding(6)
                }
                .frame(maxHeight: 280)
            }
        }
        .frame(width: 280)
        .onAppear {
            searchFocused = true
            if access == .full && repository.entries.isEmpty {
                onEnsureLoaded()
            }
        }
    }
}

private struct ShortcutIconRow: View {
    let entry: MenuEntry
    let isBound: Bool
    let action: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let symbol = entry.reading?.symbol ?? entry.systemSymbol {
                        Image(systemName: symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ModaTheme.ink)
                    } else if let icon = entry.icon {
                        Image(nsImage: icon)
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(systemName: "app")
                            .font(.system(size: 14))
                            .foregroundStyle(ModaTheme.quiet)
                    }
                }
                .frame(width: 20, height: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ModaTheme.textPrimary)
                        .lineLimit(1)
                    Text(entry.section.title)
                        .font(.system(size: 11))
                        .foregroundStyle(ModaTheme.quiet)
                }

                Spacer(minLength: 6)

                if isBound {
                    Text(tr("已绑定"))
                        .font(.system(size: 11))
                        .foregroundStyle(ModaTheme.accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered ? ModaTheme.surfaceWell : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
