import Foundation

nonisolated struct ReadingTotals: Equatable {
    var seconds: TimeInterval = 0
    var highlights = 0
    var bookmarks = 0

    mutating func add(_ other: Self) {
        seconds += other.seconds
        highlights += other.highlights
        bookmarks += other.bookmarks
    }
}

/// All breakdowns use the same half-open range of local calendar days.
/// Mark timestamps in Gull's existing stores are Unix milliseconds.
nonisolated struct ReadingReport {
    struct Book: Identifiable {
        let id: String
        let title: String
        var totals = ReadingTotals()
    }

    let dates: [Date]
    let selectedTitle: String?
    var daily: [ReadingTotals]
    var hourly = Array(repeating: ReadingTotals(), count: 24)
    var weekdays = Array(repeating: ReadingTotals(), count: 7)
    var books: [Book] = []
    var total = ReadingTotals()
    var earlierActivity: Date?

    var readingDays: Int { daily.count { $0.seconds > 0 } }
    var longestStreak: Int {
        var run = 0, longest = 0
        for day in daily {
            run = day.seconds > 0 ? run + 1 : 0
            longest = max(run, longest)
        }
        return longest
    }

    /// Compare the same local hour on both days. When midnight is skipped,
    /// counting from 01:00 to 00:00 can put a date in the wrong period.
    static func periodOffset(containing date: Date, today: Date, days: Int, calendar: Calendar = .current) -> Int {
        func noon(_ day: Date) -> Date {
            calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day)!
        }
        let distance = calendar.dateComponents([.day], from: noon(date), to: noon(today)).day!
        return max(0, distance) / days * days
    }

    init(ending day: Date, days: Int, calendar: Calendar = .current, bookKey: String? = nil,
         history: ReadingHistory, highlights: [String: [Highlight]], bookmarks: [String: [Bookmark]],
         libraryTitles: [String: String] = [:]) {
        func title(for key: String) -> String {
            history.books[key]?.title ?? libraryTitles[key] ?? Self.fallbackTitle(for: key)
        }
        selectedTitle = bookKey.map(title)
        // Adding days preserves the hour, so normalize each bucket separately.
        dates = (1...days).map {
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: $0 - days, to: day)!)
        }
        daily = Array(repeating: ReadingTotals(), count: days)
        let start = dates[0]
        let end = calendar.dateInterval(of: .day, for: day)!.end
        let dayIndices = Dictionary(uniqueKeysWithValues: dates.enumerated().map { ($1, $0) })
        let keys = Set(history.books.keys).union(highlights.keys).union(bookmarks.keys)

        for key in keys where bookKey == nil || key == bookKey {
            var book = Book(id: key, title: title(for: key))
            func add(_ values: ReadingTotals, at date: Date) {
                if date < start {
                    earlierActivity = max(earlierActivity ?? date, date)
                    return
                }
                guard date < end, let index = dayIndices[calendar.startOfDay(for: date)] else { return }
                daily[index].add(values)
                hourly[calendar.component(.hour, from: date)].add(values)
                book.totals.add(values)
            }

            for interval in history.books[key]?.intervals ?? [] {
                if interval.start < start {
                    let previous = max(interval.start, min(interval.end, start).addingTimeInterval(-0.001))
                    earlierActivity = max(earlierActivity ?? previous, previous)
                }
                var cursor = max(interval.start, start)
                let limit = min(interval.end, end)
                while cursor < limit {
                    let next = min(calendar.dateInterval(of: .hour, for: cursor)?.end ?? limit, limit)
                    guard next > cursor else { break }
                    add(ReadingTotals(seconds: next.timeIntervalSince(cursor)), at: cursor)
                    cursor = next
                }
            }
            for highlight in highlights[key] ?? [] {
                add(ReadingTotals(highlights: 1), at: Date(timeIntervalSince1970: highlight.createdAt / 1000))
            }
            for bookmark in bookmarks[key] ?? [] {
                add(ReadingTotals(bookmarks: 1), at: Date(timeIntervalSince1970: bookmark.createdAt / 1000))
            }
            if book.totals != ReadingTotals() { books.append(book) }
        }

        for (date, values) in zip(dates, daily) {
            let weekday = (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
            weekdays[weekday].add(values)
            total.add(values)
        }
        books.sort {
            if $0.totals.seconds != $1.totals.seconds { return $0.totals.seconds > $1.totals.seconds }
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    // The original file may no longer be in the library.
    static func fallbackTitle(for key: String) -> String {
        if key.hasPrefix("publication:") { return "Book · " + key.dropFirst("publication:".count) }
        return URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
    }
}
