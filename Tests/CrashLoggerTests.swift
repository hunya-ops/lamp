import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    guard condition() else {
        throw TestFailure(description: "Line \(line): \(message)")
    }
}

@main
enum CrashLoggerTests {
    static func main() {
        do {
            try testBreadcrumbBufferEvictionAndUTF8()
            try testFormatExceptionReport()
            try testFinalizePendingSignalLogs()
            try testPruneAndLatestCrashLogs()
            try testRuntimeLogRotation()
            print("All CrashLoggerTests passed.")
        } catch {
            fputs("CrashLoggerTests failed: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lamp-crash-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func testBreadcrumbBufferEvictionAndUTF8() throws {
        let buffer = BreadcrumbBuffer(capacity: 36)
        buffer.append("[1] first-line")
        buffer.append("[2] second-line")
        buffer.append("[3] 中文third")

        let snapshot = buffer.snapshot()
        try expect(!snapshot.contains("[1] first-line"), "Oldest breadcrumb line should be evicted; got: \(snapshot)")
        try expect(snapshot.contains("[3] 中文third"), "Newest UTF-8 breadcrumb line should be preserved; got: \(snapshot)")

        let tiny = BreadcrumbBuffer(capacity: 7)
        tiny.append("前缀中文abc")
        let tinySnapshot = tiny.snapshot()
        try expect(tinySnapshot.utf8.count <= 7, "Oversized line tail must fit capacity; got \(tinySnapshot.utf8.count) bytes")
        try expect(tinySnapshot.hasSuffix("abc\n"), "Retained tail should end with latest ASCII bytes; got: \(tinySnapshot)")
    }

    private static func testFormatExceptionReport() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let report = CrashLogger.formatExceptionReport(
            name: "NSRangeException",
            reason: "column 0 out of bounds",
            userInfoDescription: "row: 0",
            callStackSymbols: ["0 CoreFoundation ...", "1 Lamp ..."],
            source: "NSApplication.reportException",
            breadcrumbs: "[12:00:00.001] present\n[12:00:01.002] syncSearchQuery(len=2)",
            date: date,
            header: "Lamp Crash Report\nVersion: 1.0 (6)"
        )

        try expect(report.contains("Lamp Crash Report"), "Report should include header")
        try expect(report.contains("Version: 1.0 (6)"), "Report should include version")
        try expect(report.contains("Source: NSApplication.reportException"), "Report should include source")
        try expect(report.contains("Name: NSRangeException"), "Report should include exception name")
        try expect(report.contains("Reason: column 0 out of bounds"), "Report should include reason")
        try expect(report.contains("UserInfo: row: 0"), "Report should include userInfo")
        try expect(report.contains("0 CoreFoundation ..."), "Report should include backtrace")
        try expect(report.contains("Recent Breadcrumbs:"), "Report should include breadcrumbs section")
        try expect(report.contains("syncSearchQuery(len=2)"), "Report should include breadcrumb entries")
    }

    private static func testFinalizePendingSignalLogs() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pending = dir.appendingPathComponent("crash-signal-4321.log")
        try "signal crash contents".write(to: pending, atomically: true, encoding: .utf8)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: pending.path)

        CrashLogger.finalizePendingSignalLogs(in: dir)

        try expect(!FileManager.default.fileExists(atPath: pending.path), "Pending signal log should be moved")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let finalized = files.filter { $0.hasPrefix("crash-") && !$0.hasPrefix("crash-signal-") && $0.hasSuffix("-4321.log") }
        try expect(finalized.count == 1, "Expected 1 finalized crash log for pid 4321; got \(files)")

        let pending2 = dir.appendingPathComponent("crash-signal-4321.log")
        try "second crash contents".write(to: pending2, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: pending2.path)
        CrashLogger.finalizePendingSignalLogs(in: dir)

        let filesAfterSecond = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let finalizedAfterSecond = filesAfterSecond.filter { $0.hasPrefix("crash-") && !$0.hasPrefix("crash-signal-") }
        try expect(finalizedAfterSecond.count == 2, "Second crash with same mtime+pid must not overwrite first; got \(filesAfterSecond)")
    }

    private static func testPruneAndLatestCrashLogs() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try expect(CrashLogger.latestCrashLog(in: dir) == nil, "Empty directory should have no latest crash log")

        let runtimeLog = dir.appendingPathComponent("lamp.log")
        try "session log".write(to: runtimeLog, atomically: true, encoding: .utf8)

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<5 {
            let url = dir.appendingPathComponent("crash-2026010\(index)-000000-\(index).log")
            try "crash \(index)".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.modificationDate: base.addingTimeInterval(TimeInterval(index * 60))],
                ofItemAtPath: url.path
            )
        }

        let latestBeforePrune = CrashLogger.latestCrashLog(in: dir)
        try expect(latestBeforePrune?.lastPathComponent == "crash-20260104-000000-4.log",
                   "Newest crash log should be returned; got \(String(describing: latestBeforePrune?.lastPathComponent))")

        CrashLogger.pruneCrashLogs(in: dir, keeping: 2)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        try expect(remaining == [
            "crash-20260103-000000-3.log",
            "crash-20260104-000000-4.log",
            "lamp.log",
        ], "Prune should keep 2 newest crash logs and preserve lamp.log; got \(remaining)")
    }

    private static func testRuntimeLogRotation() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let longLine = String(repeating: "a", count: 80)
        CrashLogger.writeRuntimeLog(longLine, in: dir, maxBytes: 100)
        CrashLogger.writeRuntimeLog(longLine, in: dir, maxBytes: 100)
        CrashLogger.writeRuntimeLog("after-rotate", in: dir, maxBytes: 100)

        let logURL = dir.appendingPathComponent("lamp.log")
        let rotatedURL = dir.appendingPathComponent("lamp.log.1")
        try expect(FileManager.default.fileExists(atPath: logURL.path), "Current lamp.log should exist")
        try expect(FileManager.default.fileExists(atPath: rotatedURL.path), "Rotated lamp.log.1 should exist")

        let currentText = try String(contentsOf: logURL, encoding: .utf8)
        let rotatedText = try String(contentsOf: rotatedURL, encoding: .utf8)
        try expect(currentText == "after-rotate\n", "Current log should hold post-rotation line; got \(currentText)")
        try expect(rotatedText.contains(longLine), "Rotated log should preserve prior lines")
    }
}
