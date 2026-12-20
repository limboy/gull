import Foundation
import Testing
@testable import Gull

@Suite struct ReadingActivityTests {
    private let start = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        return calendar
    }

    @Test func idleCutoffAndResume() {
        var clock = ReadingClock(start: start)
        #expect(clock.advance(to: start + 30)?.duration == 30)
        #expect(clock.advance(to: start + 90, input: true) == nil)
        #expect(clock.advance(to: start + 500) == DateInterval(start: start + 30, end: start + 390))
        #expect(clock.advance(to: start + 600) == nil)
        #expect(clock.advance(to: start + 700, input: true) == nil)
        #expect(clock.advance(to: start + 721) == DateInterval(start: start + 700, end: start + 721))
    }

    @Test func inputBeforeNextCheckpointDoesNotCreditIdleTime() {
        var clock = ReadingClock(start: start)
        #expect(clock.advance(to: start + 310, input: true)?.duration == 300)
        #expect(clock.advance(to: start + 320)?.duration == 10)
    }

    @Test func checkpointsMergeAndPersistWithoutFillingBreaks() throws {
        var history = ReadingHistory()
        for offset in [0, 30, 60, 300] {
            history.record(key: "a", title: "A", interval: DateInterval(start: start + Double(offset), duration: 30))
        }
        let data = try JSONEncoder().encode(history)
        let copy = try JSONDecoder().decode(ReadingHistory.self, from: data)
        #expect(copy.books["a"]?.intervals.map(\.duration) == [90, 30])
    }

    @Test func calendarBoundariesAndBreakdowns() {
        var history = ReadingHistory()
        history.record(key: "a", title: "A", interval: DateInterval(start: start - 600, duration: 1200))
        history.record(key: "b", title: "B", interval: DateInterval(start: start + 86400 - 600, duration: 1800))
        let report = ReadingReport(ending: start + 86400, days: 3, calendar: calendar,
                                   history: history, highlights: [:], bookmarks: [:])
        #expect(report.daily.map(\.seconds) == [600, 1200, 1200])
        #expect(report.total.seconds == 3000)
        #expect(report.hourly[0].seconds == 1800)
        #expect(report.hourly[23].seconds == 1200)
        #expect(report.weekdays.map(\.seconds) == [0, 600, 1200, 1200, 0, 0, 0])
        #expect(report.books.map(\.id) == ["b", "a"])
        #expect(report.longestStreak == 3)
        let filtered = ReadingReport(ending: start, days: 1, calendar: calendar, bookKey: "a",
                                     history: history, highlights: [:], bookmarks: [:])
        #expect(filtered.total.seconds == 600)
        #expect(filtered.readingDays == 1)
        #expect(filtered.earlierActivity! < start)
    }

    @Test func savedMarksUseMillisecondsAndDoNotInventReadingTime() {
        let marks = [-1.0, 0, 86400].map { offset in
            Highlight(id: String(offset), chapterId: "", start: 0, end: 1, text: "x",
                      createdAt: (start + offset).timeIntervalSince1970 * 1000)
        }
        let bookmark = Bookmark(id: "b", position: ReadingPosition(progress: 0), chapterTitle: "", snippet: "",
                                createdAt: (start + 43200).timeIntervalSince1970 * 1000)
        let report = ReadingReport(ending: start, days: 1, calendar: calendar, history: ReadingHistory(),
                                   highlights: ["/Book.pdf": marks], bookmarks: ["/Book.pdf": [bookmark]])
        #expect(report.total == ReadingTotals(highlights: 1, bookmarks: 1))
        #expect(report.hourly[0].highlights == 1)
        #expect(report.hourly[12].bookmarks == 1)
        #expect(report.books.first?.title == "Book")
        #expect(report.earlierActivity == start - 1)
        #expect(report.readingDays == 0)
        #expect(report.longestStreak == 0)
    }

    @Test func repeatedHourAndMissingHour() throws {
        var local = calendar
        local.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        for (month, day, hours) in [(3, 9, 23), (11, 2, 25)] {
            let midnight = try #require(local.date(from: DateComponents(year: 2025, month: month, day: day)))
            var history = ReadingHistory()
            history.record(key: "a", title: "A", interval: DateInterval(start: midnight - 60, duration: 26 * 3600))
            let report = ReadingReport(ending: midnight, days: 1, calendar: local,
                                       history: history, highlights: [:], bookmarks: [:])
            #expect(report.total.seconds == Double(hours * 3600))
            #expect(report.hourly[1].seconds == (hours == 25 ? 7200 : 3600))
            #expect(report.hourly[2].seconds == (hours == 23 ? 0 : 3600))
        }
    }

    @Test func clockMovingBackDoesNotRecountOrExtendIdleTime() {
        var clock = ReadingClock(start: start)
        #expect(clock.advance(to: start + 60)?.duration == 60)
        #expect(clock.advance(to: start + 30) == nil)
        #expect(clock.advance(to: start + 75) == DateInterval(start: start + 60, end: start + 75))
        #expect(clock.advance(to: start - 600) == nil)
        #expect(clock.isIdle(at: start - 300))
        #expect(clock.advance(to: start + 90) == nil)
        #expect(clock.advance(to: start + 100, input: true) == nil)
        #expect(clock.advance(to: start + 130)?.duration == 30)
    }

    @MainActor @Test func redundantStartsPreserveIdleDeadlineAndBookChangesFlushOnce() {
        var saves = 0
        let tracker = ReadingTracker(history: ReadingHistory()) { _ in saves += 1 }
        tracker.start(key: "a", title: "A", at: start)
        tracker.start(key: "a", title: "New title", at: start + 40)
        tracker.start(key: "a", title: "New title", at: start + 500)
        #expect(saves == 0)
        tracker.start(key: "b", title: "B", at: start + 600)
        #expect(saves == 1)
        #expect(tracker.history.books["a"]?.title == "New title")
        #expect(tracker.history.books["a"]?.intervals == [DateInterval(start: start, duration: 300)])
        tracker.stop(at: start + 630)
        tracker.stop(at: start + 640)
        #expect(saves == 2)
        #expect(tracker.history.books["b"]?.intervals == [DateInterval(start: start + 600, duration: 30)])
    }

    @MainActor @Test func wakeAndRefocusWaitForInput() {
        let tracker = ReadingTracker(history: ReadingHistory()) { _ in }
        tracker.start(key: "a", title: "A", at: start)
        tracker.suspend(at: start + 45)
        tracker.suspend(at: start + 46)
        tracker.start(key: "a", title: "A", at: start + 600)
        tracker.start(key: "a", title: "A", at: start + 601)
        tracker.stop(at: start + 1200)
        #expect(tracker.history.books["a"]?.intervals.map(\.duration) == [45])
        tracker.start(key: "a", title: "A", at: start + 1300)
        tracker.recordInput(at: start + 1400)
        tracker.stop(at: start + 1420)
        #expect(tracker.history.books["a"]?.intervals.last == DateInterval(start: start + 1400, duration: 20))
        tracker.start(key: "a", title: "A", at: start + 1500)
        tracker.stop(at: start + 1510)
        #expect(tracker.history.books["a"]?.intervals.map(\.duration) == [45, 20, 10])
    }

    @Test func skippedMidnightPreservesEarlierDaysAndPeriodNavigation() throws {
        var local = calendar
        local.timeZone = try #require(TimeZone(identifier: "America/Havana"))
        func date(_ day: Int, hour: Int = 12) -> Date {
            local.date(from: DateComponents(year: 2025, month: 3, day: day, hour: hour))!
        }
        let transition = local.startOfDay(for: date(9))
        #expect(local.component(.hour, from: transition) == 1)
        var history = ReadingHistory()
        for day in 3...9 {
            history.record(key: "a", title: "A", interval: DateInterval(start: date(day), duration: 60))
        }
        history.record(key: "b", title: "B", interval: DateInterval(start: date(10, hour: 0) - 30, duration: 60))
        let report = ReadingReport(ending: transition, days: 7, calendar: local, history: history,
                                   highlights: [:], bookmarks: [:])
        #expect(report.dates.map { local.component(.hour, from: $0) } == [0, 0, 0, 0, 0, 0, 1])
        #expect(report.daily.map(\.seconds) == [60, 60, 60, 60, 60, 60, 90])
        #expect(report.longestStreak == 7)
        #expect(ReadingReport.periodOffset(containing: transition, today: date(16, hour: 0), days: 7, calendar: local) == 7)
        #expect(ReadingReport.periodOffset(containing: date(3), today: date(9), days: 7, calendar: local) == 0)
    }

    @Test func stableOrderAndTitleAcrossPeriods() {
        var history = ReadingHistory()
        let key = "publication:z"
        func selectedTitle() -> String? {
            ReadingReport(ending: start - 86400, days: 7, calendar: calendar, bookKey: key,
                          history: history, highlights: [:], bookmarks: [:]).selectedTitle
        }
        #expect(selectedTitle() == "Book · z")
        history.record(key: key, title: "Same", interval: DateInterval(start: start, duration: 0.0005))
        history.record(key: "a", title: "Same", interval: DateInterval(start: start + 100, duration: 0.0005))
        #expect(selectedTitle() == "Same")
        let report = ReadingReport(ending: start, days: 1, calendar: calendar, history: history,
                                   highlights: [:], bookmarks: [:])
        #expect(report.books.map(\.id) == ["a", key])
        let next = ReadingReport(ending: start + 86400, days: 1, calendar: calendar, bookKey: key,
                                 history: history, highlights: [:], bookmarks: [:])
        #expect(next.earlierActivity == start)
    }
}
