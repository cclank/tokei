import Foundation

/// 一天的 token 消耗(来自账本,权威;旧 session 被 CLI 清理也不缩水)。
struct QuotaDailyPoint: Codable, Identifiable {
    var d: String
    var c: Int
    var x: Int
    var g: Int

    var id: String { d }
    var total: Int { c + x + g }
}

struct QuotaDailySeries {
    struct Bar: Identifiable {
        let id: String
        let day: Date
        let tool: String
        let tokens: Int
    }

    var hasRows = false
    var claude = 0
    var codex = 0
    var grok = 0
    var bars: [Bar] = []
    var pointsByDay: [Date: QuotaDailyPoint] = [:]
    var strideDays = 1
}

/// Owned by one decoded payload. Only the history view queries this cache.
final class QuotaDailyCharts {
    enum Span: Int { case month = 30, year = 365 }
    private let points: [QuotaDailyPoint]
    private var context: (today: Date, calendar: Calendar, locale: Locale)?
    private var ranges: [Span: QuotaDailySeries] = [:]

    init(_ points: [QuotaDailyPoint]) { self.points = points }

    func series(_ span: Span, now: Date = Date(), calendar: Calendar = .current,
                locale: Locale = .current) -> QuotaDailySeries {
        let today = calendar.startOfDay(for: now)
        if let context, context.today == today, context.calendar == calendar, context.locale == locale {
            if let cached = ranges[span] { return cached }
        } else {
            ranges.removeAll(keepingCapacity: true)
            context = (today, calendar, locale)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let cutoff = calendar.date(byAdding: .day, value: 1 - span.rawValue, to: now) ?? now
        let key = formatter.string(from: cutoff)
        var result = QuotaDailySeries()
        for point in points where point.d >= key {
            result.hasRows = true
            result.claude += point.c
            result.codex += point.x
            result.grok += point.g
            guard let day = formatter.date(from: point.d) else { continue }
            let start = calendar.startOfDay(for: day)
            if result.pointsByDay[start] == nil { result.pointsByDay[start] = point }
            for (tool, tokens) in [("Claude Code", point.c), ("Codex", point.x), ("Grok", point.g)] {
                result.bars.append(.init(id: "\(point.d)-\(tool)", day: day, tool: tool, tokens: tokens))
            }
        }
        if let first = result.pointsByDay.keys.min(), let last = result.pointsByDay.keys.max(),
           let distance = calendar.dateComponents([.day], from: first, to: last).day {
            result.strideDays = max(1, (distance + 9) / 9)
        }
        ranges[span] = result
        return result
    }
}
