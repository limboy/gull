import Charts
import SwiftUI

struct ReadingActivityView: View {
    @State private var days = 30
    @State private var offset = 0
    @State private var bookKey: String?
    @State private var selectedDay: Date?

    var body: some View {
        TimelineView(.everyMinute) { context in
            let end = Calendar.current.date(byAdding: .day, value: -offset, to: context.date)!
            let report = ReadingReport(ending: end, days: days, bookKey: bookKey,
                                       history: ReadingTracker.shared.history)
            VStack(spacing: 0) {
                controls(report)
                Divider()
                if report.books.isEmpty {
                    empty(report, today: context.date)
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            summary(report)
                            ActivityCharts(report: report, selectedDay: $selectedDay)
                            BookBreakdown(report: report, selection: $bookKey)
                            Text("Time counts while a book is in the foreground and pauses after 5 minutes of inactivity.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(22)
                    }
                }
            }
        }
        .frame(minWidth: 620, minHeight: 460)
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
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
    }

    private func empty(_ report: ReadingReport, today: Date) -> some View {
        ContentUnavailableView {
            Label("No activity in this period", systemImage: "chart.bar")
        } description: {
            Text("Read a book to see your reading time here. It is recorded on this Mac.")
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
            figure("Reading time", duration(report.total), "clock")
            figure("Daily average", duration(report.total / Double(days)), "calendar")
            figure("Reading days", "\(report.readingDays) / \(days)", "book")
        }
    }

    private func figure(_ name: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text(name).foregroundStyle(.secondary) } icon: {
                Image(systemName: icon).foregroundStyle(.blue)
            }
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private func duration(_ seconds: TimeInterval) -> String {
    if seconds > 0 && seconds < 1 { return "<1s" }
    let value = Int(seconds)
    if value < 60 { return "\(value)s" }
    if value < 3600 { return value % 60 == 0 ? "\(value / 60)m" : "\(value / 60)m \(value % 60)s" }
    return value / 60 % 60 == 0 ? "\(value / 3600)h" : "\(value / 3600)h \(value / 60 % 60)m"
}

/// Round ticks in one unit, so every label reads on its own ("30m", not "0.5").
private struct ValueAxis {
    let unit: Double
    let suffix: String
    let step: Double
    let top: Double

    init(peak: TimeInterval) {
        let candidates: [Double]
        if peak < 60 {
            (unit, suffix) = (1, "s")
            candidates = [1, 2, 5, 10, 15, 20, 30]
        } else if peak < 90 * 60 {
            (unit, suffix) = (60, "m")
            candidates = [1, 2, 5, 10, 15, 20, 30]
        } else {
            (unit, suffix) = (3600, "h")
            candidates = [1, 2, 3, 4, 6, 8, 12, 24, 48, 100]
        }
        // Scale to whole seconds, as labelled: 2m 0.4s shouldn't add an empty 3m band.
        let value = peak.rounded(.down) / unit
        step = candidates.first { value / $0 <= 4 } ?? candidates.last!
        top = max(1, (value / step).rounded(.up)) * step
    }

    var ticks: [Double] { stride(from: 0, through: top, by: step).map { $0 } }

    func label(_ value: Double) -> String { value == 0 ? "0" : "\(Int(value))\(suffix)" }
}

private struct ActivityCharts: View {
    let report: ReadingReport
    @Binding var selectedDay: Date?

    private var dayIndex: Binding<Int?> {
        Binding(get: { selectedDay.flatMap { report.dates.firstIndex(of: $0) } },
                set: { selectedDay = $0.map { report.dates[$0] } })
    }

    var body: some View {
        let day = dayIndex.wrappedValue
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Daily reading").font(.headline)
                    Spacer()
                    Text(day == nil ? "Click a day to see its hours" : "Click it again to show all days")
                        .font(.callout).foregroundStyle(.tertiary)
                }
                ActivityChart(values: report.daily, labels: report.dates.map {
                    report.daily.count == 7 ? $0.formatted(.dateTime.weekday()) : $0.formatted(.dateTime.month(.abbreviated).day())
                }, details: report.dates.map { $0.formatted(.dateTime.weekday().month().day()) },
                              step: report.daily.count == 7 ? 1 : report.daily.count == 30 ? 4 : 14,
                              selection: dayIndex)
                    .frame(height: 160)
                if report.longestStreak > 0 {
                    Text("Longest streak in this period · \(report.longestStreak) \(report.longestStreak == 1 ? "day" : "days")")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            .activityPanel()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Time of day").font(.headline)
                    Text(day.map { report.dates[$0].formatted(.dateTime.weekday().month().day()) }
                         ?? "All \(report.daily.count) days")
                        .foregroundStyle(day == nil ? Color.secondary : Color.blue)
                }
                ActivityChart(values: day.map { report.hourlyByDay[$0] } ?? report.hourly,
                              labels: (0..<24).map { String(format: "%02d", $0) },
                              details: (0..<24).map { String(format: "%02d:00–%02d:00", $0, $0 + 1) },
                              step: 2)
                    .frame(height: 140)
            }
            .activityPanel()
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
    let values: [TimeInterval]
    let labels: [String]
    let details: [String]
    let step: Int
    /// When given, a click selects a bar and a second click clears it.
    var selection: Binding<Int?>?
    @State private var hover: Int?
    @State private var plotWidth: CGFloat = 0

    // Few wide slots would otherwise draw slabs; keep bars slim.
    private var barWidth: MarkDimension {
        guard plotWidth > 0 else { return .ratio(0.7) }
        return .fixed(min(plotWidth / CGFloat(values.count) * 0.7, 40))
    }

    var body: some View {
        let peak = values.indices.max { values[$0] < values[$1] } ?? 0
        let selected = selection?.wrappedValue.flatMap { values.indices.contains($0) ? $0 : nil }
        let focus = hover ?? selected
        let index = focus ?? peak
        let axis = ValueAxis(peak: values[peak])
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if values[peak] > 0 || focus != nil {
                    Text("\(focus == nil ? "Peak · " : "")\(details[index]) · \(duration(values[index]))")
                        .monospacedDigit()
                } else {
                    Text("No time recorded")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Chart(values.indices, id: \.self) { i in
                BarMark(x: .value("Period", String(i)), y: .value("Time", values[i] / axis.unit),
                        width: barWidth)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                    .foregroundStyle(Color.blue.gradient)
                    .opacity(focus == nil || i == focus || i == selected ? 1 : 0.35)
                    .accessibilityLabel(details[i])
                    .accessibilityValue(duration(values[i]))
            }
            .chartXAxis {
                AxisMarks { tick in
                    if let raw = tick.as(String.self), let i = Int(raw), i.isMultiple(of: step), labels.indices.contains(i) {
                        AxisValueLabel {
                            Text(labels[i]).foregroundStyle(i == selected ? Color.blue : Color.secondary)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: axis.ticks) { tick in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: tick.index == 0 ? [] : [2, 3]))
                    AxisValueLabel {
                        if let value = tick.as(Double.self) { Text(axis.label(value)).monospacedDigit() }
                    }
                }
            }
            .chartYScale(domain: 0...axis.top)
            .chartPlotStyle { $0.onGeometryChange(for: CGFloat.self, of: \.size.width) { plotWidth = $0 } }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let point) = phase { hover = bar(at: point, proxy, geometry) } else { hover = nil }
                        }
                        .onTapGesture { point in
                            guard let selection, let i = bar(at: point, proxy, geometry) else { return }
                            selection.wrappedValue = selection.wrappedValue == i ? nil : i
                        }
                }
            }
        }
    }

    private func bar(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> Int? {
        guard let frame = proxy.plotFrame else { return nil }
        let plot = geometry[frame]
        guard plot.insetBy(dx: 0, dy: -24).contains(point) else { return nil }
        return proxy.value(atX: point.x - plot.minX, as: String.self).flatMap(Int.init)
    }
}

private struct BookBreakdown: View {
    let report: ReadingReport
    @Binding var selection: String?

    var body: some View {
        let total = report.books.reduce(0) { $0 + $1.seconds }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Books (\(report.books.count))").font(.headline)
                Spacer()
                Text("Time").foregroundStyle(.secondary).frame(width: 86, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.trailing, 22)
            ForEach(report.books) { book in
                let selected = selection == book.id
                Button { selection = selected ? nil : book.id } label: {
                    HStack {
                        Text(book.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        ShareBar(fraction: book.seconds / max(total, 1))
                        Text(duration(book.seconds)).frame(width: 86, alignment: .trailing)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? AnyShapeStyle(.blue) : AnyShapeStyle(.tertiary))
                            .frame(width: 14)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .foregroundStyle(selection == nil || selected ? .primary : .secondary)
                    .background(selected ? Color.blue.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(selected ? "Show all books" : "Show only \(book.title)")
            }
        }
        .monospacedDigit()
        .activityPanel()
    }
}

/// Unlike a progress view, an empty share draws no knob at the start.
private struct ShareBar: View {
    let fraction: Double
    private static let width: CGFloat = 110

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .overlay(alignment: .leading) {
                if fraction > 0 {
                    Capsule().fill(.blue).frame(width: max(6, Self.width * min(fraction, 1)))
                }
            }
            .frame(width: Self.width, height: 6)
            .accessibilityHidden(true)
    }
}
