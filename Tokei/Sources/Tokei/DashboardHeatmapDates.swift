import Foundation

/// The year grid has 371 days. Selecting a cell or refreshing token counts only changes its values.
final class DashboardHeatmapDates {
    private var context: (day: Date, calendar: Calendar, locale: Locale)?
    private var ranges: [Int: [String?]] = [:]

    func columns(days: Int, now: Date = Date(), calendar: Calendar = .current,
                 locale: Locale = .current) -> [String?] {
        let day = calendar.startOfDay(for: now)
        if let context, context.day == day, context.calendar == calendar, context.locale == locale {
            if let labels = ranges[days] { return labels }
        } else {
            ranges.removeAll(keepingCapacity: true)
            context = (day, calendar, locale)
        }
        guard let start = calendar.date(byAdding: .day, value: 1 - days, to: day) else { return [] }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let offset = (calendar.component(.weekday, from: start) + 5) % 7
        var labels = [String?](repeating: nil, count: offset)
        labels.reserveCapacity(offset + days)
        for i in 0..<days {
            labels.append(calendar.date(byAdding: .day, value: i, to: start).map(formatter.string(from:)))
        }
        if days == 7 || days == 35 || days == 371 { ranges[days] = labels }
        return labels
    }
}
