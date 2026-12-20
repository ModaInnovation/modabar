import ModaDesign
import SwiftUI

struct LayoutEditor: View {
    @ObservedObject var organizer: MenuOrganizer
    @ObservedObject var quick: QuickAccess
    let choosingShortcut: Bool
    let done: () -> Void
    let bind: (String) -> Void
    @ViewState private var sections = [MenuSection: CGRect]()
    @ViewState private var frames = [UUID: CGRect]()
    @ViewState private var hover: UUID?
    @Environment(\.colorScheme) private var colorScheme
    @GestureState private var dragging: DragGesture.Value?
    private let space = "menuLayout"

    private var targetSection: MenuSection? {
        guard let point = dragging?.location else { return nil }
        return sections.first { $0.value.contains(point) }?.key
    }

    private func at(_ point: CGPoint) -> MenuEntry? {
        organizer.items.first { $0.canMove && frames[$0.id]?.contains(point) == true }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Text(choosingShortcut ? tr("选择快捷键目标") : tr("整理图标")).font(.system(size: 17, weight: .semibold))
                if organizer.busy { ProgressView().controlSize(.small) }
                Spacer()
                if !choosingShortcut { layoutActions.disabled(organizer.busy) }
                IconAction(title: tr("刷新图标"), symbol: "arrow.clockwise") { organizer.refresh() }.disabled(organizer.busy)
                Button(choosingShortcut ? tr("取消") : tr("完成"), systemImage: choosingShortcut ? "xmark" : "checkmark", action: done)
                    .buttonStyle(ActionStyle(prominent: !choosingShortcut))
                    .disabled(organizer.busy && !choosingShortcut)
            }
            if !choosingShortcut { IconStylePicker(organizer: organizer).disabled(organizer.busy) }
            if !choosingShortcut && !quick.favorites.isEmpty { favoriteRow }
            if !organizer.message.isEmpty {
                Label(tr(organizer.message), systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(Theme.warning).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(MenuSection.allCases, id: \.self) { section in
                sectionView(section)
            }
            if !choosingShortcut { newItemRow }
        }.padding(.horizontal, 6)
        .coordinateSpace(name: space)
        .overlay(alignment: .topLeading) {
            if let drag = dragging, let source = at(drag.startLocation) {
                tile(source).frame(width: 74, height: 58)
                    .background(ModaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ModaTheme.separator, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                    .position(drag.location).allowsHitTesting(false)
            }
        }
        .onChange(of: organizer.items.map(\.id)) { _, ids in
            let live = Set(ids)
            frames = frames.filter { live.contains($0.key) }
        }
    }

    @ViewBuilder private var layoutActions: some View {
        IconAction(title: tr("恢复上次确认的布局"), symbol: "arrow.counterclockwise.circle") {
            if let checkpoint = organizer.checkpoint { organizer.recover(checkpoint) }
        }.disabled(organizer.checkpoint == nil || organizer.items.isEmpty)
        IconAction(title: tr("撤销上次排列"), symbol: "arrow.uturn.backward") {
            if let previous = organizer.previous { organizer.recover(previous) }
        }.disabled(organizer.previous == nil || organizer.items.isEmpty)
        IconAction(title: tr("恢复初始布局"), symbol: "clock.arrow.circlepath") {
            if let original = organizer.original { organizer.recover(original) }
        }.disabled(organizer.original == nil || organizer.items.isEmpty)
    }

    private var favoriteRow: some View {
        HStack(spacing: 8) {
            Label(tr("常用"), systemImage: "star.fill").fontWeight(.medium)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(quick.favorites, id: \.self) { key in
                        let entry = organizer.items.first { $0.key == key }
                        HStack(spacing: 3) {
                            Button { quick.move(key, by: -1) } label: { Image(systemName: "chevron.left") }
                                .disabled(quick.favorites.first == key).help(tr("向左移")).accessibilityLabel(tr("向左移"))
                            Text(entry?.shortName ?? ItemLink.title(key)).lineLimit(1).frame(maxWidth: 112)
                            Button { quick.move(key, by: 1) } label: { Image(systemName: "chevron.right") }
                                .disabled(quick.favorites.last == key).help(tr("向右移")).accessibilityLabel(tr("向右移"))
                            Button { quick.toggle(key) } label: { Image(systemName: "xmark.circle.fill") }
                                .foregroundStyle(Theme.quiet).help(tr("取消收藏")).accessibilityLabel(tr("取消收藏"))
                        }.padding(.horizontal, 8).frame(height: 30).background(Theme.well, in: Capsule())
                    }
                }.buttonStyle(.plain).font(.system(size: 12))
            }.scrollBounceBehavior(.basedOnSize)
        }.frame(height: 36).foregroundStyle(Theme.tint)
    }

    private var newItemRow: some View {
        HStack {
            Label(tr("新图标默认位置"), systemImage: "plus.app").foregroundStyle(Theme.quiet)
            Spacer()
            Picker(tr("新图标默认位置"), selection: $organizer.newItems) {
                Text(tr("跟随系统")).tag(MenuSection?.none)
                ForEach(MenuSection.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }.labelsHidden().fixedSize().disabled(organizer.busy)
        }.padding(.top, 2)
    }

    private func sectionView(_ section: MenuSection) -> some View {
        let items = organizer.items.filter { $0.section == section }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(section.title).font(.system(size: 13, weight: .semibold))
                Text(String(items.count)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.quiet)
                Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 6)
            }.padding(.leading, 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 3) {
                ForEach(items) { item in
                    if choosingShortcut {
                        Button { bind(item.key) } label: { tile(item) }
                            .buttonStyle(.plain).disabled(!item.canLink || organizer.busy)
                            .accessibilityLabel(item.displayName)
                    } else if item.canMove {
                        tile(item)
                            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { frames[item.id] = $0 }
                            .opacity(dragging.map { at($0.startLocation)?.id == item.id } == true ? 0.35 : 1)
                            .gesture(drag(item))
                            .contextMenu { moveOptions(item) }
                    } else { tile(item).contextMenu { moveOptions(item) } }
                }
            }
            .padding(.vertical, 2).frame(maxWidth: .infinity, minHeight: items.isEmpty ? 46 : 62)
            .background(targetSection == section ? Theme.tint.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if items.isEmpty {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.ink.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .overlay(Image(systemName: "plus").foregroundStyle(Theme.quiet)).allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { sections[section] = $0 }
        }
    }

    private func tile(_ item: MenuEntry) -> some View {
        let highlighted = hover == item.id && dragging == nil
        let saved = quick.favorites.contains(item.key)
        return VStack(spacing: 3) {
            Group {
                if item.systemSymbol == "clock" {
                    Image(systemName: "clock").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.ink)
                } else if let stat = item.stat {
                    Image(systemName: stat.symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.ink)
                } else if let artwork = organizer.images[item.id] {
                    Image(nsImage: artwork.image(isDark: colorScheme == .dark)).renderingMode(.original).resizable().scaledToFit()
                } else if let systemSymbol = item.systemSymbol {
                    Image(systemName: systemSymbol).font(.system(size: 21, weight: .medium))
                        .foregroundStyle(item.detail.isEmpty ? Theme.ink : Theme.tint)
                } else if let image = item.icon {
                    Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
                } else { Image(systemName: "app.dashed") }
            }.frame(maxWidth: 56, minHeight: 32, maxHeight: 32)
            Text(item.shortName).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(Theme.quiet)
        }
        .frame(maxWidth: .infinity, minHeight: 61)
        .background(dragging.map { at($0.location)?.id == item.id } == true ? Theme.tint.opacity(0.14) : highlighted ? Theme.well : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .topTrailing) {
            if item.canLink && !item.alwaysHidden && !choosingShortcut && (saved || highlighted) {
                Button { quick.toggle(item.key) } label: {
                    Image(systemName: saved ? "star.fill" : "star").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(saved ? Theme.tint : Theme.quiet)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }.buttonStyle(.plain).help(saved ? tr("取消收藏") : tr("加入常用"))
            } else if !item.canMove && highlighted { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Theme.quiet).padding(3) }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hover = item.id } else if hover == item.id { hover = nil }
        }
        .help([item.displayName, item.detail, item.canMove ? tr("拖动排序，或右键移动") : tr("位置固定或暂时无法区分")]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore).accessibilityLabel(item.displayName)
        .accessibilityValue(item.section.title).accessibilityActions { moveOptions(item) }
    }

    @ViewBuilder private func moveOptions(_ item: MenuEntry) -> some View {
        if item.canLink {
            if !item.alwaysHidden {
                let saved = quick.favorites.contains(item.key)
                Button(saved ? tr("取消收藏") : tr("加入常用"), systemImage: saved ? "star.slash" : "star") {
                    quick.toggle(item.key)
                }
            }
            Button(tr("设置快捷键…"), systemImage: "keyboard") { bind(item.key) }.disabled(organizer.busy)
        }
        if item.canMove {
            Divider()
            ForEach(MenuSection.allCases, id: \.self) { section in
                Button(tr("移到%@", section.title), systemImage: section.symbol) {
                    organizer.move(LayoutMove(key: item.key, section: section, before: nil))
                }.disabled(item.section == section || organizer.busy)
            }
        }
    }

    private func drag(_ source: MenuEntry) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
            .updating($dragging) { value, state, _ in state = value }
            .onEnded { value in
                guard !organizer.busy, let section = sections.first(where: { $0.value.contains(value.location) })?.key else { return }
                let destination = at(value.location)
                guard destination?.id != source.id else { return }
                var before = destination?.key
                if let destination, let rect = frames[destination.id], value.location.x > rect.midX {
                    before = organizer.items.drop(while: { $0.id != destination.id }).dropFirst()
                        .first(where: { $0.section == section && $0.canMove })?.key
                }
                if before != source.key { organizer.move(LayoutMove(key: source.key, section: section, before: before)) }
            }
    }
}
