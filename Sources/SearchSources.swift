import AppKit
import CoreServices

enum AppCatalog {
    static func load(running: [URL], excluding ownID: String?) -> [SearchEntry] {
        let manager = FileManager.default
        let directories = manager.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask, .systemDomainMask])
            + [URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)]
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        var candidates = running + [finder]
        for directory in directories {
            guard let files = manager.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files where url.pathExtension.lowercased() == "app" {
                files.skipDescendants()
                candidates.append(url)
            }
        }

        var seen = Set<String>()
        var entries: [SearchEntry] = []
        for url in candidates {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != ownID,
                  bundle.executableURL != nil, seen.insert(id).inserted else { continue }
            let filename = url.deletingPathExtension().lastPathComponent
            let visibleName = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                ?? (bundle.localizedInfoDictionary?["CFBundleName"] as? String)
                ?? (bundle.infoDictionary?["CFBundleDisplayName"] as? String) ?? filename
            var aliases = [filename]
            if let bundleName = bundle.infoDictionary?["CFBundleName"] as? String {
                aliases.append(bundleName)
            }
            if visibleName.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
               let pinyin = visibleName.applyingTransform(.mandarinToLatin, reverse: false) {
                aliases.append(pinyin)
            }
            let lastUsed = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL).flatMap {
                MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date
            }
            entries.append(SearchEntry(id: "app:\(id)", title: visibleName, url: url,
                                       isApp: true, aliases: aliases, lastUsed: lastUsed))
        }
        return entries
    }
}

struct FileResult: Sendable {
    let entries: [SearchEntry]
    var message: String? = nil
}

@MainActor
final class FileSearch {
    private let root: URL
    private var generation = 0
    private var pending: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var scan: Task<[SearchEntry], Never>?
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    func cancel() {
        generation += 1
        pending?.cancel()
        scan?.cancel()
        stopMetadataQuery()
    }

    func run(_ request: SearchRequest, completion: @escaping @MainActor @Sendable (FileResult) -> Void) {
        cancel()
        let current = generation
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.startMetadataQuery(request, generation: current, completion: completion)
        }
    }

    private func startMetadataQuery(_ request: SearchRequest, generation current: Int,
                                    completion: @escaping @MainActor @Sendable (FileResult) -> Void) {
        let query = NSMetadataQuery()
        query.searchScopes = [root.path]
        query.operationQueue = .main
        query.notificationBatchingInterval = 0.2
        query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false),
                                 NSSortDescriptor(key: "kMDItemFSContentChangeDate", ascending: false)]
        if request.mode == .contents {
            query.predicate = NSPredicate(format: "kMDItemTextContent CONTAINS[cd] %@", request.term)
        } else {
            query.predicate = NSPredicate(format: "kMDItemFSName CONTAINS[cd] %@ OR kMDItemDisplayName CONTAINS[cd] %@",
                                          request.term, request.term)
        }
        self.query = query
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering,
                                                          object: query, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.finishMetadataQuery(request, generation: current, completion: completion)
            }
        }
        guard query.start() else {
            stopMetadataQuery()
            fallback(request, generation: current, unavailable: true, completion: completion)
            return
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.stopMetadataQuery()
            self.fallback(request, generation: current, unavailable: true, completion: completion)
        }
    }

    private func finishMetadataQuery(_ request: SearchRequest, generation current: Int,
                                     completion: @escaping @MainActor @Sendable (FileResult) -> Void) {
        guard generation == current, let query else { return }
        query.disableUpdates()
        var entries: [SearchEntry] = []
        for index in 0..<min(query.resultCount, 600) {
            guard let metadata = query.result(at: index) as? NSMetadataItem,
                  let path = metadata.value(forAttribute: "kMDItemPath") as? String else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard !Self.isExcluded(url, under: root) else { continue }
            let used = (metadata.value(forAttribute: "kMDItemLastUsedDate") as? Date)
                ?? (metadata.value(forAttribute: "kMDItemFSContentChangeDate") as? Date)
            let name = metadata.value(forAttribute: "kMDItemDisplayName") as? String
            entries.append(Self.entry(for: url, root: root, title: name, lastUsed: used))
            if entries.count == 300 { break }
        }
        stopMetadataQuery()
        if entries.isEmpty {
            fallback(request, generation: current, unavailable: false, completion: completion)
        } else {
            completion(FileResult(entries: entries))
        }
    }

    private func stopMetadataQuery() {
        timeout?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        query?.stop()
        query = nil
    }

    private func fallback(_ request: SearchRequest, generation current: Int, unavailable: Bool,
                          completion: @escaping @MainActor @Sendable (FileResult) -> Void) {
        if request.mode == .contents {
            completion(FileResult(entries: [], message: unavailable ? "Spotlight 文件索引暂不可用" : nil))
            return
        }

        let root = self.root
        let scan = Task.detached(priority: .userInitiated) { Self.scanNames(root: root, term: request.term) }
        self.scan = scan
        Task { [weak self] in
            let entries = await scan.value
            guard self?.generation == current else { return }
            completion(FileResult(entries: entries))
        }
    }

    nonisolated static func scanNames(root: URL, term: String) -> [SearchEntry] {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .localizedNameKey, .isDirectoryKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let term = folded(term)
        var entries: [SearchEntry] = []
        for _ in 0..<30_000 {
            guard !Task.isCancelled, entries.count < 300, let rawURL = files.nextObject() as? URL else { break }
            let url = rawURL.standardizedFileURL
            if Self.isExcluded(url, under: root) {
                files.skipDescendants()
                continue
            }
            let values = try? rawURL.resourceValues(forKeys: keys)
            let name = values?.localizedName ?? url.lastPathComponent
            if folded(name).contains(term) || folded(url.lastPathComponent).contains(term) {
                entries.append(entry(for: url, root: root, title: name, lastUsed: values?.contentModificationDate))
            }
        }
        return entries
    }

    nonisolated private static func isExcluded(_ url: URL, under root: URL) -> Bool {
        let prefix = root.path + "/"
        guard url.path.hasPrefix(prefix) else { return true }
        let relativePath = url.path.dropFirst(prefix.count)
        let components = relativePath.split(separator: "/")
        return components.first == "Library" || components.contains("node_modules")
            || components.contains(where: { $0.hasPrefix(".") })
    }

    nonisolated private static func entry(for url: URL, root: URL, title: String? = nil,
                                         lastUsed: Date? = nil) -> SearchEntry {
        let path = url.deletingLastPathComponent().path
        let hint = path.hasPrefix(root.path + "/") || path == root.path
            ? "~" + path.dropFirst(root.path.count) : path
        return SearchEntry(id: "file:\(url.standardizedFileURL.path)", title: title ?? url.lastPathComponent,
                           url: url, isApp: false, aliases: [url.lastPathComponent], lastUsed: lastUsed, pathHint: hint)
    }
}
