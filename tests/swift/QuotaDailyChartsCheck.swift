import Foundation

@main
struct QuotaDailyChartsCheck {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US_POSIX")
        let midnight = ISO8601DateFormatter().date(from: "2026-03-09T04:00:00Z")!
        let rows = ["2025-03-08", "2026-02-07", "2026-02-08", "2026-03-08", "2026-03-08", "invalid"]
            .enumerated().map { QuotaDailyPoint(d: $1, c: $0 + 1, x: 2, g: 3) }
        let charts = QuotaDailyCharts(rows)
        func series(_ span: QuotaDailyCharts.Span, _ now: Date) -> QuotaDailySeries {
            charts.series(span, now: now, calendar: calendar, locale: locale)
        }
        let before = series(.month, midnight.addingTimeInterval(-1))
        precondition(before.claude == 20 && before.bars.count == 12)
        let month = series(.month, midnight)
        precondition(month.hasRows && month.claude == 18 && month.codex == 8 && month.grok == 12)
        precondition(month.bars.map(\.tokens) == [3, 2, 3, 4, 2, 3, 5, 2, 3])
        precondition(month.strideDays == 4 && month.pointsByDay.count == 2)
        let day = calendar.date(byAdding: .day, value: -1, to: midnight)!
        precondition(month.pointsByDay[day]?.c == 4)
        precondition(series(.year, midnight).bars.count == 12)
        precondition(series(.month, midnight).bars.map(\.id) == month.bars.map(\.id))
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        precondition(series(.month, midnight).bars.count == 12)
        precondition(!QuotaDailyCharts([]).series(.year).hasRows)
        precondition(QuotaDailyCharts([rows[2]]).series(.month, now: midnight,
            calendar: calendar, locale: locale).claude == 3)
        if CommandLine.arguments.contains("--benchmark") { benchmark() }
        print("daily chart checks passed")
    }

    private static func benchmark() {
        let calendar = Calendar.current
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let points = (0..<400).map { offset -> QuotaDailyPoint in
            let day = calendar.date(byAdding: .day, value: -offset, to: now)!
            return .init(d: formatter.string(from: day), c: offset, x: offset + 1, g: offset + 2)
        }
        let charts = QuotaDailyCharts(points)
        for span in [QuotaDailyCharts.Span.month, .year] {
            var samples = [[Double]](repeating: [], count: 2)
            for i in 0..<45 {
                for j in [i % 2, (i + 1) % 2] {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let source = j == 0 ? QuotaDailyCharts(points) : charts
                    let data = source.series(span, now: now)
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                    precondition(data.bars.count == span.rawValue * 3 && data.pointsByDay.count == span.rawValue)
                    if i >= 5 { samples[j].append(ms) }
                }
            }
            for (name, values) in zip(["new payload", "reopen"], samples) {
                let sorted = values.sorted()
                print(String(format: "%@ %@ P50 %.4f ms P95 %.4f ms", String(describing: span),
                             name, sorted[19], sorted[37]))
            }
        }
    }
}
