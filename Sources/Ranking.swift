import Foundation

struct SearchRequest: Sendable {
    let term: String
    let foldedTerm: String
    let tokens: [String]

    init(_ input: String) {
        term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        foldedTerm = folded(term)
        tokens = foldedTerm.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    var historyKey: String? {
        guard !tokens.isEmpty else { return nil }
        return "app:\(tokens.joined(separator: " "))"
    }
}

func folded(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
}

func isCJKCharacter(_ character: Character) -> Bool {
    character.unicodeScalars.contains { scalar in
        (0x3400...0x9fff).contains(scalar.value) || (0xf900...0xfaff).contains(scalar.value)
    }
}

struct MatchScore: Comparable, Sendable {
    let tier: Int
    let detail: Int

    static func < (lhs: MatchScore, rhs: MatchScore) -> Bool {
        lhs.tier != rhs.tier ? lhs.tier < rhs.tier : lhs.detail < rhs.detail
    }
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
        var unique: [String] = []
        var seen = Set<String>()
        for candidate in [title] + aliases where !candidate.isEmpty {
            if seen.insert(candidate).inserted {
                unique.append(candidate)
            }
        }
        names = unique.map(SearchName.init)
    }

    func matchScore(for request: SearchRequest) -> MatchScore? {
        guard !request.tokens.isEmpty else { return nil }
        var best = names.compactMap { $0.matchToken(request.foldedTerm) }.min()
        guard request.tokens.count > 1 else { return best }

        for name in names {
            var maxTier = 0
            var sumDetail = 0
            var allMatched = true
            for token in request.tokens {
                guard let score = name.matchToken(token) else {
                    allMatched = false
                    break
                }
                maxTier = max(maxTier, score.tier)
                sumDetail += score.detail
            }
            if allMatched {
                let candidate = MatchScore(tier: maxTier, detail: sumDetail)
                best = best.map { min($0, candidate) } ?? candidate
            }
        }

        var crossMaxTier = 0
        var crossSumDetail = 0
        var crossMatched = true
        for token in request.tokens {
            guard let score = names.compactMap({ $0.matchToken(token) }).min() else {
                crossMatched = false
                break
            }
            crossMaxTier = max(crossMaxTier, score.tier)
            crossSumDetail += score.detail
        }
        if crossMatched {
            let candidate = MatchScore(tier: crossMaxTier, detail: crossSumDetail + 10)
            best = best.map { min($0, candidate) } ?? candidate
        }

        return best
    }
}

private struct SearchName: Sendable {
    let text: String
    let words: [String]
    let wordChars: [[Character]]
    let compact: String
    let compactChars: [Character]
    let wordStarts: [Bool]

    init(_ name: String) {
        text = folded(name)
        let split = Self.splitWords(name)
        words = split
        wordChars = split.map(Array.init)
        compact = split.joined()
        var chars: [Character] = []
        var starts: [Bool] = []
        chars.reserveCapacity(compact.count)
        starts.reserveCapacity(compact.count)
        for word in wordChars {
            for (index, character) in word.enumerated() {
                chars.append(character)
                starts.append(index == 0)
            }
        }
        compactChars = chars
        wordStarts = starts
    }

    private static func splitWords(_ name: String) -> [String] {
        let chars = Array(name)
        var result: [String] = []
        var current = ""

        func flush() {
            guard !current.isEmpty else { return }
            let word = folded(current)
            if !word.isEmpty { result.append(word) }
            current.removeAll(keepingCapacity: true)
        }

        for index in chars.indices {
            let character = chars[index]
            guard character.isLetter || character.isNumber else {
                flush()
                continue
            }
            if let prev = current.last {
                let next = index + 1 < chars.count ? chars[index + 1] : nil
                let cjkBoundary = isCJKCharacter(prev) != isCJKCharacter(character)
                let camelBoundary = (prev.isLowercase || prev.isNumber) && character.isUppercase
                let acronymBoundary = prev.isUppercase && character.isUppercase && (next?.isLowercase == true)
                if cjkBoundary || camelBoundary || acronymBoundary {
                    flush()
                }
            }
            current.append(character)
        }
        flush()
        return result
    }

    func matchToken(_ token: String) -> MatchScore? {
        if text == token { return MatchScore(tier: 0, detail: 0) }
        if token.count >= 2 && compact == token { return MatchScore(tier: 0, detail: 1) }

        if text.hasPrefix(token) { return MatchScore(tier: 1, detail: 0) }
        if token.count >= 2 && compact.hasPrefix(token) { return MatchScore(tier: 1, detail: 1) }
        if token.count >= 2 && matchesWordChain(token, fromStartOnly: true) {
            return MatchScore(tier: 1, detail: 2)
        }
        if words.contains(where: { $0.hasPrefix(token) }) { return MatchScore(tier: 1, detail: 3) }
        if token.count >= 2 && matchesWordChain(token, fromStartOnly: false) {
            return MatchScore(tier: 1, detail: 4)
        }

        if text.contains(token) { return MatchScore(tier: 2, detail: 0) }
        if token.count >= 2 && compact.contains(token) { return MatchScore(tier: 2, detail: 1) }

        if let penalty = fuzzyPenalty(for: token) {
            return MatchScore(tier: 3, detail: penalty)
        }
        return nil
    }

    private func matchesWordChain(_ query: String, fromStartOnly: Bool) -> Bool {
        let qChars = Array(query)
        let m = qChars.count
        guard m >= 2, !wordChars.isEmpty else { return false }

        let starts = fromStartOnly ? (0..<1) : wordChars.indices
        for start in starts {
            var reachable = Array(repeating: false, count: m + 1)
            reachable[0] = true
            for word in wordChars[start...] {
                var next = Array(repeating: false, count: m + 1)
                var any = false
                for pos in 0..<m where reachable[pos] {
                    var len = 0
                    while len < word.count && pos + len < m && word[len] == qChars[pos + len] {
                        len += 1
                        next[pos + len] = true
                        any = true
                    }
                }
                if next[m] { return true }
                if !any { break }
                reachable = next
            }
        }
        return false
    }

    private func fuzzyPenalty(for query: String) -> Int? {
        let qChars = Array(query)
        guard qChars.count >= 3, qChars.count <= compactChars.count else { return nil }

        var qi = 0
        for character in compactChars where character == qChars[qi] {
            qi += 1
            if qi == qChars.count { break }
        }
        guard qi == qChars.count else { return nil }

        let m = compactChars.count
        var prevRow = Array(repeating: Int.max, count: m)
        for ci in 0..<m where compactChars[ci] == qChars[0] {
            prevRow[ci] = (wordStarts[ci] ? 0 : 8) + ci
        }

        for qIndex in 1..<qChars.count {
            let target = qChars[qIndex]
            var curr = Array(repeating: Int.max, count: m)
            for ci in qIndex..<m where compactChars[ci] == target {
                var best = Int.max
                for prev in (qIndex - 1)..<ci where prevRow[prev] != Int.max {
                    let gap = ci - prev - 1
                    let step = gap == 0 ? 0 : (wordStarts[ci] ? 2 + min(gap, 6) : 10 + gap * 2)
                    best = min(best, prevRow[prev] + step)
                }
                curr[ci] = best
            }
            prevRow = curr
        }

        guard let penalty = prevRow.min(), penalty != Int.max else { return nil }
        return penalty
    }
}

struct UsageHistory: Codable, Sendable {
    struct Choice: Codable, Sendable {
        let itemID: String
        let date: Date
    }

    struct Stats: Codable, Sendable {
        var score: Double
        var lastUsed: Date

        func decayedScore(at now: Date, halfLife: TimeInterval) -> Double {
            let elapsed = max(0, now.timeIntervalSince(lastUsed))
            return score * pow(0.5, elapsed / halfLife)
        }
    }

    private static let halfLife: TimeInterval = 7 * 24 * 60 * 60
    private static let choiceSpan: TimeInterval = 28 * 24 * 60 * 60
    private static let minScore = 0.05

    private var stats: [String: Stats] = [:]
    private var choices: [String: Choice] = [:]

    private enum CodingKeys: String, CodingKey {
        case stats
        case choices
        case selections
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        choices = try container.decodeIfPresent([String: Choice].self, forKey: .choices) ?? [:]
        if let decodedStats = try container.decodeIfPresent([String: Stats].self, forKey: .stats) {
            stats = decodedStats
        } else if let legacySelections = try container.decodeIfPresent([String: [Date]].self, forKey: .selections) {
            var migrated: [String: Stats] = [:]
            for (itemID, dates) in legacySelections {
                guard let latest = dates.max() else { continue }
                let total = dates.reduce(0.0) { partial, date in
                    let elapsed = max(0, latest.timeIntervalSince(date))
                    return partial + pow(0.5, elapsed / Self.halfLife)
                }
                if total >= Self.minScore {
                    migrated[itemID] = Stats(score: total, lastUsed: latest)
                }
            }
            stats = migrated
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stats, forKey: .stats)
        try container.encode(choices, forKey: .choices)
    }

    mutating func record(_ itemID: String, for request: SearchRequest, rememberKeywords: Bool = true, now: Date = .now) {
        stats = stats.filter { $0.value.decayedScore(at: now, halfLife: Self.halfLife) >= Self.minScore }
        choices = choices.filter { now.timeIntervalSince($0.value.date) <= Self.choiceSpan }

        let currentScore = stats[itemID]?.decayedScore(at: now, halfLife: Self.halfLife) ?? 0
        let latest = max(stats[itemID]?.lastUsed ?? now, now)
        stats[itemID] = Stats(score: currentScore + 1.0, lastUsed: latest)

        if rememberKeywords, let key = request.historyKey {
            choices[key] = Choice(itemID: itemID, date: now)
        }
    }

    mutating func clear() {
        stats.removeAll()
        choices.removeAll()
    }

    func preference(for request: SearchRequest, now: Date) -> String? {
        guard let key = request.historyKey, let choice = choices[key],
              now.timeIntervalSince(choice.date) <= Self.choiceSpan else { return nil }
        return choice.itemID
    }

    func usage(of itemID: String, now: Date) -> (score: Double, last: Date) {
        guard let entry = stats[itemID] else { return (0, .distantPast) }
        let decayed = entry.decayedScore(at: now, halfLife: Self.halfLife)
        guard decayed >= Self.minScore else { return (0, .distantPast) }
        return (decayed, entry.lastUsed)
    }

    static func load(from url: URL) throws -> UsageHistory {
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(UsageHistory.self, from: data)
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

private struct RankedEntry {
    let entry: AppEntry
    let preferred: Bool
    let match: MatchScore
    let scoreBucket: Int
    let last: Date
}

func ranked(_ entries: [AppEntry], for request: SearchRequest, history: UsageHistory,
            rememberKeywords: Bool, now: Date = .now) -> [AppEntry] {
    guard !request.tokens.isEmpty else { return [] }
    let preferred = rememberKeywords ? history.preference(for: request, now: now) : nil
    let matches = entries.compactMap { entry -> RankedEntry? in
        guard let match = entry.matchScore(for: request) else { return nil }
        let usage = history.usage(of: entry.id, now: now)
        let scoreBucket = Int((usage.score * 100).rounded())
        return RankedEntry(entry: entry, preferred: entry.id == preferred, match: match,
                           scoreBucket: scoreBucket, last: usage.last)
    }

    return matches.sorted { first, second in
        if first.preferred != second.preferred { return first.preferred }
        if first.match.tier != second.match.tier { return first.match.tier < second.match.tier }
        if first.scoreBucket != second.scoreBucket { return first.scoreBucket > second.scoreBucket }
        if first.match.detail != second.match.detail { return first.match.detail < second.match.detail }
        if first.last != second.last { return first.last > second.last }
        let firstUsed = first.entry.lastUsed ?? .distantPast
        let secondUsed = second.entry.lastUsed ?? .distantPast
        if firstUsed != secondUsed { return firstUsed > secondUsed }
        let order = first.entry.title.localizedStandardCompare(second.entry.title)
        if order != .orderedSame { return order == .orderedAscending }
        return first.entry.id < second.entry.id
    }.map(\.entry)
}
