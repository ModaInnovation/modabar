import ModaDesign
import ModaPermissions
import SwiftUI

struct AccessGuide: View {
    @ObservedObject var model: MenuSearch
    private let pane = AccessPane.current

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill").foregroundStyle(ModaTheme.tint)
                        .font(.system(size: 23)).accessibilityHidden(true)
                    Text(model.access == .limited ? tr("已授权部分 App") : tr("允许访问菜单栏图标"))
                        .font(.system(size: 17, weight: .semibold))
                }.padding(.trailing, 28)
                Text(pane == .protection
                     ? tr("完整授权允许 modaBar 控制整台 Mac 和所有 App，用于查找、排列图标并打开你选中的菜单。")
                     : tr("允许 modaBar 读取其他 App 的菜单栏图标，打开你选中的菜单。"))
                    .foregroundStyle(ModaTheme.quiet)
                Divider()
                Label(tr("隐私与安全 → %@", tr(pane.rawValue)), systemImage: "gearshape")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(pane.steps(for: model.access, appName: "modaBar").enumerated()), id: \.offset) { index, text in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Image(systemName: "\(index + 1).circle.fill")
                                .foregroundStyle(ModaTheme.tint).accessibilityHidden(true)
                            Text(text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if model.settingsUnavailable {
                    Text(tr("请手动打开「系统设置」，按上方路径授权。"))
                        .foregroundStyle(ModaTheme.warning)
                } else if model.awaitingGrant {
                    Label(tr("正在等待系统确认…"), systemImage: "clock")
                        .foregroundStyle(ModaTheme.quiet)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions }
                    VStack(alignment: .trailing, spacing: 10) { actions }
                }.padding(.top, 3)
            }
            .font(.system(size: 13)).lineSpacing(2)
            .padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { model.guideHeight = ceil($0) }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private var actions: some View {
        Button(tr("先用基础收纳")) { model.inline?() }.buttonStyle(ActionStyle())
            .help(tr("使用基础收纳，稍后再授权"))
        Spacer(minLength: 0)
        Button(model.awaitingGrant ? tr("重新打开系统设置") : tr("打开系统设置"),
               systemImage: "arrow.up.forward") { model.permission?() }
            .buttonStyle(ActionStyle(prominent: true))
    }
}
