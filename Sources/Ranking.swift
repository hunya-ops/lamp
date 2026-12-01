import Foundation

struct SearchRequest: Sendable {
    let term: String

    init(_ input: String) {
        term = input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var historyKey: String? {
        guard !term.isEmpty else { return nil }
        return "app:\(folded(term))"
    }
}

func folded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}

struct AppEntry: Sendable {
    let id: String
    let title: String
    let url: URL
    let lastUsed: Date?
    private let names: [SearchName]

    init(id: String, title: String, url: URL, aliases: [String], lastUsed: Date? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.lastUsed = lastUsed
        names = Set([title] + aliases).filter { !$0.isEmpty }.map(SearchName.init)
    }

    func matchQuality(for term: String) -> Int? {
        names.compactMap { $0.match(term) }.min()
    }
}

private struct SearchName: Sendable {
    let text: String
    let words: [String]
    let initials: String
    let compact: String

    init(_ name: String) {
        text = folded(name)
        let spaced = name.replacingOccurrences(of: "([\\p{Ll}0-9])(\\p{Lu})", with: "$1 $2",
                                              options: .regularExpression)
        words = spaced.split { !$0.isLetter && !$0.isNumber }.map { folded(String($0)) }
        initials = String(words.compactMap(\.first))
        compact = words.joined()
    }

    func match(_ term: String) -> Int? {
        if text == term { return 0 }
        if text.hasPrefix(term) { return 1 }
        if term.count >= 2 && (initials.hasPrefix(term) || compact.hasPrefix(term)) { return 1 }
        if words.contains(where: { $0.hasPrefix(term) }) { return 2 }
        if text.contains(term) { return 3 }
        if term.count >= 3 {
            var unmatched = term[...]
            for character in compact where character == unmatched.first {
                unmatched.removeFirst()
                if unmatched.isEmpty { return 4 }
            }
        }
        return nil
    }
}

struct UsageHistory: Codable, Sendable {
    struct Choice: Codable, Sendable {
        let itemID: String
        let date: Date
    }

    private static let span: TimeInterval = 28 * 24 * 60 * 60
    private var selections: [String: [Date]] = [:]
    private var choices: [String: Choice] = [:]

    mutating func record(_ itemID: String, for request: SearchRequest, rememberKeywords: Bool = true, now: Date = .now) {
        let cutoff = now.addingTimeInterval(-Self.span)
        selections = selections.compactMapValues { dates in
            let recent = dates.filter { $0 >= cutoff }
            return recent.isEmpty ? nil : recent
        }
        choices = choices.filter { $0.value.date >= cutoff }
        selections[itemID, default: []].append(now)
        if rememberKeywords, let key = request.historyKey {
            choices[key] = Choice(itemID: itemID, date: now)
        }
    }

    func preference(for request: SearchRequest, now: Date) -> String? {
        guard let key = request.historyKey, let choice = choices[key],
              now.timeIntervalSince(choice.date) <= Self.span else { return nil }
        return choice.itemID
    }

    func usage(of itemID: String, now: Date) -> (count: Int, last: Date) {
        let cutoff = now.addingTimeInterval(-Self.span)
        let recent = selections[itemID, default: []].filter { $0 >= cutoff }
        return (recent.count, recent.max() ?? .distantPast)
    }

    static func load(from url: URL) -> UsageHistory {
        guard let data = try? Data(contentsOf: url),
              let history = try? JSONDecoder().decode(UsageHistory.self, from: data) else { return .init() }
        return history
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

private struct RankedEntry {
    let entry: AppEntry
    let preferred: Bool
    let quality: Int
    let count: Int
    let last: Date

    var matchTier: Int {
        switch quality {
        case 0: 0
        case 1, 2, 3: 1
        default: 2
        }
    }
}

func ranked(_ entries: [AppEntry], for request: SearchRequest, history: UsageHistory,
            rememberKeywords: Bool, now: Date = .now) -> [AppEntry] {
    guard !request.term.isEmpty else { return [] }
    let term = folded(request.term)
    let preferred = rememberKeywords ? history.preference(for: request, now: now) : nil
    let matches = entries.compactMap { entry -> RankedEntry? in
        guard let match = entry.matchQuality(for: term) else { return nil }
        let usage = history.usage(of: entry.id, now: now)
        return RankedEntry(entry: entry, preferred: entry.id == preferred, quality: match,
                           count: usage.count, last: usage.last)
    }

    return matches.sorted { first, second in
        if first.preferred != second.preferred { return first.preferred }
        if first.matchTier != second.matchTier { return first.matchTier < second.matchTier }
        if first.count != second.count { return first.count > second.count }
        if first.last != second.last { return first.last > second.last }
        if first.quality != second.quality { return first.quality < second.quality }
        let firstUsed = first.entry.lastUsed ?? .distantPast
        let secondUsed = second.entry.lastUsed ?? .distantPast
        if firstUsed != secondUsed { return firstUsed > secondUsed }
        let order = first.entry.title.localizedStandardCompare(second.entry.title)
        if order != .orderedSame { return order == .orderedAscending }
        return first.entry.id < second.entry.id
    }.map(\.entry)
}
