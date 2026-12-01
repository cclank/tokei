import Foundation

/// The year grid has 371 days. Selecting a cell or refreshing token counts only changes its values.
final class DashboardHeatmapDates {
    private var cached: (days: Int, day: Date, calendar: Calendar, locale: Locale, labels: [String?])?

    func columns(days: Int, now: Date = Date(), calendar: Calendar = .current,
                 locale: Locale = .current) -> [String?] {
        let day = calendar.startOfDay(for: now)
        if let cached, cached.days == days, cached.day == day,
           cached.calendar == calendar, cached.locale == locale { return cached.labels }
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
        cached = (days, day, calendar, locale, labels)
        return labels
    }
}
