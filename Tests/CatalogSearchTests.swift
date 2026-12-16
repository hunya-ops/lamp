import Foundation

@main
enum CatalogSearchTests {
    @MainActor
    static func main() async throws {
        testRefresh()
        try testScanAndHistory()
        try await testWatcher()
        try await testSearch()
        print("All CatalogSearchTests passed.")
    }

    private static func testRefresh() {
        let now = Date()
        var refresh = CatalogRefresh()
        precondition(refresh.begin(now: now))
        for _ in 0..<3 {
            refresh.invalidate()
            precondition(!refresh.begin(now: now))
        }
        precondition(refresh.finish(now: now))
        precondition(refresh.begin(now: now))
        precondition(!refresh.finish(now: now))
        precondition(!refresh.begin(now: now.addingTimeInterval(299)))
        precondition(refresh.begin(now: now.addingTimeInterval(300)))
        refresh.invalidate()
        precondition(refresh.finish(now: now))
        precondition(refresh.begin(now: now.addingTimeInterval(1)))
    }

    private static func testScanAndHistory() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let bundleID = "org.example.lamp-test"

        func install(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path, isDirectory: true)
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            try manager.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": bundleID, "CFBundleExecutable": "Demo", "CFBundlePackageType": "APPL"]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            try Data().write(to: contents.appendingPathComponent("MacOS/Demo"))
            return url
        }

        let a = try install("A/Utilities/Tools/Demo.app")
        let b = try install("B/Demo.app")
        _ = try install("B/Demo.app/Contents/Helpers/Hidden.app")
        let idA = "app:\(bundleID):\(a.resolvingSymlinksInPath().standardizedFileURL.path)"
        let idB = "app:\(bundleID):\(b.resolvingSymlinksInPath().standardizedFileURL.path)"
        precondition(idA != idB)
        // The file enumerator can return a different spelling of the temporary directory.
        let apps = AppCatalog.scan(directories: [root], running: [], excluding: nil)
        precondition(apps.count == 2 && Set(apps.map(\.id)) == [idA, idB],
                     "Unexpected directory scan: \(apps.map(\.id)), expected \(idA) and \(idB)")
        let combined = AppCatalog.scan(directories: [root], running: [a, b], excluding: nil)
        precondition(combined.count == 2 && Set(combined.map(\.id)) == [idA, idB])
        let reversed = AppCatalog.scan(directories: [], running: [b, a], excluding: nil)
        precondition(reversed.map(\.id) == [idB, idA])
        precondition(AppCatalog.scan(directories: [root], running: [b], excluding: bundleID).isEmpty)
        let single = AppCatalog.scan(directories: [], running: [a], excluding: nil)
        precondition(single.map(\.id) == [idA])

        let now = Date()
        let request = SearchRequest("demo")
        var history = UsageHistory()
        history.record("app:\(bundleID)", for: request, now: now)
        var ambiguous = history
        precondition(history.migrateBundleKeys(using: single))
        precondition(!history.migrateBundleKeys(using: apps))
        let saved = root.appendingPathComponent("usage.json")
        try history.save(to: saved)
        history = try UsageHistory.load(from: saved)
        precondition(history.preference(for: request, now: now) == idA)
        precondition(history.usage(of: single[0].id, now: now).score == 1)
        precondition(history.usage(of: idB, now: now).score == 0)

        precondition(ambiguous.migrateBundleKeys(using: apps))
        precondition(!ambiguous.migrateBundleKeys(using: single))
        precondition(!ambiguous.isEmpty)
        for app in apps {
            precondition(ambiguous.preference(for: request, now: now) != app.id)
            precondition(ambiguous.usage(of: app.id, now: now).score == 0)
        }
    }

    @MainActor
    private static func testWatcher() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let nested = root.appendingPathComponent("A/B/C", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        var changed = false
        let watcher = AppCatalogWatcher(directories: [root]) { changed = true }
        precondition(watcher != nil, "Unable to start FSEvents")
        defer { withExtendedLifetime(watcher) {} }
        try manager.createDirectory(at: nested.appendingPathComponent("Demo.app"), withIntermediateDirectories: false)
        for _ in 0..<100 {
            if changed { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        preconditionFailure("Missing event for a nested installation")
    }

    @MainActor
    private static func testSearch() async throws {
        let search = SearchController()
        let demo = AppEntry(id: "app:demo", title: "Demo", url: URL(fileURLWithPath: "/Demo.app"), aliases: [])
        var delivered: [String] = []
        func submit(_ text: String) {
            search.search(SearchRequest(text), in: [demo], history: UsageHistory(), rememberKeywords: true) { results in
                if let calc = results.calculation {
                    delivered.append(calc.copyValue)
                } else if let first = results.matches.first {
                    precondition(!first.highlight.titleRanges.isEmpty)
                    delivered.append(first.entry.title)
                } else {
                    delivered.append("empty")
                }
            }
        }
        submit("2+2")
        submit("2+3")
        search.flush()
        search.flush()
        precondition(delivered == ["5"])
        submit("2+4")
        search.cancel()
        submit("dem")
        for _ in 0..<200 {
            if delivered.count > 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(delivered == ["5", "Demo"])
    }
}
