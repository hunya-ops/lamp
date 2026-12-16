import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    guard condition() else {
        throw TestFailure(description: "Line \(line): \(message)")
    }
}

private func entry(_ id: String, _ title: String, aliases: [String] = [], lastUsed: Date? = nil) -> AppEntry {
    AppEntry(id: "app:\(id)", title: title, url: URL(fileURLWithPath: "/Applications/\(title).app"), aliases: aliases, lastUsed: lastUsed)
}

private func fullRange(_ text: String) -> NSRange {
    NSRange(location: 0, length: text.utf16.count)
}

@main
enum RankingTests {
    static func main() {
        do {
            try testTierOrderingAndPrefixAntiHijack()
            try testMultiWordQueries()
            try testCamelCaseAndAcronyms()
            try testWordChainsAndPinyin()
            try testFuzzyBoundaryScoring()
            try testFrecencyAndLegacyMigration()
            try testStrictWeakOrderingStability()
            try testLimitedRanking()
            try testIMEMarkedTextNormalizationAndSearch()
            try testMatchHighlightAndHistoryEmpty()
            try testEmptyQueryRecommendations()
            print("All RankingTests passed.")
        } catch {
            fputs("RankingTests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func testLimitedRanking() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let apps = (0..<500).reversed().map { i in
            entry("test.\(i)", "Utility \(i % 125)", aliases: ["Tool \(i)"])
        }
        var history = UsageHistory()
        for i in stride(from: 0, to: apps.count, by: 17) {
            history.record(apps[i].id, for: SearchRequest("ut"), now: now)
        }
        for term in ["ut", "utility 2", "tool", "uti", "nothing"] {
            let request = SearchRequest(term)
            let all = ranked(apps, for: request, history: history, rememberKeywords: true, now: now)
            for limit in [0, 1, 30, 600] {
                let top = ranked(apps, for: request, history: history, rememberKeywords: true, now: now, limit: limit)
                try expect(top.map(\.id) == all.prefix(limit).map(\.id), "Wrong top \(limit) for \(term)")
            }
        }
    }

    private static func testTierOrderingAndPrefixAntiHijack() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let safari = entry("com.apple.Safari", "Safari")
        let messages = entry("com.apple.MobileSMS", "Messages")
        let alacritty = entry("org.alacritty", "Alacritty")
        let terminal = entry("com.apple.Terminal", "Terminal")
        let safariWeb = entry("com.example.SafariHelper", "Safari Web Helper")
        let mySafari = entry("com.example.MySafari", "MySafari")

        var history = UsageHistory()
        for offset in 0..<15 {
            let t = now.addingTimeInterval(Double(-offset * 3600))
            history.record(messages.id, for: SearchRequest("messages"), now: t)
            history.record(terminal.id, for: SearchRequest("terminal"), now: t)
        }

        let sResults = ranked([messages, safari, mySafari], for: SearchRequest("s"), history: history, rememberKeywords: true, now: now)
        try expect(sResults.map(\.id) == [safari.id, mySafari.id, messages.id],
                   "Prefix 's' should rank Safari and MySafari ahead of frequent substring Messages; got \(sResults.map(\.title))")

        let alResults = ranked([terminal, alacritty], for: SearchRequest("al"), history: history, rememberKeywords: true, now: now)
        try expect(alResults.map(\.id) == [alacritty.id, terminal.id],
                   "Prefix 'al' should rank Alacritty ahead of frequent substring Terminal; got \(alResults.map(\.title))")

        let exactVsPrefix = ranked([safariWeb, safari, mySafari], for: SearchRequest("safari"), history: UsageHistory(), rememberKeywords: true, now: now)
        try expect(exactVsPrefix.map(\.id) == [safari.id, safariWeb.id, mySafari.id],
                   "Expected exact > prefix > substring; got \(exactVsPrefix.map(\.title))")
    }

    private static func testMultiWordQueries() throws {
        let vscode = entry("com.microsoft.VSCode", "Visual Studio Code", aliases: ["VSCode"])
        let sysSettings = entry("com.apple.systempreferences", "System Settings", aliases: ["系统设置", "xi tong she zhi"])
        let qqMusic = entry("com.tencent.QQMusicMac", "QQ音乐", aliases: ["QQMusic", "qq yin le"])

        let catalog = [vscode, sysSettings, qqMusic]
        let empty = UsageHistory()

        try expect(ranked(catalog, for: SearchRequest("vs code"), history: empty, rememberKeywords: true).first?.id == vscode.id,
                   "'vs code' should match Visual Studio Code")
        try expect(ranked(catalog, for: SearchRequest("  sys   set "), history: empty, rememberKeywords: true).first?.id == sysSettings.id,
                   "'sys set' should match System Settings")
        try expect(ranked(catalog, for: SearchRequest("visual code"), history: empty, rememberKeywords: true).first?.id == vscode.id,
                   "'visual code' should match Visual Studio Code")
        try expect(ranked(catalog, for: SearchRequest("qq 音乐"), history: empty, rememberKeywords: true).first?.id == qqMusic.id,
                   "'qq 音乐' should match QQ音乐")
        try expect(SearchRequest("  vs   code  ").historyKey == "app:vs code",
                   "SearchRequest should normalize multi-space historyKey")
    }

    private static func testCamelCaseAndAcronyms() throws {
        let vscode = entry("vscode", "VSCode")
        let pdfExpert = entry("pdf", "PDFExpert")
        let mysql = entry("mysql", "MySQLWorkbench")
        let onePass = entry("1pass", "1Password")
        let empty = UsageHistory()

        try expect(ranked([vscode], for: SearchRequest("code"), history: empty, rememberKeywords: true).count == 1,
                   "'code' should word-prefix match VSCode")
        try expect(vscode.matchScore(for: SearchRequest("code"))?.tier == 1,
                   "'code' should match VSCode at Tier 1")
        try expect(pdfExpert.matchScore(for: SearchRequest("expert"))?.tier == 1,
                   "'expert' should match PDFExpert at Tier 1")
        try expect(mysql.matchScore(for: SearchRequest("sql"))?.tier == 1,
                   "'sql' should match MySQLWorkbench at Tier 1")
        try expect(mysql.matchScore(for: SearchRequest("workbench"))?.tier == 1,
                   "'workbench' should match MySQLWorkbench at Tier 1")
        try expect(onePass.matchScore(for: SearchRequest("password"))?.tier == 1,
                   "'password' should match 1Password at Tier 1")
    }

    private static func testWordChainsAndPinyin() throws {
        let wechat = entry("wechat", "微信", aliases: ["WeChat", "wei xin"])
        let vscode = entry("vscode", "Visual Studio Code", aliases: ["VSCode"])
        let qqMusic = entry("qqmusic", "QQ音乐", aliases: ["qq yin le"])
        let netease = entry("netease", "网易云音乐", aliases: ["wang yi yun yin le"])
        let empty = UsageHistory()

        for (app, query) in [
            (wechat, "wx"),
            (wechat, "weixin"),
            (vscode, "vscode"),
            (qqMusic, "qqyl"),
            (qqMusic, "yl"),
            (qqMusic, "yinle"),
            (netease, "wyyun"),
            (netease, "yl"),
        ] {
            let results = ranked([app], for: SearchRequest(query), history: empty, rememberKeywords: true)
            try expect(results.first?.id == app.id, "Query '\(query)' should match \(app.title)")
            let score = app.matchScore(for: SearchRequest(query))
            try expect(score != nil && score!.tier <= 1, "Query '\(query)' should match \(app.title) at tier <= 1")
        }
    }

    private static func testFuzzyBoundaryScoring() throws {
        let audioSetup = entry("audio", "Audio MIDI Setup")
        let alarmUtility = entry("alarm", "AlarmSystemUtility")
        let results = ranked([alarmUtility, audioSetup], for: SearchRequest("amst"), history: UsageHistory(), rememberKeywords: true)
        try expect(results.map(\.id) == [audioSetup.id, alarmUtility.id],
                   "Boundary-aligned fuzzy match 'amst' should prefer Audio MIDI Setup; got \(results.map(\.title))")

        let vscode = entry("vscode", "Visual Studio Code")
        let vectorDecode = entry("vector", "VectorDecode")
        let vcodeResults = ranked([vectorDecode, vscode], for: SearchRequest("vcode"), history: UsageHistory(), rememberKeywords: true)
        try expect(vcodeResults.map(\.id) == [vscode.id, vectorDecode.id],
                   "Boundary-aligned fuzzy match 'vcode' should prefer Visual Studio Code; got \(vcodeResults.map(\.title))")
    }

    private static func testFrecencyAndLegacyMigration() throws {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let oldApp = entry("old", "AlphaOne")
        let recentApp = entry("recent", "AlphaTwo")

        var history = UsageHistory()
        for day in 18...21 {
            history.record(oldApp.id, for: SearchRequest("old"), now: base.addingTimeInterval(Double(-day * 86_400)))
        }
        history.record(recentApp.id, for: SearchRequest("recent"), now: base.addingTimeInterval(-3600))
        history.record(recentApp.id, for: SearchRequest("recent"), now: base.addingTimeInterval(-1800))

        let frecencyOrder = ranked([oldApp, recentApp], for: SearchRequest("alpha"), history: history, rememberKeywords: true, now: base)
        try expect(frecencyOrder.map(\.id) == [recentApp.id, oldApp.id],
                   "Recent frequent launches should outrank older launches after half-life decay")

        history.record(oldApp.id, for: SearchRequest("al"), rememberKeywords: true, now: base)
        let remembered = ranked([oldApp, recentApp], for: SearchRequest("al"), history: history, rememberKeywords: true, now: base)
        let forgotten = ranked([oldApp, recentApp], for: SearchRequest("al"), history: history, rememberKeywords: false, now: base)
        try expect(remembered.first?.id == oldApp.id, "rememberKeywords=true should boost chosen item")
        try expect(forgotten.first?.id == recentApp.id, "rememberKeywords=false should ignore keyword choice")

        let legacyPayload: [String: Any] = [
            "selections": [
                oldApp.id: [base.timeIntervalSinceReferenceDate - 3600, base.timeIntervalSinceReferenceDate - 7200],
            ],
            "choices": [
                "app:al": [
                    "itemID": oldApp.id,
                    "date": base.timeIntervalSinceReferenceDate - 3600,
                ],
            ],
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyPayload)
        let decoded = try JSONDecoder().decode(UsageHistory.self, from: legacyData)
        try expect(decoded.usage(of: oldApp.id, now: base).score > 1.5, "Legacy selections should migrate to decayed score")
        try expect(decoded.preference(for: SearchRequest("al"), now: base) == oldApp.id, "Legacy choices should migrate")

        var mutable = decoded
        mutable.clear()
        try expect(mutable.usage(of: oldApp.id, now: base).score == 0, "clear() should reset usage score")
        try expect(mutable.preference(for: SearchRequest("al"), now: base) == nil, "clear() should reset choices")
    }

    private static func testStrictWeakOrderingStability() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let items = [
            entry("1", "Notes", lastUsed: now.addingTimeInterval(-100)),
            entry("2", "Notebook", lastUsed: now.addingTimeInterval(-100)),
            entry("3", "Notion", aliases: ["NotesApp"]),
            entry("4", "Keynote"),
            entry("5", "OneNote"),
            entry("6", "MacNotes", lastUsed: now.addingTimeInterval(-50)),
        ]
        var history = UsageHistory()
        history.record(items[2].id, for: SearchRequest("not"), now: now.addingTimeInterval(-600))
        history.record(items[0].id, for: SearchRequest("notes"), now: now.addingTimeInterval(-3600))

        let req = SearchRequest("no")
        let forward = ranked(items, for: req, history: history, rememberKeywords: true, now: now).map(\.id)
        let reversed = ranked(items.reversed(), for: req, history: history, rememberKeywords: true, now: now).map(\.id)
        try expect(forward == reversed, "Ranking must satisfy strict weak ordering independent of input order")
        try expect(forward.count == 6, "Expected all 6 entries to match 'no'")
    }

    private static func testIMEMarkedTextNormalizationAndSearch() throws {
        let chrome = entry("com.google.Chrome", "Google Chrome")
        let safari = entry("com.apple.Safari", "Safari")
        let wechat = entry("com.tencent.xinWeChat", "微信", aliases: ["WeChat", "wei xin"])
        let transfer = entry("com.example.Transfer", "传输", aliases: ["chuan shu"])
        let vscode = entry("com.microsoft.VSCode", "Visual Studio Code", aliases: ["VSCode"])
        let empty = UsageHistory()

        let markedCH = SearchRequest("ch", markedRange: fullRange("ch"))
        try expect(markedCH == SearchRequest("ch"), "Marked 'ch' should match committed SearchRequest('ch')")
        try expect(markedCH.historyKey == "app:ch", "Marked 'ch' should keep historyKey 'app:ch'")
        let chResults = ranked([safari, chrome, wechat], for: markedCH, history: empty, rememberKeywords: true)
        try expect(chResults.map(\.id) == [chrome.id, wechat.id],
                   "Marked 'ch' should match Google Chrome and WeChat; got \(chResults.map(\.title))")

        let markedChrome = SearchRequest("ch\u{2006}ro\u{2006}me", markedRange: fullRange("ch\u{2006}ro\u{2006}me"))
        try expect(markedChrome.tokens == ["chrome"], "Expected U+2006 separators in marked Latin text to collapse")
        try expect(chrome.matchScore(for: markedChrome)?.tier == 1, "'ch\\u{2006}ro\\u{2006}me' should match Google Chrome at Tier 1")

        let markedSafari = SearchRequest("sa\u{2006}fa\u{2006}ri", markedRange: fullRange("sa\u{2006}fa\u{2006}ri"))
        try expect(markedSafari.tokens == ["safari"], "Expected 'sa\\u{2006}fa\\u{2006}ri' to normalize to 'safari'")
        try expect(safari.matchScore(for: markedSafari)?.tier == 0, "'sa\\u{2006}fa\\u{2006}ri' should exact-match Safari at Tier 0")

        let markedWeixin = SearchRequest("wei\u{2006}xin", markedRange: fullRange("wei\u{2006}xin"))
        try expect(markedWeixin.tokens == ["weixin"], "Expected 'wei\\u{2006}xin' to normalize to 'weixin'")
        try expect(wechat.matchScore(for: markedWeixin)?.tier == 0, "'wei\\u{2006}xin' should match 微信 at Tier 0")

        try expect(SearchRequest("ch ro me", markedRange: fullRange("ch ro me")).tokens == ["chrome"],
                   "Marked spaces between Latin syllables should collapse")
        try expect(SearchRequest("ch'ro'me", markedRange: fullRange("ch'ro'me")).tokens == ["chrome"],
                   "Marked apostrophes between Latin syllables should collapse")
        try expect(SearchRequest("ch\u{2019}ro\u{2019}me", markedRange: fullRange("ch\u{2019}ro\u{2019}me")).tokens == ["chrome"],
                   "Marked curly apostrophes between Latin syllables should collapse")
        try expect(SearchRequest("ch'", markedRange: fullRange("ch'")).tokens == ["ch"],
                   "Trailing apostrophe in marked text should be stripped")
        try expect(SearchRequest("'", markedRange: fullRange("'")).tokens.isEmpty,
                   "Standalone apostrophe in marked text should produce empty tokens")

        let committedZh = SearchRequest("传", markedRange: NSRange(location: NSNotFound, length: 0))
        let zhResults = ranked([chrome, transfer, wechat], for: committedZh, history: empty, rememberKeywords: true)
        try expect(zhResults.map(\.id) == [transfer.id],
                   "Committed Chinese '传' should switch results to 传输 and exclude Google Chrome; got \(zhResults.map(\.title))")
        let committedWechat = SearchRequest("微信", markedRange: NSRange(location: NSNotFound, length: 0))
        try expect(wechat.matchScore(for: committedWechat)?.tier == 0, "Committed '微信' should match 微信 at Tier 0")

        let partialMarked = SearchRequest("vs co\u{2006}de", markedRange: NSRange(location: 3, length: 5))
        try expect(partialMarked.tokens == ["vs", "code"],
                   "Committed spaces outside markedRange should be preserved; got \(partialMarked.tokens)")
        try expect(ranked([chrome, vscode], for: partialMarked, history: empty, rememberKeywords: true).first?.id == vscode.id,
                   "Partial marked 'vs co\\u{2006}de' should match Visual Studio Code")
        try expect(SearchRequest("ch ro", markedRange: nil).tokens == ["ch", "ro"],
                   "Nil markedRange should preserve space-separated tokens")

        let mixedMarked = SearchRequest("微\u{2006}xin", markedRange: fullRange("微\u{2006}xin"))
        try expect(mixedMarked.tokens == ["微", "xin"],
                   "Mixed CJK and Latin in marked range should keep a word boundary space; got \(mixedMarked.tokens)")
        try expect(wechat.matchScore(for: mixedMarked)?.tier == 1,
                   "Mixed marked '微\\u{2006}xin' should match 微信 at Tier 1")
        try expect(SearchRequest("微\u{2006}信", markedRange: fullRange("微\u{2006}信")).tokens == ["微信"],
                   "IME narrow separator between CJK characters should collapse")
        try expect(SearchRequest("微 信", markedRange: fullRange("微 信")).tokens == ["微", "信"],
                   "Explicit space between CJK characters in marked range should be preserved")

        let fullwidthCH = SearchRequest("ｃｈ", markedRange: fullRange("ｃｈ"))
        try expect(fullwidthCH.tokens == ["ch"], "Fullwidth 'ｃｈ' should fold to 'ch'")
        try expect(chrome.matchScore(for: fullwidthCH)?.tier == 1, "Fullwidth 'ｃｈ' should match Google Chrome at Tier 1")
        let fullwidthChro = SearchRequest("ｃｈ\u{2006}ｒｏ", markedRange: fullRange("ｃｈ\u{2006}ｒｏ"))
        try expect(fullwidthChro.tokens == ["chro"], "Fullwidth 'ｃｈ\\u{2006}ｒｏ' should normalize and fold to 'chro'")
        try expect(chrome.matchScore(for: fullwidthChro)?.tier == 1, "Fullwidth 'ｃｈ\\u{2006}ｒｏ' should match Google Chrome at Tier 1")

        try expect(searchQueryText(from: "🚗ch\u{2006}ro", markedRange: NSRange(location: 2, length: 5)) == "🚗chro",
                   "UTF-16 surrogate pair before markedRange should normalize safely")
        try expect(searchQueryText(from: "chrome", markedRange: NSRange(location: 100, length: 5)) == "chrome",
                   "Out-of-bounds markedRange location should safely return original text")
        try expect(searchQueryText(from: "chrome", markedRange: NSRange(location: 0, length: 100)) == "chrome",
                   "Out-of-bounds markedRange length should safely return original text")
        try expect(searchQueryText(from: "🚗", markedRange: NSRange(location: 0, length: 1)) == "🚗",
                   "Surrogate-splitting markedRange should safely return original text")
    }

    private static func highlightedSubstrings(in text: String, ranges: [NSRange]) -> [String] {
        let nsText = text as NSString
        return ranges.map { nsText.substring(with: $0) }
    }

    private static func testMatchHighlightAndHistoryEmpty() throws {
        var history = UsageHistory()
        try expect(history.isEmpty, "Fresh history should be empty")
        history.record("app:safari", for: SearchRequest("sa"))
        try expect(!history.isEmpty, "History should not be empty after recording")
        history.clear()
        try expect(history.isEmpty, "History should be empty after clear")

        let vscode = entry("vscode", "Visual Studio Code", aliases: ["VSCode"])
        try expect(vscode.matchHighlight(for: SearchRequest("")) == .empty, "Empty query should produce empty highlight")

        let visHighlight = vscode.matchHighlight(for: SearchRequest("vis"))
        try expect(highlightedSubstrings(in: vscode.title, ranges: visHighlight.titleRanges) == ["Vis"],
                   "Prefix highlight mismatch: \(visHighlight.titleRanges)")
        try expect(visHighlight.matchedAlias == nil && visHighlight.aliasRanges.isEmpty,
                   "Title match should not show alias hint")

        let vscHighlight = vscode.matchHighlight(for: SearchRequest("vsc"))
        try expect(highlightedSubstrings(in: vscode.title, ranges: vscHighlight.titleRanges) == ["V", "S", "C"],
                   "Word-chain highlight mismatch for 'vsc'")

        let vscodeHighlight = vscode.matchHighlight(for: SearchRequest("vscode"))
        try expect(highlightedSubstrings(in: vscode.title, ranges: vscodeHighlight.titleRanges) == ["V", "S", "Code"],
                   "Word-chain highlight mismatch for 'vscode'")

        let vsCodeHighlight = vscode.matchHighlight(for: SearchRequest("vs code"))
        try expect(highlightedSubstrings(in: vscode.title, ranges: vsCodeHighlight.titleRanges) == ["V", "S", "Code"],
                   "Multi-token highlight mismatch for 'vs code'")

        let fuzzyHighlight = vscode.matchHighlight(for: SearchRequest("vcode"))
        try expect(highlightedSubstrings(in: vscode.title, ranges: fuzzyHighlight.titleRanges) == ["V", "Code"],
                   "Fuzzy highlight mismatch for 'vcode'")

        let audioSetup = entry("audio", "Audio MIDI Setup")
        let amstHighlight = audioSetup.matchHighlight(for: SearchRequest("amst"))
        try expect(highlightedSubstrings(in: audioSetup.title, ranges: amstHighlight.titleRanges) == ["A", "M", "S", "t"],
                   "Fuzzy highlight mismatch for 'amst'")

        let wechat = AppEntry(
            id: "app:wechat",
            title: "微信",
            url: URL(fileURLWithPath: "/Applications/微信.app"),
            aliases: ["WeChat"],
            pinyinAliases: ["wei xin"]
        )
        let wechatAliasHighlight = wechat.matchHighlight(for: SearchRequest("wechat"))
        try expect(wechatAliasHighlight.titleRanges.isEmpty, "Alias-only match should have empty titleRanges")
        try expect(wechatAliasHighlight.matchedAlias == "WeChat", "Expected matchedAlias 'WeChat'")
        try expect(highlightedSubstrings(in: "WeChat", ranges: wechatAliasHighlight.aliasRanges) == ["WeChat"],
                   "Expected full alias highlight")

        let chatAliasHighlight = wechat.matchHighlight(for: SearchRequest("chat"))
        try expect(chatAliasHighlight.matchedAlias == "WeChat", "Word match on alias should show 'WeChat'")
        try expect(highlightedSubstrings(in: "WeChat", ranges: chatAliasHighlight.aliasRanges) == ["Chat"],
                   "Expected word highlight 'Chat' inside 'WeChat'")

        let pinyinOnly = wechat.matchHighlight(for: SearchRequest("weixin"))
        try expect(pinyinOnly == .empty, "Synthetic pinyin alias should never be surfaced as matchedAlias")

        let mixedHighlight = wechat.matchHighlight(for: SearchRequest("微 chat"))
        try expect(highlightedSubstrings(in: wechat.title, ranges: mixedHighlight.titleRanges) == ["微"],
                   "Mixed query should highlight matched title part")
        try expect(mixedHighlight.matchedAlias == "WeChat", "Mixed query should surface matched display alias")
        try expect(highlightedSubstrings(in: "WeChat", ranges: mixedHighlight.aliasRanges) == ["Chat"],
                   "Mixed query should highlight matched alias part")

        let cafe = entry("cafe", "🚀 Café App")
        let cafeHighlight = cafe.matchHighlight(for: SearchRequest("ｃａｆｅ"))
        try expect(highlightedSubstrings(in: cafe.title, ranges: cafeHighlight.titleRanges) == ["Café"],
                   "Emoji + diacritic + fullwidth UTF-16 range mismatch")

        let decomposedCafe = entry("dcafe", "🚀 Cafe\u{0301} App")
        let decomposedHighlight = decomposedCafe.matchHighlight(for: SearchRequest("cafe"))
        try expect(highlightedSubstrings(in: decomposedCafe.title, ranges: decomposedHighlight.titleRanges) == ["Cafe\u{0301}"],
                   "Decomposed combining mark UTF-16 range should include combining accent")
    }

    private static func testEmptyQueryRecommendations() throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let finder = entry("com.apple.Finder", "Finder")
        let safariDup = AppEntry(
            id: "app:COM.APPLE.SAFARI:/Volumes/External/Safari.app",
            title: "Safari Copy",
            url: URL(fileURLWithPath: "/Volumes/External/Safari.app"),
            aliases: []
        )
        let notes = entry("com.apple.Notes", "Notes")
        let terminal = entry("com.apple.Terminal", "Terminal", lastUsed: now.addingTimeInterval(-120))
        let mail = entry("com.apple.mail", "Mail")
        let preview = entry("com.apple.Preview", "Preview", lastUsed: now.addingTimeInterval(-60))
        let slack = entry("com.tinyspeck.slackmacgap", "Slack", lastUsed: now.addingTimeInterval(-30))
        let alpha = entry("com.example.Alpha", "Alpha")
        let zebra = entry("com.example.Zebra", "Zebra")
        let beta = entry("com.example.Beta", "Beta")
        let gamma = entry("com.example.Gamma", "Gamma")
        let delta = entry("com.example.Delta", "Delta")

        // 1. Empty history with Spotlight lastUsed metadata sorts defaults by lastUsed descending.
        let metadataOnly = [
            entry("a", "A", lastUsed: now.addingTimeInterval(-300)),
            entry("b", "B", lastUsed: now.addingTimeInterval(-100)),
            entry("c", "C", lastUsed: now.addingTimeInterval(-200)),
            entry("d", "D", lastUsed: now.addingTimeInterval(-50)),
            entry("e", "E", lastUsed: now.addingTimeInterval(-400)),
            entry("f", "F", lastUsed: now.addingTimeInterval(-250)),
            entry("g", "G", lastUsed: now.addingTimeInterval(-150)),
            entry("h", "H", lastUsed: now.addingTimeInterval(-500)),
        ]
        let emptyHistory = UsageHistory()
        try expect(ranked(metadataOnly, for: SearchRequest(""), history: emptyHistory, rememberKeywords: true, now: now).isEmpty,
                   "ranked() should remain empty for empty search requests")
        let metaRecs = recommendedApps(from: metadataOnly, history: emptyHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(metaRecs.frequent.isEmpty, "Empty history should produce no frequent apps")
        try expect(metaRecs.defaults.map(\.title) == ["D", "B", "G", "C", "F", "A", "E"],
                   "Expected lastUsed descending defaults up to totalLimit; got \(metaRecs.defaults.map(\.title))")

        // 2. Partial lastUsed + built-in bundle ID backfill (case-insensitive & path-suffixed) + alphabetical fallback.
        let partialCatalog = [zebra, alpha, safariDup, notes, finder, terminal, mail, preview, slack]
        let partialRecs = recommendedApps(from: partialCatalog, history: emptyHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(partialRecs.frequent.isEmpty, "Expected no frequent apps without usage history")
        try expect(
            partialRecs.defaults.map(\.id) == [
                slack.id,
                preview.id,
                terminal.id,
                finder.id,
                safariDup.id,
                notes.id,
                mail.id,
            ],
            "Expected lastUsed first, then built-in bundle ID order; got \(partialRecs.defaults.map(\.id))"
        )

        let fallbackCatalog = [zebra, safariDup, alpha, beta]
        let fallbackRecs = recommendedApps(from: fallbackCatalog, history: emptyHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(fallbackRecs.defaults.map(\.id) == [safariDup.id, alpha.id, beta.id, zebra.id],
                   "Expected built-in apps followed by alphabetical fallback; got \(fallbackRecs.defaults.map(\.id))")

        // 3. Partial frequent apps fill remaining slots up to totalLimit with deduplicated defaults.
        var partialHistory = UsageHistory()
        partialHistory.record(alpha.id, for: SearchRequest("al"), now: now.addingTimeInterval(-600))
        partialHistory.record(slack.id, for: SearchRequest("sl"), now: now.addingTimeInterval(-300))
        partialHistory.record(slack.id, for: SearchRequest("sl"), now: now.addingTimeInterval(-100))

        let mixedRecs = recommendedApps(from: partialCatalog, history: partialHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(mixedRecs.frequent.map(\.id) == [slack.id, alpha.id],
                   "Frequent apps should be sorted by frecency; got \(mixedRecs.frequent.map(\.id))")
        try expect(
            mixedRecs.defaults.map(\.id) == [preview.id, terminal.id, finder.id, safariDup.id, notes.id],
            "Defaults should fill remaining 5 slots without duplicating frequent apps; got \(mixedRecs.defaults.map(\.id))"
        )

        // 4. Full frequent apps (>= totalLimit) returns up to frequentLimit with empty defaults.
        let fullCatalog = [finder, safariDup, notes, terminal, mail, preview, slack, alpha, beta, gamma, delta, zebra]
        var fullHistory = UsageHistory()
        for (index, item) in fullCatalog.prefix(10).enumerated() {
            let launches = 10 - index
            for step in 0..<launches {
                let offset = Double(-(launches - 1 - step) * 60)
                fullHistory.record(item.id, for: SearchRequest(""), now: now.addingTimeInterval(offset))
            }
        }
        let fullRecs = recommendedApps(from: fullCatalog, history: fullHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(fullRecs.frequent.map(\.id) == fullCatalog.prefix(9).map(\.id),
                   "Expected top 9 frequent apps; got \(fullRecs.frequent.map(\.id))")
        try expect(fullRecs.defaults.isEmpty, "Defaults should be empty when frequent apps meet or exceed totalLimit")

        // 5. Empty SearchRequest("") promotes an app into frequent without storing a keyword choice.
        var emptyQueryHistory = UsageHistory()
        emptyQueryHistory.record(gamma.id, for: SearchRequest(""), rememberKeywords: true, now: now)
        let emptyQueryRecs = recommendedApps(from: [alpha, gamma], history: emptyQueryHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(emptyQueryRecs.frequent.map(\.id) == [gamma.id],
                   "Empty SearchRequest should still record app into frequent recommendations")
        try expect(emptyQueryHistory.preference(for: SearchRequest(""), now: now) == nil,
                   "Empty SearchRequest should not record a keyword choice")

        // 6. Uninstalled apps in history are omitted; expired or cleared history falls back to defaults.
        var missingAppHistory = UsageHistory()
        missingAppHistory.record("app:com.example.Uninstalled", for: SearchRequest("uninstalled"), now: now.addingTimeInterval(-10))
        missingAppHistory.record(beta.id, for: SearchRequest("beta"), now: now.addingTimeInterval(-200))
        let filteredRecs = recommendedApps(from: [alpha, beta, finder], history: missingAppHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(filteredRecs.frequent.map(\.id) == [beta.id],
                   "Uninstalled apps in history should not appear in frequent recommendations")

        let expiredTime = now.addingTimeInterval(40 * 24 * 60 * 60)
        let expiredRecs = recommendedApps(from: [alpha, beta, finder], history: missingAppHistory, frequentLimit: 9, totalLimit: 7, now: expiredTime)
        try expect(expiredRecs.frequent.isEmpty, "Expired usage history should yield no frequent apps")
        try expect(expiredRecs.defaults.map(\.id) == [finder.id, alpha.id, beta.id],
                   "Expired usage history should fall back to defaults")

        var clearedHistory = missingAppHistory
        clearedHistory.clear()
        let clearedRecs = recommendedApps(from: [alpha, beta, finder], history: clearedHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(clearedRecs.frequent.isEmpty && clearedRecs.defaults.map(\.id) == [finder.id, alpha.id, beta.id],
                   "Cleared usage history should fall back to defaults")

        // 7. Strict weak ordering: output must be independent of input catalog order.
        let tieCatalog = [
            entry("tie1", "Notes", lastUsed: now.addingTimeInterval(-100)),
            entry("tie2", "Notebook", lastUsed: now.addingTimeInterval(-100)),
            entry("tie3", "Alpha"),
            entry("tie4", "Beta"),
            finder,
            safariDup,
        ]
        var tieHistory = UsageHistory()
        tieHistory.record("app:tie3", for: SearchRequest(""), now: now.addingTimeInterval(-50))
        tieHistory.record("app:tie4", for: SearchRequest(""), now: now.addingTimeInterval(-50))
        let forwardRecs = recommendedApps(from: tieCatalog, history: tieHistory, frequentLimit: 9, totalLimit: 7, now: now)
        let reverseRecs = recommendedApps(from: tieCatalog.reversed(), history: tieHistory, frequentLimit: 9, totalLimit: 7, now: now)
        try expect(forwardRecs.frequent.map(\.id) == reverseRecs.frequent.map(\.id),
                   "Frequent ordering must be independent of input order")
        try expect(forwardRecs.defaults.map(\.id) == reverseRecs.defaults.map(\.id),
                   "Default ordering must be independent of input order")
    }
}
