import Foundation

/// Plain-text ways out for highlights: a Markdown file per book (for Obsidian
/// and other plain-text notes) and a quotation with its source.
nonisolated enum HighlightExport {
    /// One TOC section's highlights, in reading order.
    struct Group: Equatable, Sendable {
        var title: String
        var highlights: [Highlight]
    }

    /// The book's highlights as Markdown: front matter, then a heading per
    /// section, each highlight a block quote followed by its note.
    static func markdown(title: String, author: String, groups: [Group], exportedAt: Date = .now) -> String {
        var lines: [String] = ["---"]
        lines.append("title: \(yamlString(title))")
        if !author.isEmpty { lines.append("author: \(yamlString(author))") }
        lines.append("highlights: \(groups.reduce(0) { $0 + $1.highlights.count })")
        let day = exportedAt.formatted(.iso8601.year().month().day())
        lines.append("exported: \(day)")
        lines.append("tags: [highlights]")
        lines.append("---")
        lines.append("")
        lines.append("# \(singleLine(title))")
        if !author.isEmpty { lines.append(""); lines.append("*\(singleLine(author))*") }

        for group in groups where !group.highlights.isEmpty {
            lines.append("")
            lines.append("## \(group.title.isEmpty ? "Highlights" : singleLine(group.title))")
            for highlight in group.highlights {
                lines.append("")
                lines.append(contentsOf: quote(highlight.text))
                if highlight.hasNote, let note = highlight.note {
                    lines.append("")
                    lines.append(contentsOf: note.trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: .newlines))
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A quotation with where it's from, for pasting into notes or messages:
    ///
    ///     “The passage.”
    ///     — Author, Book Title, Chapter
    static func citation(text: String, title: String, author: String, chapter: String?) -> String {
        let passage = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        var source = [author, title].map(singleLine).filter { !$0.isEmpty }
        if let chapter = chapter.map(singleLine), !chapter.isEmpty, chapter != singleLine(title) { source.append(chapter) }
        let quoted = "“\(passage)”"
        return source.isEmpty ? quoted : "\(quoted)\n— \(source.joined(separator: ", "))"
    }

    /// A file name for the export, without characters Finder or Obsidian reject.
    static func fileName(title: String) -> String {
        let cleaned = singleLine(title).components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|#^[]")).joined(separator: " ")
        let collapsed = cleaned.split(separator: " ").joined(separator: " ")
        return (collapsed.isEmpty ? "Highlights" : String(collapsed.prefix(120))) + " – Highlights.md"
    }

    private static func quote(_ text: String) -> [String] {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { "> " + $0 }
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func yamlString(_ text: String) -> String {
        let escaped = singleLine(text).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
