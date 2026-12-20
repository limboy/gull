import AppKit
import Observation

/// Like highlights, time follows the publication ID where available. Only
/// foreground intervals and book titles are kept, never input events.
nonisolated struct ReadingHistory: Codable {
    struct Book: Codable {
        var title: String
        var intervals: [DateInterval] = []

        mutating func append(_ interval: DateInterval, title: String) {
            self.title = title
            if let last = intervals.indices.last, intervals[last].end == interval.start {
                intervals[last].end = interval.end
            } else {
                intervals.append(interval)
            }
        }
    }

    private(set) var books: [String: Book] = [:]

    mutating func record(key: String, title: String, interval: DateInterval) {
        guard interval.duration > 0 else { return }
        books[key, default: Book(title: title)].append(interval, title: title)
    }
}

/// Checkpoints split a long read for persistence. A gesture after an idle
/// period starts a fresh interval without crediting the gap.
nonisolated struct ReadingClock {
    static let idleLimit: TimeInterval = 5 * 60
    private var cursor: Date
    private var lastInput: Date

    init(start: Date) {
        cursor = start
        lastInput = start
    }

    mutating func advance(to now: Date, input: Bool = false) -> DateInterval? {
        // If wall time moved back, keep the last credited boundary and
        // don't let an input timestamp in the future extend the idle limit.
        lastInput = min(lastInput, now)
        // A scroll can generate many events. Extend the deadline without
        // mutating history until a checkpoint or a break in activity.
        if input, !isIdle(at: now) {
            lastInput = now
            return nil
        }
        let start = cursor
        let end = min(now, lastInput.addingTimeInterval(Self.idleLimit))
        cursor = max(cursor, now)
        if input { lastInput = now }
        guard end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    func isIdle(at now: Date) -> Bool {
        now.timeIntervalSince(lastInput) >= Self.idleLimit
    }
}

/// Only the key reader can own the clock, even with several books open.
@Observable
final class ReadingTracker {
    static let shared = ReadingTracker(
        history: Storage.load(ReadingHistory.self, from: "reading-history.json") ?? ReadingHistory(),
        persist: { Storage.save($0, to: "reading-history.json") })
    private(set) var history: ReadingHistory
    private let persist: (ReadingHistory) -> Void

    @ObservationIgnored private var waitingForInput = false
    @ObservationIgnored private var clock: ReadingClock?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var checkpoint: Task<Void, Never>?
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var title = ""
    @ObservationIgnored private var dirty = false

    init(history: ReadingHistory, persist: @escaping (ReadingHistory) -> Void) {
        self.history = history
        self.persist = persist
    }

    func start(key: String, title: String, at now: Date = .now) {
        if self.key == key {
            self.title = title
            return
        }
        stop(at: now)
        self.key = key
        self.title = title
        if !waitingForInput {
            clock = ReadingClock(start: now)
            scheduleCheckpoints()
        }
        let events: NSEvent.EventTypeMask = [.scrollWheel, .keyDown, .leftMouseDown, .rightMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            if event.window?.isKeyWindow == true { self?.recordInput() }
            return event
        }
    }

    /// A display waking or a window regaining focus doesn't establish that
    /// the reader returned. Keep this requirement through any focus changes.
    func suspend(at now: Date = .now) {
        stop(at: now)
        waitingForInput = true
    }

    func stop(at now: Date = .now) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        checkpoint?.cancel()
        checkpoint = nil
        advance(to: now)
        clock = nil
        key = nil
        save()
    }

    func recordInput(at now: Date = .now) {
        guard key != nil else { return }
        if waitingForInput {
            waitingForInput = false
            clock = ReadingClock(start: now)
        } else {
            advance(to: now, input: true)
        }
        if checkpoint == nil { scheduleCheckpoints() }
    }

    private func advance(to now: Date, input: Bool = false) {
        if let key, let interval = clock?.advance(to: now, input: input) {
            history.record(key: key, title: title, interval: interval)
            dirty = true
        }
    }

    private func scheduleCheckpoints() {
        checkpoint = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let now = Date.now
                advance(to: now)
                save()
                if clock?.isIdle(at: now) == true {
                    checkpoint = nil
                    return
                }
            }
        }
    }

    private func save() {
        guard dirty else { return }
        persist(history)
        dirty = false
    }
}
