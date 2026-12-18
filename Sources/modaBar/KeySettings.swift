import SwiftUI

struct KeySettings: View {
    @ObservedObject var keys: Shortcuts
    let enabled: Bool

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Action.allCases, id: \.self) { action in
                let recording = keys.editing == action
                let binding = keys.bindings[action]
                HStack(spacing: 14) {
                    Image(systemName: action == .toggle ? "menubar.rectangle" : "magnifyingglass")
                        .font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.tint)
                        .frame(width: 30).accessibilityHidden(true)
                    Text(action.title).font(.system(size: 15, weight: .medium))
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
                }.frame(minHeight: 76)
                Divider()
            }
            HStack(spacing: 12) {
                if !keys.message.isEmpty {
                    Label(keys.message, systemImage: "exclamationmark.circle.fill").foregroundStyle(Theme.warning)
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(tr("恢复默认"), action: keys.reset).buttonStyle(ActionStyle())
            }.padding(.top, 17)
        }.disabled(!enabled).padding(.horizontal, 9)
    }
}
