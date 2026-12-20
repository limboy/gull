import Charts
import SwiftUI

struct ReadingActivityView: View {
    @State private var days = 30
    @State private var offset = 0
    @State private var bookKey: String?
    @State private var metric: ActivityMetric?
    @State private var libraryTitles: [String: String] = [:]

    private var titleRequest: PublicationTitleIndex.Request {
        // Previously opened books are the most likely matches. Include the
        // rest too, since a file may have moved since it was last read.
        let paths = LibraryStore.shared.books.map(\.filePath)
        var opened: [String] = [], others: [String] = []
        for path in paths {
            if PositionStore.shared.position(for: path) != nil { opened.append(path) }
            else { others.append(path) }
        }
        return PublicationTitleIndex.Request(history: ReadingTracker.shared.history,
                                             highlights: HighlightStore.shared.byBook,
                                             bookmarks: BookmarkStore.shared.byBook, paths: opened + others)
    }

    var body: some View {
        let request = titleRequest
        TimelineView(.everyMinute) { context in
            let end = Calendar.current.date(byAdding: .day, value: -offset, to: context.date)!
            let report = ReadingReport(ending: end, days: days, bookKey: bookKey,
                                       history: ReadingTracker.shared.history,
                                       highlights: HighlightStore.shared.byBook,
                                       bookmarks: BookmarkStore.shared.byBook, libraryTitles: libraryTitles)
            VStack(spacing: 0) {
                controls(report)
                Divider()
                if report.books.isEmpty {
                    empty(report, today: context.date)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            summary(report)
                            ActivityCharts(report: report, selection: $metric)
                            if bookKey == nil {
                                BookBreakdown(report: report) { bookKey = $0.id }
                            }
                            Text("Time counts while a book is in the foreground and pauses after 5 minutes of inactivity. Highlights and bookmarks include saved marks from earlier versions.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(22)
                    }
                    .id(bookKey)
                }
            }
        }
        .task(id: request, priority: .utility) {
            let titles = await PublicationTitleIndex.shared.titles(for: request)
            if !Task.isCancelled { libraryTitles = titles }
        }
        .frame(minWidth: 720, minHeight: 510)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func controls(_ report: ReadingReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Button { offset += days } label: { Label("Previous period", systemImage: "chevron.left") }
                    .disabled(report.earlierActivity == nil)
                    .help("Previous period")
                Text((report.dates.first!..<report.dates.last!).formatted(.interval.month(.abbreviated).day().year()))
                    .font(.headline)
                    .monospacedDigit()
                Button { offset = max(0, offset - days) } label: { Label("Next period", systemImage: "chevron.right") }
                    .disabled(offset == 0)
                    .help("Next period")
                Button("Today") { offset = 0 }.disabled(offset == 0)
                Spacer()
                Picker("Period", selection: $days) {
                    ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .labelStyle(.iconOnly)
            if let title = report.selectedTitle {
                HStack {
                    Button { bookKey = nil } label: { Label("All books", systemImage: "chevron.left") }
                    Text(title).font(.headline).lineLimit(1).help(title)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
    }

    private func empty(_ report: ReadingReport, today: Date) -> some View {
        ContentUnavailableView {
            Label("No activity in this period", systemImage: "chart.bar")
        } description: {
            Text("Read a book, highlight a passage or add a bookmark to see it here. Reading time is recorded on this Mac.")
        } actions: {
            if let date = report.earlierActivity {
                Button("Show earlier activity") {
                    offset = ReadingReport.periodOffset(containing: date, today: today, days: days)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summary(_ report: ReadingReport) -> some View {
        HStack(spacing: 12) {
            figure("Reading time", duration(report.total.seconds), "clock", .blue)
            figure("Daily average", duration(report.total.seconds / Double(days)), "calendar", .blue)
            figure("Reading days", "\(report.readingDays) / \(days)", "book", .blue)
            figure("Highlights", report.total.highlights.formatted(), "highlighter", .orange)
            figure("Bookmarks", report.total.bookmarks.formatted(), "bookmark", .teal)
        }
    }

    private func figure(_ name: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text(name).foregroundStyle(.secondary) } icon: {
                Image(systemName: icon).foregroundStyle(color)
            }
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private enum ActivityMetric: String, CaseIterable {
    case time = "Time", highlights = "Highlights", bookmarks = "Bookmarks"

    var color: Color {
        switch self {
        case .time: .blue
        case .highlights: .orange
        case .bookmarks: .teal
        }
    }

    func value(_ totals: ReadingTotals) -> Double {
        switch self {
        case .time: totals.seconds
        case .highlights: Double(totals.highlights)
        case .bookmarks: Double(totals.bookmarks)
        }
    }

    func formatted(_ value: Double) -> String {
        self == .time ? duration(value) : Int(value).formatted()
    }
}

private func duration(_ seconds: TimeInterval) -> String {
    if seconds > 0 && seconds < 1 { return "<1s" }
    let value = Int(seconds)
    if value < 60 { return "\(value)s" }
    if value < 3600 { return "\(value / 60)m \(value % 60)s" }
    return "\(value / 3600)h \(value / 60 % 60)m"
}

private struct ActivityCharts: View {
    let report: ReadingReport
    @Binding var selection: ActivityMetric?

    // A returning reader can immediately explore historical marks, even
    // before the first timed read.
    private var metric: ActivityMetric {
        selection ?? (report.total.seconds > 0 ? .time : report.total.highlights > 0 ? .highlights : .bookmarks)
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Daily activity").font(.headline)
                    Spacer()
                    Picker("Measure", selection: Binding(get: { metric }, set: { selection = $0 })) {
                        ForEach(ActivityMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                ActivityChart(values: report.daily, metric: metric, labels: report.dates.map {
                    report.daily.count == 7 ? $0.formatted(.dateTime.weekday()) : $0.formatted(.dateTime.month(.abbreviated).day())
                }, details: report.dates.map { $0.formatted(.dateTime.weekday().month().day()) },
                              step: report.daily.count == 7 ? 1 : report.daily.count == 30 ? 4 : 14)
                    .frame(height: 165)
                if metric == .time, report.longestStreak > 0 {
                    Text("Longest streak in this period · \(report.longestStreak) \(report.longestStreak == 1 ? "day" : "days")")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            .activityPanel()

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Time of day").font(.headline)
                    ActivityChart(values: report.hourly, metric: metric,
                                  labels: (0..<24).map { String(format: "%02d", $0) },
                                  details: (0..<24).map { String(format: "%02d:00–%02d:00", $0, $0 + 1) }, step: 4)
                }
                .activityPanel()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Day of week").font(.headline)
                    let calendar = Calendar.current
                    let indices = (0..<7).map { ($0 + calendar.firstWeekday - 1) % 7 }
                    ActivityChart(values: report.weekdays, metric: metric,
                                  labels: indices.map { calendar.shortStandaloneWeekdaySymbols[$0] },
                                  details: indices.map { calendar.standaloneWeekdaySymbols[$0] }, step: 1)
                }
                .activityPanel()
            }
            .frame(height: 184)
        }
    }
}

private extension View {
    func activityPanel() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary, lineWidth: 0.5))
    }
}

private struct ActivityChart: View {
    let values: [ReadingTotals]
    let metric: ActivityMetric
    let labels: [String]
    let details: [String]
    let step: Int
    @State private var selection: String?

    var body: some View {
        let amounts = values.map(metric.value)
        let peak = amounts.indices.max { amounts[$0] < amounts[$1] } ?? 0
        let selected = selection.flatMap(Int.init).flatMap { amounts.indices.contains($0) ? $0 : nil }
        let index = selected ?? peak
        let unit: Double = metric == .time && amounts[peak] >= 60 ? 60 : 1
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if amounts[peak] > 0 {
                    Text("\(selected == nil ? "Peak · " : "")\(details[index]) · \(metric.formatted(amounts[index]))")
                        .monospacedDigit()
                } else {
                    Text(metric == .time ? "No time recorded" : "No \(metric.rawValue.lowercased())")
                }
                Spacer()
                Text(metric == .time ? (unit == 60 ? "Minutes" : "Seconds") : metric.rawValue)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Chart(amounts.indices, id: \.self) { i in
                BarMark(x: .value("Period", String(i)), y: .value(metric.rawValue, amounts[i] / unit),
                        width: .ratio(0.72))
                    .cornerRadius(3)
                    .foregroundStyle(metric.color.gradient)
                    .opacity(selected == nil || index == i ? 1 : 0.4)
                    .accessibilityLabel(details[i])
                    .accessibilityValue(metric.formatted(amounts[i]))
            }
            .chartXSelection(value: $selection)
            .chartXAxis {
                AxisMarks { tick in
                    if let raw = tick.as(String.self), let i = Int(raw), i.isMultiple(of: step), labels.indices.contains(i) {
                        AxisValueLabel { Text(labels[i]) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(minimumStride: 1, desiredCount: 4)) {
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartYScale(domain: 0...max(1, (amounts[peak] / unit).rounded(.up)))
        }
    }
}

private struct BookBreakdown: View {
    let report: ReadingReport
    let select: (ReadingReport.Book) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Books (\(report.books.count))").font(.headline)
                Spacer()
                Text("Time").frame(width: 86, alignment: .trailing)
                Text("Highlights").frame(width: 84, alignment: .trailing)
                Text("Bookmarks").frame(width: 84, alignment: .trailing)
            }
            .padding(.trailing, 22)
            .foregroundStyle(.secondary)
            ForEach(report.books) { book in
                Divider()
                Button { select(book) } label: {
                    HStack {
                        Text(book.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if report.total.seconds > 0 {
                            ProgressView(value: book.totals.seconds, total: report.total.seconds)
                                .progressViewStyle(.linear)
                                .frame(width: 110)
                                .tint(.blue)
                        }
                        Text(duration(book.totals.seconds)).frame(width: 86, alignment: .trailing)
                        Text(book.totals.highlights.formatted()).frame(width: 84, alignment: .trailing)
                        Text(book.totals.bookmarks.formatted()).frame(width: 84, alignment: .trailing)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary).frame(width: 14)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show activity for \(book.title)")
            }
        }
        .monospacedDigit()
        .activityPanel()
    }
}
