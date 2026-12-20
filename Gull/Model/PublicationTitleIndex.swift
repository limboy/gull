import Foundation

/// Older marks have a publication identifier but no title. Resolve them
/// without opening a reader, changing reading history or downloading books.
actor PublicationTitleIndex {
    static let shared = PublicationTitleIndex()

    nonisolated struct Request: Equatable {
        let keys: Set<String>
        let paths: [String]

        init(history: ReadingHistory, highlights: [String: [Highlight]], bookmarks: [String: [Bookmark]],
             paths: [String]) {
            keys = Set(highlights.keys).union(bookmarks.keys).filter {
                $0.hasPrefix("publication:") && history.books[$0] == nil
            }
            self.paths = keys.isEmpty ? [] : paths
        }
    }

    private struct Entry {
        let modified: Date
        let size: Int
        let key: String
        let title: String
    }

    private var cache: [String: Entry] = [:]

    func titles(for request: Request) -> [String: String] {
        var remaining = request.keys
        var result: [String: String] = [:]
        for path in request.paths {
            if remaining.isEmpty || Task.isCancelled { break }
            guard let entry = try? autoreleasepool(invoking: { try lookup(path) }),
                  remaining.remove(entry.key) != nil else { continue }
            result[entry.key] = entry.title
        }
        return result
    }

    private func lookup(_ path: String) throws -> Entry? {
        let url = URL(fileURLWithPath: path)
        guard let format = BookFormat(url: url), format != .pdf else { return nil }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                                                      .ubiquitousItemDownloadingStatusKey])
        guard values.isRegularFile == true, values.ubiquitousItemDownloadingStatus != .notDownloaded,
              let size = values.fileSize, size <= BookLimits.maxBookFileSize,
              let modified = values.contentModificationDate else { return nil }
        if let hit = cache[path], hit.modified == modified, hit.size == size { return hit }

        let info = try format == .epub ? EPUBParser.publication(url: url) : MOBIParser.publication(url: url)
        let key = HighlightStore.key(filePath: path, identifier: info.identifier)
        let title = info.title.isEmpty ? url.deletingPathExtension().lastPathComponent : info.title
        let entry = Entry(modified: modified, size: size, key: key, title: title)
        cache[path] = entry
        return entry
    }
}
