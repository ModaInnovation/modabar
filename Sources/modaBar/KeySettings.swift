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
    let choose: () -> Void

    var body: some View {
        Divider()
        HStack(spacing: 12) {
            Button(tr("选择图标…"), systemImage: "plus", action: choose).buttonStyle(ActionStyle())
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
