import Foundation

struct SearchRequest: Sendable, Equatable {
    let term: String
    let foldedTerm: String
    let tokens: [String]

    init(_ input: String, markedRange: NSRange? = nil) {
        let effectiveInput = searchQueryText(from: input, markedRange: markedRange)
        term = effectiveInput.trimmingCharacters(in: .whitespacesAndNewlines)
        foldedTerm = folded(term)
        tokens = foldedTerm.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    var historyKey: String? {
        guard !tokens.isEmpty else { return nil }
        return "app:\(tokens.joined(separator: " "))"
    }
}

func searchQueryText(from text: String, markedRange: NSRange?) -> String {
    guard let markedRange,
          markedRange.location != NSNotFound,
          markedRange.location >= 0,
          markedRange.length > 0,
          let range = Range(markedRange, in: text) else {
        return text
    }
    return String(text[..<range.lowerBound]) + normalizeMarkedSegment(text[range]) + String(text[range.upperBound...])
}

private func normalizeMarkedSegment(_ segment: Substring) -> String {
    var result = ""
    result.reserveCapacity(segment.count)
    var lastContentCharacter: Character?
    var pendingSeparators: [Character] = []

    for character in segment {
        if isMarkedSeparator(character) {
            if lastContentCharacter != nil {
                pendingSeparators.append(character)
            }
            continue
        }

        if let prev = lastContentCharacter, !pendingSeparators.isEmpty {
            let prevIsLatin = isLatinWordCharacter(prev)
            let currIsLatin = isLatinWordCharacter(character)
            if prevIsLatin && currIsLatin {
                // Collapse syllable separators (spaces, U+2006, apostrophes) inside marked Latin preedit text.
            } else if prevIsLatin != currIsLatin {
                result.append(" ")
            } else if !pendingSeparators.allSatisfy(isIMENarrowSeparator) {
                result.append(" ")
            }
            pendingSeparators.removeAll(keepingCapacity: true)
        }

        result.append(character)
        lastContentCharacter = character
    }

    return result
}

private func isMarkedSeparator(_ character: Character) -> Bool {
    character.isWhitespace || character == "'" || character == "\u{2019}"
}

private func isIMENarrowSeparator(_ character: Character) -> Bool {
    character == "\u{2006}" || character == "'" || character == "\u{2019}"
}

private func isLatinWordCharacter(_ character: Character) -> Bool {
    let normalized = folded(String(character))
    guard !normalized.isEmpty else { return false }
    return normalized.unicodeScalars.allSatisfy { scalar in
        (0x30...0x39).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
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

struct MatchHighlight: Equatable, Sendable {
    let titleRanges: [NSRange]
    let matchedAlias: String?
    let aliasRanges: [NSRange]

    static let empty = MatchHighlight(titleRanges: [], matchedAlias: nil, aliasRanges: [])
}

struct AppEntry: Sendable {
    let id: String
    // Older history keys and diagnostics identify a bundle without its install path.
    var bundleKey: String {
        guard let separator = id.range(of: ":/") else { return id }
        return String(id[..<separator.lowerBound])
    }
    let title: String
    let url: URL
    let lastUsed: Date?
    private let titleSearch: SearchName
    private let displayAliasSearches: [SearchName]
    private let names: [SearchName]

    init(
        id: String,
        title: String,
        url: URL,
        aliases: [String],
        pinyinAliases: [String] = [],
        lastUsed: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.lastUsed = lastUsed
        let titleSearch = SearchName(title)
        self.titleSearch = titleSearch

        let foldedTitle = folded(title)
        var seenDisplay = Set<String>()
        if !foldedTitle.isEmpty {
            seenDisplay.insert(foldedTitle)
        }
        var displaySearches: [SearchName] = []
        for alias in aliases where !alias.isEmpty {
            let foldedAlias = folded(alias)
            if !foldedAlias.isEmpty, seenDisplay.insert(foldedAlias).inserted {
                displaySearches.append(SearchName(alias))
            }
        }
        self.displayAliasSearches = displaySearches

        var indexed = [titleSearch]
        var seen: Set<String> = [title]
        for candidate in aliases + pinyinAliases where !candidate.isEmpty {
            if seen.insert(candidate).inserted {
                indexed.append(displaySearches.first { $0.original == candidate } ?? SearchName(candidate))
            }
        }
        names = indexed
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

    func matchHighlight(for request: SearchRequest) -> MatchHighlight {
        guard !request.tokens.isEmpty else { return .empty }

        let titleFull = titleSearch.matchTokenWithRanges(request.foldedTerm)
        var titleMulti: (score: MatchScore, ranges: [NSRange])?
        if request.tokens.count > 1,
           let matched = Self.matchAllTokens(request.tokens, in: titleSearch) {
            titleMulti = matched
        }

        let chosenTitleRanges: [NSRange]?
        switch (titleFull, titleMulti) {
        case let (full?, multi?):
            chosenTitleRanges = full.score <= multi.score ? full.ranges : multi.ranges
        case let (full?, nil):
            chosenTitleRanges = full.ranges
        case let (nil, multi?):
            chosenTitleRanges = multi.ranges
        case (nil, nil):
            chosenTitleRanges = nil
        }

        if let chosenTitleRanges {
            return MatchHighlight(
                titleRanges: mergeNSRanges(chosenTitleRanges, maxLength: title.utf16.count),
                matchedAlias: nil,
                aliasRanges: []
            )
        }

        var partialTitleRanges: [NSRange] = []
        var unmatchedTokens: [String] = []
        if request.tokens.count > 1 {
            for token in request.tokens {
                if let match = titleSearch.matchTokenWithRanges(token) {
                    partialTitleRanges.append(contentsOf: match.ranges)
                } else {
                    unmatchedTokens.append(token)
                }
            }
        }
        let mergedTitleRanges = mergeNSRanges(partialTitleRanges, maxLength: title.utf16.count)

        var bestAlias: (priority: Int, score: MatchScore, name: String, ranges: [NSRange])?
        for aliasSearch in displayAliasSearches {
            let fullMatch = aliasSearch.matchTokenWithRanges(request.foldedTerm)
            let multiMatch = request.tokens.count > 1
                ? Self.matchAllTokens(request.tokens, in: aliasSearch)
                : nil

            let primaryCandidate: (score: MatchScore, ranges: [NSRange])?
            switch (fullMatch, multiMatch) {
            case let (full?, multi?):
                primaryCandidate = full.score <= multi.score ? full : multi
            case let (full?, nil):
                primaryCandidate = full
            case let (nil, multi?):
                primaryCandidate = multi
            case (nil, nil):
                primaryCandidate = nil
            }

            if let candidate = primaryCandidate {
                let shouldReplace = if let current = bestAlias {
                    current.priority > 0 || candidate.score < current.score
                } else {
                    true
                }
                if shouldReplace {
                    bestAlias = (0, candidate.score, aliasSearch.original, candidate.ranges)
                }
                continue
            }

            if !mergedTitleRanges.isEmpty && !unmatchedTokens.isEmpty,
               let partialAliasMatch = Self.matchAllTokens(unmatchedTokens, in: aliasSearch) {
                let shouldReplace = if let current = bestAlias {
                    current.priority == 1 && partialAliasMatch.score < current.score
                } else {
                    true
                }
                if shouldReplace {
                    bestAlias = (1, partialAliasMatch.score, aliasSearch.original, partialAliasMatch.ranges)
                }
            }
        }

        if let bestAlias {
            return MatchHighlight(
                titleRanges: mergedTitleRanges,
                matchedAlias: bestAlias.name,
                aliasRanges: mergeNSRanges(bestAlias.ranges, maxLength: bestAlias.name.utf16.count)
            )
        }

        return MatchHighlight(titleRanges: mergedTitleRanges, matchedAlias: nil, aliasRanges: [])
    }

    private static func matchAllTokens(
        _ tokens: [String],
        in name: SearchName
    ) -> (score: MatchScore, ranges: [NSRange])? {
        var maxTier = 0
        var sumDetail = 0
        var ranges: [NSRange] = []
        for token in tokens {
            guard let match = name.matchTokenWithRanges(token) else { return nil }
            maxTier = max(maxTier, match.score.tier)
            sumDetail += match.score.detail
            ranges.append(contentsOf: match.ranges)
        }
        return (MatchScore(tier: maxTier, detail: sumDetail), ranges)
    }
}

private struct SearchName: Sendable {
    private struct WordToken: Sendable {
        let text: String
        let chars: [Character]
        let ranges: [NSRange]
    }

    let original: String
    let text: String
    let textChars: [Character]
    let textCharRanges: [NSRange]
    let words: [String]
    let wordChars: [[Character]]
    let wordCharRanges: [[NSRange]]
    let compact: String
    let compactChars: [Character]
    let compactCharRanges: [NSRange]
    let wordStarts: [Bool]

    init(_ name: String) {
        original = name

        var builtText = ""
        var builtTextChars: [Character] = []
        var builtTextRanges: [NSRange] = []
        var utf16Offset = 0
        for character in name {
            let utf16Length = character.utf16.count
            let range = NSRange(location: utf16Offset, length: utf16Length)
            utf16Offset += utf16Length
            for foldedChar in folded(String(character)) {
                builtText.append(foldedChar)
                builtTextChars.append(foldedChar)
                builtTextRanges.append(range)
            }
        }
        text = builtText
        textChars = builtTextChars
        textCharRanges = builtTextRanges

        let split = Self.splitWords(name)
        words = split.map(\.text)
        wordChars = split.map(\.chars)
        wordCharRanges = split.map(\.ranges)
        compact = split.map(\.text).joined()

        let totalCompactChars = split.reduce(0) { $0 + $1.chars.count }
        var chars: [Character] = []
        var charRanges: [NSRange] = []
        var starts: [Bool] = []
        chars.reserveCapacity(totalCompactChars)
        charRanges.reserveCapacity(totalCompactChars)
        starts.reserveCapacity(totalCompactChars)

        for token in split {
            for index in token.chars.indices {
                chars.append(token.chars[index])
                charRanges.append(token.ranges[index])
                starts.append(index == 0)
            }
        }
        compactChars = chars
        compactCharRanges = charRanges
        wordStarts = starts
    }

    private static func splitWords(_ name: String) -> [WordToken] {
        var indexedChars: [(character: Character, range: NSRange)] = []
        indexedChars.reserveCapacity(name.count)
        var utf16Offset = 0
        for character in name {
            let utf16Length = character.utf16.count
            indexedChars.append((character, NSRange(location: utf16Offset, length: utf16Length)))
            utf16Offset += utf16Length
        }

        var result: [WordToken] = []
        var current: [(character: Character, range: NSRange)] = []

        func flush() {
            guard !current.isEmpty else { return }
            var wordText = ""
            var wordChars: [Character] = []
            var wordRanges: [NSRange] = []
            for item in current {
                for foldedChar in folded(String(item.character)) {
                    wordText.append(foldedChar)
                    wordChars.append(foldedChar)
                    wordRanges.append(item.range)
                }
            }
            if !wordText.isEmpty {
                result.append(WordToken(text: wordText, chars: wordChars, ranges: wordRanges))
            }
            current.removeAll(keepingCapacity: true)
        }

        for index in indexedChars.indices {
            let item = indexedChars[index]
            let character = item.character
            guard character.isLetter || character.isNumber else {
                flush()
                continue
            }
            if let prev = current.last?.character {
                let next = index + 1 < indexedChars.count ? indexedChars[index + 1].character : nil
                let cjkBoundary = isCJKCharacter(prev) != isCJKCharacter(character)
                let camelBoundary = (prev.isLowercase || prev.isNumber) && character.isUppercase
                let acronymBoundary = prev.isUppercase && character.isUppercase && (next?.isLowercase == true)
                if cjkBoundary || camelBoundary || acronymBoundary {
                    flush()
                }
            }
            current.append(item)
        }
        flush()
        return result
    }

    func matchToken(_ token: String) -> MatchScore? {
        matchTokenWithRanges(token)?.score
    }

    func matchTokenWithRanges(_ token: String) -> (score: MatchScore, ranges: [NSRange])? {
        let qChars = Array(token)
        guard !qChars.isEmpty else { return nil }

        if text == token { return (MatchScore(tier: 0, detail: 0), textCharRanges) }
        if qChars.count >= 2 && compact == token { return (MatchScore(tier: 0, detail: 1), compactCharRanges) }

        if text.hasPrefix(token) {
            return (MatchScore(tier: 1, detail: 0), Array(textCharRanges.prefix(qChars.count)))
        }
        if qChars.count >= 2 && compact.hasPrefix(token) {
            return (MatchScore(tier: 1, detail: 1), Array(compactCharRanges.prefix(qChars.count)))
        }
        if qChars.count >= 2, let ranges = matchWordChainRanges(qChars, fromStartOnly: true) {
            return (MatchScore(tier: 1, detail: 2), ranges)
        }
        if let wordIndex = words.firstIndex(where: { $0.hasPrefix(token) }) {
            return (MatchScore(tier: 1, detail: 3), Array(wordCharRanges[wordIndex].prefix(qChars.count)))
        }
        if qChars.count >= 2, let ranges = matchWordChainRanges(qChars, fromStartOnly: false) {
            return (MatchScore(tier: 1, detail: 4), ranges)
        }

        if let ranges = firstSubsequenceRange(of: qChars, in: textChars, ranges: textCharRanges) {
            return (MatchScore(tier: 2, detail: 0), ranges)
        }
        if text.contains(token) {
            return (MatchScore(tier: 2, detail: 0), [])
        }
        if qChars.count >= 2 {
            if let ranges = firstSubsequenceRange(of: qChars, in: compactChars, ranges: compactCharRanges) {
                return (MatchScore(tier: 2, detail: 1), ranges)
            }
            if compact.contains(token) {
                return (MatchScore(tier: 2, detail: 1), [])
            }
        }

        if let fuzzy = fuzzyMatch(for: qChars) {
            return (MatchScore(tier: 3, detail: fuzzy.penalty), fuzzy.ranges)
        }
        return nil
    }

    private func firstSubsequenceRange(
        of needle: [Character],
        in haystack: [Character],
        ranges: [NSRange]
    ) -> [NSRange]? {
        guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
        let limit = haystack.count - needle.count
        for start in 0...limit {
            var matched = true
            for offset in 0..<needle.count where haystack[start + offset] != needle[offset] {
                matched = false
                break
            }
            if matched {
                return Array(ranges[start..<(start + needle.count)])
            }
        }
        return nil
    }

    private func matchWordChainRanges(_ qChars: [Character], fromStartOnly: Bool) -> [NSRange]? {
        let m = qChars.count
        guard m >= 2, !wordChars.isEmpty else { return nil }

        let starts = fromStartOnly ? (0..<1) : wordChars.indices
        for start in starts {
            var paths: [[NSRange]?] = Array(repeating: nil, count: m + 1)
            paths[0] = []
            for wordIndex in start..<wordChars.count {
                let word = wordChars[wordIndex]
                let wordRanges = wordCharRanges[wordIndex]
                var nextPaths: [[NSRange]?] = Array(repeating: nil, count: m + 1)
                var any = false
                for pos in 0..<m {
                    guard let prefixRanges = paths[pos] else { continue }
                    var len = 0
                    while len < word.count && pos + len < m && word[len] == qChars[pos + len] {
                        len += 1
                        if nextPaths[pos + len] == nil {
                            nextPaths[pos + len] = prefixRanges + wordRanges[0..<len]
                        }
                        any = true
                    }
                }
                if let matched = nextPaths[m] {
                    return matched
                }
                if !any { break }
                paths = nextPaths
            }
        }
        return nil
    }

    private func fuzzyMatch(for qChars: [Character]) -> (penalty: Int, ranges: [NSRange])? {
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

        var backpointers = Array(repeating: Array(repeating: -1, count: m), count: qChars.count)
        for qIndex in 1..<qChars.count {
            let target = qChars[qIndex]
            var curr = Array(repeating: Int.max, count: m)
            for ci in qIndex..<m where compactChars[ci] == target {
                var best = Int.max
                var bestPrev = -1
                for prev in (qIndex - 1)..<ci where prevRow[prev] != Int.max {
                    let gap = ci - prev - 1
                    let step = gap == 0 ? 0 : (wordStarts[ci] ? 2 + min(gap, 6) : 10 + gap * 2)
                    let candidate = prevRow[prev] + step
                    if candidate < best {
                        best = candidate
                        bestPrev = prev
                    }
                }
                curr[ci] = best
                backpointers[qIndex][ci] = bestPrev
            }
            prevRow = curr
        }

        var bestPenalty = Int.max
        var bestEnd = -1
        for ci in 0..<m where prevRow[ci] < bestPenalty {
            bestPenalty = prevRow[ci]
            bestEnd = ci
        }
        guard bestEnd >= 0, bestPenalty != Int.max else { return nil }

        var indices = Array(repeating: 0, count: qChars.count)
        var cursor = bestEnd
        for qIndex in stride(from: qChars.count - 1, through: 0, by: -1) {
            guard cursor >= 0 else { return (bestPenalty, []) }
            indices[qIndex] = cursor
            if qIndex > 0 {
                cursor = backpointers[qIndex][cursor]
            }
        }
        return (bestPenalty, indices.map { compactCharRanges[$0] })
    }
}

private func mergeNSRanges(_ ranges: [NSRange], maxLength: Int) -> [NSRange] {
    let clamped = ranges.compactMap { range -> NSRange? in
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        let start = max(0, min(range.location, maxLength))
        let end = max(start, min(range.location + range.length, maxLength))
        guard end > start else { return nil }
        return NSRange(location: start, length: end - start)
    }.sorted { lhs, rhs in
        lhs.location != rhs.location ? lhs.location < rhs.location : lhs.length < rhs.length
    }

    var merged: [NSRange] = []
    for range in clamped {
        if let last = merged.last, range.location <= last.location + last.length {
            let newEnd = max(last.location + last.length, range.location + range.length)
            merged[merged.count - 1] = NSRange(location: last.location, length: newEnd - last.location)
        } else {
            merged.append(range)
        }
    }
    return merged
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

    var isEmpty: Bool { stats.isEmpty && choices.isEmpty }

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

    mutating func migrateBundleKeys(using apps: [AppEntry]) -> Bool {
        guard !isEmpty else { return false }
        let keys = Set(stats.keys).union(choices.values.map(\.itemID))
        var replacements: [String: String] = [:]
        for app in apps {
            let key = app.bundleKey
            guard key != app.id, keys.contains(key) else { continue }
            // A legacy key was assigned by enumeration order. If ambiguous, keep
            // its data separate even if one copy disappears on the next scan.
            if replacements[key] != nil || keys.contains(app.id) {
                replacements[key] = key + ":unresolved"
            } else {
                replacements[key] = app.id
            }
        }
        guard !replacements.isEmpty else { return false }
        for (old, new) in replacements {
            if let previous = stats.removeValue(forKey: old) { stats[new] = previous }
        }
        choices = choices.mapValues { choice in
            guard let new = replacements[choice.itemID] else { return choice }
            return Choice(itemID: new, date: choice.date)
        }
        return true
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
    let index: Int
    let preferred: Bool
    let match: MatchScore
    let scoreBucket: Int
    let last: Date
}

private func usageBucket(_ score: Double) -> Int {
    Int(exactly: (score * 100).rounded()) ?? Int.max
}

func ranked(_ entries: [AppEntry], for request: SearchRequest, history: UsageHistory,
            rememberKeywords: Bool, now: Date = .now, limit: Int? = nil) -> [AppEntry] {
    guard !request.tokens.isEmpty, (limit ?? Int.max) > 0 else { return [] }
    let preferred = rememberKeywords ? history.preference(for: request, now: now) : nil

    func comesFirst(_ first: RankedEntry, _ second: RankedEntry) -> Bool {
        if first.preferred != second.preferred { return first.preferred }
        if first.match.tier != second.match.tier { return first.match.tier < second.match.tier }
        if first.scoreBucket != second.scoreBucket { return first.scoreBucket > second.scoreBucket }
        if first.match.detail != second.match.detail { return first.match.detail < second.match.detail }
        if first.last != second.last { return first.last > second.last }
        let lhs = entries[first.index], rhs = entries[second.index]
        let firstUsed = lhs.lastUsed ?? .distantPast
        let secondUsed = rhs.lastUsed ?? .distantPast
        if firstUsed != secondUsed { return firstUsed > secondUsed }
        let order = lhs.title.localizedStandardCompare(rhs.title)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.id < rhs.id
    }

    var matches: [RankedEntry] = []
    for (index, entry) in entries.enumerated() {
        if Task.isCancelled { return [] }
        guard let match = entry.matchScore(for: request) else { continue }
        let usage = history.usage(of: entry.id, now: now)
        let candidate = RankedEntry(index: index, preferred: entry.id == preferred, match: match,
                                    scoreBucket: usageBucket(usage.score), last: usage.last)
        guard let limit else {
            matches.append(candidate)
            continue
        }
        // Keep only the best visible rows, preserving input order for equal scores.
        if matches.count == limit, let last = matches.last {
            guard comesFirst(candidate, last) else { continue }
            matches.removeLast()
        }
        var lower = 0, upper = matches.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if comesFirst(candidate, matches[mid]) { upper = mid } else { lower = mid + 1 }
        }
        matches.insert(candidate, at: lower)
    }
    if limit == nil { matches.sort(by: comesFirst) }
    return matches.map { entries[$0.index] }
}

let defaultRecommendationBundleIDs: [String] = [
    "com.apple.finder",
    "com.apple.Safari",
    "com.apple.systempreferences",
    "com.apple.Terminal",
    "com.apple.Notes",
    "com.apple.mail",
    "com.apple.iCal",
    "com.apple.MobileSMS",
    "com.apple.ActivityMonitor",
    "com.apple.calculator",
    "com.apple.Preview",
    "com.apple.AppStore",
]

struct EmptyQueryRecommendations: Sendable {
    let frequent: [AppEntry]
    let defaults: [AppEntry]

    var isEmpty: Bool { frequent.isEmpty && defaults.isEmpty }
}

private struct FrequentCandidate {
    let entry: AppEntry
    let scoreBucket: Int
    let last: Date
}

private struct DefaultCandidate {
    let entry: AppEntry
    let tier: Int
    let lastUsed: Date
    let defaultRank: Int
}

private func bundleIdentifier(for entry: AppEntry) -> String? {
    let raw = entry.id.hasPrefix("app:") ? String(entry.id.dropFirst(4)) : entry.id
    let bundleID = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    return bundleID.isEmpty ? nil : bundleID.lowercased()
}

func recommendedApps(
    from entries: [AppEntry],
    history: UsageHistory,
    frequentLimit: Int = 9,
    totalLimit: Int = 7,
    now: Date = .now
) -> EmptyQueryRecommendations {
    guard !entries.isEmpty, frequentLimit > 0 || totalLimit > 0 else {
        return EmptyQueryRecommendations(frequent: [], defaults: [])
    }

    let frequentCap = max(0, frequentLimit)
    let frequent: [AppEntry]
    if frequentCap > 0 {
        let candidates = entries.compactMap { entry -> FrequentCandidate? in
            let usage = history.usage(of: entry.id, now: now)
            guard usage.score > 0 else { return nil }
            let scoreBucket = usageBucket(usage.score)
            return FrequentCandidate(entry: entry, scoreBucket: scoreBucket, last: usage.last)
        }
        frequent = Array(candidates.sorted { first, second in
            if first.scoreBucket != second.scoreBucket { return first.scoreBucket > second.scoreBucket }
            if first.last != second.last { return first.last > second.last }
            let firstUsed = first.entry.lastUsed ?? .distantPast
            let secondUsed = second.entry.lastUsed ?? .distantPast
            if firstUsed != secondUsed { return firstUsed > secondUsed }
            let order = first.entry.title.localizedStandardCompare(second.entry.title)
            if order != .orderedSame { return order == .orderedAscending }
            return first.entry.id < second.entry.id
        }.prefix(frequentCap).map(\.entry))
    } else {
        frequent = []
    }

    let remainingSlots = max(0, totalLimit - frequent.count)
    guard remainingSlots > 0 else {
        return EmptyQueryRecommendations(frequent: frequent, defaults: [])
    }

    let frequentIDs = Set(frequent.map(\.id))
    let defaultRanks = Dictionary(
        uniqueKeysWithValues: defaultRecommendationBundleIDs.enumerated().map { ($1.lowercased(), $0) }
    )
    let defaultCandidates = entries.compactMap { entry -> DefaultCandidate? in
        guard !frequentIDs.contains(entry.id) else { return nil }
        let rank = bundleIdentifier(for: entry).flatMap { defaultRanks[$0] }
        let tier = entry.lastUsed != nil ? 0 : (rank != nil ? 1 : 2)
        return DefaultCandidate(
            entry: entry,
            tier: tier,
            lastUsed: entry.lastUsed ?? .distantPast,
            defaultRank: rank ?? Int.max
        )
    }

    let defaults = Array(defaultCandidates.sorted { first, second in
        if first.tier != second.tier { return first.tier < second.tier }
        if first.lastUsed != second.lastUsed { return first.lastUsed > second.lastUsed }
        if first.defaultRank != second.defaultRank { return first.defaultRank < second.defaultRank }
        let order = first.entry.title.localizedStandardCompare(second.entry.title)
        if order != .orderedSame { return order == .orderedAscending }
        return first.entry.id < second.entry.id
    }.prefix(remainingSlots).map(\.entry))

    return EmptyQueryRecommendations(frequent: frequent, defaults: defaults)
}
