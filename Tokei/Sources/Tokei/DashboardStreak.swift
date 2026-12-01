import Foundation

enum DashboardStreak {
    /// The collector supplies sorted ISO local dates. Parse the labels on a UTC calendar
    /// so adjacent labels stay one day apart across daylight-saving transitions.
    static func runs(in dates: [String], now: Date = Date(), timeZone: TimeZone = .current)
        -> (max: Int, current: Int) {
        let utcDay = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        var days: [Date] = []
        days.reserveCapacity(dates.count)
        var legacy: DateFormatter?
        for label in dates {
            if let day = try? utcDay.parse(label), utcDay.format(day) == label {
                days.append(day)
            } else {
                // Foundation's ISO parser accepts trailing text and overflowing days.
                // Preserve the original formatter's validation and older unpadded labels.
                if legacy == nil {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.timeZone = .gmt
                    formatter.dateFormat = "yyyy-MM-dd"
                    legacy = formatter
                }
                if let day = legacy?.date(from: label) { days.append(day) }
            }
        }
        if legacy != nil { days.sort() }
        var previous: Date?
        var longest = 0
        var run = 0
        for day in days {
            run = previous?.addingTimeInterval(86_400) == day ? run + 1 : 1
            longest = max(longest, run)
            previous = day
        }
        let localDay = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
        guard let last = previous, let today = try? utcDay.parse(localDay.format(now)) else {
            return (longest, 0)
        }
        return (longest, today.timeIntervalSince(last) <= 86_400 ? run : 0)
    }
}
