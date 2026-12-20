import AppKit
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

enum SearchPanelLayout {
    static let fieldHeight: CGFloat = 46
    static let footerHeight: CGFloat = 38
    static let rowHeight: CGFloat = 40
    static let headingHeight: CGFloat = 26
    static let inset: CGFloat = 8
    static let fixedHeight = fieldHeight + footerHeight + 2 * inset + 2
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
    var isComposingText: (() -> Bool)?
    private var phonetics: [String: PhoneticIndex] = [:]

    var filtered: [Choice] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let latin = key.lowercased().filter { !$0.isWhitespace }
        return key.isEmpty ? choices : choices.filter {
            $0.title.localizedStandardContains(key)
                || $0.entry.reading.map { LiveReadingRegistry.shared.matchesSearch(identity: $0, query: key) } == true
                || $0.phonetic.matches(latin)
        }
    }

    var panelHeight: CGFloat {
        if showingGuide { return guideHeight }
        let visible = filtered.prefix(6)
        guard !busy, message.isEmpty, !visible.isEmpty else { return 212 }
        let groups = Set(visible.map { $0.entry.section }).count
        return SearchPanelLayout.fixedHeight + CGFloat(visible.count) * SearchPanelLayout.rowHeight
            + CGFloat(groups) * SearchPanelLayout.headingHeight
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
            let source = entry.reading?.labelKey ?? name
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
        guard !showingGuide, !busy, message.isEmpty, isComposingText?() != true else { return }
        let results = filtered
        guard results.indices.contains(selected) else { return }
        activate?(results[selected].entry)
    }
}
