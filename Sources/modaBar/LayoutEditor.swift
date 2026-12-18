import SwiftUI

struct LayoutEditor: View {
    @ObservedObject var organizer: MenuOrganizer
    let done: () -> Void
    @ViewState private var sections = [MenuSection: CGRect]()
    @ViewState private var frames = [UUID: CGRect]()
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
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(tr("整理图标")).font(.system(size: 17, weight: .semibold))
                if organizer.busy { ProgressView().controlSize(.small) }
                Spacer()
                if !organizer.canCapture {
                    Button(tr("显示原始图标…"), systemImage: "camera.viewfinder", action: organizer.requestArtwork)
                        .buttonStyle(.plain).foregroundStyle(Theme.tint)
                        .help(tr("允许屏幕录制后，整理图标和第二菜单栏可显示菜单栏原图"))
                }
                IconAction(title: tr("撤销上次排列"), symbol: "arrow.uturn.backward") {
                    if let previous = organizer.previous { organizer.recover(previous) }
                }.disabled(organizer.previous == nil || organizer.items.isEmpty)
                IconAction(title: tr("恢复初始布局"), symbol: "clock.arrow.circlepath") {
                    if let original = organizer.original { organizer.recover(original) }
                }.disabled(organizer.original == nil || organizer.items.isEmpty)
                IconAction(title: tr("刷新图标"), symbol: "arrow.clockwise") { organizer.refresh() }
                Button(tr("完成"), systemImage: "checkmark", action: done).buttonStyle(ActionStyle(prominent: true))
            }.disabled(organizer.busy)
            if !organizer.message.isEmpty {
                Label(tr(organizer.message), systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(Theme.warning).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(MenuSection.allCases, id: \.self) { section in
                sectionView(section)
            }
            HStack {
                Label(tr("新图标默认位置"), systemImage: "plus.app").foregroundStyle(Theme.quiet)
                Spacer()
                Picker(tr("新图标默认位置"), selection: $organizer.newItems) {
                    Text(tr("跟随系统")).tag(MenuSection?.none)
                    ForEach(MenuSection.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }.labelsHidden().fixedSize().disabled(organizer.busy)
            }.padding(.top, 2)
        }.padding(.horizontal, 6)
        .coordinateSpace(name: space)
        .overlay(alignment: .topLeading) {
            if let drag = dragging, let source = at(drag.startLocation) {
                tile(source).frame(width: 74, height: 58)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                    .position(drag.location).allowsHitTesting(false)
            }
        }
        .onChange(of: organizer.items.map(\.id)) { _, ids in
            let live = Set(ids)
            frames = frames.filter { live.contains($0.key) }
        }
    }

    private func sectionView(_ section: MenuSection) -> some View {
        let items = organizer.items.filter { $0.section == section }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(section.title, systemImage: section.symbol).font(.system(size: 13, weight: .semibold))
                Text(String(items.count)).monospacedDigit().foregroundStyle(Theme.quiet)
            }.padding(.leading, 2)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 8), spacing: 4) {
                ForEach(items) { item in
                    if item.canMove {
                        tile(item)
                            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { frames[item.id] = $0 }
                            .opacity(dragging.map { at($0.startLocation)?.id == item.id } == true ? 0.35 : 1)
                            .gesture(drag(item))
                            .contextMenu { moveOptions(item) }
                    } else { tile(item) }
                }
            }
            .padding(6).frame(maxWidth: .infinity, minHeight: 66)
            .background(targetSection == section ? Theme.tint.opacity(0.08) : Theme.well,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if items.isEmpty {
                    Image(systemName: "plus.circle.dashed").font(.title2).foregroundStyle(Theme.quiet.opacity(0.7))
                        .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { sections[section] = $0 }
        }
    }

    private func tile(_ item: MenuEntry) -> some View {
        VStack(spacing: 3) {
            Group {
                if let image = organizer.images[item.id] {
                    Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 5))
                } else if let systemSymbol = item.systemSymbol {
                    Image(systemName: systemSymbol).font(.system(size: 21, weight: .medium))
                        .foregroundStyle(item.detail.isEmpty ? Theme.ink : Theme.tint)
                } else if let image = item.icon {
                    Image(nsImage: image).resizable().scaledToFit()
                } else { Image(systemName: "app.dashed") }
            }.frame(maxWidth: 64, minHeight: 28, maxHeight: 28)
            Text(item.shortName).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(dragging.map { at($0.location)?.id == item.id } == true ? Theme.tint.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay(alignment: .topTrailing) {
            if !item.canMove { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Theme.quiet).padding(3) }
        }
        .contentShape(Rectangle())
        .help([item.displayName, item.detail, item.canMove ? tr("拖动排序，或右键移动") : tr("位置固定或暂时无法区分")]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore).accessibilityLabel(item.displayName)
        .accessibilityValue(item.section.title).accessibilityActions { if item.canMove { moveOptions(item) } }
    }

    @ViewBuilder private func moveOptions(_ item: MenuEntry) -> some View {
        ForEach(MenuSection.allCases, id: \.self) { section in
            Button(tr("移到%@", section.title), systemImage: section.symbol) {
                organizer.move(LayoutMove(key: item.key, section: section, before: nil))
            }.disabled(item.section == section || organizer.busy)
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
