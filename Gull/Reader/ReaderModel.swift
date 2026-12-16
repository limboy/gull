import AppKit
import Foundation
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// One table-of-contents row, flattened for the inspector list.
struct FlatTocItem: Identifiable, Hashable {
    let id: Int
    let title: String
    let level: Int
    let href: String
}

/// What the native chapter scrollbar draws: segment start offsets in document
/// units (pixels for reflowable books, page units for PDFs) plus the viewport.
struct ScrollMap: Equatable {
    struct Segment: Equatable {
        var top: Double
        var title: String
    }

    var segments: [Segment] = []
    var total: Double = 0
    var viewportTop: Double = 0
    var viewportHeight: Double = 0
}

struct FootnoteState: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var rect: CGRect
}

/// The note popover, anchored on the highlight it belongs to.
struct NoteEditorState: Equatable, Identifiable {
    let id = UUID()
    var highlightId: String
    var rect: CGRect
}

enum InspectorMode: String, CaseIterable, Identifiable {
    case toc, highlights, bookmarks, search
    var id: String { rawValue }

    var title: String {
        switch self {
        case .toc: "Contents"
        case .highlights: "Highlights"
        case .bookmarks: "Bookmarks"
        case .search: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .toc: "list.bullet"
        case .highlights: "highlighter"
        case .bookmarks: "bookmark"
        case .search: "magnifyingglass"
        }
    }
}

/// The reader state of one window: which book is open, its outline, search,
/// highlights, and the scroll map. The library window and standalone book
/// windows each own one.
@Observable
final class ReaderModel {
    enum Phase: Equatable {
        case empty
        case loading
        case reflowable
        case pdf
        case failed(String)
    }

    let isStandalone: Bool

    private(set) var filePath: String?
    private(set) var title = ""
    private(set) var phase: Phase = .empty
    private(set) var toc: [FlatTocItem] = []
    private(set) var activeTocIndex: Int?
    private(set) var scrollMap = ScrollMap()
    private(set) var highlightKey = ""
    private(set) var searchResults: [SearchIndex.Result] = []
    private(set) var isIndexing = false
    private(set) var author = ""
    /// Where each highlight starts, in scroll-map units, to file it under a TOC entry.
    private(set) var highlightOffsets: [String: Double] = [:]
    private(set) var history = NavigationHistory()
    /// Whether the Back / Forward capsule is showing (it fades a while after a jump).
    private(set) var showsNavigationHint = false
    /// The reader's place: at the top of the view, and at its bottom (for bookmarks on screen).
    private(set) var currentPosition: ReadingPosition?
    private(set) var endPosition: ReadingPosition?
    var noteEditor: NoteEditorState?

    /// The toolbar popover showing contents, highlights, or search, if any.
    var openPanel: InspectorMode?
    var searchQuery = "" { didSet { if oldValue != searchQuery { scheduleSearch() } } }
    var footnote: FootnoteState?
    var searchFocusRequest = 0


    var isPDF: Bool { phase == .pdf }
    var hasBook: Bool { phase == .reflowable || phase == .pdf }

    var highlights: [Highlight] {
        HighlightStore.shared.highlights(for: highlightKey).sorted { $0.createdAt > $1.createdAt }
    }

    var bookmarks: [Bookmark] {
        BookmarkStore.shared.bookmarks(for: highlightKey).sorted { orderKey($0.position) < orderKey($1.position) }
    }

    var currentTocTitle: String? { activeTocIndex.flatMap { toc[safe: $0]?.title } }

    @ObservationIgnored private(set) lazy var web = WebReaderController(model: self)
    @ObservationIgnored private(set) lazy var pdf = PDFReaderController(model: self)
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var chapterHrefs: [String: String] = [:]
    @ObservationIgnored private var chapterOrder: [String: Int] = [:]
    @ObservationIgnored private var chapterTitles: [String: String] = [:]
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    /// Whether the last jump was to a search result, so stepping through results
    /// keeps the place reading was left at as the one to go back to.
    @ObservationIgnored private var lastJumpWasSearch = false
    @ObservationIgnored private var searchIndex: SearchIndex?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var tocTargets: [(index: Int, top: Double)] = []
    @ObservationIgnored private var rendered = false

    init(standalone: Bool) {
        isStandalone = standalone
    }

    // MARK: Opening

    func open(_ path: String?) {
        guard path != filePath else { return }
        close()
        filePath = path
        guard let path else { phase = .empty; title = ""; return }

        let url = URL(fileURLWithPath: path)
        title = LibraryStore.shared.book(at: path)?.title ?? url.deletingPathExtension().lastPathComponent
        phase = .loading
        let isPDF = BookFormat(url: url) == .pdf

        loadTask = Task { [weak self] in
            if isPDF { await self?.openPDF(url) } else { await self?.openReflowable(url) }
        }
    }

    /// Releases the open book (its registry entry, PDF document, and index).
    func close() {
        loadTask?.cancel()
        loadTask = nil
        searchTask?.cancel()
        if let token { BookRegistry.shared.unregister(token) }
        token = nil
        rendered = false
        chapterHrefs = [:]
        chapterOrder = [:]
        chapterTitles = [:]
        author = ""
        highlightOffsets = [:]
        history.reset()
        lastJumpWasSearch = false
        hideNavigationHint()
        currentPosition = nil
        endPosition = nil
        noteEditor = nil
        toc = []
        tocTargets = []
        activeTocIndex = nil
        scrollMap = ScrollMap()
        searchIndex = nil
        searchResults = []
        footnote = nil
        highlightKey = ""
        pdf.unload()
        PositionStore.shared.flush()
    }

    private func openReflowable(_ url: URL) async {
        let token = UUID().uuidString
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(ReflowableBook, Data), Error> in
            Result {
                try BookLimits.validate(url)
                let format = BookFormat(url: url)
                let book = format == .epub
                    ? try EPUBParser.parse(url: url, token: token)
                    : try MOBIParser.parse(url: url, token: token)
                let payload = try JSONSerialization.data(withJSONObject: [
                    "chapters": book.chapters.map {
                        [
                            "id": $0.id, "href": $0.href, "html": $0.html,
                            "styleScope": $0.styleScope, "bodyClasses": $0.bodyClasses,
                        ]
                    },
                    "css": book.css,
                    "language": book.language,
                    "author": book.author,
                    "tocHrefs": Self.flatten(book.toc).map(\.href),
                ])
                return (book, payload)
            }
        }.value
        guard !Task.isCancelled, url.path == filePath else { return }

        switch result {
        case .failure(let error):
            phase = .failed(error.localizedDescription)
        case .success(let (book, payload)):
            BookRegistry.shared.register(token: token, content: payload, resources: book.resources)
            self.token = token
            chapterHrefs = Dictionary(book.chapters.map { ($0.id, $0.href) }, uniquingKeysWith: { a, _ in a })
            chapterOrder = Dictionary(book.chapters.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            toc = Self.flatten(book.toc)
            chapterTitles = Self.chapterTitles(chapters: book.chapters.map { ($0.id, $0.href) }, toc: toc)
            author = book.author
            didLoad(title: book.title, identifier: book.identifier, path: url.path)
            phase = .reflowable
            web.load(token: token, position: PositionStore.shared.position(for: url.path), highlights: highlights,
                     searchTerms: SearchIndex.terms(for: searchQuery), style: readingStyle(theme: ReaderSettings.shared.currentTheme))
            buildSearchIndex {
                SearchIndex(chapters: book.chapters.map { ($0.id, $0.href, $0.text, nil) }, toc: book.toc)
            }
        }
    }

    private func openPDF(_ url: URL) async {
        do {
            try BookLimits.validate(url)
        } catch {
            phase = .failed(error.localizedDescription); return
        }
        guard let document = PDFDocument(url: url) else {
            phase = .failed("This PDF could not be opened."); return
        }
        if document.isLocked {
            phase = .failed("This PDF is password protected."); return
        }
        guard url.path == filePath else { return }
        let metadataTitle = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let outline = PDFReaderController.outline(of: document)
        toc = Self.flatten(outline)
        author = (document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let identifier = "pdf:" + url.lastPathComponent
        didLoad(title: Self.looksIntentional(metadataTitle) ? metadataTitle! : title, identifier: identifier, path: url.path)
        phase = .pdf
        pdf.load(document: document, position: PositionStore.shared.position(for: url.path))

        // Page text for the search index is extracted off the main thread.
        let pageCount = document.pageCount
        let documentURL = url
        buildSearchIndex {
            guard let copy = PDFDocument(url: documentURL) else { return SearchIndex(chapters: [], toc: []) }
            let pages = (0..<pageCount).map { index in
                (id: "page-\(index)", href: "page-\(index)", text: copy.page(at: index)?.string ?? "",
                 title: Optional("Page \(index + 1)"))
            }
            return SearchIndex(chapters: pages, toc: outline)
        }
    }

    /// PDF titles are often junk like "Microsoft Word - draft3.doc".
    private static func looksIntentional(_ title: String?) -> Bool {
        guard let title, title.count > 2 else { return false }
        let lower = title.lowercased()
        return !lower.hasPrefix("microsoft word") && !lower.hasSuffix(".doc") && !lower.hasSuffix(".docx")
            && !lower.hasSuffix(".pdf") && lower != "untitled"
    }

    private func didLoad(title: String, identifier: String, path: String) {
        // The window shows the book's own title; the sidebar keeps the file name.
        if !title.isEmpty { self.title = title }
        let key = HighlightStore.key(filePath: path, identifier: identifier.hasPrefix("pdf:") ? nil : identifier)
        HighlightStore.shared.migrate(from: path, to: key)
        highlightKey = key
    }

    private func buildSearchIndex(_ build: @Sendable @escaping () -> SearchIndex) {
        isIndexing = true
        let path = filePath
        Task { [weak self] in
            let index = await Task.detached(priority: .utility) { build() }.value
            guard let self, self.filePath == path else { return }
            self.searchIndex = index
            self.isIndexing = false
            self.runSearch()
        }
    }

    /// The TOC title each chapter file falls under: the first entry pointing into
    /// it, else the one before it in reading order (a chapter split across files).
    nonisolated static func chapterTitles(chapters: [(id: String, href: String)], toc: [FlatTocItem]) -> [String: String] {
        var firstTitle: [String: String] = [:]
        for item in toc {
            let path = BookPath.splitFragment(item.href).path
            if firstTitle[path] == nil { firstTitle[path] = item.title }
        }
        var result: [String: String] = [:]
        var current = ""
        for chapter in chapters {
            if let title = firstTitle[chapter.href] { current = title }
            result[chapter.id] = current
        }
        return result
    }

    nonisolated static func flatten(_ items: [TocItem]) -> [FlatTocItem] {
        var output: [FlatTocItem] = []
        func walk(_ items: [TocItem], level: Int) {
            for item in items {
                output.append(FlatTocItem(id: output.count, title: item.title, level: min(level, 3), href: item.href))
                walk(item.children, level: level + 1)
            }
        }
        walk(items, level: 1)
        return output
    }

    // MARK: Navigation

    func goToToc(_ item: FlatTocItem) {
        recordJump()
        switch phase {
        case .reflowable: web.scrollToHref(item.href)
        case .pdf: pdf.go(toHref: item.href)
        default: return
        }
        activeTocIndex = item.id
    }

    /// A click or drag on the chapter scrollbar starts: the place it leaves can be gone back to.
    func scrollbarJumpBegan() { recordJump() }

    func scrollTo(offset: Double) {
        switch phase {
        case .reflowable: web.scrollTo(offset: offset)
        case .pdf: pdf.scrollTo(unit: offset)
        default: break
        }
    }

    // MARK: Web reader events

    func readerRendered() {
        rendered = true
    }

    // MARK: History

    /// Records the current place before a jump (TOC, search, highlight, link, bookmark).
    private func recordJump(search: Bool = false, from position: ReadingPosition? = nil) {
        defer { lastJumpWasSearch = search }
        if search && lastJumpWasSearch { return }
        guard let position = position ?? currentPosition else { return }
        history.recordJump(from: position)
        flashNavigationHint()
    }

    /// A link inside the book was followed.
    func readerJumped(from position: ReadingPosition) {
        recordJump(from: position)
    }

    var canGoBack: Bool { hasBook && history.canGoBack }
    var canGoForward: Bool { hasBook && history.canGoForward }

    func goBack() {
        guard let current = currentPosition, let target = history.goBack(from: current) else { return }
        lastJumpWasSearch = false
        go(to: target)
        flashNavigationHint()
    }

    func goForward() {
        guard let current = currentPosition, let target = history.goForward(from: current) else { return }
        lastJumpWasSearch = false
        go(to: target)
        flashNavigationHint()
    }

    private func go(to position: ReadingPosition) {
        switch phase {
        case .reflowable: web.go(to: position)
        case .pdf: pdf.go(to: position)
        default: break
        }
    }

    /// Shows the Back / Forward capsule, then fades it after a while unless the pointer is on it.
    func flashNavigationHint() {
        guard history.canGoBack || history.canGoForward else { hideNavigationHint(); return }
        showsNavigationHint = true
        scheduleHintHide()
    }

    func navigationHintHovered(_ hovering: Bool) {
        if hovering { hintTask?.cancel() } else if showsNavigationHint { scheduleHintHide() }
    }

    func hideNavigationHint() {
        hintTask?.cancel()
        if showsNavigationHint { showsNavigationHint = false }
    }

    private func scheduleHintHide() {
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.showsNavigationHint = false
        }
    }

    // MARK: Bookmarks

    /// Reading order for a position: chapter, then how far into it.
    private func orderKey(_ position: ReadingPosition) -> Double {
        if let chapterId = position.chapterId, let index = chapterOrder[chapterId] {
            return Double(index) + min(0.999_999, max(0, position.ratio ?? 0))
        }
        if position.chapterId == PDFReaderController.pdfUnitMarker, let unit = position.ratio { return unit }
        return position.progress * Double(max(chapterOrder.count, 1))
    }

    /// Bookmarks that fall on the page or screen showing.
    var visibleBookmarks: [Bookmark] {
        guard let top = currentPosition, let bottom = endPosition else { return [] }
        let low = orderKey(top)
        let high = max(orderKey(bottom), low)
        return bookmarks.filter {
            let key = orderKey($0.position)
            return key >= low - 0.000_001 && key <= high
        }
    }

    /// ⌘B: removes the bookmarks on screen, or adds one where the view starts.
    func toggleBookmark() {
        guard hasBook, !highlightKey.isEmpty else { return }
        let visible = visibleBookmarks
        if !visible.isEmpty {
            BookmarkStore.shared.remove(Set(visible.map(\.id)), key: highlightKey)
            return
        }
        guard let position = currentPosition else { return }
        let key = highlightKey
        let chapter = currentTocTitle ?? ""
        let save = { (snippet: String) in
            BookmarkStore.shared.add(Bookmark(id: UUID().uuidString, position: position, chapterTitle: chapter,
                                              snippet: snippet, createdAt: Date.now.timeIntervalSince1970 * 1000),
                                     key: key)
        }
        switch phase {
        case .reflowable: web.snippetAtTop { save($0) }
        case .pdf: save(pdf.snippet(at: position))
        default: break
        }
    }

    func openBookmark(_ bookmark: Bookmark) {
        recordJump()
        go(to: bookmark.position)
    }

    func removeBookmark(_ bookmark: Bookmark) {
        BookmarkStore.shared.remove([bookmark.id], key: highlightKey)
    }

    // MARK: Web reader layout

    func readerLayout(height: Double, viewport: Double, targets: [(index: Int, top: Double)], chapters: [(id: String, top: Double)],
                      highlightOffsets: [String: Double]) {
        if highlightOffsets != self.highlightOffsets { self.highlightOffsets = highlightOffsets }
        tocTargets = targets
        var segments: [ScrollMap.Segment]
        if !targets.isEmpty {
            segments = targets.sorted { $0.top < $1.top }.map { .init(top: $0.top, title: toc[safe: $0.index]?.title ?? "") }
        } else {
            let titles = Dictionary(toc.map { (BookPath.splitFragment($0.href).path, $0.title) }, uniquingKeysWith: { a, _ in a })
            segments = chapters.map { .init(top: $0.top, title: chapterHrefs[$0.id].flatMap { titles[$0] } ?? "") }
        }
        scrollMap.segments = segments
        scrollMap.total = height
        scrollMap.viewportHeight = viewport
        updateActiveToc()
    }

    func readerScrolled(top: Double, height: Double, viewport: Double, position: ReadingPosition, end: ReadingPosition) {
        scrollMap.viewportTop = top
        scrollMap.total = height
        scrollMap.viewportHeight = viewport
        updateActiveToc()
        guard rendered else { return }
        if position != currentPosition { currentPosition = position }
        if end != endPosition { endPosition = end }
        if let filePath { PositionStore.shared.setPosition(position, for: filePath) }
    }

    /// The active entry is the last one (in TOC order) whose target has scrolled past the top,
    /// or, in pages, the last one on the spread showing.
    private func updateActiveToc() {
        guard let first = tocTargets.first else { return }
        let threshold = layout.paginated && phase == .reflowable
            ? scrollMap.viewportTop + scrollMap.viewportHeight - 1
            : scrollMap.viewportTop + 60
        var active = first.index
        for target in tocTargets where target.top <= threshold { active = target.index }
        if active != activeTocIndex { activeTocIndex = active }
    }

    // MARK: PDF reader events

    func pdfScrolled(map: ScrollMap, activeToc: Int?, position: ReadingPosition) {
        if map != scrollMap { scrollMap = map }
        if activeToc != activeTocIndex { activeTocIndex = activeToc }
        if position != currentPosition { currentPosition = position }
        let end = ReadingPosition(progress: position.progress, chapterId: position.chapterId,
                                  ratio: map.viewportTop + map.viewportHeight)
        if end != endPosition { endPosition = end }
    }

    /// PDF outline entries' places, for filing highlights and bookmarks under them.
    func pdfTocTargets(_ targets: [(index: Int, top: Double)]) {
        tocTargets = targets.sorted { $0.top < $1.top }
    }

    func pdfHighlightOffsets(_ offsets: [String: Double]) {
        if offsets != highlightOffsets { highlightOffsets = offsets }
    }

    // MARK: Search

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.runSearch()
        }
    }

    private func runSearch() {
        let terms = SearchIndex.terms(for: searchQuery)
        searchResults = searchIndex?.matches(for: searchQuery) ?? []
        switch phase {
        case .reflowable: web.setSearchTerms(terms)
        case .pdf: pdf.setSearchTerms(terms)
        default: break
        }
    }

    var searchStatus: String? {
        guard hasBook else { return "Open a book to search." }
        let normalized = SearchIndex.normalize(searchQuery)
        if normalized.isEmpty { return "Type to search in the current book." }
        if normalized.count < SearchIndex.minQueryLength { return "Enter at least \(SearchIndex.minQueryLength) characters." }
        if isIndexing { return "Indexing…" }
        if searchResults.isEmpty { return "No matches for “\(normalized)”." }
        return nil
    }

    func openSearchResult(_ result: SearchIndex.Result) {
        recordJump(search: true)
        switch phase {
        case .reflowable: web.jumpToSearchResult(result)
        case .pdf: pdf.jumpToSearchResult(result)
        default: return
        }
        if let index = toc.firstIndex(where: { $0.href == result.href }) { activeTocIndex = index }
    }

    func focusSearch() {
        openPanel = .search
        searchFocusRequest += 1
    }

    /// Opens search with `text` (whitespace collapsed) as the query.
    func searchInBook(_ text: String) {
        let query = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !query.isEmpty else { return }
        searchQuery = query
        focusSearch()
    }

    func lookUpSelection() {
        switch phase {
        case .reflowable: web.lookUpSelection()
        case .pdf: pdf.lookUpSelection()
        default: break
        }
    }

    // MARK: Highlights

    /// The color new highlights get: the last one picked.
    var highlightColor: HighlightColor {
        get {
            access(keyPath: \.highlightColor)
            return UserDefaults.standard.string(forKey: "highlightColor").flatMap(HighlightColor.init(rawValue:)) ?? .yellow
        }
        set {
            withMutation(keyPath: \.highlightColor) {
                UserDefaults.standard.set(newValue.rawValue, forKey: "highlightColor")
            }
        }
    }

    func highlightSelection(color: HighlightColor? = nil) {
        if let color { highlightColor = color }
        switch phase {
        case .reflowable: web.highlightSelection(color: highlightColor)
        case .pdf: pdf.highlightSelection(color: highlightColor)
        default: break
        }
    }

    func addHighlight(_ highlight: Highlight, replacing removed: [String], offset: Double? = nil) {
        guard !highlightKey.isEmpty else { return }
        HighlightStore.shared.add(highlight, replacing: removed, key: highlightKey)
        if let offset { highlightOffsets[highlight.id] = offset }
    }

    func highlight(_ id: String) -> Highlight? { HighlightStore.shared.highlight(id, key: highlightKey) }

    func setHighlightColor(_ id: String, _ color: HighlightColor) {
        guard !highlightKey.isEmpty else { return }
        highlightColor = color
        HighlightStore.shared.setColor(color, for: id, key: highlightKey)
        refreshHighlight(id)
    }

    func setHighlightNote(_ id: String, _ note: String) {
        guard !highlightKey.isEmpty else { return }
        HighlightStore.shared.setNote(note, for: id, key: highlightKey)
        refreshHighlight(id)
    }

    private func refreshHighlight(_ id: String) {
        guard let highlight = highlight(id) else { return }
        switch phase {
        case .reflowable: web.updateHighlight(highlight)
        case .pdf: pdf.updateHighlight(highlight)
        default: break
        }
    }

    /// Opens the note popover on a highlight in the page.
    func editNote(_ id: String) {
        openPanel = nil
        footnote = nil
        switch phase {
        case .reflowable:
            web.highlightRect(id) { [weak self] rect in
                guard let self else { return }
                noteEditor = NoteEditorState(highlightId: id, rect: rect ?? CGRect(x: 40, y: 40, width: 1, height: 1))
            }
        case .pdf:
            noteEditor = NoteEditorState(highlightId: id, rect: pdf.highlightRect(id) ?? CGRect(x: 40, y: 40, width: 1, height: 1))
        default: break
        }
    }

    // MARK: Sections and citations

    /// The TOC entry at a scroll-map offset: the last whose target starts at or before it.
    func tocTitle(atOffset offset: Double) -> String? {
        var title: String?
        for target in tocTargets.sorted(by: { $0.top < $1.top }) where target.top <= offset + 1 {
            title = toc[safe: target.index]?.title
        }
        return title ?? tocTargets.min(by: { $0.top < $1.top }).flatMap { toc[safe: $0.index]?.title }
    }

    /// The section a highlight belongs to, by where it sits, else by its chapter file.
    func sectionTitle(for highlight: Highlight) -> String {
        if let offset = highlightOffsets[highlight.id], !tocTargets.isEmpty, let title = tocTitle(atOffset: offset) {
            return title
        }
        return sectionTitle(chapterId: highlight.chapterId, offset: nil)
    }

    func sectionTitle(chapterId: String?, offset: Double?) -> String {
        if let offset, !tocTargets.isEmpty, let title = tocTitle(atOffset: offset) { return title }
        guard let chapterId else { return "" }
        if let title = chapterTitles[chapterId] { return title }
        if chapterId.hasPrefix("page-"), let page = Int(chapterId.dropFirst(5)) {
            return tocTitle(atOffset: Double(page)) ?? "Page \(page + 1)"
        }
        return ""
    }

    /// Highlights by TOC section, in reading order.
    var highlightGroups: [HighlightExport.Group] {
        let sorted = HighlightStore.shared.highlights(for: highlightKey).sorted { a, b in
            let keyA = readingOrder(a), keyB = readingOrder(b)
            return keyA != keyB ? keyA < keyB : a.start < b.start
        }
        var groups: [HighlightExport.Group] = []
        for highlight in sorted {
            let title = sectionTitle(for: highlight)
            if groups.last?.title == title { groups[groups.count - 1].highlights.append(highlight) } else {
                groups.append(.init(title: title, highlights: [highlight]))
            }
        }
        return groups
    }

    private func readingOrder(_ highlight: Highlight) -> Double {
        if let offset = highlightOffsets[highlight.id] { return offset }
        if highlight.chapterId.hasPrefix("page-"), let page = Int(highlight.chapterId.dropFirst(5)) { return Double(page) }
        // Off screen and not yet measured: after everything measured, in chapter order.
        return 1e12 + Double(chapterOrder[highlight.chapterId] ?? 0) * 1e6 + Double(highlight.start)
    }

    func copyWithCitation(text: String, chapterId: String?, offset: Double?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let citation = HighlightExport.citation(text: trimmed, title: title, author: author,
                                                chapter: sectionTitle(chapterId: chapterId, offset: offset))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(citation, forType: .string)
    }

    func copyWithCitation(_ highlight: Highlight) {
        let citation = HighlightExport.citation(text: highlight.text, title: title, author: author,
                                                chapter: sectionTitle(for: highlight))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(citation, forType: .string)
    }

    var highlightsMarkdown: String {
        HighlightExport.markdown(title: title, author: author, groups: highlightGroups)
    }

    func exportHighlights(window: NSWindow?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = HighlightExport.fileName(title: title)
        panel.canCreateDirectories = true
        let markdown = highlightsMarkdown
        let handler = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(markdown.utf8).write(to: url, options: .atomic)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) } else { panel.begin(completionHandler: handler) }
    }

    func copyHighlightsMarkdown() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(highlightsMarkdown, forType: .string)
    }

    func repairHighlights(_ repaired: [Highlight]) {
        guard !highlightKey.isEmpty else { return }
        HighlightStore.shared.update(repaired, key: highlightKey)
    }

    func removeHighlight(_ id: String) {
        guard !highlightKey.isEmpty else { return }
        if noteEditor?.highlightId == id { noteEditor = nil }
        HighlightStore.shared.remove(id, key: highlightKey)
        switch phase {
        case .reflowable: web.removeHighlight(id)
        case .pdf: pdf.removeHighlight(id)
        default: break
        }
    }

    func openHighlight(_ highlight: Highlight) {
        recordJump()
        switch phase {
        case .reflowable: web.jumpToHighlight(highlight)
        case .pdf: pdf.jumpToHighlight(highlight)
        default: break
        }
    }

    // MARK: Style

    /// The typography for this book: the global settings with its own overrides on top.
    var layout: BookLayout {
        ReaderSettings.shared.layout.applying(BookSettingsStore.shared.overrides(for: highlightKey))
    }

    func readingStyle(theme: ReaderTheme) -> ReadingStyle {
        ReaderSettings.style(layout: layout, theme: theme)
    }

    /// Whether typography edits apply to this book only.
    var usesBookSettings: Bool {
        get { BookSettingsStore.shared.isEnabled(for: highlightKey) }
        set { BookSettingsStore.shared.setEnabled(newValue, for: highlightKey) }
    }

    /// A binding for one typography setting that reads this book's value and
    /// writes to the book's overrides in "This Book Only" mode, else to the global setting.
    func layoutBinding<Value: Equatable>(_ global: ReferenceWritableKeyPath<ReaderSettings, Value>,
                                         _ local: WritableKeyPath<LayoutOverrides, Value?>,
                                         _ effective: KeyPath<BookLayout, Value>) -> Binding<Value> {
        Binding(
            get: { [weak self] in self?.layout[keyPath: effective] ?? ReaderSettings.shared[keyPath: global] },
            set: { [weak self] value in self?.setLayout(value, global, local) })
    }

    func setLayout<Value: Equatable>(_ value: Value, _ global: ReferenceWritableKeyPath<ReaderSettings, Value>,
                                     _ local: WritableKeyPath<LayoutOverrides, Value?>) {
        if usesBookSettings {
            // A value equal to the global one is no difference, so the book keeps following it.
            let matchesGlobal = ReaderSettings.shared[keyPath: global] == value
            BookSettingsStore.shared.update(highlightKey) { $0[keyPath: local] = matchesGlobal ? nil : value }
        } else {
            ReaderSettings.shared[keyPath: global] = value
        }
    }

    func stepFontSize(_ direction: Int) {
        setLayout(ReaderSettings.steppedFontSize(layout.fontSize, direction), \.fontSize, \.fontSize)
    }

    func toggleFullWidth() { setLayout(!layout.fullWidth, \.fullWidth, \.fullWidth) }
    func togglePaginated() { setLayout(!layout.paginated, \.paginated, \.paginated) }

    func applySettings(_ settings: ReaderSettings, theme: ReaderTheme) {
        web.apply(style: readingStyle(theme: theme), hideScrollbar: settings.chapterScrollbar)
        pdf.apply(zoom: settings.pdfZoom)
        pdf.apply(background: theme.background)
        pdf.setScrollerHidden(settings.chapterScrollbar)
    }
}
