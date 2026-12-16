import CoreServices
import Foundation

enum AppCatalog {
    static func applicationDirectories() -> [URL] {
        FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask])
            + [URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)]
    }

    static func load(running: [URL], excluding ownID: String?) -> [AppEntry] {
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        return scan(directories: applicationDirectories(), running: [finder] + running, excluding: ownID)
    }

    static func scan(directories: [URL], running: [URL], excluding ownID: String?) -> [AppEntry] {
        let manager = FileManager.default
        var candidates: [URL] = []
        for directory in directories {
            guard let files = manager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in files {
                if url.pathExtension.lowercased() == "app" {
                    files.skipDescendants()
                    candidates.append(url)
                }
            }
        }

        candidates.append(contentsOf: running)
        var seenPaths = Set<String>()
        var entries: [AppEntry] = []

        for url in candidates {
            let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard seenPaths.insert(resolvedPath).inserted else { continue }

            guard let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
                  let bundleID = nonEmpty(info["CFBundleIdentifier"] as? String),
                  bundleID != ownID,
                  let executable = nonEmpty(info["CFBundleExecutable"] as? String) else { continue }

            let macOSExec = url.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable).path
            let directExec = url.appendingPathComponent(executable).path
            guard manager.fileExists(atPath: macOSExec) || manager.fileExists(atPath: directExec) else { continue }

            // A second installation must not change the identity of the first one.
            let entryID = "app:\(bundleID):\(resolvedPath)"
            let filename = url.deletingPathExtension().lastPathComponent
            let finderName = nonEmpty(stripAppExtension(manager.displayName(atPath: url.path)))
            let infoDisplayName = nonEmpty(info["CFBundleDisplayName"] as? String)
            let infoBundleName = nonEmpty(info["CFBundleName"] as? String)
            let visibleName = finderName ?? infoDisplayName ?? infoBundleName ?? filename

            var rawAliases: [String] = []
            for candidate in [filename, infoDisplayName, infoBundleName] {
                if let candidate { rawAliases.append(candidate) }
            }

            var pinyinAliases: [String] = []
            var seenNames = Set<String>()
            for candidate in [visibleName] + rawAliases {
                guard seenNames.insert(candidate).inserted else { continue }
                if let pinyin = pinyinAlias(for: candidate), !pinyin.isEmpty {
                    pinyinAliases.append(pinyin)
                }
            }

            let lastUsed = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL).flatMap {
                MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
            }
            entries.append(AppEntry(
                id: entryID,
                title: visibleName,
                url: url,
                aliases: rawAliases,
                pinyinAliases: pinyinAliases,
                lastUsed: lastUsed
            ))
        }

        return entries
    }

    private static func stripAppExtension(_ name: String) -> String {
        if name.lowercased().hasSuffix(".app") {
            return String(name.dropLast(4))
        }
        return name
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func pinyinAlias(for text: String) -> String? {
        guard text.contains(where: isCJKCharacter) else { return nil }
        var segmented = ""
        segmented.reserveCapacity(text.count + 4)
        var previousCJK: Bool?
        for character in text {
            let currentCJK = isCJKCharacter(character)
            if let previousCJK, previousCJK != currentCJK, !character.isWhitespace {
                segmented.append(" ")
            }
            segmented.append(character)
            previousCJK = currentCJK
        }
        return segmented.applyingTransform(.mandarinToLatin, reverse: false)
    }
}

struct CatalogRefresh {
    private(set) var lastScan: Date?
    private var dirty = true
    private var scanning = false

    mutating func invalidate() {
        dirty = true
    }

    mutating func begin(now: Date = .now) -> Bool {
        guard !scanning else { return false }
        if !dirty, let lastScan, now.timeIntervalSince(lastScan) < 300 { return false }
        dirty = false
        scanning = true
        return true
    }

    // Invalidations during a scan are coalesced into a single follow-up.
    mutating func finish(now: Date = .now) -> Bool {
        scanning = false
        lastScan = now
        return dirty
    }
}

// One recursive stream covers new subdirectories as well as existing ones.
final class AppCatalogWatcher {
    private final class Handler: Sendable {
        let notify: @MainActor @Sendable () -> Void

        init(_ notify: @escaping @MainActor @Sendable () -> Void) {
            self.notify = notify
        }
    }

    private let stream: FSEventStreamRef

    init?(directories: [URL] = AppCatalog.applicationDirectories(),
          onChange: @escaping @MainActor @Sendable () -> Void) {
        let handler = Handler(onChange)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { pointer in
                if let pointer { _ = Unmanaged<Handler>.fromOpaque(pointer).retain() }
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<Handler>.fromOpaque(pointer).release() }
            },
            copyDescription: nil
        )
        let paths = directories.map(\.path) as CFArray
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in handler.notify() }
        }
        guard let stream = withExtendedLifetime(handler, {
            FSEventStreamCreate(nil, callback, &context, paths,
                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        }) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
