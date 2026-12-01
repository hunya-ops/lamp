import Foundation
import CoreServices

enum AppCatalog {
    static func load(running: [URL], excluding ownID: String?) -> [AppEntry] {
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
        var entries: [AppEntry] = []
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
            entries.append(AppEntry(id: "app:\(id)", title: visibleName, url: url, aliases: aliases, lastUsed: lastUsed))
        }
        return entries
    }
}
