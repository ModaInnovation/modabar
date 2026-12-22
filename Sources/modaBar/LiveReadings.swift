import ApplicationServices
import Foundation

extension StatModule {
    var displayWidth: CGFloat {
        switch self {
        case .network: 98
        case .disks, .fans, .time: 84
        case .combined: 78
        default: 67
        }
    }

    func reading(from title: String) -> String {
        func match(_ pattern: String, in source: String) -> String? {
            guard let range = source.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            return String(source[range]).replacingOccurrences(of: " ", with: "")
        }
        switch self {
        case .network:
            let rates = title.matches(of: #/(?i)[0-9]+(?:[.,][0-9]+)?\s*[kmgt]?i?b(?:/s|/秒)?/#)
            guard let rate = rates.first else { return "" }
            let first = String(rate.output).replacingOccurrences(of: " ", with: "")
            guard rates.count >= 2 else { return first }
            let second = String(rates[1].output).replacingOccurrences(of: " ", with: "")
            let prefix = title[..<rates[0].range.lowerBound].lowercased()
            let downloadFirst = ["down", "下载", "下行", "↓"].contains(where: prefix.contains)
            return downloadFirst ? "↑ \(second)\n↓ \(first)" : "↑ \(first)\n↓ \(second)"
        case .cpu, .gpu, .memory, .battery:
            return match(#"\d+(?:[.,]\d+)?\s*[%％]"#, in: title) ?? ""
        case .sensors, .weather:
            return match(#"[−-]?\d+(?:[.,]\d+)?\s*[°℃℉]"#, in: title) ?? ""
        case .disks:
            return match(#"\d+(?:[.,]\d+)?\s*[KMGT]i?B"#, in: title) ?? ""
        case .fans: return match(#"\d[\d,]*\s*rpm"#, in: title) ?? ""
        case .time: return match(#"\d{1,2}:\d{2}(?::\d{2})?"#, in: title) ?? ""
        case .combined: return ""
        }
    }
}

struct LiveReading: Equatable {
    let title: String
    let value: String

    init(entry: MenuEntry, title: String) {
        self.title = title
        if let reading = entry.reading {
            self.value = LiveReadingRegistry.shared.reading(for: reading, from: title)
        } else {
            self.value = Self.metric(title) ?? ""
        }
    }

    // 普通应用只显示完整的短读数，避免将消息正文或其他长标题带入第二栏。
    static func metric(_ title: String) -> String? {
        guard !title.isEmpty, title.count <= 14,
              title.wholeMatch(of: #/(?i)(?:\d{1,2}:\d{2}(?::\d{2})?|[↑↓]?\s*\d+(?:[.,]\d+)?\s*(?:[%％°℃℉]|[kmgt]?i?b/s))/#) != nil else { return nil }
        return title
    }

    init(cpu: String, memory: String) {
        self.title = tr("CPU 占用 %@，内存压力 %@", cpu, memory)
        self.value = tr("CPU %@\n内存 %@", cpu, memory)
    }

    static func sample(_ entries: [MenuEntry]) -> [UUID: LiveReading] {
        var values: [UUID: LiveReading] = [:]
        for entry in entries where !entry.omitted && (entry.reading != nil || entry.metric != nil) {
            guard !Task.isCancelled else { break }
            let title = entry.liveTitle() ?? ""
            values[entry.id] = LiveReading(entry: entry, title: title)
        }
        // 综合项只给出名称。仅合并同一进程、同一轮读取到的数值。
        for combined in entries where combined.reading?.isCombined == true {
            if let merged = LiveReadingRegistry.shared.combinedReading(for: combined, among: entries, values: values) {
                values[combined.id] = merged
            }
        }
        return values
    }
}

extension MenuEntry {
    /// Compatibility accessor for callers and tests working directly with iStat Menus `StatModule`.
    var stat: StatModule? {
        get {
            guard reading?.providerID == IStatMenusReadingProvider.providerID,
                  let token = reading?.token else { return nil }
            return StatModule(rawValue: token)
        }
        set {
            reading = newValue.map(IStatMenusReadingProvider.identity(for:))
        }
    }

    init(
        pid: pid_t,
        name: String,
        systemSymbol: String?,
        frame: CGRect,
        element: AXUIElement,
        isOverflow: Bool,
        inDrawer: Bool,
        key: String = "",
        alwaysHidden: Bool = false,
        isSystem: Bool = false,
        canMove: Bool = false,
        detail: String = "",
        stat: StatModule?,
        metric: String? = nil
    ) {
        self.init(
            pid: pid,
            name: name,
            systemSymbol: systemSymbol,
            frame: frame,
            element: element,
            isOverflow: isOverflow,
            inDrawer: inDrawer,
            key: key,
            alwaysHidden: alwaysHidden,
            isSystem: isSystem,
            canMove: canMove,
            detail: detail,
            reading: stat.map(IStatMenusReadingProvider.identity(for:)),
            metric: metric
        )
    }
}
