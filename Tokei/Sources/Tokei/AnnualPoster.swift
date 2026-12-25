import Foundation

enum AnnualPage: String, CaseIterable {
    case tide, vinyl, peak

    var number: Int {
        switch self {
        case .tide: return 1
        case .vinyl: return 2
        case .peak: return 3
        }
    }
}

/// Only aggregate values reach the artwork. A device may have an annual total
/// but no breakdown. Never invent dates or hours to account for the difference.
struct AnnualPoster {
    struct Day {
        let date: String
        let tokens: Int
    }

    let id = UUID()
    let year: Int
    let through: String
    let devices: Int
    let total: Int
    let activeDays: Int
    let days: [Day]
    let months: [Int]
    let hours: [Int]
    let median: Double?

    var scope: String { devices == 1 ? L("本机") : L("%@ 台设备", String(devices)) }
    var exact: String { total.formatted(.number.locale(Locale(identifier: "en_US"))) }

    static func displayHeight(contentWidth: CGFloat, contentHeight: CGFloat?) -> CGFloat {
        // Keep the year picker, playback and export controls visible together.
        let controls: CGFloat = 106
        let fullWidthHeight = contentWidth / 0.7
        return floor(min(fullWidthHeight, max(260, (contentHeight ?? .infinity) - controls)))
    }

    init(year: Int, through: String, devices: Int, dashboardTotal: Int?,
         rows: [WrappedStoryDay], hours: [Int]) {
        self.year = year
        self.through = through
        self.devices = devices
        self.hours = hours.count == 24 ? hours.map { max(0, $0) } : Array(repeating: 0, count: 24)
        var byDate: [String: Int] = [:]
        let prefix = "\(year)-"
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        for row in rows where row.date.hasPrefix(prefix) && row.date <= through && row.date.count == 10 {
            let tokens = max(0, row.tokens ?? 0)
            guard tokens > 0 || (row.total ?? 0) > 0,
                  let month = Int(row.date.dropFirst(5).prefix(2)), (1...12).contains(month),
                  row.date.dropFirst(7).first == "-", let day = Int(row.date.suffix(2)),
                  (1...lengths[month-1]).contains(day) else { continue }
            byDate[row.date, default: 0] += tokens
        }
        activeDays = byDate.count
        days = byDate.compactMap { date, tokens in
            tokens > 0 ? Day(date: date, tokens: tokens) : nil
        }.sorted { $0.date < $1.date }
        var monthly = Array(repeating: 0, count: 12)
        for day in days {
            if let month = Int(day.date.dropFirst(5).prefix(2)) { monthly[month - 1] += day.tokens }
        }
        months = monthly
        total = dashboardTotal ?? monthly.reduce(0, +)
        median = WrappedStoryData.activeDayMedian(days.map(\.tokens))
    }

    func values(_ page: AnnualPage) -> [Int] {
        switch page {
        case .tide: return months
        case .vinyl: return hours
        case .peak: return days.map(\.tokens)
        }
    }

    func best(_ page: AnnualPage) -> Int {
        let v = values(page)
        return v.firstIndex(of: v.max() ?? 0) ?? 0
    }

    func rank(_ page: AnnualPage, at index: Int) -> Int {
        let v = values(page)
        guard v.indices.contains(index) else { return 0 }
        return 1 + v.filter { $0 > v[index] }.count
    }

    func coverage(_ page: AnnualPage) -> String? {
        let known = (page == .vinyl ? hours : months).reduce(0, +)
        guard known != total else { return nil }
        guard known < total else { return L("明细与汇总有差异") }
        let percent = 100 * Double(known) / Double(total)
        return L("覆盖 %@", percent >= 99.95 ? ">99.9%" : String(format: "%.1f%%", percent))
    }

    /// Location in the poster, in fractions of the 7:10 image bounds.
    func selection(_ page: AnnualPage, x: Double, y: Double) -> Int? {
        switch page {
        case .tide:
            guard y > 0.72 else { return nil }
            return max(0, min(11, Int((x * 1050 - 60) / (930 / 12.0))))
        case .vinyl:
            let dx = (x * 1050 - 516) / 482, dy = (y * 1500 - 782) / 498
            guard (0.38...1.04).contains(hypot(dx, dy)) else { return nil }
            return (Int((atan2(dx, -dy) * 12 / .pi).rounded()) + 24) % 24
        case .peak:
            guard !days.isEmpty else { return nil }
            return Int((min(1, max(0, (x - 0.05) / 0.9)) * Double(days.count - 1)).rounded())
        }
    }
}

/// Pages are one finite sequence. The tab shortcut remembers the current
/// receipt, but a backwards *turn* from the first print always reaches the
/// immediately preceding page (the summary).
struct AnnualReadingOrder {
    let receipts: Int
    let current: Int
    let page: AnnualPage?

    var index: Int { page.map { receipts + $0.number - 1 } ?? current }
    var count: Int { receipts + AnnualPage.allCases.count }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index + 1 < count }

    enum Destination: Equatable {
        case receipt(Int)
        case poster(AnnualPage)
    }

    func turn(_ delta: Int) -> Destination? {
        let next = index + delta
        guard receipts > 0, (0..<count).contains(next) else { return nil }
        if next < receipts { return .receipt(next) }
        return .poster(AnnualPage.allCases[next - receipts])
    }
}
