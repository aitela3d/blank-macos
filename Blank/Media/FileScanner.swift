import Foundation

/// Expands dropped/picked URLs into the list of supported files.
/// Folders are walked recursively; hidden files and package contents (e.g. Photos library) are skipped.
enum FileScanner {
    struct Result: Sendable {
        var files: [URL] = []
        var unsupportedCount = 0
        var hitLimit = false
    }

    /// Safety cap so dropping a huge folder can never freeze or exhaust memory.
    static let maxFiles = 10_000

    static func scan(_ urls: [URL], limit: Int = maxFiles) -> Result {
        var result = Result()
        var seen = Set<String>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isHiddenKey, .isPackageKey, .isSymbolicLinkKey]

        func consider(_ url: URL) {
            guard result.files.count < limit else {
                result.hitLimit = true
                return
            }
            let name = url.lastPathComponent
            if name.hasPrefix(".") { return }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isHidden == true || values?.isSymbolicLink == true { return }
            guard values?.isRegularFile == true else { return }
            guard MediaFormat.isSupported(url) else {
                result.unsupportedCount += 1
                return
            }
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted {
                result.files.append(url.standardizedFileURL)
            }
        }

        for url in urls {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true, values?.isPackage != true {
                guard !url.lastPathComponent.hasPrefix(".") else { continue }
                let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )
                while let item = enumerator?.nextObject() as? URL {
                    if result.files.count >= limit {
                        result.hitLimit = true
                        break
                    }
                    let itemValues = try? item.resourceValues(forKeys: [.isDirectoryKey])
                    if itemValues?.isDirectory == true { continue }
                    consider(item)
                }
            } else {
                consider(url)
            }
        }
        result.files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return result
    }
}
