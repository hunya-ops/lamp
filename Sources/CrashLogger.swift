import Darwin
import Foundation
import os

struct RawBreadcrumbRing {
    let pointer: UnsafeMutablePointer<UInt8>
    let capacity: Int
    var length: Int = 0

    mutating func appendLine(_ line: String) {
        let normalized = line.hasSuffix("\n") ? line : "\(line)\n"
        var bytes = Array(normalized.utf8)
        guard !bytes.isEmpty, capacity > 0 else { return }

        if bytes.count > capacity {
            var start = bytes.count - capacity
            // Advance past any UTF-8 continuation bytes so the retained tail starts at a valid scalar.
            while start < bytes.count && (bytes[start] & 0xC0) == 0x80 {
                start += 1
            }
            if start >= bytes.count {
                length = 0
                return
            }
            bytes = Array(bytes[start...])
        }

        if length + bytes.count > capacity {
            let needed = (length + bytes.count) - capacity
            var dropCount = length
            for index in 0..<length where pointer[index] == 0x0A {
                let candidate = index + 1
                if candidate >= needed {
                    dropCount = candidate
                    break
                }
            }
            let remaining = length - dropCount
            if remaining > 0 {
                Darwin.memmove(pointer, pointer.advanced(by: dropCount), remaining)
            }
            length = max(0, remaining)
        }

        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            Darwin.memcpy(pointer.advanced(by: length), base, bytes.count)
        }
        length += bytes.count
    }

    func snapshot() -> String {
        guard length > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: length), as: UTF8.self)
    }
}

final class BreadcrumbBuffer: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Void>(initialState: ())
    private var ring: RawBreadcrumbRing

    init(capacity: Int = 8192) {
        let safeCapacity = max(1, capacity)
        let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: safeCapacity)
        self.ring = RawBreadcrumbRing(pointer: pointer, capacity: safeCapacity, length: 0)
    }

    deinit {
        ring.pointer.deallocate()
    }

    func append(_ line: String) {
        lock.withLock {
            ring.appendLine(line)
        }
    }

    func snapshot() -> String {
        lock.withLock {
            ring.snapshot()
        }
    }
}

private nonisolated(unsafe) let breadcrumbLock: os_unfair_lock_t = {
    let ptr = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    ptr.initialize(to: os_unfair_lock())
    return ptr
}()

private nonisolated(unsafe) let signalEntryLock: os_unfair_lock_t = {
    let ptr = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    ptr.initialize(to: os_unfair_lock())
    return ptr
}()

private nonisolated(unsafe) var sharedBreadcrumbs = RawBreadcrumbRing(
    pointer: UnsafeMutablePointer<UInt8>.allocate(capacity: 8192),
    capacity: 8192,
    length: 0
)

private nonisolated(unsafe) var signalLogPathPtr: UnsafeMutablePointer<CChar>?
private nonisolated(unsafe) var signalHeaderPtr: UnsafeMutablePointer<UInt8>?
private nonisolated(unsafe) var signalHeaderLength: Int = 0
private nonisolated(unsafe) let signalFramesPtr = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 128)
private nonisolated(unsafe) var previousExceptionHandler: (@convention(c) (NSException) -> Void)?

private typealias SignalAction = Darwin.sigaction

private let crashSignals: [Int32] = [SIGABRT, SIGILL, SIGSEGV, SIGBUS, SIGFPE, SIGTRAP]

private func crashUncaughtExceptionHandler(_ exception: NSException) {
    CrashLogger.recordException(exception, source: "NSSetUncaughtExceptionHandler")
    previousExceptionHandler?(exception)
}

private func writeAll(_ bytes: UnsafePointer<UInt8>, count: Int, to fd: Int32) {
    var written = 0
    while written < count {
        let result = Darwin.write(fd, bytes.advanced(by: written), count - written)
        if result > 0 {
            written += result
        } else if result < 0 && errno == EINTR {
            continue
        } else {
            break
        }
    }
}

private func writeStatic(_ text: StaticString, to fd: Int32) {
    text.withUTF8Buffer { buffer in
        guard let base = buffer.baseAddress else { return }
        writeAll(base, count: buffer.count, to: fd)
    }
}

private func writeInt32(_ value: Int32, to fd: Int32) {
    var storage: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var remaining = value < 0 ? -Int64(value) : Int64(value)
    var count = 0
    withUnsafeMutableBytes(of: &storage) { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        var index = bytes.count
        repeat {
            index -= 1
            bytes[index] = UInt8(48 + (remaining % 10))
            remaining /= 10
            count += 1
        } while remaining > 0
        if value < 0 {
            index -= 1
            bytes[index] = 45
            count += 1
        }
        if let base = bytes.baseAddress {
            writeAll(base.advanced(by: index), count: count, to: fd)
        }
    }
}

private func signalName(_ sig: Int32) -> StaticString {
    switch sig {
    case SIGABRT: "SIGABRT"
    case SIGILL: "SIGILL"
    case SIGSEGV: "SIGSEGV"
    case SIGBUS: "SIGBUS"
    case SIGFPE: "SIGFPE"
    case SIGTRAP: "SIGTRAP"
    default: "SIGNAL"
    }
}

private func reraiseDefaultSignal(_ sig: Int32) {
    var dfl = SignalAction()
    dfl.__sigaction_u.__sa_handler = nil
    Darwin.sigemptyset(&dfl.sa_mask)
    dfl.sa_flags = 0
    withUnsafePointer(to: &dfl) { ptr in
        _ = sigaction(sig, ptr, nil)
    }

    var unblockSet = sigset_t()
    Darwin.sigemptyset(&unblockSet)
    Darwin.sigaddset(&unblockSet, sig)
    Darwin.pthread_sigmask(SIG_UNBLOCK, &unblockSet, nil)

    Darwin.raise(sig)
}

private func crashSignalHandler(_ sig: Int32) {
    // Only the first fatal signal writes the log so concurrent faults don't interleave.
    guard os_unfair_lock_trylock(signalEntryLock) else {
        var pause = timespec(tv_sec: 0, tv_nsec: 100_000_000)
        Darwin.nanosleep(&pause, nil)
        reraiseDefaultSignal(sig)
        return
    }

    if let path = signalLogPathPtr {
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC, mode_t(0o600))
        if fd >= 0 {
            if let header = signalHeaderPtr, signalHeaderLength > 0 {
                writeAll(header, count: signalHeaderLength, to: fd)
            }
            writeStatic("Crash Type: Fatal Signal\nSignal: ", to: fd)
            writeStatic(signalName(sig), to: fd)
            writeStatic(" (", to: fd)
            writeInt32(sig, to: fd)
            writeStatic(")\n\nBacktrace:\n", to: fd)

            let frameCount = Darwin.backtrace(signalFramesPtr, 128)
            if frameCount > 0 {
                Darwin.backtrace_symbols_fd(signalFramesPtr, frameCount, fd)
            }

            if os_unfair_lock_trylock(breadcrumbLock) {
                let len = sharedBreadcrumbs.length
                if len > 0 {
                    writeStatic("\nRecent Breadcrumbs:\n", to: fd)
                    writeAll(sharedBreadcrumbs.pointer, count: len, to: fd)
                }
                os_unfair_lock_unlock(breadcrumbLock)
            }

            Darwin.fsync(fd)
            Darwin.close(fd)
        }
    }

    reraiseDefaultSignal(sig)
}

enum CrashLogger {
    static let maxRuntimeLogBytes: UInt64 = 256 * 1024
    static let maxKeptCrashLogs = 20

    private static let installLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private static let exceptionLock = OSAllocatedUnfairLock<Set<ObjectIdentifier>>(initialState: [])
    private static let runtimeLogLock = OSAllocatedUnfairLock<Void>(initialState: ())

    static var logsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Lamp", isDirectory: true)
    }

    static func install() {
        let shouldInstall = installLock.withLock { installed -> Bool in
            if installed { return false }
            installed = true
            return true
        }
        guard shouldInstall else { return }

        let dir = logsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        finalizePendingSignalLogs(in: dir)
        pruneCrashLogs(in: dir, keeping: maxKeptCrashLogs)

        let pid = ProcessInfo.processInfo.processIdentifier
        let pendingPath = dir.appendingPathComponent("crash-signal-\(pid).log").path
        let pathBytes = Array(pendingPath.utf8CString)
        let pathPtr = UnsafeMutablePointer<CChar>.allocate(capacity: pathBytes.count)
        pathBytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            pathPtr.initialize(from: base, count: pathBytes.count)
        }
        signalLogPathPtr = pathPtr

        let header = "\(metadataHeader())\n"
        let headerBytes = Array(header.utf8)
        if !headerBytes.isEmpty {
            let hdrPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: headerBytes.count)
            headerBytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                hdrPtr.initialize(from: base, count: headerBytes.count)
            }
            signalHeaderPtr = hdrPtr
            signalHeaderLength = headerBytes.count
        }

        previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(crashUncaughtExceptionHandler)

        for sig in crashSignals {
            var action = SignalAction()
            action.__sigaction_u.__sa_handler = crashSignalHandler
            Darwin.sigemptyset(&action.sa_mask)
            action.sa_flags = Int32(SA_RESETHAND)
            withUnsafePointer(to: &action) { ptr in
                _ = sigaction(sig, ptr, nil)
            }
        }

        let info = appMetadata()
        logDiagnostic("Session started: version=\(info.versionLabel), os=\(info.osVersion), arch=\(info.arch), pid=\(info.pid)")
    }

    static func recordBreadcrumb(_ event: String) {
        let line = "[\(breadcrumbTimestamp())] \(event)"
        os_unfair_lock_lock(breadcrumbLock)
        sharedBreadcrumbs.appendLine(line)
        os_unfair_lock_unlock(breadcrumbLock)
    }

    static func logDiagnostic(_ message: String) {
        recordBreadcrumb(message)
        let line = "[\(Date().ISO8601Format(.iso8601(timeZone: .current)))] \(message)"
        writeRuntimeLog(line, in: logsDirectory, maxBytes: maxRuntimeLogBytes)
    }

    static func recordException(_ exception: NSException, source: String) {
        recordExceptionReport(
            identity: ObjectIdentifier(exception),
            name: exception.name.rawValue,
            reason: exception.reason,
            userInfoDescription: formatUserInfo(exception.userInfo),
            callStackSymbols: exception.callStackSymbols,
            source: source
        )
    }

    static func recordExceptionReport(
        identity: ObjectIdentifier,
        name: String,
        reason: String?,
        userInfoDescription: String?,
        callStackSymbols: [String],
        source: String
    ) {
        let isNew = exceptionLock.withLock { recorded -> Bool in
            if recorded.contains(identity) { return false }
            recorded.insert(identity)
            return true
        }
        guard isNew else { return }

        recordBreadcrumb("exception(\(source)): \(name)")
        let breadcrumbs = snapshotBreadcrumbs()
        let now = Date()
        let report = formatExceptionReport(
            name: name,
            reason: reason,
            userInfoDescription: userInfoDescription,
            callStackSymbols: callStackSymbols,
            source: source,
            breadcrumbs: breadcrumbs,
            date: now
        )

        let dir = logsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let crashURL = uniqueCrashURL(in: dir, date: now, pid: String(ProcessInfo.processInfo.processIdentifier))
        try? report.write(to: crashURL, atomically: true, encoding: .utf8)

        let summary = "[\(now.ISO8601Format(.iso8601(timeZone: .current)))] EXCEPTION (\(source)): \(name) - \(reason ?? "<none>") -> \(crashURL.lastPathComponent)"
        writeRuntimeLog(summary, in: dir, maxBytes: maxRuntimeLogBytes)
    }

    static func latestCrashLog(in directory: URL = logsDirectory) -> URL? {
        finalizedCrashLogsSortedNewestFirst(in: directory).first
    }

    static func finalizePendingSignalLogs(in directory: URL) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for entry in entries {
            let filename = entry.lastPathComponent
            guard filename.hasPrefix("crash-signal-"), filename.hasSuffix(".log") else { continue }
            let start = filename.index(filename.startIndex, offsetBy: "crash-signal-".count)
            let end = filename.index(filename.endIndex, offsetBy: -".log".count)
            let rawPID = start < end ? String(filename[start..<end]) : "0"
            let pid = rawPID.isEmpty ? "0" : rawPID
            let values = try? entry.resourceValues(forKeys: [.contentModificationDateKey])
            let mtime = values?.contentModificationDate ?? Date()
            let target = uniqueCrashURL(in: directory, date: mtime, pid: pid)
            try? manager.moveItem(at: entry, to: target)
        }
    }

    static func pruneCrashLogs(in directory: URL, keeping limit: Int) {
        let sorted = finalizedCrashLogsSortedNewestFirst(in: directory)
        let keepCount = max(0, limit)
        guard sorted.count > keepCount else { return }
        for obsolete in sorted.dropFirst(keepCount) {
            try? FileManager.default.removeItem(at: obsolete)
        }
    }

    static func writeRuntimeLog(
        _ line: String,
        in directory: URL = logsDirectory,
        maxBytes: UInt64 = maxRuntimeLogBytes
    ) {
        let normalized = line.hasSuffix("\n") ? line : "\(line)\n"
        guard let data = normalized.data(using: .utf8) else { return }

        runtimeLogLock.withLock {
            let manager = FileManager.default
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let logURL = directory.appendingPathComponent("lamp.log")
            let rotatedURL = directory.appendingPathComponent("lamp.log.1")

            if let attrs = try? manager.attributesOfItem(atPath: logURL.path),
               let fileSize = (attrs[.size] as? NSNumber)?.uint64Value,
               fileSize >= maxBytes {
                try? manager.removeItem(at: rotatedURL)
                try? manager.moveItem(at: logURL, to: rotatedURL)
            }

            if !manager.fileExists(atPath: logURL.path) {
                manager.createFile(atPath: logURL.path, contents: data)
                return
            }

            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                do {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } catch {}
            }
        }
    }

    static func formatExceptionReport(
        name: String,
        reason: String?,
        userInfoDescription: String?,
        callStackSymbols: [String],
        source: String,
        breadcrumbs: String,
        date: Date = Date(),
        header: String? = nil
    ) -> String {
        var lines: [String] = []
        lines.append(header ?? metadataHeader())
        lines.append("Timestamp: \(date.ISO8601Format(.iso8601(timeZone: .current)))")
        lines.append("Crash Type: Objective-C Exception")
        lines.append("Source: \(source)")
        lines.append("Name: \(name)")
        lines.append("Reason: \(reason ?? "<none>")")
        if let userInfoDescription, !userInfoDescription.isEmpty {
            lines.append("UserInfo: \(userInfoDescription)")
        }
        lines.append("")
        lines.append("Backtrace:")
        if callStackSymbols.isEmpty {
            lines.append("  <empty>")
        } else {
            lines.append(contentsOf: callStackSymbols)
        }
        let trimmedBreadcrumbs = breadcrumbs.trimmingCharacters(in: .newlines)
        if !trimmedBreadcrumbs.isEmpty {
            lines.append("")
            lines.append("Recent Breadcrumbs:")
            lines.append(trimmedBreadcrumbs)
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func snapshotBreadcrumbs() -> String {
        os_unfair_lock_lock(breadcrumbLock)
        let result = sharedBreadcrumbs.snapshot()
        os_unfair_lock_unlock(breadcrumbLock)
        return result
    }

    private static func finalizedCrashLogsSortedNewestFirst(in directory: URL) -> [URL] {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let candidates: [(url: URL, date: Date)] = entries.compactMap { url in
            let filename = url.lastPathComponent
            guard filename.hasPrefix("crash-"),
                  !filename.hasPrefix("crash-signal-"),
                  filename.hasSuffix(".log") else {
                return nil
            }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            return (url, values?.contentModificationDate ?? .distantPast)
        }

        return candidates.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            return lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }.map(\.url)
    }

    private static func uniqueCrashURL(in directory: URL, date: Date, pid: String) -> URL {
        let stamp = filenameTimestamp(for: date)
        let baseName = "crash-\(stamp)-\(pid)"
        let manager = FileManager.default
        let primary = directory.appendingPathComponent("\(baseName).log")
        if !manager.fileExists(atPath: primary.path) {
            return primary
        }
        var suffix = 1
        while true {
            let candidate = directory.appendingPathComponent("\(baseName)-\(suffix).log")
            if !manager.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private static func formatUserInfo(_ userInfo: [AnyHashable: Any]?) -> String? {
        guard let userInfo, !userInfo.isEmpty else { return nil }
        return userInfo
            .map { "\($0.key): \($0.value)" }
            .sorted()
            .joined(separator: "; ")
    }

    private static func appMetadata() -> (
        appName: String,
        bundleID: String,
        versionLabel: String,
        osVersion: String,
        arch: String,
        pid: Int32
    ) {
        let info = Bundle.main.infoDictionary
        let appName = info?["CFBundleDisplayName"] as? String
            ?? info?["CFBundleName"] as? String
            ?? "Lamp"
        let bundleID = Bundle.main.bundleIdentifier ?? "local.lamp"
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let buildVersion = info?["CFBundleVersion"] as? String ?? "0"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        return (
            appName: appName,
            bundleID: bundleID,
            versionLabel: "\(shortVersion) (\(buildVersion))",
            osVersion: osVersion,
            arch: arch,
            pid: ProcessInfo.processInfo.processIdentifier
        )
    }

    private static func metadataHeader() -> String {
        let info = appMetadata()
        return [
            "Lamp Crash Report",
            "App: \(info.appName) (\(info.bundleID))",
            "Version: \(info.versionLabel)",
            "OS: \(info.osVersion)",
            "Architecture: \(info.arch)",
            "PID: \(info.pid)",
        ].joined(separator: "\n")
    }

    private static func breadcrumbTimestamp() -> String {
        var tv = timeval()
        Darwin.gettimeofday(&tv, nil)
        var tm = Darwin.tm()
        var sec = tv.tv_sec
        Darwin.localtime_r(&sec, &tm)
        let millis = Int(tv.tv_usec / 1000)
        return String(format: "%02d:%02d:%02d.%03d", tm.tm_hour, tm.tm_min, tm.tm_sec, millis)
    }

    private static func filenameTimestamp(for date: Date) -> String {
        var sec = time_t(date.timeIntervalSince1970)
        var tm = Darwin.tm()
        Darwin.localtime_r(&sec, &tm)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            tm.tm_year + 1900,
            tm.tm_mon + 1,
            tm.tm_mday,
            tm.tm_hour,
            tm.tm_min,
            tm.tm_sec
        )
    }
}
