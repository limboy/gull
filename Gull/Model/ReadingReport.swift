import Foundation

/// All breakdowns use the same half-open range of local calendar days.
/// A selected book filters the charts and totals; `books` always lists every
/// book read in the period, so the list stays put while one is selected.
nonisolated struct ReadingReport {
    struct Book: Identifiable {
        let id: String
        let title: String
        var seconds: TimeInterval = 0
    }

    let dates: [Date]
    let selectedTitle: String?
    var daily: [TimeInterval]
    var hourly = Array(repeating: TimeInterval(0), count: 24)
    /// Hours of each day in `dates`, for showing one day's detail.
    var hourlyByDay: [[TimeInterval]]
    var weekdays = Array(repeating: TimeInterval(0), count: 7)
    var books: [Book] = []
    var total: TimeInterval = 0
    var earlierActivity: Date?

    var readingDays: Int { daily.count { $0 > 0 } }
    var longestStreak: Int {
        var run = 0, longest = 0
        for day in daily {
            run = day > 0 ? run + 1 : 0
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
         history: ReadingHistory) {
        func title(for key: String) -> String {
            history.books[key]?.title ?? Self.fallbackTitle(for: key)
        }
        selectedTitle = bookKey.map(title)
        // Adding days preserves the hour, so normalize each bucket separately.
        dates = (1...days).map {
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: $0 - days, to: day)!)
        }
        daily = Array(repeating: 0, count: days)
        hourlyByDay = Array(repeating: Array(repeating: 0, count: 24), count: days)
        let start = dates[0]
        let end = calendar.dateInterval(of: .day, for: day)!.end
        let dayIndices = Dictionary(uniqueKeysWithValues: dates.enumerated().map { ($1, $0) })
        for key in history.books.keys {
            let included = bookKey == nil || key == bookKey
            var book = Book(id: key, title: title(for: key))
            func add(_ seconds: TimeInterval, at date: Date) {
                guard date < end, let index = dayIndices[calendar.startOfDay(for: date)] else { return }
                book.seconds += seconds
                guard included else { return }
                let hour = calendar.component(.hour, from: date)
                daily[index] += seconds
                hourly[hour] += seconds
                hourlyByDay[index][hour] += seconds
            }

            for interval in history.books[key]?.intervals ?? [] {
                if included, interval.start < start {
                    let previous = max(interval.start, min(interval.end, start).addingTimeInterval(-0.001))
                    earlierActivity = max(earlierActivity ?? previous, previous)
                }
                var cursor = max(interval.start, start)
                let limit = min(interval.end, end)
                while cursor < limit {
                    let next = min(calendar.dateInterval(of: .hour, for: cursor)?.end ?? limit, limit)
                    guard next > cursor else { break }
                    add(next.timeIntervalSince(cursor), at: cursor)
                    cursor = next
                }
            }
            if book.seconds > 0 { books.append(book) }
        }

        for (date, seconds) in zip(dates, daily) {
            let weekday = (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
            weekdays[weekday] += seconds
            total += seconds
        }
        books.sort {
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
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
