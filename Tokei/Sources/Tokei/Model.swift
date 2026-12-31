import Foundation

enum RangeKey: String, CaseIterable, Identifiable {
    case yesterday, today, week, lastWeek = "last_week", month, year, all
    var id: String { rawValue }
    static let displayCases: [RangeKey] = [.today, .yesterday, .week, .lastWeek, .month, .year]
    var label: String {
        switch self {
        case .today: return L("今日")
        case .yesterday: return L("昨日")
        case .week: return L("本周")
        case .lastWeek: return L("上周")
        case .month: return L("本月")
        case .year: return L("本年")
        case .all: return L("全部")
        }
    }
}

struct ClaudeModelStat: Codable, Identifiable {
    var name: String
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var cost: Double
    var pin: Double      // 输入单价 $/M
    var pout: Double     // 输出单价 $/M
    var pcr: Double?     // 缓存读单价 $/M；老数据没有
    var web_searches: Int? = nil
    var web_fetches: Int? = nil
    var id: String { name }
    var total: Int { `in` + out + cr + cw }
}

/// 平均输出速度（token/秒）与 TTFT 中位数（秒）。采集器按请求计时后汇总；没有样本时整个字段缺省。
/// o/g/th 是算出它们的累加值（输出 token、生成秒数、TTFT 细分桶直方图），合并多台设备时据此重算。
/// 用不可变的引用类型：Usage 里有一百多处 perf，做成值类型会把本来就很大的 Usage 再撑大。
final class PerfStat: Codable, Equatable {
    private enum CodingKeys: String, CodingKey { case tps, ttft, n, o, g, tn, th, models, en, estimated }
    private let indexLock = NSLock()
    private var normalizedModels: [String: PerfModelStat]?
    let tps: Double
    let ttft: Double?
    let n: Int
    let o: Int?
    let g: Double?
    let tn: Int?
    let th: [String: Int]?
    let models: [String: PerfModelStat]?
    let en: Int?
    let estimated: Int?

    init(tps: Double, ttft: Double?, n: Int, o: Int? = nil, g: Double? = nil, tn: Int? = nil,
         th: [String: Int]? = nil, models: [String: PerfModelStat]? = nil, en: Int? = nil,
         estimated: Int? = nil) {
        self.tps = tps; self.ttft = ttft; self.n = n
        self.o = o; self.g = g; self.tn = tn; self.th = th; self.models = models
        self.en = en
        self.estimated = estimated
    }

    static func == (lhs: PerfStat, rhs: PerfStat) -> Bool {
        lhs.overall == rhs.overall && lhs.models == rhs.models
    }

    var overall: PerfModelStat {
        .init(tps: tps, ttft: ttft, n: n, o: o, g: g, tn: tn, th: th, en: en, estimated: estimated)
    }

    /// 按模型行的显示名找这一行的速度。两边名字出自同一套归并规则，但同一模型的大小写、
    /// 标点写法可能不完全一样（GLM-5.3 / glm 5.3），对不上时只比字母和数字。
    func model(named name: String) -> PerfModelStat? {
        guard let models, !models.isEmpty else { return nil }
        if let exact = models[name] { return exact }
        indexLock.lock()
        defer { indexLock.unlock() }
        if normalizedModels == nil {
            normalizedModels = Dictionary(models.map { (Self.matchKey($0.key), $0.value) },
                                          uniquingKeysWith: { first, _ in first })
        }
        return normalizedModels?[Self.matchKey(name)]
    }

    static func matchKey(_ name: String) -> String {
        String(String.UnicodeScalarView(
            name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// 跨设备合并：速度 = 输出 token 合计 ÷ 生成秒数合计，TTFT 按合并后的直方图重新取中位数。
    static func merged(_ lhs: PerfStat?, _ rhs: PerfStat?) -> PerfStat? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        let total = lhs.overall.merged(with: rhs.overall)
        var models = lhs.models ?? [:]
        for (name, stat) in rhs.models ?? [:] {
            models[name] = models[name].map { $0.merged(with: stat) } ?? stat
        }
        return PerfStat(tps: total.tps, ttft: total.ttft, n: total.n, o: total.o, g: total.g,
                        tn: total.tn, th: total.th, models: models.isEmpty ? nil : models,
                        en: total.en, estimated: total.estimated)
    }
}

struct PerfModelStat: Codable, Equatable {
    var tps: Double
    var ttft: Double?
    var n: Int
    var o: Int? = nil
    var g: Double? = nil
    var tn: Int? = nil
    var th: [String: Int]? = nil
    var en: Int? = nil
    var estimated: Int? = nil

    func merged(with other: PerfModelStat) -> PerfModelStat {
        let n = n + other.n
        var result = PerfModelStat(tps: 0, ttft: nil, n: n)
        if en != nil || other.en != nil { result.en = (en ?? 0) + (other.en ?? 0) }
        if estimated != nil || other.estimated != nil {
            result.estimated = (estimated ?? 0) + (other.estimated ?? 0)
        }
        if let o, let g, let otherO = other.o, let otherG = other.g, g + otherG > 0 {
            result.o = o + otherO
            result.g = g + otherG
            result.tps = (Double(o + otherO) / (g + otherG) * 10).rounded() / 10
        } else if n > 0 {
            // 没带累加值的旧数据只能按请求数加权
            result.tps = ((tps * Double(self.n) + other.tps * Double(other.n)) / Double(n) * 10).rounded() / 10
        }
        if let th, let otherTh = other.th {
            let hist = th.merging(otherTh, uniquingKeysWith: +)
            result.th = hist
            result.tn = hist.values.reduce(0, +)
            result.ttft = PerfModelStat.median(hist)
        } else {
            // 没有直方图时只能按样本数加权两边的中位数
            let left = tn ?? (ttft == nil ? 0 : self.n), right = other.tn ?? (other.ttft == nil ? 0 : other.n)
            if left + right > 0 {
                result.tn = left + right
                let value = ((ttft ?? 0) * Double(left) + (other.ttft ?? 0) * Double(right)) / Double(left + right)
                result.ttft = (value * 100).rounded() / 100
            }
        }
        return result
    }

    /// 和采集器同一套分桶：第 0 桶 [0, 0.05)，第 k 桶 [0.05×1.05^(k-1), 0.05×1.05^k)，桶内线性插值。
    static func median(_ hist: [String: Int]) -> Double? {
        let buckets = hist.compactMap { key, count in Int(key).map { ($0, count) } }
            .filter { $0.1 > 0 }.sorted { $0.0 < $1.0 }
        let total = buckets.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        func atRank(_ rank: Int) -> Double {
            var seen = 0
            for (bucket, count) in buckets {
                if seen + count >= rank {
                    let low = bucket <= 0 ? 0 : 0.05 * pow(1.05, Double(bucket - 1))
                    let high = 0.05 * pow(1.05, Double(max(bucket, 0)))
                    return low + (high - low) * ((Double(rank - seen) - 0.5) / Double(count))
                }
                seen += count
            }
            return 0
        }
        return ((atRank((total + 1) / 2) + atRank((total + 2) / 2)) / 2 * 100).rounded() / 100
    }
}

struct ClaudeRange: Codable {
    var hit: Double
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var cost: Double
    var models: [ClaudeModelStat] = []
    var sessions: Int = 0
    var perf: PerfStat? = nil

    var tokens: Int { `in` + out + cr + cw }
    var hasUsage: Bool { sessions > 0 || tokens > 0 }
}

struct ClaudeRanges: Codable {
    var today: ClaudeRange
    var yesterday: ClaudeRange
    var week: ClaudeRange
    var last_week: ClaudeRange
    var month: ClaudeRange
    var year: ClaudeRange
    var all: ClaudeRange?
    func get(_ k: RangeKey) -> ClaudeRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: ClaudeRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct ClaudeStat: Codable {
    var ranges: ClaudeRanges
    var session_name: String
    var session_total: Int
    var q5: Double?
    var q5_reset: Int?
    var q7: Double?
    var q7_reset: Int?
    var qf: Double?
    var qf_reset: Int?
    var q_updated: Int?
    var q5_stale: Bool?
    var q7_stale: Bool?
    var qf_stale: Bool?
    var desktop_recorded_only: Bool?
}

struct CodexRange: Codable {
    var hit: Double
    var `in`: Int
    var cached: Int
    var out: Int
    var reason: Int
    var cost: Double
    var sessions: Int = 0
    var models: [TokenModelStat] = []
    var perf: PerfStat? = nil

    var tokens: Int { `in` + cached + out }

    // The ledger can retain tokens after the original sessions have been removed.
    var hasUsage: Bool { sessions > 0 || `in` > 0 || cached > 0 || out > 0 || reason > 0 }

    init(hit: Double = 0, `in` input: Int = 0, cached: Int = 0, out: Int = 0,
         reason: Int = 0, cost: Double = 0, sessions: Int = 0, models: [TokenModelStat] = []) {
        self.hit = hit
        self.in = input
        self.cached = cached
        self.out = out
        self.reason = reason
        self.cost = cost
        self.sessions = sessions
        self.models = models
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        cached = try c.decodeIfPresent(Int.self, forKey: .cached) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        // A peer without the latest catalog may still send bare GPT IDs. Normalize only
        // Codex numeric GPT versions and leave custom provider prefixes intact.
        for i in models.indices {
            guard let id = models[i].modelId?.lowercased(), id.hasPrefix("gpt-"),
                  id.range(of: #"^gpt-\d+(?:\.\d+)?(?:-[a-z0-9]+)*$"#, options: .regularExpression) != nil
            else { continue }
            models[i].modelId = "openai/" + id
        }
        perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
    }
}

struct CodexRanges: Codable {
    var today: CodexRange
    var yesterday: CodexRange
    var week: CodexRange
    var last_week: CodexRange
    var month: CodexRange
    var year: CodexRange
    var all: CodexRange?
    func get(_ k: RangeKey) -> CodexRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: CodexRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

/// Exact Codex plan_type values. Other plans (including edu_pro) must not
/// inherit a personal Pro tier just because their identifiers contain "pro".
enum CodexSubscription: String {
    case plus
    case pro100 = "prolite"
    case pro200 = "pro"
    case pro500 = "promax"
    case businessPremium = "self_serve_business_prolite"

    var label: String {
        switch self {
        case .plus: return "Plus"
        case .pro100: return "Pro 100"
        case .pro200: return "Pro 200"
        case .pro500: return "Pro 500"
        case .businessPremium: return "Business Premium"
        }
    }
}

struct CodexStat: Codable {
    var ranges: CodexRanges
    var reserveRanges: CodexRanges?
    var reserveQuota: CodexReserveQuota?
    var monthlyQuota: CodexMonthlyQuota?
    var p5: Double?
    var pw: Double?
    var r5: Int?
    var rw: Int?
    var q_updated: Int?
    var p5_stale: Bool?
    var pw_stale: Bool?
    var plan: String?
    var reset_cards: CodexResetCards?

    var subscription: CodexSubscription? {
        guard let plan else { return nil }
        return CodexSubscription(rawValue: plan.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    // https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac
    var excludesSkydive: Bool { subscription == .plus }

    var hasQuotaData: Bool {
        p5 != nil || pw != nil || monthlyQuota != nil || reserveQuota != nil || (reset_cards?.count ?? 0) > 0
    }

    enum CodingKeys: String, CodingKey {
        case ranges
        case reserveRanges = "reserve_ranges"
        case reserveQuota = "reserve_quota"
        case monthlyQuota = "monthly_quota"
        case p5, pw, r5, rw, q_updated, p5_stale, pw_stale, plan, reset_cards
    }
}

struct CodexMonthlyQuota: Codable {
    var remaining: Double
    var reset: Int
    var below_one: Bool
    var stale: Bool
}

struct CodexResetCards: Codable {
    var count: Int
    var expires: [Int]
    var updated: Int?
}

struct CodexReserveQuota: Codable {
    var usedPercent: Double?
    var resetsAt: Int?
    var windowMinutes: Int?
    var plan: String?
    var updated: Int?
    var stale: Bool?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case resetsAt = "resets_at"
        case windowMinutes = "window_minutes"
        case plan, updated, stale
    }
}

struct GeminiModelStat: Codable, Identifiable {
    var name: String
    var `in`: Int
    var out: Int
    var cached: Int
    var thoughts: Int
    var cost: Double
    var pin: Double      // 输入单价 $/M
    var pout: Double     // 输出单价 $/M
    var pcr: Double?     // 缓存读单价 $/M；老数据没有
    var id: String { name }
}

struct GeminiRange: Codable {
    var hit: Double
    var `in`: Int
    var out: Int
    var cached: Int
    var thoughts: Int
    var cost: Double
    var models: [GeminiModelStat] = []
    var sessions: Int = 0
    var perf: PerfStat? = nil

    var totalTokens: Int { self.in + out + cached + thoughts }
    var hasUsage: Bool { sessions > 0 || totalTokens > 0 }
}

struct GeminiRanges: Codable {
    var today: GeminiRange
    var yesterday: GeminiRange
    var week: GeminiRange
    var last_week: GeminiRange
    var month: GeminiRange
    var year: GeminiRange
    var all: GeminiRange?

    func get(_ k: RangeKey) -> GeminiRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: GeminiRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct GeminiProfileUsage: Codable {
    var label: String?
    var tokens: [String: Int]
}

struct GeminiStat: Codable {
    var ranges: GeminiRanges
    var profiles: [GeminiProfileUsage]?
}

struct GrokRange: Codable {
    var tokens: Int
    var hit: Double = 0
    var `in`: Int = 0
    var out: Int = 0
    var cr: Int = 0
    var cw: Int = 0
    var reason: Int = 0
    var cost: Double = 0
    var models: [TokenModelStat] = []
    var usage_available: Bool = false
    var usage_calls: Int = 0
    var usage_sessions: Int = 0
    var sessions: Int = 0
    var turns: Int?
    var tools: Int?
    var duration: Int?
    var ctx_used: Int?
    var ctx_window: Int?
    var ctx: Double?
    var errors: Int?
    var cancellations: Int?
    var ttft: Int?
    var response: Int?
    var perf: PerfStat? = nil

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
        usage_available = try c.decodeIfPresent(Bool.self, forKey: .usage_available) ?? false
        usage_calls = try c.decodeIfPresent(Int.self, forKey: .usage_calls) ?? 0
        usage_sessions = try c.decodeIfPresent(Int.self, forKey: .usage_sessions) ?? 0
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        turns = try c.decodeIfPresent(Int.self, forKey: .turns)
        tools = try c.decodeIfPresent(Int.self, forKey: .tools)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        ctx_used = try c.decodeIfPresent(Int.self, forKey: .ctx_used)
        ctx_window = try c.decodeIfPresent(Int.self, forKey: .ctx_window)
        ctx = try c.decodeIfPresent(Double.self, forKey: .ctx)
        errors = try c.decodeIfPresent(Int.self, forKey: .errors)
        cancellations = try c.decodeIfPresent(Int.self, forKey: .cancellations)
        ttft = try c.decodeIfPresent(Int.self, forKey: .ttft)
        response = try c.decodeIfPresent(Int.self, forKey: .response)
    }
}

struct GrokRanges: Codable {
    var today: GrokRange
    var yesterday: GrokRange
    var week: GrokRange
    var last_week: GrokRange
    var month: GrokRange
    var year: GrokRange
    var all: GrokRange?
    func get(_ k: RangeKey) -> GrokRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: GrokRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct GrokProductUsage: Codable, Identifiable {
    var name: String
    var pct: Double?
    var id: String { name }
}

struct GrokStat: Codable {
    var ranges: GrokRanges
    var model: String?
    /// 本周期已用百分比（0–100）。
    var pct: Double?
    /// 周期重置时间（unix epoch 秒）。
    var reset: Int?
    /// 套餐名，如 SuperGrok。
    var plan: String?
    /// 分产品已用百分比（GrokBuild / Api 等）。
    var products: [GrokProductUsage] = []
    /// week / month。
    var window: String?
    /// log / live / cache。
    var source: String?
    var q_updated: Int?
    var stale: Bool?
    /// 实时开关开着，但 Grok 登录已过期：没有发请求，显示的是本地日志里的额度。
    var auth_expired: Bool?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ranges = try c.decode(GrokRanges.self, forKey: .ranges)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        pct = try c.decodeIfPresent(Double.self, forKey: .pct)
        reset = try c.decodeIfPresent(Int.self, forKey: .reset)
        plan = try c.decodeIfPresent(String.self, forKey: .plan)
        products = try c.decodeIfPresent([GrokProductUsage].self, forKey: .products) ?? []
        window = try c.decodeIfPresent(String.self, forKey: .window)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        q_updated = try c.decodeIfPresent(Int.self, forKey: .q_updated)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale)
        auth_expired = try c.decodeIfPresent(Bool.self, forKey: .auth_expired)
    }
}

struct QoderRange: Codable {
    var `in`: Int = 0
    var out: Int = 0
    var cr: Int = 0
    var cw: Int = 0
    var credits: Double = 0
    var usage_calls: Int = 0
    var usage_available: Bool = false
    var hit: Double = 0
    var models: [TokenModelStat] = []
    var sessions: Int = 0
    var calls: Int = 0
    var sub_agents: Int = 0
    var turns: Int = 0
    var duration: Int = 0
    var ctx: Double = 0
    var tools: Int = 0
    var est: Int = 0
    var perf: PerfStat? = nil

    var totalTokens: Int { self.in + out + cr + cw }

    enum CodingKeys: String, CodingKey {
        case `in`, out, cr, cw, credits, usage_calls, usage_available, hit, models
        case sessions, calls, sub_agents, turns, duration, ctx, tools, est, perf
    }

    init(`in` input: Int = 0, out: Int = 0, cr: Int = 0, cw: Int = 0,
         credits: Double = 0, usage_calls: Int = 0, usage_available: Bool = false,
         hit: Double = 0, models: [TokenModelStat] = [],
         sessions: Int = 0, calls: Int = 0, sub_agents: Int = 0,
         turns: Int = 0, duration: Int = 0, ctx: Double = 0,
         tools: Int = 0, est: Int = 0) {
        self.in = input
        self.out = out
        self.cr = cr
        self.cw = cw
        self.credits = credits
        self.usage_calls = usage_calls
        self.usage_available = usage_available
        self.hit = hit
        self.models = models
        self.sessions = sessions
        self.calls = calls
        self.sub_agents = sub_agents
        self.turns = turns
        self.duration = duration
        self.ctx = ctx
        self.tools = tools
        self.est = est
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.in = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        self.out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        self.cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        self.cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        self.credits = try c.decodeIfPresent(Double.self, forKey: .credits) ?? 0
        self.usage_calls = try c.decodeIfPresent(Int.self, forKey: .usage_calls) ?? 0
        self.usage_available = try c.decodeIfPresent(Bool.self, forKey: .usage_available) ?? false
        self.hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        self.models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        self.sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        self.calls = try c.decodeIfPresent(Int.self, forKey: .calls) ?? 0
        self.sub_agents = try c.decodeIfPresent(Int.self, forKey: .sub_agents) ?? 0
        self.turns = try c.decodeIfPresent(Int.self, forKey: .turns) ?? 0
        self.duration = try c.decodeIfPresent(Int.self, forKey: .duration) ?? 0
        self.ctx = try c.decodeIfPresent(Double.self, forKey: .ctx) ?? 0
        self.tools = try c.decodeIfPresent(Int.self, forKey: .tools) ?? 0
        self.est = try c.decodeIfPresent(Int.self, forKey: .est) ?? 0
        self.perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
    }
}

struct QoderRanges: Codable {
    var today: QoderRange
    var yesterday: QoderRange
    var week: QoderRange
    var last_week: QoderRange
    var month: QoderRange
    var year: QoderRange
    var all: QoderRange? = nil
    static var empty: QoderRanges {
        let r = QoderRange()
        return QoderRanges(today: r, yesterday: r, week: r, last_week: r, month: r, year: r)
    }
    func get(_ k: RangeKey) -> QoderRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: QoderRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

struct QoderStat: Codable {
    var ranges: QoderRanges
    var model: String?
}

struct QoderIdeRange: Codable {
    var `in`: Int
    var out: Int
    var cached: Int = 0
    var sessions: Int = 0
    var sub_agents: Int = 0
    var calls: Int = 0
    var messages: Int = 0
    var ctx: Double = 0
    var duration: Int = 0

    enum CodingKeys: String, CodingKey {
        case `in`, out, cached, sessions, sub_agents, calls, messages, ctx, duration
    }

    init(`in` input: Int = 0, out: Int = 0, cached: Int = 0, sessions: Int = 0,
         sub_agents: Int = 0, calls: Int = 0, messages: Int = 0,
         ctx: Double = 0, duration: Int = 0) {
        self.in = input
        self.out = out
        self.cached = cached
        self.sessions = sessions
        self.sub_agents = sub_agents
        self.calls = calls
        self.messages = messages
        self.ctx = ctx
        self.duration = duration
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.`in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        self.out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        self.cached = try c.decodeIfPresent(Int.self, forKey: .cached) ?? 0
        self.sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        self.sub_agents = try c.decodeIfPresent(Int.self, forKey: .sub_agents) ?? 0
        self.calls = try c.decodeIfPresent(Int.self, forKey: .calls) ?? 0
        self.messages = try c.decodeIfPresent(Int.self, forKey: .messages) ?? 0
        self.ctx = try c.decodeIfPresent(Double.self, forKey: .ctx) ?? 0
        self.duration = try c.decodeIfPresent(Int.self, forKey: .duration) ?? 0
    }
}

struct QoderIdeRanges: Codable {
    var today: QoderIdeRange
    var yesterday: QoderIdeRange
    var week: QoderIdeRange
    var last_week: QoderIdeRange
    var month: QoderIdeRange
    var year: QoderIdeRange
    var all: QoderIdeRange? = nil
    static var empty: QoderIdeRanges {
        let r = QoderIdeRange()
        return QoderIdeRanges(today: r, yesterday: r, week: r, last_week: r, month: r, year: r)
    }
    func get(_ k: RangeKey) -> QoderIdeRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: QoderIdeRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}

/// A member's charges across devices are separate from the device token ranges.
struct QoderIdeBilling: Decodable {
    struct Bill: Decodable {
        var credits: Double
        var partial: Bool
    }
    var ranges: [String: Bill]
    var as_of: Int?
    var stale: Bool
}

struct QoderIdeStat: Codable {
    // Only the live collector can verify which member is configured.
    private enum CodingKeys: String, CodingKey { case ranges, model }
    var ranges: QoderIdeRanges
    var model: String?
    var billing: QoderIdeBilling? = nil
}

struct HermesRange: Codable {
    var hit: Double
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var reason: Int
    var cost: Double
    var sessions: Int = 0
    var models: [TokenModelStat] = []
    var perf: PerfStat? = nil
}
/// Codex speed selected in the local log, priced separately for each context length.
struct CodexServiceTier: Codable, Equatable {
    let tier: String
    let long_context: Bool
    let fallback: Bool
    var requests: Int
    var cost: Double
    let pin: Double
    let pout: Double
    let pcr: Double
    var threshold: Int? = nil

    // Rates identify a row across refreshes even as request counts and costs grow.
    struct Rate: Hashable {
        let speed: String
        let longContext, fallback: Bool
        let input, output, cached: Double
        let threshold: Int?
    }
    var rate: Rate {
        Rate(speed: tier, longContext: long_context, fallback: fallback,
             input: pin, output: pout, cached: pcr, threshold: threshold)
    }

    func sameRate(as other: Self) -> Bool { rate == other.rate }
}

struct TokenModelStat: Codable, Identifiable {
    var modelId: String?
    var name: String
    var tokens: Int?
    var requests: Int?
    var `in`: Int
    var out: Int
    var cr: Int = 0
    var cw: Int = 0
    var reason: Int = 0
    var cost_cny: Double? = nil
    var cost: Double
    var credits: Double = 0
    var pin: Double = 0
    var pout: Double = 0
    var pcr: Double = 0
    /// 这个模型没有公开价、按别的模型估算成本时，参照的那个模型名。
    var pref: String? = nil
    var serviceTiers: [CodexServiceTier]?
    var id: String { modelId ?? name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        name = try c.decode(String.self, forKey: .name)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
        requests = try? c.decodeIfPresent(Int.self, forKey: .requests)
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        credits = try c.decodeIfPresent(Double.self, forKey: .credits) ?? 0
        cost_cny = try c.decodeIfPresent(Double.self, forKey: .cost_cny)
        pin = try c.decodeIfPresent(Double.self, forKey: .pin) ?? 0
        pout = try c.decodeIfPresent(Double.self, forKey: .pout) ?? 0
        pcr = try c.decodeIfPresent(Double.self, forKey: .pcr) ?? 0
        pref = try c.decodeIfPresent(String.self, forKey: .pref)
        serviceTiers = try c.decodeIfPresent([CodexServiceTier].self, forKey: .serviceTiers)
    }

    private enum CodingKeys: String, CodingKey {
        case modelId = "model_id"
        case serviceTiers = "service_tiers"
        case name, tokens, `in`, out, cr, cw, reason, cost, cost_cny, pin, pout, pcr, pref
        case credits, requests
    }
}
struct HermesRanges: Codable {
    var today, yesterday, week, last_week, month, year: HermesRange
    var all: HermesRange? = nil
    func get(_ k: RangeKey) -> HermesRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: HermesRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}
struct HermesStat: Codable { var ranges: HermesRanges }

struct OpenClawRange: Codable {
    var tasks: Int
    var completed: Int
    var failed: Int
    var hit: Double
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var reason: Int = 0
    var cost: Double
    var sessions: Int
    var models: [TokenModelStat]
    var perf: PerfStat? = nil

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try c.decode(Int.self, forKey: .tasks)
        completed = try c.decode(Int.self, forKey: .completed)
        failed = try c.decode(Int.self, forKey: .failed)
        hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
    }
}
struct OpenClawRanges: Codable {
    var today, yesterday, week, last_week, month, year: OpenClawRange
    var all: OpenClawRange? = nil
    func get(_ k: RangeKey) -> OpenClawRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: OpenClawRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}
struct OpenClawStat: Codable { var ranges: OpenClawRanges }

struct TokenUsageRange: Codable {
    var tokens: Int
    var hit: Double
    var `in`: Int
    var out: Int
    var cr: Int
    var cw: Int
    var reason: Int
    var cost_cny: Double? = nil
    var cost: Double
    var credits: Double
    var requests: Int
    var tool_calls: Int?
    var sessions: Int = 0
    var models: [TokenModelStat] = []
    var coverage: String?
    var perf: PerfStat? = nil
    var has_recorded_cost: Bool? = nil

    var hasRecordedCost: Bool { has_recorded_cost == true || cost > 0 || (cost_cny ?? 0) > 0 }

    var totalTokens: Int {
        tokens > 0 ? tokens : `in` + out + cr + cw + reason
    }

    var hasComponents: Bool {
        `in` + out + cr + cw + reason > 0
    }

    init(tokens: Int = 0, hit: Double = 0, `in` input: Int = 0, out: Int = 0,
         cr: Int = 0, cw: Int = 0, reason: Int = 0, cost: Double = 0,
         credits: Double = 0, requests: Int = 0, sessions: Int = 0, models: [TokenModelStat] = [],
         coverage: String? = nil) {
        self.tokens = tokens
        self.hit = hit
        self.in = input
        self.out = out
        self.cr = cr
        self.cw = cw
        self.reason = reason
        self.cost = cost
        self.credits = credits
        self.requests = requests
        self.sessions = sessions
        self.models = models
        self.coverage = coverage
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        hit = try c.decodeIfPresent(Double.self, forKey: .hit) ?? 0
        `in` = try c.decodeIfPresent(Int.self, forKey: .in) ?? 0
        out = try c.decodeIfPresent(Int.self, forKey: .out) ?? 0
        cr = try c.decodeIfPresent(Int.self, forKey: .cr) ?? 0
        cw = try c.decodeIfPresent(Int.self, forKey: .cw) ?? 0
        reason = try c.decodeIfPresent(Int.self, forKey: .reason) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        credits = try c.decodeIfPresent(Double.self, forKey: .credits) ?? 0
        cost_cny = try c.decodeIfPresent(Double.self, forKey: .cost_cny)
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        tool_calls = try? c.decodeIfPresent(Int.self, forKey: .tool_calls)
        sessions = try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        models = try c.decodeIfPresent([TokenModelStat].self, forKey: .models) ?? []
        coverage = try c.decodeIfPresent(String.self, forKey: .coverage)
        has_recorded_cost = try c.decodeIfPresent(Bool.self, forKey: .has_recorded_cost)
        perf = try? c.decodeIfPresent(PerfStat.self, forKey: .perf)
    }
}
struct TokenUsageRanges: Codable {
    var today, yesterday, week, last_week, month, year: TokenUsageRange
    var all: TokenUsageRange? = nil
    static var empty: TokenUsageRanges {
        let r = TokenUsageRange()
        return TokenUsageRanges(today: r, yesterday: r, week: r, last_week: r, month: r, year: r)
    }
    func get(_ k: RangeKey) -> TokenUsageRange {
        switch k {
        case .today: return today; case .yesterday: return yesterday
        case .week: return week; case .lastWeek: return last_week
        case .month: return month; case .year: return year
        case .all: return all ?? year
        }
    }
    mutating func set(_ k: RangeKey, _ v: TokenUsageRange) {
        switch k {
        case .today: today = v; case .yesterday: yesterday = v
        case .week: week = v; case .lastWeek: last_week = v
        case .month: month = v; case .year: year = v
        case .all: all = v
        }
    }
}
struct TokenUsageStat: Codable { var ranges: TokenUsageRanges }

/// Kimi Code 既有本地 token 统计,也有官方额度(5h 滚动窗口 + 订阅周期)。
/// 订阅窗口的周期长度接口没有给,因此只透传它返回的重置时刻,不替它命名周期。
struct KimiCodeStat: Codable {
    var ranges: TokenUsageRanges
    var subscription_period: String? = nil
    var p7: Double? = nil
    var r7: Int? = nil
    var p7_stale: Bool? = nil
    var p5: Double? = nil
    var pw: Double? = nil
    var r5: Int? = nil
    var rw: Int? = nil
    var q_updated: Int? = nil
    var p5_stale: Bool? = nil
    var pw_stale: Bool? = nil
    var plan: String? = nil

    var hasQuota: Bool { p5 != nil || pw != nil || p7 != nil }
    var hasStaleQuota: Bool { p5_stale == true || pw_stale == true || p7_stale == true }
}

/// A single quota bucket reported by the QwenWork desktop app.
/// `total == 0` does not imply that the bucket is empty: some plans expose
/// only an absolute remaining-credit balance.
struct QwenWorkQuotaSegment: Codable, Identifiable {
    var id = ""
    var kind = ""
    var total: Double?
    var used: Double?
    var remaining: Double?
    var percentage_used: Double?
    var unit: String?
    var renews_at: Int?
    var expires_at: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        total = try? c.decodeIfPresent(Double.self, forKey: .total)
        used = try? c.decodeIfPresent(Double.self, forKey: .used)
        remaining = try? c.decodeIfPresent(Double.self, forKey: .remaining)
        percentage_used = try? c.decodeIfPresent(Double.self, forKey: .percentage_used)
        unit = try? c.decodeIfPresent(String.self, forKey: .unit)
        renews_at = try? c.decodeIfPresent(Int.self, forKey: .renews_at)
        expires_at = try? c.decodeIfPresent(Int.self, forKey: .expires_at)
    }
}

/// A team/shared package is displayed separately and never added to the
/// personal credit balance.
struct QwenWorkSharedQuota: Codable {
    var total: Double?
    var used: Double?
    var remaining: Double?
    var percentage_used: Double?
    var unit: String?
    var expires_at: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = try? c.decodeIfPresent(Double.self, forKey: .total)
        used = try? c.decodeIfPresent(Double.self, forKey: .used)
        remaining = try? c.decodeIfPresent(Double.self, forKey: .remaining)
        percentage_used = try? c.decodeIfPresent(Double.self, forKey: .percentage_used)
        unit = try? c.decodeIfPresent(String.self, forKey: .unit)
        expires_at = try? c.decodeIfPresent(Int.self, forKey: .expires_at)
    }
}

struct QwenWorkQuota: Codable {
    var available = false
    var remaining: Double?
    var remaining_pct: Double?
    var exceeded = false
    var is_team = false
    var expires_at: Int?
    var plan_expiration: Int?
    var segments: [QwenWorkQuotaSegment] = []
    var shared: QwenWorkSharedQuota?
    var source: String?
    var updated: Int?
    var stale = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? false
        remaining = try? c.decodeIfPresent(Double.self, forKey: .remaining)
        remaining_pct = try? c.decodeIfPresent(Double.self, forKey: .remaining_pct)
        exceeded = (try? c.decodeIfPresent(Bool.self, forKey: .exceeded)) ?? false
        is_team = (try? c.decodeIfPresent(Bool.self, forKey: .is_team)) ?? false
        expires_at = try? c.decodeIfPresent(Int.self, forKey: .expires_at)
        plan_expiration = try? c.decodeIfPresent(Int.self, forKey: .plan_expiration)
        segments = (try? c.decodeIfPresent([QwenWorkQuotaSegment].self, forKey: .segments)) ?? []
        shared = try? c.decodeIfPresent(QwenWorkSharedQuota.self, forKey: .shared)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        updated = try? c.decodeIfPresent(Int.self, forKey: .updated)
        stale = (try? c.decodeIfPresent(Bool.self, forKey: .stale)) ?? false
    }
}

struct ProviderQuotaWindow: Codable, Identifiable, Equatable {
    var id = ""
    var title = ""
    var used_pct: Double?
    var remaining_pct: Double?
    var remaining_label: String?
    var reset: Int?
    var window_minutes: Int?
    var detail: String?
    var usage_known = true
    var scope: String?

    var resolvedRemainingPct: Double? {
        if let remaining = remaining_pct, remaining.isFinite {
            return max(0, min(100, remaining))
        }
        guard usage_known, let used = used_pct, used.isFinite else { return nil }
        return max(0, min(100, 100 - used))
    }

    init(
        id: String = "",
        title: String = "",
        used_pct: Double? = nil,
        remaining_pct: Double? = nil,
        reset: Int? = nil,
        window_minutes: Int? = nil,
        detail: String? = nil,
        usage_known: Bool = true,
        scope: String? = nil
    ) {
        self.id = id
        self.title = title.isEmpty ? id : title
        self.used_pct = used_pct
        self.remaining_pct = remaining_pct
        self.reset = reset
        self.window_minutes = window_minutes
        self.detail = detail
        self.usage_known = usage_known
        self.scope = scope
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? id
        used_pct = try? c.decodeIfPresent(Double.self, forKey: .used_pct)
        remaining_pct = try? c.decodeIfPresent(Double.self, forKey: .remaining_pct)
        remaining_label = try? c.decodeIfPresent(String.self, forKey: .remaining_label)
        reset = try? c.decodeIfPresent(Int.self, forKey: .reset)
        window_minutes = try? c.decodeIfPresent(Int.self, forKey: .window_minutes)
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        usage_known = (try? c.decodeIfPresent(Bool.self, forKey: .usage_known)) ?? true
        scope = try? c.decodeIfPresent(String.self, forKey: .scope)
    }
}

struct AntigravityAccountSnapshot: Codable, Identifiable, Equatable {
    var account: String = ""
    var plan: String?
    var windows: [ProviderQuotaWindow] = []
    var updated: Int?

    var id: String { account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    init(
        account: String = "",
        plan: String? = nil,
        windows: [ProviderQuotaWindow] = [],
        updated: Int? = nil
    ) {
        self.account = account
        self.plan = plan
        self.windows = windows
        self.updated = updated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        account = (try? c.decodeIfPresent(String.self, forKey: .account)) ?? ""
        plan = try? c.decodeIfPresent(String.self, forKey: .plan)
        windows = (try? c.decodeIfPresent([ProviderQuotaWindow].self, forKey: .windows)) ?? []
        updated = try? c.decodeIfPresent(Int.self, forKey: .updated)
    }

    func window(id: String) -> ProviderQuotaWindow? {
        windows.first { $0.id == id }
    }
}

struct ProviderQuotaDetail: Codable {
    var label = ""
    var value = ""
    var secondary: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        secondary = try? c.decodeIfPresent(String.self, forKey: .secondary)
    }
}

struct GrokBotUsageFetch: Codable {
    let status: String
    let reported_events: Int?
    let received_events: Int?
    let accepted_events: Int?
    let latest_day: String?
    let latest_usage: TokenUsageRange?
    let complete_from_day: String?
    let billing_latest: String?

    var billingLabel: String? {
        guard let latest = billing_latest, !latest.isEmpty else { return nil }
        return status == "partial"
            ? L("接口明细不全 · 最新账单 %@", latest)
            : L("最新账单记录 · %@", latest)
    }

    var gapLabel: String? {
        guard status == "partial", let reported = reported_events,
              let accepted = accepted_events ?? received_events,
              accepted >= 0, reported > accepted else { return nil }
        return accepted == 0
            ? L("本次未获取到可计量的 Token 明细")
            : L("本次明细 %@ / %@ 条", accepted, reported)
    }
}

struct ProviderQuotaStat: Codable {
    var available = false
    var status: String?
    var plan: String?
    var account: String?
    var account_id: String?
    var accounts: [ProviderQuotaStat]?
    var mixed_since: Int?

    var hasMixedUsage: Bool { mixed_since != nil || (accounts?.count ?? 0) > 1 }

    /// Never store labels or session credentials in the local timeline.
    var historyID: String? {
        guard let account, !account.isEmpty, let id = account_id, id.utf8.count == 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return id
    }

    func antigravityHistory(at date: Date = Date()) -> [String: Double] {
        var readings: [String: Double] = [:]
        for item in accounts ?? [self] {
            let id = item.historyID
            guard id != nil || (!hasMixedUsage && item.account == nil) else { continue }
            for (key, value) in item.remainingByWindow(at: date)
                where key.hasPrefix("antigravity-") && key.hasSuffix("-weekly") {
                readings[id.map { $0 + ":" + key } ?? key] = value
            }
        }
        return readings
    }
    var windows: [ProviderQuotaWindow] = []
    var details: [ProviderQuotaDetail] = []
    var usage: TokenUsageStat? = nil
    var usage_fetch: GrokBotUsageFetch?
    var source: String?
    var updated: Int?
    var stale = false
    var other_accounts: [AntigravityAccountSnapshot] = []

    /// Only current, known quota readings may become history points.
    func remainingByWindow(at date: Date = Date()) -> [String: Double] {
        guard available, !stale, (accounts?.count ?? 0) < 2 else { return [:] }
        let now = Int(date.timeIntervalSince1970)
        return windows.reduce(into: [:]) { result, window in
            guard !window.id.isEmpty, window.usage_known,
                  let used = window.used_pct, used.isFinite, (0...100).contains(used),
                  window.reset.map({ $0 > now }) ?? true else { return }
            result[window.id] = 100 - used
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = (try? c.decodeIfPresent(Bool.self, forKey: .available)) ?? false
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        plan = try? c.decodeIfPresent(String.self, forKey: .plan)
        account = try? c.decodeIfPresent(String.self, forKey: .account)
        account_id = try? c.decodeIfPresent(String.self, forKey: .account_id)
        mixed_since = try? c.decodeIfPresent(Int.self, forKey: .mixed_since)
        accounts = try? c.decodeIfPresent([ProviderQuotaStat].self, forKey: .accounts)
        windows = (try? c.decodeIfPresent([ProviderQuotaWindow].self, forKey: .windows)) ?? []
        details = (try? c.decodeIfPresent([ProviderQuotaDetail].self, forKey: .details)) ?? []
        usage = try? c.decodeIfPresent(TokenUsageStat.self, forKey: .usage)
        usage_fetch = try? c.decodeIfPresent(GrokBotUsageFetch.self, forKey: .usage_fetch)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        updated = try? c.decodeIfPresent(Int.self, forKey: .updated)
        stale = (try? c.decodeIfPresent(Bool.self, forKey: .stale)) ?? false
        other_accounts = (try? c.decodeIfPresent([AntigravityAccountSnapshot].self, forKey: .other_accounts)) ?? []
    }
}

struct OpenCodeStat: Codable {
    var ranges: TokenUsageRanges
    var quota: ProviderQuotaStat?

    private enum QuotaKeys: String, CodingKey { case available, status }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ranges = try c.decode(TokenUsageRanges.self, forKey: .ranges)
        // An empty quota represents a disabled query. An explicit failure still has a quota section.
        if let keys = try? c.nestedContainer(keyedBy: QuotaKeys.self, forKey: .quota),
           keys.contains(.available) || keys.contains(.status) {
            quota = try c.decode(ProviderQuotaStat.self, forKey: .quota)
        }
    }
}

struct GrokBotStat: Codable {
    var ranges: QoderRanges
    var quota: ProviderQuotaStat

    static var empty: GrokBotStat {
        GrokBotStat(ranges: .empty, quota: ProviderQuotaStat())
    }

    init(ranges: QoderRanges, quota: ProviderQuotaStat) {
        self.ranges = ranges
        self.quota = quota
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ranges = (try? c.decodeIfPresent(QoderRanges.self, forKey: .ranges)) ?? .empty
        quota = (try? c.decodeIfPresent(ProviderQuotaStat.self, forKey: .quota))
            ?? ProviderQuotaStat()
    }
}

struct MuseRange: Codable {
    var input = 0
    var output = 0
    var count = 0
    var speed_count = 0
    var tps: Double?
    var ttft: Double?
    var tokens: Int { input + output }
}

struct MuseStat: Codable {
    var ranges: [String: MuseRange] = [:]
    var scope: String?
    var available: Bool?
    var usage_off: Bool?
    var snapshot_total: Int?
    var snapshot_time: Int?

    func get(_ key: RangeKey) -> MuseRange { ranges[key.rawValue] ?? .init() }
}

struct SkydiveRange: Codable {
    var sessions = 0
    var tasks = 0
    var seconds: Double = 0

    var duration: String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e11 else { return "—" }
        if seconds > 0 && seconds < 1 { return "<1s" }
        return Fmt.duration(Int(seconds.rounded()) * 1000)
    }
}

struct SkydiveStat: Codable {
    var ranges: [String: SkydiveRange] = [:]
    var cycle_reset: Int?
    var cycle_seconds: Double?
    var partial: Bool?

    var hasActivity: Bool {
        ranges.values.contains { $0.sessions > 0 || $0.tasks > 0 }
    }

    func get(_ key: RangeKey) -> SkydiveRange { ranges[key.rawValue] ?? .init() }

    // No standalone pool. An expired Codex reading can lack a reset and
    // default to zero used. That is not evidence of a fresh shared allowance.
    func sharedWeek(_ codex: CodexStat, now: Date = Date()) -> (remaining: Double, reset: Int)? {
        // A Plus account can report a valid Codex quota even though it
        // cannot use Skydive. Local history can outlive a plan change.
        guard !codex.excludesSkydive,
              let used = codex.pw, (0...100).contains(used), codex.pw_stale != true,
              let reset = codex.rw, Double(reset) > now.timeIntervalSince1970,
              Double(reset) <= now.timeIntervalSince1970 + 604800 else { return nil }
        return (100 - used, reset)
    }
}

enum SkydiveSpeed: String, CaseIterable {
    case standard, fastest

    // Use the old picker only as a speed preference until the new key is set.
    // An old manually selected tier must never override the current account.
    static func legacyDefault(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: "skydiveEstimateBasis") == "fastest" ? .fastest : .standard
    }

    var pro500Hours: Double { self == .fastest ? 2.7 : 25 }

    var label: String {
        let name = self == .fastest ? "Fastest" : L("默认")
        return name + " · " + L("%@h/周", String(format: "%g", pro500Hours))
    }
}

/// Full-week equivalents if the entire shared allowance is spent on Skydive.
/// https://openai.com/index/meet-skydive/
struct SkydiveBasis {
    let plan: CodexSubscription?
    let speed: SkydiveSpeed

    var allowsSpeedSelection: Bool { plan == .pro500 }

    private var weeklyHours: Double? {
        switch plan {
        case .pro100, .businessPremium: return 5
        case .pro200: return 10
        case .pro500: return speed.pro500Hours
        case .plus, nil: return nil
        }
    }

    var label: String {
        guard let plan else { return L("默认速度 · 5–25h/周") }
        guard let weeklyHours else { return plan.label }
        let detail = allowsSpeedSelection ? speed.label : L("%@h/周", String(format: "%g", weeklyHours))
        return plan.label + " · " + detail
    }

    func estimate(seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0, seconds <= 604800 else { return nil }
        func percent(_ hours: Double) -> String {
            let value = seconds / (hours * 36)
            return value < 0.1 ? "<0.1" : String(format: "%.1f", value)
        }
        if let weeklyHours { return "\(percent(weeklyHours))%" }
        // Only a missing tier can use the default-speed range.
        guard plan == nil else { return nil }
        let low = percent(25), high = percent(5)
        return low == high ? "\(low)%" : "\(low)–\(high)%"
    }
}

/// Cached Agent conversations only. Token, model, cost and timing data are unavailable.
struct DoubaoWorkRange: Codable, Equatable {
    var sessions: Int = 0
    /// nil preserves the uncertainty of older snapshots without conversation identities.
    var session_ids: [String]?

    init(sessions: Int = 0, session_ids: [String]? = nil) {
        self.sessions = max(0, sessions)
        if let ids = session_ids, ids.allSatisfy({ id in
            id.utf8.count == 64 && id.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0)
            }
        }) {
            self.session_ids = Array(Set(ids.map { $0.lowercased() })).sorted()
        } else {
            self.session_ids = nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            sessions: (try? c.decodeIfPresent(Int.self, forKey: .sessions)) ?? 0,
            session_ids: try? c.decodeIfPresent([String].self, forKey: .session_ids)
        )
    }

    private var completeIDs: Set<String>? {
        if sessions == 0 && (session_ids?.isEmpty ?? true) { return [] }
        guard let session_ids, session_ids.count == sessions else { return nil }
        return Set(session_ids)
    }

    func merged(with other: DoubaoWorkRange) -> DoubaoWorkRange {
        guard let left = completeIDs, let right = other.completeIDs else {
            // Cloud caches overlap; missing or inconsistent IDs cannot safely be added.
            return DoubaoWorkRange(sessions: max(sessions, other.sessions))
        }
        let ids = left.union(right)
        return DoubaoWorkRange(sessions: ids.count, session_ids: Array(ids))
    }
}

struct DoubaoWorkRanges: Codable {
    var today = DoubaoWorkRange()
    var yesterday = DoubaoWorkRange()
    var week = DoubaoWorkRange()
    var last_week = DoubaoWorkRange()
    var month = DoubaoWorkRange()
    var year = DoubaoWorkRange()
    var all: DoubaoWorkRange?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        today = (try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .today)) ?? .init()
        yesterday = (try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .yesterday)) ?? .init()
        week = (try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .week)) ?? .init()
        last_week = (try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .last_week)) ?? .init()
        month = (try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .month)) ?? .init()
        year = (try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .year)) ?? .init()
        all = try? c.decodeIfPresent(DoubaoWorkRange.self, forKey: .all)
    }

    func get(_ key: RangeKey) -> DoubaoWorkRange {
        switch key {
        case .today: return today
        case .yesterday: return yesterday
        case .week: return week
        case .lastWeek: return last_week
        case .month: return month
        case .year: return year
        case .all: return all ?? year
        }
    }

    mutating func set(_ key: RangeKey, _ value: DoubaoWorkRange) {
        switch key {
        case .today: today = value
        case .yesterday: yesterday = value
        case .week: week = value
        case .lastWeek: last_week = value
        case .month: month = value
        case .year: year = value
        case .all: all = value
        }
    }
}

struct DoubaoWorkQuotaWindow: Codable, Equatable {
    let window_type: Int
    let used_percent: Double
    let start_time_ms: Int64
    let end_time_ms: Int64
    let less_than_one_percent: Bool

    var isValid: Bool {
        [1, 2].contains(window_type) && used_percent.isFinite && (0...100).contains(used_percent)
            && start_time_ms >= 0 && end_time_ms >= 0 && end_time_ms <= 32_503_680_000_000
            && (end_time_ms == 0 || end_time_ms >= start_time_ms)
    }
    var remaining: Double { 100 - used_percent }
    var label: String { window_type == 1 ? L("当前时段额度") : L("7 天额度") }
    var reset: Int? { end_time_ms > 0 ? Int(end_time_ms / 1000) : nil }
    func hasReset(now: Date = Date()) -> Bool {
        reset.map { $0 <= Int(now.timeIntervalSince1970) } ?? false
    }
}

struct DoubaoWorkQuota: Codable {
    var version = 1
    var status: String
    var updated: Int?
    var windows: [DoubaoWorkQuotaWindow]

    init(status: String, updated: Int? = nil, windows: [DoubaoWorkQuotaWindow] = []) {
        self.status = status
        self.updated = updated
        self.windows = windows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        status = try c.decode(String.self, forKey: .status)
        updated = try c.decodeIfPresent(Int.self, forKey: .updated)
        windows = try c.decodeIfPresent([DoubaoWorkQuotaWindow].self, forKey: .windows) ?? []
        guard version == 1, ["connected", "login_required", "unavailable"].contains(status),
              windows.count <= 2, windows.allSatisfy(\.isValid),
              Set(windows.map(\.window_type)).count == windows.count,
              status != "connected" || (!windows.isEmpty && (updated ?? 0) > 0) else {
            throw DecodingError.dataCorruptedError(forKey: .windows, in: c,
                debugDescription: "Invalid Doubao quota snapshot")
        }
    }

    func isFresh(now: Date = Date()) -> Bool {
        guard status == "connected", let updated else { return false }
        return (-300...1800).contains(Int(now.timeIntervalSince1970) - updated)
    }

    var summary: String? {
        guard isFresh() else { return nil }
        let rows = windows.filter { !$0.hasReset() }.sorted { $0.window_type < $1.window_type }
        guard !rows.isEmpty else { return nil }
        return rows.map { window in
            window.less_than_one_percent
                ? "\(window.label) · \(L("已用 <1%"))"
                : "\(window.label) · \(L("剩余")) \(String(format: "%g%%", window.remaining))"
        }.joined(separator: " · ")
    }
}

struct DoubaoWorkStat: Codable {
    var ranges = DoubaoWorkRanges()
    var source: String?
    var updated: Int?
    var quota: DoubaoWorkQuota?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ranges = (try? c.decodeIfPresent(DoubaoWorkRanges.self, forKey: .ranges)) ?? .init()
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        updated = try? c.decodeIfPresent(Int.self, forKey: .updated)
        quota = try? c.decodeIfPresent(DoubaoWorkQuota.self, forKey: .quota)
    }

    /// Detection uses the displayed snapshot; the selected period may legitimately be zero.
    var hasActivity: Bool {
        RangeKey.allCases.contains { ranges.get($0).sessions > 0 } || !(quota?.windows.isEmpty ?? true)
    }

    static func activityLabel(for range: RangeKey) -> String {
        range == .all ? L("累计会话") : L("%@ 新建会话", range.label)
    }

    static var sourceCaption: String { L("仅统计已缓存的 Agent 会话，未提供 Token 用量") }
    var displaySourceCaption: String {
        quota?.windows.isEmpty == false
            ? L("账号额度来自豆包官网；会话数来自本机缓存，未提供 Token 用量")
            : Self.sourceCaption
    }
}

/// Devin 的两个来源互不相干：`ranges` 来自 CLI 自己的会话库，
/// `quota` 来自桌面端启动时写下的那一行套餐缓存。
struct DevinStat: Codable {
    var ranges: TokenUsageRanges
    var quota: ProviderQuotaStat

    static var empty: DevinStat {
        DevinStat(ranges: .empty, quota: ProviderQuotaStat())
    }

    init(ranges: TokenUsageRanges, quota: ProviderQuotaStat) {
        self.ranges = ranges
        self.quota = quota
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ranges = (try? c.decodeIfPresent(TokenUsageRanges.self, forKey: .ranges)) ?? .empty
        quota = (try? c.decodeIfPresent(ProviderQuotaStat.self, forKey: .quota))
            ?? ProviderQuotaStat()
    }
}

/// MiniMax Code 同样是两个互不相干的来源：`ranges` 来自桌面端的本地运行时库，
/// `quota` 来自用户自愿填写 Token Plan Key 后的联网查询，形状与 Devin 相同。
typealias MiniMaxStat = DevinStat

/// 写时复制的堆上存储。Usage 有三十多个工具字段，全部内联时超过 30 KB：每复制一次、每多一个
/// 临时值都要在栈上放一整份，编译器展开后的函数栈帧动辄上百 KB，后台线程 512 KB 的栈会被撑爆。
/// 字段放到堆上后 Usage 只剩一排指针，改哪个字段才复制哪个，值语义不变。
@propertyWrapper
struct Boxed<Value> {
    private final class Storage {
        var value: Value
        init(_ value: Value) { self.value = value }
    }
    private var storage: Storage

    init(wrappedValue: Value) { storage = Storage(wrappedValue) }

    var wrappedValue: Value {
        get { storage.value }
        set {
            if isKnownUniquelyReferenced(&storage) { storage.value = newValue }
            else { storage = Storage(newValue) }
        }
        _modify {
            if !isKnownUniquelyReferenced(&storage) { storage = Storage(storage.value) }
            yield &storage.value
        }
    }
}

extension Boxed: Decodable where Value: Decodable {
    init(from decoder: Decoder) throws { storage = Storage(try Value(from: decoder)) }
}

extension Boxed: Encodable where Value: Encodable {
    func encode(to encoder: Encoder) throws { try storage.value.encode(to: encoder) }
}

/// 解码时编译器会把三十多个工具的解码全部展开在一个函数里，栈帧仍有上百 KB；
/// 所有解码统一走这里，放到 16 MB 栈的专用线程上做，不占调用方线程的栈。
extension Usage {
    static func decode(from data: Data) throws -> Usage {
        final class Box: @unchecked Sendable { var result: Result<Usage, Error>? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try JSONDecoder().decode(Usage.self, from: data) }
            done.signal()
        }
        thread.stackSize = 16 << 20
        thread.start()
        done.wait()
        return try box.result!.get()
    }
}

/// Optional local presentation metadata. It is deliberately absent from
/// Usage.CodingKeys so snapshots shared between devices never include it.
struct AnnualLedgerPrice: Decodable {
    let year: Int
    let cost: Double
    let cost_cny: Double?
}

struct Usage: Codable {
    private enum LocalKeys: String, CodingKey { case annualPrice = "_annual_estimate" }
    var annualPrice: AnnualLedgerPrice?
    @Boxed var claude: ClaudeStat
    @Boxed var codex: CodexStat
    @Boxed var gemini: GeminiStat
    @Boxed var grok: GrokStat
    @Boxed var grokBot: GrokBotStat
    @Boxed var skydive: SkydiveStat
    @Boxed var doubaoWork: DoubaoWorkStat
    @Boxed var qoderwork: QoderStat
    @Boxed var qoder: QoderIdeStat
    @Boxed var qodercli: QoderStat
    /// Qoder 国内版（~/.qoder-cn），与 Qoder CLI 同格式、单独统计。
    @Boxed var qodercliCN: QoderStat
    @Boxed var hermes: HermesStat
    @Boxed var zcode: TokenUsageStat
    @Boxed var mimocode: TokenUsageStat
    /// DevEco Code（华为鸿蒙 AI Agent，OpenCode 分支），与 MiMoCode 同格式、单独统计。
    @Boxed var deveco: TokenUsageStat
    @Boxed var openclaw: OpenClawStat
    @Boxed var pi: TokenUsageStat
    @Boxed var prime_agent: TokenUsageStat
    @Boxed var workbuddy: TokenUsageStat
    @Boxed var workbuddyAI: TokenUsageStat
    @Boxed var codebuddy: TokenUsageStat
    @Boxed var deepseekHarness: TokenUsageStat
    @Boxed var opencode: OpenCodeStat
    @Boxed var qwencode: TokenUsageStat
    @Boxed var qwenwork: QwenWorkQuota
    @Boxed var kimicode: KimiCodeStat
    @Boxed var muse: MuseStat
    @Boxed var musecode: TokenUsageStat
    @Boxed var cmdcode: TokenUsageStat
    @Boxed var reasonix: TokenUsageStat
    @Boxed var trae_cli: TokenUsageStat
    @Boxed var copilot: TokenUsageStat
    @Boxed var devin: DevinStat
    @Boxed var minimax: MiniMaxStat
    @Boxed var antigravity: ProviderQuotaStat
    @Boxed var cursor: ProviderQuotaStat
    @Boxed var zed: ProviderQuotaStat
    @Boxed var kiro: ProviderQuotaStat
    @Boxed var sub2api: ProviderQuotaStat
    @Boxed var orcarouter: ProviderQuotaStat
    @Boxed var zai: ProviderQuotaStat

    enum CodingKeys: String, CodingKey {
        case claude, codex, gemini, grok, grokBot = "grok_bot"
        case doubaoWork = "doubaowork"
        case skydive, muse
        case qoder, qoderwork, qodercli, qodercliCN = "qodercli_cn", hermes, zcode, mimocode, deveco
        case openclaw, pi, workbuddy, workbuddyAI = "workbuddy_ai"
        case codebuddy
        case deepseekHarness = "deepseek_harness", opencode, qwencode
        case qwenwork, kimicode, musecode, cmdcode, reasonix, trae_cli, copilot, prime_agent, devin, minimax, antigravity, cursor, zed, kiro, sub2api, orcarouter, zai
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        annualPrice = try? decoder.container(keyedBy: LocalKeys.self).decode(AnnualLedgerPrice.self, forKey: .annualPrice)
        claude = try c.decode(ClaudeStat.self, forKey: .claude)
        codex = try c.decode(CodexStat.self, forKey: .codex)
        gemini = try c.decode(GeminiStat.self, forKey: .gemini)
        grok = try c.decode(GrokStat.self, forKey: .grok)
        grokBot = try c.decodeIfPresent(GrokBotStat.self, forKey: .grokBot) ?? .empty
        muse = (try? c.decodeIfPresent(MuseStat.self, forKey: .muse)) ?? .init()
        skydive = (try? c.decodeIfPresent(SkydiveStat.self, forKey: .skydive)) ?? .init()
        doubaoWork = (try? c.decodeIfPresent(DoubaoWorkStat.self, forKey: .doubaoWork)) ?? .init()
        qoderwork = (try? c.decodeIfPresent(QoderStat.self, forKey: .qoderwork))
            ?? QoderStat(ranges: .empty, model: nil)
        qoder = (try? c.decodeIfPresent(QoderIdeStat.self, forKey: .qoder))
            ?? QoderIdeStat(ranges: .empty, model: nil)
        qodercli = (try? c.decodeIfPresent(QoderStat.self, forKey: .qodercli))
            ?? QoderStat(ranges: .empty, model: nil)
        qodercliCN = (try? c.decodeIfPresent(QoderStat.self, forKey: .qodercliCN))
            ?? QoderStat(ranges: .empty, model: nil)
        hermes = try c.decode(HermesStat.self, forKey: .hermes)
        zcode = try c.decodeIfPresent(TokenUsageStat.self, forKey: .zcode) ?? TokenUsageStat(ranges: .empty)
        mimocode = try c.decodeIfPresent(TokenUsageStat.self, forKey: .mimocode) ?? TokenUsageStat(ranges: .empty)
        deveco = try c.decodeIfPresent(TokenUsageStat.self, forKey: .deveco) ?? TokenUsageStat(ranges: .empty)
        openclaw = try c.decode(OpenClawStat.self, forKey: .openclaw)
        pi = try c.decodeIfPresent(TokenUsageStat.self, forKey: .pi) ?? TokenUsageStat(ranges: .empty)
        prime_agent = try c.decodeIfPresent(TokenUsageStat.self, forKey: .prime_agent) ?? TokenUsageStat(ranges: .empty)
        workbuddy = try c.decodeIfPresent(TokenUsageStat.self, forKey: .workbuddy) ?? TokenUsageStat(ranges: .empty)
        workbuddyAI = try c.decodeIfPresent(TokenUsageStat.self, forKey: .workbuddyAI) ?? TokenUsageStat(ranges: .empty)
        codebuddy = try c.decodeIfPresent(TokenUsageStat.self, forKey: .codebuddy) ?? TokenUsageStat(ranges: .empty)
        deepseekHarness = try c.decodeIfPresent(TokenUsageStat.self, forKey: .deepseekHarness) ?? TokenUsageStat(ranges: .empty)
        opencode = try c.decode(OpenCodeStat.self, forKey: .opencode)
        qwencode = try c.decodeIfPresent(TokenUsageStat.self, forKey: .qwencode) ?? TokenUsageStat(ranges: .empty)
        qwenwork = (try? c.decodeIfPresent(QwenWorkQuota.self, forKey: .qwenwork)) ?? QwenWorkQuota()
        kimicode = try c.decodeIfPresent(KimiCodeStat.self, forKey: .kimicode) ?? KimiCodeStat(ranges: .empty)
        musecode = try c.decodeIfPresent(TokenUsageStat.self, forKey: .musecode) ?? TokenUsageStat(ranges: .empty)
        cmdcode = try c.decodeIfPresent(TokenUsageStat.self, forKey: .cmdcode) ?? TokenUsageStat(ranges: .empty)
        reasonix = try c.decodeIfPresent(TokenUsageStat.self, forKey: .reasonix) ?? TokenUsageStat(ranges: .empty)
        trae_cli = try c.decodeIfPresent(TokenUsageStat.self, forKey: .trae_cli) ?? TokenUsageStat(ranges: .empty)
        copilot = try c.decodeIfPresent(TokenUsageStat.self, forKey: .copilot) ?? TokenUsageStat(ranges: .empty)
        devin = (try? c.decodeIfPresent(DevinStat.self, forKey: .devin)) ?? .empty
        minimax = (try? c.decodeIfPresent(MiniMaxStat.self, forKey: .minimax)) ?? .empty
        antigravity = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .antigravity) ?? ProviderQuotaStat()
        cursor = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .cursor) ?? ProviderQuotaStat()
        zed = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .zed) ?? ProviderQuotaStat()
        kiro = (try? c.decode(ProviderQuotaStat.self, forKey: .kiro)) ?? ProviderQuotaStat()
        sub2api = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .sub2api) ?? ProviderQuotaStat()
        orcarouter = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .orcarouter) ?? ProviderQuotaStat()
        zai = try c.decodeIfPresent(ProviderQuotaStat.self, forKey: .zai) ?? ProviderQuotaStat()
    }
}

/// Foundation formatters are safe to share on supported macOS versions once configured.
private final class PanelLabelFormatters {
    static let shared = PanelLabelFormatters()

    struct Formats {
        let locale = Locale.current
        let calendar = Calendar.current
        let zone = NSTimeZone.default
        let timestamp = DateFormatter()
        let day = DateFormatter()
        let count = NumberFormatter()

        init() {
            timestamp.timeZone = zone
            timestamp.dateFormat = "MM-dd HH:mm"
            day.timeZone = zone
            day.dateFormat = "MM-dd"
            count.numberStyle = .decimal
            count.groupingSeparator = ","
            count.usesGroupingSeparator = true
        }
    }

    private let lock = NSLock()
    private var formats: Formats?

    private init() {
        // A change to the user's hour-cycle preference can leave the locale identifier unchanged.
        _ = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification,
                                                   object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.formats = nil
            self.lock.unlock()
        }
    }

    func current() -> Formats {
        lock.lock()
        defer { lock.unlock() }
        if let formats, formats.zone == NSTimeZone.default,
           formats.locale == .current, formats.calendar == .current { return formats }
        let current = Formats()
        formats = current
        return current
    }
}

enum Fmt {
    static func credits(_ n: Double) -> String {
        if abs(n.rounded() - n) < 0.000_001 {
            return String(format: "%.0f", n)
        }
        return String(format: "%.2f", n)
            .replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }

    static func human(_ n: Int) -> String {
        let v = Double(n)
        // 中文按「亿」进位；其他语言用国际通行的 B（十亿）。
        if L10n.isChinese {
            if v >= 100_000_000 { return String(format: "%.1f", v / 100_000_000) + L("亿") }
        } else if v >= 1_000_000_000 {
            return String(format: "%.1fB", v / 1_000_000_000)
        }
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if v >= 1_000 { return String(format: "%.0fK", v / 1_000) }
        return String(format: "%.0f", v)
    }

    /// 千分位精确写法，如 234,567,890。分隔符固定为逗号，不随语言环境变化。
    static func grouped(_ n: Int) -> String {
        PanelLabelFormatters.shared.current().count.string(from: NSNumber(value: n)) ?? String(n)
    }

    static func reset(_ epoch: Int?) -> String {
        guard let e = epoch else { return "?" }
        return localTime(e)
    }

    static func day(_ epoch: Int?) -> String {
        guard let e = epoch else { return "?" }
        return PanelLabelFormatters.shared.current().day.string(from: Date(timeIntervalSince1970: TimeInterval(e)))
    }

    /// 按系统时区显示时刻（Codex 重置卡到期时间等），和额度行的重置时间一致。
    static func localTime(_ epoch: Int) -> String {
        PanelLabelFormatters.shared.current().timestamp.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    /// 重置卡到期列表上的时区说明，如「本地 · GMT+8」。
    static func localTimeZoneCaption() -> String {
        let zone = TimeZone.current
        let locale = Locale(identifier: AppLanguage.current.rawValue)
        let name = zone.localizedName(for: .shortStandard, locale: locale)
            ?? zone.localizedName(for: .generic, locale: locale)
            ?? zone.identifier
        return L("本地 · %@", name)
    }

    /// 离到期还有多久。重置卡往往十几天后才到期，两天以上按天显示（16d6h），
    /// 两天以内同 countdown；已经过了就是「已到期」。
    static func remaining(_ epoch: Int, now: Date = Date()) -> String {
        let seconds = Int(TimeInterval(epoch) - now.timeIntervalSince1970)
        if seconds <= 0 { return L("已到期") }
        if seconds >= 2 * 86400 { return "\(seconds / 86400)d\((seconds % 86400) / 3600)h" }
        let h = seconds / 3600, m = (seconds % 3600) / 60
        return h > 0 ? "\(h)h\(m)m" : "\(max(m, 1))m"
    }

    static func countdown(_ epoch: Int?) -> String {
        guard let e = epoch else { return "?" }
        let s = TimeInterval(e) - Date().timeIntervalSince1970
        if s <= 0 { return L("即将重置") }
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        return h > 0 ? "\(h)h\(m)m" : "\(m)m"
    }

    /// 输出速度：两位数以上取整（98 tok/s），以下留一位小数（6.2 tok/s）。
    static func tps(_ value: Double, estimated: Bool = false) -> String {
        let speed = value >= 10 ? String(format: "%.0f tok/s", value) : String(format: "%.1f tok/s", value)
        return estimated ? "≈ \(speed)" : speed
    }

    /// 首字延迟这类秒级时长：1.4s、12s。
    static func seconds(_ value: Double) -> String {
        value >= 10 ? String(format: "%.0fs", value) : String(format: "%.1fs", value)
    }

    static func duration(_ ms: Int) -> String {
        let s = ms / 1000
        if s >= 3600 { return String(format: "%dh%dm", s / 3600, (s % 3600) / 60) }
        if s >= 60 { return String(format: "%dm%ds", s / 60, s % 60) }
        return "\(s)s"
    }

    static func price(_ x: Double) -> String { String(format: "%g", x) }

    /// 周一到周日的短标签。中文沿用「一…日」，其他语言用系统自带的缩写（Mon / lun. / 月 / 월）。
    static var weekdayLabels: [String] {
        if L10n.isChinese { return ["一", "二", "三", "四", "五", "六", "日"] } // l10n-ignore
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: AppLanguage.current.rawValue)
        let sundayFirst = formatter.shortStandaloneWeekdaySymbols ?? []
        guard sundayFirst.count == 7 else { return ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] }
        return Array(sundayFirst[1...]) + [sundayFirst[0]]
    }

    static func relativeDate(_ iso: String, days: Int?) -> String {
        guard let days else { return iso }
        if days == 0 { return L("今天") }
        if days == 1 { return L("昨天") }
        if days <= 7 { return L("%@天前", days) }
        if days <= 30 { return L("%@周前", days / 7) }
        return L("%@月前", days / 30)
    }
}

enum RoutedEstimate {
    // Compare the collector's stable wire label before applying display localization.
    static func unresolved(_ name: String) -> Bool {
        name == "路由模型未识别" || name.hasPrefix("group/") // l10n-ignore
    }

    static func label(_ cost: Double, unresolved: Bool) -> String {
        // A separately priced search or another known model can still have a cost.
        cost == 0 && unresolved ? "—" : nativeMoney(cost)
    }
}

/// Cost fields retain native currencies; no exchange-rate conversion or mixed sum.
func nativeMoney(_ usd: Double, _ cny: Double? = nil) -> String {
    // 不到 1 分的写「<$0.01」：$0.00 看着像没算钱，其实是算了、只是很少
    func amount(_ symbol: String, _ value: Double) -> String {
        value > 0 && value < 0.005 ? "<\(symbol)0.01" : String(format: "\(symbol)%.2f", value)
    }
    var parts: [String] = []
    if usd > 0 || (cny ?? 0) <= 0 { parts.append(amount("$", usd)) }
    if let cny, cny > 0 { parts.append(amount("¥", cny)) }
    return parts.joined(separator: " + ")
}
