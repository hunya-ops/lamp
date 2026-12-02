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
            print("All RankingTests passed.")
        } catch {
            fputs("RankingTests failed: \(error)\n", stderr)
            exit(1)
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
}
