import Foundation
import Observation

/// A place in a book the reader marked to come back to (⌘B).
nonisolated struct Bookmark: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var position: ReadingPosition
    /// The TOC entry it falls under, when it was made.
    var chapterTitle: String
    /// The first words on screen, when it was made.
    var snippet: String
    var createdAt: Double
}

/// Bookmarks for every book, under the same key as its highlights.
@Observable
final class BookmarkStore {
    static let shared = BookmarkStore()

    private(set) var byBook: [String: [Bookmark]] = [:]
    @ObservationIgnored private lazy var saver = DebouncedSaver { [weak self] in
        guard let self else { return }
        Storage.save(byBook, to: "bookmarks.json")
    }

    private init() {
        byBook = Storage.load([String: [Bookmark]].self, from: "bookmarks.json") ?? [:]
    }

    func bookmarks(for key: String) -> [Bookmark] { byBook[key] ?? [] }

    func add(_ bookmark: Bookmark, key: String) {
        byBook[key, default: []].append(bookmark)
        saver.schedule()
    }

    func remove(_ ids: Set<String>, key: String) {
        byBook[key]?.removeAll { ids.contains($0.id) }
        if byBook[key]?.isEmpty == true { byBook[key] = nil }
        saver.schedule()
    }

    func flush() { saver.flush() }
}

/// Where the reader has jumped from, for Go Back / Go Forward (⌘[ / ⌘]). A
/// jump records the place it left; going back records the place it left on
/// the forward stack, as a browser does.
nonisolated struct NavigationHistory: Equatable, Sendable {
    private(set) var back: [ReadingPosition] = []
    private(set) var forward: [ReadingPosition] = []
    static let limit = 50

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    /// Records `from` before a jump. A new jump forgets the forward path.
    mutating func recordJump(from position: ReadingPosition) {
        if let last = back.last, Self.isSamePlace(last, position) {
            forward.removeAll()
            return
        }
        back.append(position)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
    }

    /// The place to return to, recording `current` so Forward can come back.
    mutating func goBack(from current: ReadingPosition) -> ReadingPosition? {
        guard let target = back.popLast() else { return nil }
        forward.append(current)
        return target
    }

    mutating func goForward(from current: ReadingPosition) -> ReadingPosition? {
        guard let target = forward.popLast() else { return nil }
        back.append(current)
        return target
    }

    mutating func reset() {
        back.removeAll()
        forward.removeAll()
    }

    /// Two positions close enough that jumping between them isn't worth a step.
    static func isSamePlace(_ a: ReadingPosition, _ b: ReadingPosition) -> Bool {
        if let chapterA = a.chapterId, let chapterB = b.chapterId {
            return chapterA == chapterB && abs((a.ratio ?? 0) - (b.ratio ?? 0)) < 0.002
        }
        return abs(a.progress - b.progress) < 0.0005
    }
}
