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
        self.value = entry.stat?.reading(from: title) ?? Self.metric(title) ?? ""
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
        for entry in entries where entry.stat != nil || entry.metric != nil {
            guard !Task.isCancelled else { break }
            let title = entry.liveTitle() ?? ""
            values[entry.id] = LiveReading(entry: entry, title: title)
        }
        // 综合项只给出名称。仅合并同一进程、同一轮读取到的数值。
        for combined in entries where combined.stat == .combined {
            func reading(_ module: StatModule) -> String? {
                guard let item = entries.first(where: { $0.pid == combined.pid && $0.stat == module }) else { return nil }
                return values[item.id]?.value
            }
            if let cpu = reading(.cpu), let memory = reading(.memory), !cpu.isEmpty, !memory.isEmpty {
                values[combined.id] = LiveReading(cpu: cpu, memory: memory)
            }
        }
        return values
    }
}
