import Foundation

struct WrappedAchievement: Codable, Identifiable {
    var icon: String; var title: String; var desc: String
    var tint: String = "coral"
    /// 带「亿」的描述另附原始数和模板，其他语言按 K / M / B 重写，见 displayDesc。
    var tokens: Int? = nil
    var tokens_template: String? = nil
    var id: String { title }

    var lowerBound: Bool? = nil
}

struct WrappedProject: Codable, Identifiable {
    var name: String; var tokens: Int; var cost: Double
    var cost_cny: Double? = nil
    var id: String { name }
}

struct WrappedBusiest: Codable { var date = ""; var tokens = 0 }
struct WrappedModel: Codable { var name = "-"; var tokens = 0 }
struct WrappedPeakDay: Codable { var date: String; var tokens: Int; var projects: [String]? }

struct WrappedData: Codable {
    var total_tokens = 0
    var cost_cny: Double? = nil
    var total_cost: Double = 0
    var active_days = 0
    var streak_max = 0
    var streak_cur = 0
    var busiest = WrappedBusiest()
    var peak_days: [WrappedPeakDay]?          // 可选:老 JSON 缺字段时为 nil
    var day_projects: [String: [String]]?     // 日期→当日项目(合并视图回填用)
    var top_model = WrappedModel()
    var hours: [Int] = []
    var weekday: [Int] = []
    var projects: [WrappedProject] = []
    var max_projs_day = 0
    var project_count: Int?
    var project_tokens: Int?
    var loop_streak: Int?
    var night_share: Double = 0
    var first_day = ""
    var achievements: [WrappedAchievement] = []
    var period: String = "all"
}

extension WrappedData {
    // Mirror build_wrapped on the merged period. Titles and templates are collector keys,
    // translated only at display time. Never add badge counts or reuse one device's title.
    mutating func rebuildAchievements(sources: [WrappedData], projectsByDay: [String: [String]]) {
        var cards: [WrappedAchievement] = []
        func add(_ icon: String, _ title: String, _ desc: String, _ tint: String,
                 tokens: Int? = nil, template: String? = nil, minimum: Bool = false) {
            cards.append(WrappedAchievement(icon: icon, title: title, desc: desc, tint: tint,
                                             tokens: tokens, tokens_template: template, lowerBound: minimum))
        }
        func rounded(_ value: Double) -> String { String(format: "%.0f", value) }
        if total_tokens >= 1_000_000_000 {
            let rank: (String, String, String, Double)
            switch total_tokens {
            case 1_000_000_000_000...: rank = ("crown.fill", "万亿先生", "%.2f 万亿 token", 1e12) // l10n-ignore
            case 100_000_000_000...: rank = ("hexagon.fill", "千亿先生", "%.0f 亿 token", 1e8) // l10n-ignore
            case 10_000_000_000...: rank = ("diamond.fill", "百亿先生", "%.0f 亿 token", 1e8) // l10n-ignore
            default: rank = ("diamond", "十亿先生", "%.1f 亿 token", 1e8) // l10n-ignore
            }
            add(rank.0, rank.1, String(format: rank.2, Double(total_tokens) / rank.3),
                "gold", tokens: total_tokens, template: "%@ token")
        }
        if total_cost.isFinite, total_cost >= 1000 {
            let rank = total_cost >= 100_000 ? ("dollarsign.circle.fill", "十万刀") // l10n-ignore
                : total_cost >= 10_000 ? ("banknote.fill", "破万刀") : ("banknote", "破千刀") // l10n-ignore
            let amount = total_cost.rounded(.down).formatted(.number.locale(Locale(identifier: "en_US")))
            add(rank.0, rank.1, "≈$" + amount, "green")
        }
        if streak_max >= 7 {
            let title = streak_max >= 100 ? "百日筑基" : streak_max >= 30 ? "铁人" : "坚持" // l10n-ignore
            add("flame.fill", title, "连续 \(streak_max) 天", "coral") // l10n-ignore
        }
        if busiest.tokens >= 1_000_000_000 {
            add("bolt.fill", "爆肝日", "单日 \(rounded(Double(busiest.tokens) / 1e8)) 亿 token", // l10n-ignore
                "coral", tokens: busiest.tokens, template: "单日 %@ token") // l10n-ignore
        }

        // Device snapshots include only the top eight projects and up to three names per day.
        // Use the known union as a lower bound, never sum counts or divide by a truncated list.
        let known = Set(sources.flatMap { $0.projects.map(\.name) })
        let count = max(known.count, sources.compactMap(\.project_count).max() ?? 0)
        let truncated = sources.contains { ($0.project_count ?? Int.max) > $0.projects.count }
        max_projs_day = max(max_projs_day, projectsByDay.values.map { Set($0).count }.max() ?? 0)
        if max_projs_day >= 3 {
            let rank = max_projs_day >= 5 ? ("square.grid.3x3.fill", "多线作战") : ("square.grid.2x2.fill", "多面手") // l10n-ignore
            add(rank.0, rank.1, "单日 \(max_projs_day) 个项目", "blue", // l10n-ignore
                minimum: sources.count > 1 && sources.contains { $0.max_projs_day > 3 })
        }
        let projectTotal = sources.compactMap(\.project_tokens).reduce(0.0) { $0 + Double($1) }
        if projectTotal > 0, sources.allSatisfy({ $0.project_tokens != nil }), let top = projects.first {
            let share = Double(top.tokens) / projectTotal * 100
            if share >= 50, share <= 100 {
                add("scope", "专一", "主项目占 \(rounded(share))%", "blue", minimum: truncated) // l10n-ignore
            }
        }
        if count >= 10 {
            add("rectangle.3.group.fill", "广撒网", "\(count) 个项目", "blue", minimum: sources.count > 1 && truncated) // l10n-ignore
        }
        if hours.filter({ $0 > 0 }).count == 24 {
            add("clock.badge.checkmark.fill", "永动机", "24h 每个时段都有活跃", "purple") // l10n-ignore
        }
        // Do not upload a per-day activity bitmap. The longest known full-day run is a lower bound.
        if let loop = sources.compactMap(\.loop_streak).max(), loop >= 3 {
            let rank = loop >= 30 ? ("repeat.circle.fill", "Loop滴神") : ("repeat.circle", "Loop Engineering !!") // l10n-ignore
            add(rank.0, rank.1, "连续 \(loop) 天 24/7", "purple", minimum: sources.count > 1) // l10n-ignore
        }
        if (night_share * 10).rounded(.toNearestOrEven) >= 50 {
            add("moon.stars.fill", "夜猫子", "\(rounded(night_share))% 在凌晨", "purple") // l10n-ignore
        }
        let morning = Double(hours.dropFirst(5).prefix(4).reduce(0, +)) * 100 / Double(max(1, hours.reduce(0, +)))
        if morning >= 12 { add("sunrise.fill", "早起鸟", "\(rounded(morning))% 在清晨", "purple") } // l10n-ignore
        let weekend = Double(weekday.dropFirst(5).prefix(2).reduce(0, +)) * 100 / Double(max(1, weekday.reduce(0, +)))
        if weekend >= 30 { add("beach.umbrella.fill", "周末战士", "周末占 \(rounded(weekend))%", "purple") } // l10n-ignore
        if active_days >= 100 { add("calendar", "元老", "\(active_days) 天活跃", "pink") } // l10n-ignore
        achievements = cards
    }
}
