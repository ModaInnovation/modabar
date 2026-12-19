import SwiftUI

struct QuickSettings: View {
    @ObservedObject var quick: QuickAccess

    var body: some View {
        SettingRow(tr("第二栏显示最近使用"), "clock.arrow.circlepath") {
            Toggle(tr("第二栏显示最近使用"), isOn: $quick.showRecent).labelsHidden()
        }
        Divider().padding(.leading, 35)
        SettingRow(tr("新图标先显示 15 秒"), "sparkle") {
            Toggle(tr("新图标先显示 15 秒"), isOn: $quick.previewNew).labelsHidden()
        }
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
            SettingsSection(tr("全局操作")) { rows(Action.builtins) }
            SettingsSection(tr("图标快捷键")) {
                if icons.isEmpty {
                    Text(tr("点「选择图标」为菜单栏图标设置快捷键。"))
                        .font(.system(size: 13)).foregroundStyle(Theme.quiet).padding(.vertical, 16)
                } else {
                    rows(icons)
                }
            }
        }
    }

    private func rows(_ actions: [Action]) -> some View {
        ForEach(actions, id: \.self) { action in
            if action != actions.first { Divider() }
            let recording = keys.editing == action
            let binding = keys.bindings[action]
            HStack(spacing: 14) {
                Image(systemName: action.symbol)
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.tint)
                    .frame(width: 30).accessibilityHidden(true)
                Text(action.title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .help(action.title)
                Spacer(minLength: 8)
                if keys.failed.contains(action) {
                    Text(tr("已占用")).font(.callout).foregroundStyle(Theme.warning)
                }
                Button {
                    if recording { keys.cancel() } else { keys.begin(action) }
                } label: {
                    if recording {
                        HStack(spacing: 8) {
                            Image(systemName: "keyboard")
                            Text(tr("录制中"))
                        }.padding(.horizontal, 14).frame(height: 33).foregroundStyle(Theme.tint)
                            .background(Theme.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.tint))
                    } else if let binding {
                        HStack(spacing: 5) {
                            ForEach(Array(binding.labels.enumerated()), id: \.offset) { _, label in
                                KeyCap(text: label)
                            }
                        }.contentShape(Rectangle())
                    } else {
                        Image(systemName: "plus").frame(width: 34, height: 32)
                            .background(Theme.well, in: RoundedRectangle(cornerRadius: 7))
                    }
                }.buttonStyle(.plain)
                    .accessibilityLabel(tr("%@，%@", action.title, recording ? tr("录制中") : binding?.display ?? tr("未设置")))
                    .help(recording ? tr("取消录制（Esc）") : tr("录制快捷键"))
                IconAction(title: recording ? tr("取消录制") : tr("清除%@快捷键", action.title), symbol: "xmark.circle.fill") {
                    if recording { keys.cancel() } else { keys.assign(nil, to: action) }
                }.disabled(binding == nil && !recording).opacity(binding != nil || recording ? 1 : 0)
            }.frame(minHeight: 48)
        }
    }
}

struct ShortcutActions: View {
    @ObservedObject var keys: Shortcuts
    let choose: () -> Void

    var body: some View {
        Divider()
        HStack(spacing: 12) {
            Button(tr("选择图标…"), systemImage: "plus", action: choose).buttonStyle(ActionStyle())
            if !keys.message.isEmpty {
                Label(keys.message, systemImage: "exclamationmark.circle.fill").foregroundStyle(Theme.warning)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(tr("恢复默认"), action: keys.reset).buttonStyle(ActionStyle())
        }.padding(.vertical, 14)
    }
}

private extension Action {
    var symbol: String {
        switch self {
        case .toggle: return "menubar.rectangle"
        case .find: return "magnifyingglass"
        case .item(let key):
            if StatModule.alternateKey(key) != nil, let token = key.split(separator: "/").last,
               let module = StatModule(rawValue: String(token)) { return module.symbol }
            return "app"
        }
    }
}
