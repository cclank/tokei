import Combine
import Foundation

/// A matched week in the local detail cache. The sync export has no account_scope.
struct SyncedAntigravityWeek: Codable {
    let account_scope: String
    let tokens: Int
    let cost: Double
    let devices: [String: Int]
    let used_pct: Double
    let projection_available: Bool
    let partial: Bool
}

/// 一个额度周期 = 两次「余量 100%」之间。
struct QuotaCycle: Codable, Identifiable {
    var tool: String
    var window: String?
    var start: Int
    var end: Int
    var used_pct: Double?
    var tokens: Int
    /// 按 API 价折算的美元成本；旧版脚本写的缓存没有这个字段。
    var cost: Double?
    var devices: [String: Int]
    var approx: Bool
    var current: Bool
    var window_id: String?
    var window_title: String?
    var usage_scope: String?
    var projection_available: Bool?
    var cached_reading_at: Int?
    var inferred_refill: Bool?
    var synced_usage: SyncedAntigravityWeek?

    func includingPeers(for account: String?) -> QuotaCycle {
        guard tool == "antigravity", usage_scope == "local", let account, !account.isEmpty,
              let shared = synced_usage, shared.account_scope == account,
              shared.tokens >= 0, shared.cost >= 0, shared.cost.isFinite,
              (0...100).contains(shared.used_pct), shared.devices.count > 1 else { return self }
        var remaining = shared.tokens
        for count in shared.devices.values {
            guard count >= 0, count <= remaining else { return self }
            remaining -= count
        }
        guard remaining == 0 else { return self }
        var result = self
        result.tokens = shared.tokens
        result.cost = shared.cost
        result.used_pct = shared.used_pct
        result.devices = shared.devices
        result.usage_scope = shared.partial ? "partial" : "synced"
        result.approx = approx || shared.partial
        result.projection_available = projection_available == true && shared.projection_available && !shared.partial
        return result
    }

    var id: String { "\(tool)-\(window_id ?? "")-\(start)" }
    var isMonthly: Bool { window == "month" }

    /// 重锚会把周期截短,月窗口也有长短 —— 照实标出来。
    // Keep uncertain boundaries accessible without counting them as proven refills.
    var isEmptyShortWeek: Bool {
        tool == "codex" && !current && window == "week" && start < end && durationDays < 1
            && tokens == 0 && used_pct == 0 && (cost ?? 0) == 0 && devices.values.allSatisfy { $0 == 0 }
    }

    var durationDays: Double { (Double(end) - Double(start)) / 86400 }

    private var projectionUsage: Double? {
        guard cached_reading_at == nil, projection_available != false, let used = used_pct, used.isFinite,
              used > 0, used <= 100 else { return nil }
        guard tool == "antigravity" || used >= 3 else { return nil }
        return used
    }

    /// 按已记录用量外推满额度容量；Antigravity 有有效读数就直接估算。
    var projectedTotal: Int? {
        guard let used = projectionUsage, tokens > 0 else { return nil }
        let projected = Double(tokens) / used * 100
        return projected.isFinite && projected < Double(Int.max) ? Int(projected) : nil
    }

    /// 按相同额度比例估算用满时的 API 成本。
    var projectedCost: Double? {
        guard let used = projectionUsage,
              let cost, cost.isFinite, cost > 0 else { return nil }
        let projected = cost / used * 100
        return projected.isFinite ? projected : nil
    }

    var costLabel: String? {
        guard let cost, cost.isFinite, cost >= 0 else { return nil }
        return String(format: "$%.2f", cost)
    }

    var deviceBreakdown: [(name: String, tokens: Int)] {
        devices.filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .map { (name: $0.key, tokens: $0.value) }
    }
}

struct QuotaCycleGroup {
    var current: QuotaCycle?
    var completed: [QuotaCycle] = []
    var peakTokens = 1
    var hasShortWeek = false

    func includingPeers(for account: String?) -> QuotaCycleGroup {
        guard let account else { return self }
        var result = QuotaCycleGroup()
        if let current { result.add(current.includingPeers(for: account)) }
        for item in completed { result.add(item.includingPeers(for: account)) }
        return result
    }

    mutating func add(_ cycle: QuotaCycle) {
        if cycle.current {
            if current == nil { current = cycle }
        } else {
            completed.append(cycle)
            peakTokens = max(peakTokens, cycle.tokens)
            hasShortWeek = hasShortWeek || (!cycle.isMonthly && cycle.durationDays < 6.5)
        }
    }
}

struct QuotaCycleIndex {
    private struct Key: Hashable {
        let tool: String
        let window: String?
    }

    let tools: [String]
    private(set) var antigravityWindows: Set<String> = []
    private var groups: [Key: QuotaCycleGroup] = [:]
    private var live: [String: [QuotaCycle]] = [:]

    init(_ cycles: [QuotaCycle]) {
        var present = Set<String>()
        for cycle in cycles {
            present.insert(cycle.tool)
            let window = cycle.tool == "antigravity" ? cycle.window_id : nil
            if let window { antigravityWindows.insert(window) }
            let key = Key(tool: cycle.tool, window: window)
            groups[key, default: QuotaCycleGroup()].add(cycle)
            if cycle.current { live[cycle.tool, default: []].append(cycle) }
        }
        tools = ["antigravity", "claude", "codex", "grok"].filter(present.contains)
        for key in Array(groups.keys) {
            groups[key]?.completed.sort { $0.start > $1.start }
        }
    }

    func group(for tool: String, window: String? = nil) -> QuotaCycleGroup? {
        groups[Key(tool: tool, window: window)]
    }

    func current(for tool: String, window: String?, reset: Int, now: Int) -> QuotaCycle? {
        live[tool]?.first {
            (window == nil || $0.window_id == window) && $0.start <= now && $0.end > now &&
                abs(Double($0.end) - Double(reset)) <= 120
        }
    }
}

struct QuotaDetailPayload: Codable {
    let daily: [QuotaDailyPoint]
    let dailyCharts: QuotaDailyCharts
    let cycles: [QuotaCycle]
    var devices: [String]
    var missing: [String]
    var now: Int
    let cycleIndex: QuotaCycleIndex

    private enum CodingKeys: String, CodingKey { case daily, cycles, devices, missing, now }

    init(daily: [QuotaDailyPoint], cycles: [QuotaCycle], devices: [String], missing: [String], now: Int) {
        self.daily = daily
        dailyCharts = QuotaDailyCharts(daily)
        self.cycles = cycles
        self.devices = devices
        self.missing = missing
        self.now = now
        cycleIndex = QuotaCycleIndex(cycles)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(daily: values.decode([QuotaDailyPoint].self, forKey: .daily),
                      cycles: values.decode([QuotaCycle].self, forKey: .cycles),
                      devices: values.decode([String].self, forKey: .devices),
                      missing: values.decode([String].self, forKey: .missing),
                      now: values.decode(Int.self, forKey: .now))
    }

    /// 与采集器的 120 秒重置抖动容差一致；过期周期仍然不能配到新读数。
    func currentCycle(for tool: String, endingAt reset: Int?, window: String? = nil,
                      at now: Int = Int(Date().timeIntervalSince1970)) -> QuotaCycle? {
        guard let reset, reset > now else { return nil }
        return cycleIndex.current(for: tool, window: window, reset: reset, now: now)
    }
}

final class QuotaDetailRepository: ObservableObject {
    /// 离屏截图用的合成数据（`--quota-detail-json`）：只读，不跑脚本也不回写。
    static var fixtureURL: URL?
    static var fixtureMode = false
    static let shared: QuotaDetailRepository = {
        if fixtureMode {
            // 未提供周期 fixture 时显示空态，不能把本机缓存混入 --usage 截图。
            let emptyURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("tokei-shot-\(UUID().uuidString)/quota_detail.json")
            return QuotaDetailRepository(fileURL: fixtureURL ?? emptyURL, readOnly: true)
        }
        return QuotaDetailRepository()
    }()

    @Published private(set) var payload: QuotaDetailPayload?
    @Published private(set) var refreshing = false

    private let fileURL: URL
    private let readOnly: Bool
    private var loadedAt: Date?
    private var forcedReloadPending = false
    private let freshness: TimeInterval = 30

    init(fileURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/quota_detail.json"), readOnly: Bool = false) {
        self.fileURL = fileURL
        self.readOnly = readOnly
        if readOnly {
            payload = Self.readCached(fileURL)
        } else {
            DispatchQueue.global(qos: .userInitiated).async {
                guard let raw = Self.readCached(fileURL) else { return }
                var cycles = raw.cycles
                // Legacy snapshots may contain a past peak instead of current usage.
                for index in cycles.indices
                    where cycles[index].current && cycles[index].projection_available == nil {
                    cycles[index].used_pct = nil
                }
                let cached = QuotaDetailPayload(daily: raw.daily, cycles: cycles, devices: raw.devices,
                                                missing: raw.missing, now: raw.now)
                DispatchQueue.main.async {
                    if self.payload == nil { self.payload = cached }
                }
            }
        }
    }

    private static func readCached(_ url: URL) -> QuotaDetailPayload? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(QuotaDetailPayload.self, from: $0) }
    }

    func load(force: Bool = false) {
        if readOnly { return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < freshness {
            return
        }
        if refreshing {
            forcedReloadPending = forcedReloadPending || force
            return
        }
        refreshing = true

        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(args: ["--quota-detail"], timeout: 30)
            let data = result.stdoutData
            let decoded = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(QuotaDetailPayload.self, from: data)
                : nil
            if decoded != nil {
                try? data.write(to: self.fileURL, options: .atomic)
            }
            DispatchQueue.main.async {
                self.refreshing = false
                if let decoded {
                    self.loadedAt = Date()
                    self.payload = decoded
                } else {
                    fputs("Tokei quota detail failed: exit=\(result.exitCode) "
                          + "timeout=\(result.timedOut)\n", stderr)
                }
                if self.forcedReloadPending {
                    self.forcedReloadPending = false
                    self.load(force: true)
                }
            }
        }
    }
}
