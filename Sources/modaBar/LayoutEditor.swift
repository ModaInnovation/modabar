import ModaDesign
import SwiftUI

struct LayoutEditor: View {
    @ObservedObject var organizer: MenuOrganizer
    @ObservedObject var quick: QuickAccess
    @ObservedObject var preferences: PreferencesStore
    let bind: (String) -> Void

    @ViewState private var sections = [MenuSection: CGRect]()
    @ViewState private var frames = [UUID: CGRect]()
    @ViewState private var hover: UUID?
    @ViewState private var hoveringFavorite: String?
    @Environment(\.colorScheme) private var colorScheme
    @GestureState private var dragging: DragGesture.Value?
    private let space = "menuLayout"
    private let columns = [GridItem(.adaptive(minimum: 84, maximum: 108), spacing: 6)]

    private var shouldShowInlineMessage: Bool {
        guard !organizer.message.isEmpty else { return false }
        if case .failed = organizer.syncState { return false }
        return true
    }

    private var targetSection: MenuSection? {
        guard let point = dragging?.location else { return nil }
        return sections.first { $0.value.contains(point) }?.key
    }

    private func at(_ point: CGPoint) -> MenuEntry? {
        organizer.items.first { $0.canMove && frames[$0.id]?.contains(point) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            if !quick.favorites.isEmpty { favoriteRow }
            if shouldShowInlineMessage {
                Label(tr(organizer.message), systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(ModaTheme.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if organizer.items.isEmpty && organizer.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(tr("正在读取菜单栏图标…"))
                        .font(.system(size: 13))
                        .foregroundStyle(ModaTheme.quiet)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ForEach(MenuSection.allCases, id: \.self) { section in
                    sectionView(section)
                }
            }
            syncBar
            ModaSettingsSection(tr("外观与默认位置")) {
                IconStylePicker(preferences: preferences, organizer: organizer)
                ModaSettingsDivider(hasIcon: true)
                ModaSettingRow(tr("新图标默认位置"), "plus.app") {
                    Picker(tr("新图标默认位置"), selection: $organizer.newItems) {
                        Text(tr("跟随系统")).tag(MenuSection?.none)
                        ForEach(MenuSection.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }.labelsHidden().fixedSize()
                }
            }
        }
        .coordinateSpace(name: space)
        .overlay(alignment: .topLeading) {
            if let drag = dragging, let source = at(drag.startLocation) {
                tile(source)
                    .frame(width: 92, height: 64)
                    .background(ModaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ModaTheme.separator, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                    .position(drag.location)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: organizer.items.map(\.id)) { _, ids in
            let live = Set(ids)
            frames = frames.filter { live.contains($0.key) }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Text(tr("拖动图标调整分区或顺序，停手后自动同步。"))
                .font(.system(size: 12.5))
                .foregroundStyle(ModaTheme.quiet)
                .lineLimit(2)
            Spacer(minLength: 8)
            if organizer.busy && organizer.syncState == .idle {
                ProgressView().controlSize(.small)
            }
            Button(tr("撤销"), systemImage: "arrow.uturn.backward") {
                organizer.undo()
            }
            .buttonStyle(ActionStyle())
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!organizer.canUndo || organizer.isSyncing || (organizer.busy && !organizer.batchQueue.canUndoLocally))
            .help(tr("撤销上次排列"))
            .accessibilityLabel(tr("撤销上次排列"))

            Menu {
                Button(tr("恢复上次确认的布局"), systemImage: "arrow.counterclockwise.circle") {
                    if let checkpoint = organizer.checkpoint { organizer.recover(checkpoint) }
                }
                .disabled(organizer.checkpoint == nil || organizer.items.isEmpty || organizer.busy)

                Button(tr("恢复初始布局"), systemImage: "clock.arrow.circlepath") {
                    if let original = organizer.original { organizer.recover(original) }
                }
                .disabled(organizer.original == nil || organizer.items.isEmpty || organizer.busy)

                Divider()

                Button(tr("重新扫描图标"), systemImage: "arrow.clockwise") {
                    organizer.refresh()
                }
                .disabled(organizer.busy)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 28, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(tr("更多布局操作"))
            .accessibilityLabel(tr("更多布局操作"))
        }
    }

    @ViewBuilder
    private var syncBar: some View {
        switch organizer.syncState {
        case .idle:
            EmptyView()
        case .pending(let count):
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.checkmark")
                    .foregroundStyle(ModaTheme.accent)
                Text(tr("待同步 %ld 项布局更改", count))
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                Button(tr("放弃")) {
                    organizer.discardPendingMoves()
                }
                .buttonStyle(ActionStyle())
                Button(tr("应用布局")) {
                    organizer.applyPendingMoves()
                }
                .buttonStyle(ActionStyle(prominent: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ModaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ModaTheme.separator, lineWidth: 0.75))
        case .syncing(let completed, let total):
            HStack(spacing: 10) {
                ProgressView(value: Double(completed), total: Double(max(1, total)))
                    .progressViewStyle(.linear)
                    .frame(width: 120)
                Text(tr("正在同步布局（%ld / %ld）…", completed, total))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ModaTheme.quiet)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ModaTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ModaTheme.separator, lineWidth: 0.75))
        case .failed(let message, _):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(ModaTheme.warning)
                Text(tr(message))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ModaTheme.textPrimary)
                    .lineLimit(2)
                Spacer()
                Button(tr("撤销修改")) {
                    organizer.discardPendingMoves()
                }
                .buttonStyle(ActionStyle())
                Button(tr("重试")) {
                    organizer.retryPendingMoves()
                }
                .buttonStyle(ActionStyle(prominent: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(ModaTheme.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ModaTheme.warning.opacity(0.24), lineWidth: 0.75))
        }
    }

    private var favoriteRow: some View {
        HStack(spacing: 8) {
            Label(tr("常用"), systemImage: "star.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ModaTheme.accent)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quick.favorites, id: \.self) { key in
                        favoriteChip(for: key)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(minHeight: 32)
    }

    private func favoriteChip(for key: String) -> some View {
        let entry = organizer.items.first { $0.key == key }
        let isHovered = hoveringFavorite == key
        return HStack(spacing: 6) {
            miniGlyph(for: entry)
                .frame(width: 14, height: 14)
            Text(entry?.shortName ?? ItemLink.title(key))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(ModaTheme.textPrimary)
            if isHovered {
                Button {
                    quick.toggle(key)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(ModaTheme.quiet)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("取消收藏"))
                .help(tr("取消收藏"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(ModaTheme.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(ModaTheme.separator, lineWidth: 0.5)
        )
        .onHover { inside in
            if inside { hoveringFavorite = key } else if hoveringFavorite == key { hoveringFavorite = nil }
        }
        .contextMenu {
            Button(tr("向左移"), systemImage: "chevron.left") { quick.move(key, by: -1) }
                .disabled(quick.favorites.first == key)
            Button(tr("向右移"), systemImage: "chevron.right") { quick.move(key, by: 1) }
                .disabled(quick.favorites.last == key)
            Divider()
            Button(tr("取消收藏"), systemImage: "star.slash") { quick.toggle(key) }
        }
        .help(tr("右键调整顺序或取消收藏"))
    }

    @ViewBuilder
    private func miniGlyph(for entry: MenuEntry?) -> some View {
        if let entry {
            if let symbol = entry.reading?.symbol ?? entry.systemSymbol {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ModaTheme.accent)
            } else if let icon = entry.icon {
                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image(systemName: "app.dashed").font(.system(size: 11)).foregroundStyle(ModaTheme.quiet)
            }
        } else {
            Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(ModaTheme.accent)
        }
    }

    private func sectionView(_ section: MenuSection) -> some View {
        let items = organizer.items.filter { $0.section == section }
        let isTargeted = targetSection == section
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: section.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isTargeted ? ModaTheme.accent : ModaTheme.quiet)
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
                Text(String(items.count))
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(ModaTheme.quiet)
                Spacer()
            }
            .padding(.horizontal, 4)

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(items) { item in
                    if item.canMove {
                        tile(item)
                            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { frames[item.id] = $0 }
                            .opacity(dragging.map { at($0.startLocation)?.id == item.id } == true ? 0.35 : 1)
                            .gesture(drag(item))
                            .contextMenu { moveOptions(item) }
                    } else {
                        tile(item).contextMenu { moveOptions(item) }
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: items.isEmpty ? 54 : 74)
            .background(
                isTargeted ? ModaTheme.accent.opacity(0.08) : ModaTheme.surfaceElevated,
                in: RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ModaRadius.card, style: .continuous)
                    .strokeBorder(
                        isTargeted ? ModaTheme.accent.opacity(0.55) : ModaTheme.separator,
                        style: items.isEmpty ? StrokeStyle(lineWidth: 1, dash: [5, 4]) : StrokeStyle(lineWidth: 0.75)
                    )
                    .allowsHitTesting(false)
            )
            .overlay {
                if items.isEmpty {
                    Text(tr("拖动图标到此区域"))
                        .font(.system(size: 12))
                        .foregroundStyle(ModaTheme.quiet)
                        .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(space)) }) { sections[section] = $0 }
        }
    }

    private func tile(_ item: MenuEntry) -> some View {
        let highlighted = hover == item.id && dragging == nil
        let saved = quick.favorites.contains(item.key)
        return VStack(spacing: 4) {
            Group {
                if item.systemSymbol == "clock" {
                    Image(systemName: "clock").font(.system(size: 20, weight: .medium)).foregroundStyle(ModaTheme.ink)
                } else if let reading = item.reading {
                    Image(systemName: reading.symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(ModaTheme.ink)
                } else if let artwork = organizer.images[item.id] {
                    Image(nsImage: artwork.image(isDark: colorScheme == .dark)).renderingMode(.original).resizable().scaledToFit()
                } else if let systemSymbol = item.systemSymbol {
                    Image(systemName: systemSymbol).font(.system(size: 21, weight: .medium))
                        .foregroundStyle(item.detail.isEmpty ? ModaTheme.ink : ModaTheme.accent)
                } else if let image = item.icon {
                    Image(nsImage: image).renderingMode(.original).resizable().scaledToFit()
                } else {
                    Image(systemName: "app.dashed")
                }
            }
            .frame(maxWidth: 56, minHeight: 30, maxHeight: 30)

            Text(item.shortName)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(ModaTheme.textPrimary)
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 62)
        .background(
            dragging.map { at($0.location)?.id == item.id } == true
                ? ModaTheme.accent.opacity(0.14)
                : highlighted ? ModaTheme.surfaceWell : .clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(alignment: .topTrailing) {
            if item.canLink && !item.alwaysHidden && (saved || highlighted) {
                Button { quick.toggle(item.key) } label: {
                    Image(systemName: saved ? "star.fill" : "star")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(saved ? ModaTheme.accent : ModaTheme.quiet)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(saved ? tr("取消收藏") : tr("加入常用"))
                .accessibilityLabel(saved ? tr("取消收藏") : tr("加入常用"))
            } else if !item.canMove && highlighted {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(ModaTheme.quiet)
                    .padding(4)
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hover = item.id } else if hover == item.id { hover = nil }
        }
        .help([item.displayName, item.detail, item.canMove ? tr("拖动排序，或右键移动") : tr("位置固定或暂时无法区分")]
            .filter { !$0.isEmpty }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.displayName)
        .accessibilityValue(item.section.title)
        .accessibilityActions { moveOptions(item) }
    }

    @ViewBuilder
    private func moveOptions(_ item: MenuEntry) -> some View {
        if item.canLink {
            if !item.alwaysHidden {
                let saved = quick.favorites.contains(item.key)
                Button(saved ? tr("取消收藏") : tr("加入常用"), systemImage: saved ? "star.slash" : "star") {
                    quick.toggle(item.key)
                }
            }
            Button(tr("设置快捷键…"), systemImage: "keyboard") { bind(item.key) }
        }
        if item.canMove {
            Divider()
            ForEach(MenuSection.allCases, id: \.self) { section in
                Button(tr("移到%@", section.title), systemImage: section.symbol) {
                    organizer.enqueueMove(LayoutMove(key: item.key, section: section, before: nil))
                }.disabled(item.section == section)
            }
        }
    }

    private func drag(_ source: MenuEntry) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
            .updating($dragging) { value, state, _ in state = value }
            .onEnded { value in
                guard let section = sections.first(where: { $0.value.contains(value.location) })?.key else { return }
                let destination = at(value.location)
                guard destination?.id != source.id else { return }
                var before = destination?.key
                if let destination, let rect = frames[destination.id], value.location.x > rect.midX {
                    before = organizer.items.drop(while: { $0.id != destination.id }).dropFirst()
                        .first(where: { $0.section == section && $0.canMove })?.key
                }
                if before != source.key {
                    organizer.enqueueMove(LayoutMove(key: source.key, section: section, before: before))
                }
            }
    }
}
