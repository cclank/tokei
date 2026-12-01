import Foundation

enum AntigravityHistoryWindow: String, CaseIterable, Identifiable {
    case geminiWeek = "antigravity-gemini-weekly"
    case thirdPartyWeek = "antigravity-3p-weekly"
    case argonWeek = "antigravity-gemini-argon-weekly"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .geminiWeek: return "Gemini 周" // l10n-ignore
        case .thirdPartyWeek: return "Claude/GPT 周" // l10n-ignore
        case .argonWeek: return "Gemini 4 Argon 周" // l10n-ignore
        }
    }
}

enum QuotaHistoryTool: String, CaseIterable, Identifiable {
    case claude = "Claude Code"
    case codex = "Codex"
    case antigravity = "Antigravity"

    var id: String { rawValue }

    var windowNames: [String] {
        switch self {
        case .claude:
            // 数据里的窗口标识（历史记录按它存），显示时再过 L()。
            return ["5 小时", "周 · 全部", "周 · Fable"] // l10n-ignore
        case .codex:
            return ["周"] // l10n-ignore
        case .antigravity:
            return AntigravityHistoryWindow.allCases.map(\.title)
        }
    }
}

struct QuotaChartDatum: Identifiable {
    var timestamp: Date
    var remaining: Double
    var window: String
    var activity: [QuotaModelActivity]

    var id: String { "\(Int(timestamp.timeIntervalSince1970)):\(window)" }
}

struct QuotaMarkerGroup: Identifiable {
    enum Kind { case activity, latest, recovery }
    let kind: Kind
    let data: [QuotaChartDatum]
    var id: Kind { kind }
}

struct QuotaChartSeries: Identifiable {
    let window: String
    let line: [QuotaChartDatum]
    let markers: [QuotaMarkerGroup]
    var id: String { window }
}

struct QuotaChangeEvent: Identifiable {
    var timestamp: Date
    var durationMinutes: Int
    var window: String
    var previousRemaining: Double
    var remaining: Double
    var activity: [QuotaModelActivity]

    var id: String { "\(Int(timestamp.timeIntervalSince1970)):\(window)" }
    var change: Double { remaining - previousRemaining }
    var drop: Double { -change }
    var isRecovery: Bool { change > 0 }
    var isFullRecovery: Bool { isRecovery && remaining == 100 }
}

struct QuotaActivityEvent: Identifiable {
    var timestamp: Int
    var activity: [QuotaModelActivity]

    var id: Int { timestamp }
}

struct QuotaHoverRow: Identifiable, Equatable {
    var window: String
    var remaining: Double

    var id: String { window }
}

struct QuotaHoverSample: Identifiable, Equatable {
    var timestamp: Date
    var rows: [QuotaHoverRow]
    var activity: [QuotaModelActivity]

    var id: Int { Int(timestamp.timeIntervalSince1970) / 60 }
}

/// 某个本地自然日里，一个额度窗口被用掉了多少个百分点（issue #85）。
struct QuotaDailyConsumption: Identifiable {
    var dayStart: Date
    var window: String
    /// 当天所有下降量之和。回满、滚动窗口里旧用量过期造成的上升都不抵扣。
    var consumed: Double
    /// 当天回满的次数（一次上升至少 `refillThreshold` 个百分点才算）。
    var refills: Int
    /// 这天的数说得准。采样空档跨过零点、期间又掉了额度时，说不清掉在哪天，
    /// 界面标「约」；空档里额度没动就不影响。
    var isComplete: Bool

    var id: String { "\(Int(dayStart.timeIntervalSince1970)):\(window)" }
}

/// The store publishes one immutable timeline per change. View queries run on the
/// UI thread. Keep two recent curves, including at most one longer than a day of minute samples.
final class QuotaHistorySnapshot {
    let points: [QuotaHistoryPoint]
    private typealias Curve = (first: Int, tool: QuotaHistoryTool, window: String?, value: QuotaHistoryProjection)
    private var curves: [Curve] = []
    private var dailyCalendar: Calendar?
    private var dailyRows: [QuotaHistoryTool: [QuotaDailyConsumption]] = [:]
    private struct Selection: Hashable {
        let tool: QuotaHistoryTool
        let window: String?
    }
    private var summaries: [Selection: Summary] = [:]

    struct Summary {
        let latestRecovery: QuotaChangeEvent?
        let daily: [QuotaDailyConsumption]
    }

    init(sortedPoints: [QuotaHistoryPoint]) {
        points = sortedPoints
    }

    func projection(since start: Date, tool: QuotaHistoryTool, window: String?) -> QuotaHistoryProjection {
        let first = points.firstAtOrAfter(Int(start.timeIntervalSince1970))
        if let index = curves.firstIndex(where: { $0.first == first && $0.tool == tool && $0.window == window }) {
            if index != 0 { curves.swapAt(0, index) }
            return curves[0].value
        }
        if points.count - first > 1440 {
            curves.removeAll { points.count - $0.first > 1440 }
        }
        if curves.count == 2 { curves.removeLast() }
        let value = QuotaHistoryProjection(points: Array(points[first...]), tool: tool, selectedWindow: window)
        curves.insert((first, tool, window, value), at: 0)
        return value
    }

    func fullSummary(tool: QuotaHistoryTool, window: String?, calendar: Calendar = .current) -> Summary {
        if dailyCalendar != calendar {
            dailyCalendar = calendar
            dailyRows.removeAll()
            summaries.removeAll()
        }
        let selection = Selection(tool: tool, window: window)
        if let cached = summaries[selection] { return cached }
        let rows = dailyRows[tool] ?? QuotaHistoryProjection.dailyConsumption(from: points, tool: tool, calendar: calendar)
        dailyRows[tool] = rows
        let summary = Summary(latestRecovery: QuotaHistoryProjection.latestRecovery(from: points, tool: tool, selectedWindow: window),
                              daily: rows)
        summaries[selection] = summary
        return summary
    }
}

struct QuotaHistoryProjection {
    var points: [QuotaHistoryPoint]
    var windowNames: [String]
    let chartSeries: [QuotaChartSeries]
    var latestValues: [String: Double]
    var changeEvents: [QuotaChangeEvent]
    var dropEvents: [QuotaChangeEvent]
    var largestDrop: QuotaChangeEvent?
    var recoveryEvents: [QuotaChangeEvent]
    var activityEvents: [QuotaActivityEvent]
    var hoverSamples: [QuotaHoverSample]

    init(points: [QuotaHistoryPoint], tool: QuotaHistoryTool, selectedWindow: String? = nil) {
        let windows = tool.windowNames.filter { selectedWindow == nil || $0 == selectedWindow }
        var pointsWithQuota: [QuotaHistoryPoint] = []
        windowNames = windows

        var seriesByWindow = Array(repeating: [QuotaChartDatum](), count: windows.count)
        var latestValues: [String: Double] = [:]
        var changes: [QuotaChangeEvent] = []
        var activityEvents: [QuotaActivityEvent] = []
        var hoverSamples: [QuotaHoverSample] = []
        hoverSamples.reserveCapacity(points.count)

        for point in points {
            let pointActivity = Self.activity(for: point, tool: tool)
            if !pointActivity.isEmpty {
                activityEvents.append(.init(timestamp: point.timestamp, activity: pointActivity))
            }

            let date = Date(timeIntervalSince1970: TimeInterval(point.timestamp))
            var hoverRows: [QuotaHoverRow] = []
            hoverRows.reserveCapacity(windows.count)
            for (index, window) in windows.enumerated() {
                guard let remaining = Self.value(for: window, point: point, tool: tool) else {
                    continue
                }
                let windowActivity = Self.activity(for: point, window: window, tool: tool)
                let datum = QuotaChartDatum(
                    timestamp: date,
                    remaining: remaining,
                    window: window,
                    activity: windowActivity
                )
                seriesByWindow[index].append(datum)
                hoverRows.append(.init(window: window, remaining: remaining))
            }
            if !hoverRows.isEmpty {
                if tool == .antigravity { pointsWithQuota.append(point) }
                hoverSamples.append(.init(
                    timestamp: date,
                    rows: hoverRows,
                    activity: pointActivity
                ))
            }
        }

        var normalizedModels: [String: String] = [:]
        chartSeries = zip(windows, seriesByWindow).compactMap { window, series in
            guard let last = series.last else { return nil }
            latestValues[window] = last.remaining
            var activities: [QuotaChartDatum] = []
            var latest: [QuotaChartDatum] = []
            var recoveries: [QuotaChartDatum] = []
            var previousActivitySignature: String?
            for (i, datum) in series.enumerated() {
                var recovered = false
                if i > 0 {
                    let prior = series[i - 1]
                    recovered = Self.isRecovery(from: prior.remaining, to: datum.remaining)
                    if recovered || datum.remaining - prior.remaining <= -0.05 {
                        changes.append(.init(
                            timestamp: datum.timestamp,
                            durationMinutes: max(1, Int(datum.timestamp.timeIntervalSince(prior.timestamp)) / 60),
                            window: window,
                            previousRemaining: prior.remaining,
                            remaining: datum.remaining,
                            activity: datum.activity
                        ))
                    }
                }

                let signature = Self.activitySignature(datum.activity, normalizedModels: &normalizedModels)
                if recovered {
                    recoveries.append(datum)
                } else if i == series.count - 1 {
                    latest.append(datum)
                } else if let signature, signature != previousActivitySignature {
                    activities.append(datum)
                }
                previousActivitySignature = signature
            }
            let groups = [QuotaMarkerGroup(kind: .activity, data: activities),
                          QuotaMarkerGroup(kind: .latest, data: latest),
                          QuotaMarkerGroup(kind: .recovery, data: recoveries)]
            return QuotaChartSeries(window: window, line: Self.compactFlatSegments(series),
                                    markers: groups.filter { !$0.data.isEmpty })
        }
        self.points = tool == .antigravity ? pointsWithQuota : points
        self.latestValues = latestValues
        changeEvents = changes.sorted { $0.timestamp > $1.timestamp }
        dropEvents = changeEvents.filter { !$0.isRecovery }
        largestDrop = dropEvents.max(by: { $0.drop < $1.drop })
        recoveryEvents = changeEvents.filter(\.isRecovery)
        self.activityEvents = activityEvents.reversed()
        self.hoverSamples = hoverSamples
    }

    /// 最近一次明显回升取全部留存快照，避免被当前图表的 24h 范围隐藏。
    /// 这里只描述实际读数的变化，不推断是否使用了重置卡。
    static func latestRecovery(
        from points: [QuotaHistoryPoint],
        tool: QuotaHistoryTool,
        selectedWindow: String? = nil
    ) -> QuotaChangeEvent? {
        var latest: QuotaChangeEvent?
        var latestIndex = -1
        for window in tool.windowNames where selectedWindow == nil || selectedWindow == window {
            var newer: (index: Int, remaining: Double)?
            for index in points.indices.reversed() {
                if (newer?.index ?? index) < latestIndex { break }
                guard let remaining = value(for: window, point: points[index], tool: tool) else { continue }
                if let newer, isRecovery(from: remaining, to: newer.remaining) {
                    let recovered = points[newer.index]
                    // Later windows take precedence when two recoveries share a sample.
                    latestIndex = newer.index
                    latest = QuotaChangeEvent(
                        timestamp: Date(timeIntervalSince1970: TimeInterval(recovered.timestamp)),
                        durationMinutes: max(1, (recovered.timestamp - points[index].timestamp) / 60),
                        window: window, previousRemaining: remaining, remaining: newer.remaining,
                        activity: activity(for: recovered, window: window, tool: tool)
                    )
                    break
                }
                newer = (index, remaining)
            }
        }
        return latest
    }

    private static func isRecovery(from previous: Double, to remaining: Double) -> Bool {
        let increase = remaining - previous
        return increase >= 10 || (remaining == 100 && increase >= 0.05)
    }

    /// 按本地自然日汇总每个窗口剩余额度的下降量，新 → 旧（issue #85）。
    ///
    /// 只用本机已有的分钟快照，不多发任何请求。同一窗口相邻两个快照之间：下降记为
    /// 消耗，记在后一个快照所在的那天；上升不抵扣（Claude 周额度是滚动窗口，旧用量
    /// 过期时剩余会慢慢回升，那不是「没用」），一次升够 `refillThreshold` 才算回满。
    ///
    /// 什么时候标「约」：只有真说不清归属时。夜里不用 Claude 时它的额度读数会过期、
    /// 不留快照，这种空档里额度没动就谈不上归错天；只有空档跨过零点、期间又确实掉了
    /// 额度，并且落在离当天开头 / 结尾超过 `edgeTolerance` 的位置，才标两边中受影响的
    /// 那天。另外最早那天之前的用量本来就没记录，它开头缺采样时也标「约」。
    static func dailyConsumption(
        from points: [QuotaHistoryPoint],
        tool: QuotaHistoryTool,
        calendar: Calendar = .current,
        refillThreshold: Double = 10,
        edgeTolerance: TimeInterval = 2 * 3600
    ) -> [QuotaDailyConsumption] {
        struct Day {
            var consumed = 0.0
            var refills = 0
            var first = Int.max
            var last = Int.min
            var uncertain = false
        }
        let windows = tool.windowNames
        let outOfOrder = points.indices.dropFirst().contains { points[$0].timestamp < points[$0 - 1].timestamp }
        let ordered = outOfOrder ? points.sorted { $0.timestamp < $1.timestamp } : points
        var days: [String: [Date: Day]] = [:]
        var previous: [String: (value: Double, timestamp: Int, day: Date)] = [:]
        var today = Date.distantPast
        var end = Date.distantPast
        for point in ordered {
            let date = Date(timeIntervalSince1970: TimeInterval(point.timestamp))
            if date >= end || date < today {
                today = calendar.startOfDay(for: date)
                end = calendar.dateInterval(of: .day, for: date)?.end
                    ?? calendar.date(byAdding: .day, value: 1, to: today) ?? today
            }
            for window in windows {
                guard let remaining = value(for: window, point: point, tool: tool) else { continue }
                var day = days[window]?[today] ?? Day()
                day.first = min(day.first, point.timestamp)
                day.last = max(day.last, point.timestamp)
                if let prior = previous[window] {
                    if remaining < prior.value {
                        day.consumed += prior.value - remaining
                        let priorDay = prior.day
                        if priorDay != today {
                            // 这次下降跨过了零点：离当天开头太远，可能有一部分属于前一天
                            if TimeInterval(point.timestamp) - today.timeIntervalSince1970 > edgeTolerance {
                                day.uncertain = true
                            }
                            let priorEnd = calendar.date(byAdding: .day, value: 1, to: priorDay) ?? priorDay
                            if priorEnd.timeIntervalSince1970 - TimeInterval(prior.timestamp) > edgeTolerance {
                                days[window]?[priorDay]?.uncertain = true
                            }
                        }
                    } else if remaining - prior.value >= refillThreshold {
                        day.refills += 1
                    }
                }
                days[window, default: [:]][today] = day
                previous[window] = (remaining, point.timestamp, today)
            }
        }
        var consumptions: [QuotaDailyConsumption] = []
        for (window, byDay) in days {
            let oldest = byDay.keys.min()
            for (start, day) in byDay {
                let dayFirstInterval = TimeInterval(day.first)
                let startInterval = start.timeIntervalSince1970
                let missingHistory: Bool = (start == oldest) && ((dayFirstInterval - startInterval) > edgeTolerance)
                let isComplete: Bool = !day.uncertain && !missingHistory
                consumptions.append(QuotaDailyConsumption(
                    dayStart: start,
                    window: window,
                    consumed: day.consumed,
                    refills: day.refills,
                    isComplete: isComplete
                ))
            }
        }
        return consumptions.sorted { a, b in
            if a.dayStart != b.dayStart {
                return a.dayStart > b.dayStart
            }
            let aIdx = windows.firstIndex(of: a.window) ?? 0
            let bIdx = windows.firstIndex(of: b.window) ?? 0
            return aIdx < bIdx
        }
    }

    func nearestHoverSample(to date: Date) -> QuotaHoverSample? {
        guard !hoverSamples.isEmpty else { return nil }
        var lower = 0
        var upper = hoverSamples.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if hoverSamples[middle].timestamp < date {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        if lower == 0 { return hoverSamples[0] }
        if lower == hoverSamples.count { return hoverSamples[hoverSamples.count - 1] }
        let before = hoverSamples[lower - 1]
        let after = hoverSamples[lower]
        return abs(before.timestamp.timeIntervalSince(date))
            <= abs(after.timestamp.timeIntervalSince(date)) ? before : after
    }

    /// Keeps both sides of every value transition, plus the first and last
    /// samples, so a step chart remains visually exact while flat minute-by-
    /// minute plateaus no longer create hundreds of redundant marks.
    private static func compactFlatSegments(
        _ series: [QuotaChartDatum]
    ) -> [QuotaChartDatum] {
        guard series.count > 2 else { return series }

        var compacted: [QuotaChartDatum] = [series[0]]
        compacted.reserveCapacity(min(series.count, 128))
        for index in 1 ..< series.count - 1 {
            let previous = series[index - 1]
            let current = series[index]
            let next = series[index + 1]
            if current.remaining != previous.remaining ||
                current.remaining != next.remaining {
                compacted.append(current)
            }
        }
        compacted.append(series[series.count - 1])
        return compacted
    }

    private static func activitySignature(
        _ activity: [QuotaModelActivity], normalizedModels: inout [String: String]
    ) -> String? {
        guard let first = activity.first else { return nil }
        // A week of minute samples usually repeats a handful of model names.
        func normalized(_ model: String) -> String {
            if let known = normalizedModels[model] { return known }
            let value = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            normalizedModels[model] = value
            return value
        }
        if activity.count == 1 {
            let model = normalized(first.model)
            return model.isEmpty ? nil : model
        }
        let models = activity.map { normalized($0.model) }.filter { !$0.isEmpty }.sorted()
        return models.isEmpty ? nil : models.joined(separator: "\u{1F}")
    }

    private static func activity(
        for point: QuotaHistoryPoint,
        tool: QuotaHistoryTool
    ) -> [QuotaModelActivity] {
        switch tool {
        case .claude: return point.claudeActivity
        case .codex: return point.codexActivity
        case .antigravity: return []
        }
    }

    private static func activity(
        for point: QuotaHistoryPoint,
        window: String,
        tool: QuotaHistoryTool
    ) -> [QuotaModelActivity] {
        let all = activity(for: point, tool: tool)
        guard tool == .claude, window == "周 · Fable" else { return all } // l10n-ignore
        return all.filter { $0.model.localizedCaseInsensitiveContains("fable") }
    }

    private static let antigravityIDByTitle = Dictionary(uniqueKeysWithValues:
        AntigravityHistoryWindow.allCases.map { ($0.title, $0.rawValue) })

    private static func value(
        for window: String,
        point: QuotaHistoryPoint,
        tool: QuotaHistoryTool
    ) -> Double? {
        switch (tool, window) {
        case (.claude, "5 小时"): // l10n-ignore
            return point.claudeFiveHourRemaining
        case (.claude, "周 · 全部"): // l10n-ignore
            return point.claudeWeekRemaining
        case (.claude, "周 · Fable"): // l10n-ignore
            return point.claudeFableWeekRemaining
        case (.codex, "周"): // l10n-ignore
            return point.codexWeekRemaining
        case (.antigravity, _):
            guard let id = antigravityIDByTitle[window],
                  let value = point.antigravityRemaining?[id], value.isFinite,
                  (0...100).contains(value) else { return nil }
            return value
        default:
            return nil
        }
    }
}
