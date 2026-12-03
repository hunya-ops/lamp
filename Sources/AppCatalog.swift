import CoreServices
import Darwin
import Foundation

enum AppCatalog {
    private static let maxDirectoryDepth = 2

    static func applicationDirectories() -> [URL] {
        FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask, .systemDomainMask])
            + [URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)]
    }

    static func load(running: [URL], excluding ownID: String?) -> [AppEntry] {
        let manager = FileManager.default
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        var candidates: [(url: URL, fromDirectory: Bool)] = [(finder, true)]

        for directory in applicationDirectories() {
            guard let files = manager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in files {
                if url.pathExtension.lowercased() == "app" {
                    files.skipDescendants()
                    candidates.append((url, true))
                } else if files.level >= maxDirectoryDepth {
                    files.skipDescendants()
                }
            }
        }

        for url in running {
            candidates.append((url, false))
        }

        var seenPaths = Set<String>()
        var seenBundleIDs: [String: Int] = [:]
        var entries: [AppEntry] = []

        for (url, fromDirectory) in candidates {
            let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard seenPaths.insert(resolvedPath).inserted else { continue }

            guard let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any],
                  let bundleID = nonEmpty(info["CFBundleIdentifier"] as? String),
                  bundleID != ownID,
                  let executable = nonEmpty(info["CFBundleExecutable"] as? String) else { continue }

            let macOSExec = url.appendingPathComponent("Contents/MacOS").appendingPathComponent(executable).path
            let directExec = url.appendingPathComponent(executable).path
            guard manager.fileExists(atPath: macOSExec) || manager.fileExists(atPath: directExec) else { continue }

            let priorCount = seenBundleIDs[bundleID, default: 0]
            if !fromDirectory && priorCount > 0 { continue }
            seenBundleIDs[bundleID] = priorCount + 1

            let entryID = priorCount == 0 ? "app:\(bundleID)" : "app:\(bundleID):\(resolvedPath)"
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

@MainActor
final class AppCatalogWatcher {
    private static let maxWatchedDirectories = 24

    private let onChange: @MainActor () -> Void
    private nonisolated(unsafe) var sources: [any DispatchSourceFileSystemObject] = []

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    deinit {
        for source in sources {
            source.cancel()
        }
    }

    func start() {
        stop()

        let manager = FileManager.default
        var directories: [URL] = []
        var seenPaths = Set<String>()

        func appendDirectory(_ url: URL) {
            guard directories.count < Self.maxWatchedDirectories else { return }
            let path = url.standardizedFileURL.path
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  seenPaths.insert(path).inserted else { return }
            directories.append(url)
        }

        let roots = AppCatalog.applicationDirectories()
        for root in roots {
            appendDirectory(root)
        }

        for root in roots {
            guard directories.count < Self.maxWatchedDirectories else { break }
            guard let children = try? manager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children where child.pathExtension.lowercased() != "app" {
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true && values?.isPackage != true {
                    appendDirectory(child)
                }
            }
        }

        for directory in directories {
            let fd = Darwin.open(directory.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend, .attrib],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.onChange()
                }
            }
            source.setCancelHandler {
                Darwin.close(fd)
            }
            sources.append(source)
            source.resume()
        }
    }

    func stop() {
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
    }
}
