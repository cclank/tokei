import Foundation

/// The year-end story: Wrapped data for one calendar year, laid out as a run of receipt slips.
/// This file holds the data and the wording only, so it can be checked without SwiftUI.
enum WrappedStory {
    /// Set to "1" to offer the story outside December and January (for testing and screenshots).
    static let seasonOverrideKey = "TOKEI_WRAPPED_STORY"

    /// The year the story covers. January still belongs to the year that just ended.
    static func year(on date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> Int {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let year = parts.year ?? 0
        return parts.month == 1 ? year - 1 : year
    }

    /// The story is offered in December and through January.
    static func isInSeason(on date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian),
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if environment[seasonOverrideKey] == "1" { return true }
        let month = calendar.component(.month, from: date)
        return month == 12 || month == 1
    }

    /// True once the story's year is over, which decides the stamp on the cover.
    static func isClosed(year: Int, on date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        (calendar.dateComponents([.year], from: date).year ?? year) > year
    }
}

/// One model row of the dashboard payload, reduced to what the story needs.
struct WrappedStoryModelRow: Decodable {
    var name: String? = nil
    var cost: Double? = nil
    var cost_cny: Double? = nil
    var tool: String
    var `in`: Int? = nil
    var out: Int? = nil
    var cr: Int? = nil
    var cw: Int? = nil
    var reason: Int? = nil
    var tokens: Int? = nil

    /// Match the collector's model_tokens. In these four tools reasoning is a subset of output.
    var outputTokens: Int {
        let included = ["codex", "codex_reserve", "openclaw", "musecode"].contains(tool)
        return max(0, out ?? 0) + (included ? 0 : max(0, reason ?? 0))
    }
}

/// `usage.30s.py --dashboard --period <year>`, read for the story.
struct WrappedStoryPayload: Decodable {
    var models: [WrappedStoryModelRow]
    var wrapped: WrappedData
    var tool_tokens: [String: Int]? = nil
}

enum WrappedStorySlide: String, CaseIterable, Identifiable {
    case cover, tokens, tools, models, rhythm, days, projects, achievements, summary
    var id: String { rawValue }
}

/// Pausing the last slide and finishing the story are different states.
struct WrappedStoryPlayback {
    private(set) var index = 0
    private(set) var finished = false
    var playing = true

    mutating func move(_ step: Int, count: Int) {
        guard count > 0 else { return }
        let current = min(index, count - 1)
        index = min(max(current + step, 0), count - 1)
        finished = false
    }

    mutating func advance(count: Int) {
        if index < count - 1 {
            move(1, count: count)
        } else {
            finished = true
            playing = false
        }
    }

    mutating func toggle() {
        if finished {
            index = 0
            finished = false
        }
        playing.toggle()
    }
}

/// An export must never overwrite another image or mix private and redacted sets.
enum WrappedStoryFiles {
    private static func unique(_ url: URL, write: (URL) throws -> Void) throws -> URL {
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var candidate = url
        var number = 1
        while true {
            do {
                try write(candidate)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                number += 1
                let name = "\(stem) \(number)" + (ext.isEmpty ? "" : "." + ext)
                candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            }
        }
    }

    static func save(_ bytes: Data, to url: URL) throws -> URL {
        try unique(url) { try bytes.write(to: $0, options: .withoutOverwriting) }
    }

    static func saveSet(into parent: URL, year: Int, render: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        let staging = parent.appendingPathComponent(".tokei-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try render(staging)
            let folder = parent.appendingPathComponent("Tokei Wrapped \(year)", isDirectory: true)
            return try unique(folder) { try fm.moveItem(at: staging, to: $0) }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}

struct WrappedStoryShare: Identifiable, Equatable {
    var name: String
    var tokens: Int
    /// Percent of the whole, 0...100.
    var share: Double
    var id: String { name }
}

struct WrappedStoryData {
    /// Categories the collector can award (token, cost, streak, single day, projects per day,
    /// focus, breadth, all hours, loop, night, morning, weekend, tenure).
    static let achievementCategories = 13
    static let wordsPerToken = 0.6
    static let wordsInWarAndPeace = 587_287.0
    static let coffeePrice = 4.0

    let year: Int
    let wrapped: WrappedData
    /// Tools by token share, largest first, with small ones folded into one "others" row.
    let tools: [WrappedStoryShare]
    let toolCount: Int
    /// Every model by token share, largest first. Names are as the collector wrote them.
    let models: [WrappedStoryShare]
    /// The model with the largest bill at API prices, which is not always the most used one.
    /// Nil when no model has a recorded cost.
    let costliestModel: (name: String, cost: Double)?
    let costliestCNYModel: (name: String, cost: Double)?
    let includesCopilot: Bool
    let modelTokens: Int
    let splitTokens: Int
    let toolTokens: Int
    /// Percent of tokens by kind: input, output (with reasoning), cache read, cache write.
    let split: (input: Double, output: Double, cacheRead: Double, cacheWrite: Double)?
    let isClosed: Bool

    init(payload: WrappedStoryPayload, year: Int, isClosed: Bool, othersName: String) {
        self.year = year
        self.isClosed = isClosed
        wrapped = payload.wrapped

        var byTool: [String: Int] = [:]
        var byModel: [String: (tokens: Int, cost: Double, cny: Double)] = [:]
        var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
        // Grok Bot rows are account-level figures that the Wrapped totals do not include.
        for row in payload.models where row.tool != "grok_bot" {
            let reads = max(0, row.in ?? 0), writes = row.outputTokens
            let cached = max(0, row.cr ?? 0), created = max(0, row.cw ?? 0)
            let tokens = max(0, row.tokens ?? (reads + writes + cached + created))
            guard tokens > 0 else { continue }
            byTool[Self.toolName(row.tool), default: 0] += tokens
            let model = row.name.map(Self.modelName) ?? Self.toolName(row.tool)
            byModel[model, default: (0, 0, 0)].tokens += tokens
            byModel[model, default: (0, 0, 0)].cost += max(0, row.cost ?? 0)
            byModel[model, default: (0, 0, 0)].cny += max(0, row.cost_cny ?? 0)
            input += reads
            output += writes
            cacheRead += cached
            cacheWrite += created
        }
        // Per-tool ledger totals survive deletion of the underlying sessions.
        // Older saved payloads only have the model breakdown.
        if let totals = payload.tool_tokens, !totals.isEmpty {
            byTool.removeAll()
            for (key, value) in totals where key != "grok_bot" && value > 0 {
                byTool[Self.toolName(key), default: 0] += value
            }
        }
        includesCopilot = byTool[Self.toolName("copilot")] != nil
        toolTokens = byTool.values.reduce(0, +)
        let toolTotal = max(toolTokens, payload.wrapped.total_tokens)
        let ranked = byTool.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        toolCount = ranked.count
        let listed = ranked.count == 5 ? 5 : 4
        var rows = ranked.prefix(listed).map {
            WrappedStoryShare(name: $0.key, tokens: $0.value, share: Self.percent($0.value, of: toolTotal))
        }
        let rest = ranked.dropFirst(listed).reduce(0) { $0 + $1.value }
        if rest > 0 {
            rows.append(WrappedStoryShare(name: othersName, tokens: rest, share: Self.percent(rest, of: toolTotal)))
        }
        tools = rows

        modelTokens = byModel.values.reduce(0) { $0 + $1.tokens }
        let modelTotal = max(modelTokens, payload.wrapped.total_tokens)
        models = byModel
            .sorted { $0.value.tokens != $1.value.tokens ? $0.value.tokens > $1.value.tokens : $0.key < $1.key }
            .map { WrappedStoryShare(name: $0.key, tokens: $0.value.tokens,
                                     share: Self.percent($0.value.tokens, of: modelTotal)) }
        costliestModel = byModel.filter { $0.value.cost > 0 }
            .max { $0.value.cost != $1.value.cost ? $0.value.cost < $1.value.cost : $0.key > $1.key }
            .map { ($0.key, $0.value.cost) }
        costliestCNYModel = byModel.filter { $0.value.cny > 0 }
            .max { $0.value.cny != $1.value.cny ? $0.value.cny < $1.value.cny : $0.key > $1.key }
            .map { ($0.key, $0.value.cny) }

        splitTokens = input + output + cacheRead + cacheWrite
        let splitTotal = splitTokens
        split = splitTotal > 0
            ? (Self.percent(input, of: splitTotal), Self.percent(output, of: splitTotal),
               Self.percent(cacheRead, of: splitTotal), Self.percent(cacheWrite, of: splitTotal))
            : nil
    }

    // MARK: - Derived figures

    var daysInYear: Int {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 366 : 365
    }

    /// Share of the year's days with any activity, 0...100.
    var attendance: Double { Self.percent(wrapped.active_days, of: daysInYear) }

    /// Models by token share: the top four, then one row for everything else. Five models are
    /// simply listed, so the last row never reads "1 others".
    var modelsListed: Int { models.count == 5 ? 5 : min(models.count, 4) }

    func modelRows(othersName: (Int) -> String) -> [WrappedStoryShare] {
        let listed = modelsListed
        var rows = Array(models.prefix(listed))
        let rest = models.dropFirst(listed)
        let tokens = rest.reduce(0) { $0 + $1.tokens }
        if tokens > 0 {
            rows.append(WrappedStoryShare(name: othersName(rest.count), tokens: tokens,
                                          share: rest.reduce(0) { $0 + $1.share }))
        }
        return rows
    }

    var peakHour: Int? {
        guard let most = wrapped.hours.max(), most > 0 else { return nil }
        return wrapped.hours.firstIndex(of: most)
    }

    /// 0 is Monday, matching the collector's weekday buckets.
    var busiestWeekday: Int? {
        guard wrapped.weekday.count == 7, let most = wrapped.weekday.max(), most > 0 else { return nil }
        return wrapped.weekday.firstIndex(of: most)
    }

    var weekendShare: Double? {
        guard wrapped.weekday.count == 7 else { return nil }
        let total = wrapped.weekday.reduce(0, +)
        return total > 0 ? Self.percent(wrapped.weekday[5] + wrapped.weekday[6], of: total) : nil
    }

    var words: Double { Double(wrapped.total_tokens) * Self.wordsPerToken }
    var copiesOfWarAndPeace: Int { Int((words / Self.wordsInWarAndPeace).rounded()) }
    var coffees: Int { Int((wrapped.total_cost / Self.coffeePrice).rounded()) }

    /// How many projects get a row of their own: four, or all five when there are exactly five,
    /// so the last row never reads "1 others".
    var projectsListed: Int {
        min(wrapped.projects.count, projectCount == 5 ? 5 : 4)
    }

    /// Projects by token share: the top ones, then one row for everything else.
    func projectRows(othersName: (Int) -> String) -> [WrappedStoryShare] {
        let listed = wrapped.projects.prefix(projectsListed)
        let total = max(wrapped.project_tokens ?? 0, wrapped.projects.reduce(0) { $0 + $1.tokens })
        guard total > 0 else { return [] }
        var rows = listed.map { WrappedStoryShare(name: $0.name, tokens: $0.tokens, share: Self.percent($0.tokens, of: total)) }
        let rest = total - listed.reduce(0) { $0 + $1.tokens }
        let others = max(wrapped.project_count ?? wrapped.projects.count, wrapped.projects.count) - listed.count
        if rest > 0, others > 0 {
            rows.append(WrappedStoryShare(name: othersName(others), tokens: rest, share: Self.percent(rest, of: total)))
        }
        return rows
    }

    var projectCount: Int { max(wrapped.project_count ?? 0, wrapped.projects.count) }

    /// Slides that have something to show, in story order.
    var slides: [WrappedStorySlide] {
        guard wrapped.total_tokens > 0 else { return [] }
        return WrappedStorySlide.allCases.filter { slide in
            switch slide {
            case .cover, .tokens, .summary: return true
            case .tools: return !tools.isEmpty
            case .models: return !models.isEmpty
            case .rhythm: return peakHour != nil
            case .days: return !(wrapped.peak_days ?? []).isEmpty
            case .projects: return !wrapped.projects.isEmpty
            case .achievements: return !wrapped.achievements.isEmpty
            }
        }
    }

    // MARK: - Helpers

    static func percent(_ part: Int, of whole: Int) -> Double {
        whole > 0 ? Double(part) / Double(whole) * 100 : 0
    }

    /// "79%" for any language; the sign travels with the number so templates stay free of bare "%".
    static func percentText(_ value: Double) -> String {
        if value > 0, value < 0.5 { return "<1%" }
        if value >= 99.5, value < 100 { return ">99%" }
        return "\(Int(value.rounded()))%"
    }

    static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func hourText(_ hour: Int) -> String { String(format: "%02d:00", hour) }

    /// Tool labels the collector appends to model names, as in "GPT-5 (Codex)".
    private static let modelSuffixes: Set<String> = [
        "Codex", "Codex Reserve", "Command Code", "Gemini", "Grok Build", "Hermes", "Kimi Code", "Muse Code",
        "OpenClaw", "OpenCode", "Pi", "Prime Agent", "Qoder", "QoderWork", "Qwen Code", "Qoder CLI", "Qoder CN",
        "ZCode", "MiMoCode", "DevEco Code", "Devin", "MiniMax Code", "WorkBuddy", "WorkBuddy Intl.", "CodeBuddy",
        "DeepSeek Harness", "GitHub Copilot",
    ]

    /// The model itself, without the tool it was used through, so that one model reached from
    /// two tools counts once. Placeholder names such as "合成 (Codex)" are left whole, since
    /// the app translates them as written.
    static func modelName(_ raw: String) -> String {
        guard raw.hasSuffix(")"), let open = raw.range(of: " (", options: .backwards) else { return raw }
        let base = String(raw[..<open.lowerBound])
        let suffix = String(raw[open.upperBound...].dropLast())
        let placeholder = base.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) }
        return base.isEmpty || placeholder || !modelSuffixes.contains(suffix) ? raw : base
    }

    static func toolName(_ key: String) -> String {
        switch key {
        case "claude": return "Claude Code"
        case "codex", "codex_reserve": return "Codex"
        case "gemini": return "Gemini"
        case "antigravity": return "Antigravity"
        case "grok": return "Grok Build"
        case "hermes": return "Hermes"
        case "openclaw": return "OpenClaw"
        case "opencode": return "OpenCode"
        case "zcode": return "ZCode"
        case "mimocode": return "MiMoCode"
        case "deveco": return "DevEco Code"
        case "devin": return "Devin"
        case "minimax": return "MiniMax Code"
        case "qwencode": return "Qwen Code"
        case "kimicode": return "Kimi Code"
        case "musecode": return "Muse Code"
        case "cmdcode": return "Command Code"
        case "copilot": return "GitHub Copilot"
        case "pi": return "Pi"
        case "prime_agent": return "Prime Agent"
        case "workbuddy": return "WorkBuddy"
        case "workbuddy_ai": return "WorkBuddy Intl."
        case "codebuddy": return "CodeBuddy"
        case "deepseek_harness": return "DeepSeek Harness"
        case "qoder", "qoder_ide": return "Qoder"
        case "qoderwork": return "QoderWork"
        case "qodercli": return "Qoder CLI"
        case "qodercli_cn": return "Qoder CN"
        default: return key
        }
    }
}

// MARK: - Wording

/// The handwritten remarks and printed footers. Each remark is picked by a rule on the user's own
/// numbers, the same way achievements are, so two people rarely get the same receipt.
extension WrappedStoryData {
    /// The remark written under the main figures of a slide.
    func note(for slide: WrappedStorySlide, hideProjects: Bool = false,
              displayModel: (String) -> String = { $0 }) -> String? {
        switch slide {
        case .cover:
            let rate = Self.percentText(attendance)
            if attendance >= 75 { return L("出勤率 %@，比健身房会员卡勤快多了。", rate) }
            if attendance >= 40 { return L("出勤率 %@，细水长流。", rate) }
            return L("出勤率 %@，贵精不贵多。", rate)
        case .tokens:
            guard let split else { return nil }
            if split.cacheRead >= 50 { return L("%@ 是缓存复用，很环保。", Self.percentText(split.cacheRead)) }
            if split.output > 0, split.output <= 5 {
                return L("每写 1 个 token，要先读 %@ 个。", Self.grouped(Int(((100 - split.output) / split.output).rounded())))
            }
            return nil
        case .tools:
            guard let top = tools.first else { return nil }
            if toolTokens < wrapped.total_tokens { return nil }
            if toolCount == 1 { return L("从一而终，别无二心。") }
            if top.share >= 50 {
                return toolCount >= 3 ? L("试了 %@ 个工具，真爱只有一个。", toolCount)
                                      : L("嘴上说都试试，心里只有它。")
            }
            return L("%@ 个工具雨露均沾，谁也不得罪。", toolCount)
        case .models:
            guard let top = models.first else { return nil }
            if models.count == 1 {
                return modelTokens < wrapped.total_tokens ? nil : L("全年只用一个模型，够专一。")
            }
            if costliestCNYModel == nil, let costliest = costliestModel, costliest.name != top.name {
                return L("%@ 用得不算最多，账单却最高。品味不便宜。", displayModel(costliest.name))
            }
            if top.share >= 70 { return L("%@ 包办了 %@，其他模型都在坐冷板凳。", displayModel(top.name), Self.percentText(top.share)) }
            if models.count >= 8 { return L("换过 %@ 个模型，还在找对的那个？", models.count) }
            return L("%@ 领跑，但你没把鸡蛋放在一个篮子里。", displayModel(top.name))
        case .rhythm:
            guard let hour = peakHour else { return nil }
            let time = Self.hourText(hour)
            switch hour {
            case 22...23: return L("别人 %@ 准备睡觉，你打开了终端。", time)
            case 0...4: return L("%@ 还在写。睡觉也是一项功能。", time)
            case 5...8: return L("%@ 就开工，早起的鸟儿有 token 吃。", time)
            case 9...17: return L("高峰在 %@，作息健康得可疑。", time)
            default: return L("高峰在 %@，下班才是真正的上班。", time)
            }
        case .days:
            return nil  // The day and the streak each get their own remark below.
        case .projects:
            if hideProjects { return L("项目名已隐藏，你自己心里有数。") }
            let rows = projectRows { _ in "" }
            guard let top = rows.first else { return nil }
            if top.share >= 50 { return L("%@ 占了 %@，绝对主角。", top.name, Self.percentText(top.share)) }
            if projectCount >= 10 { return L("碰过 %@ 个项目，都写完了吗？", projectCount) }
            return L("%@ 是今年的心头好。", top.name)
        case .achievements:
            let count = wrapped.achievements.count
            guard count > 0 else { return nil }
            if count == Self.achievementCategories { return L("全部成就解锁，集齐了！") }
            return count >= 5 ? L("解锁 %@ 个，快成收藏家了。", count) : L("解锁 %@ 个，明年继续。", count)
        case .summary:
            return L("好年。%@ 再来一张？", String(year + 1))
        }
    }

    /// Only compare dollar-only estimates with the dollar price of a coffee.
    var coffeeNote: String? {
        (wrapped.cost_cny ?? 0) == 0 && coffees >= 10 ? L("= %@ 杯咖啡，你还好吗？", Self.grouped(coffees)) : nil
    }

    func biggestDayNote(date: String) -> String {
        L("不管 %@ 那天上线了什么，希望它没出事。", date)
    }

    var streakNote: String? {
        let streak = wrapped.streak_max
        if streak >= 30 { return L("连续 %@ 天没休息，敬你。", streak) }
        if streak >= 7 { return L("连续 %@ 天，手感正热。", streak) }
        return nil
    }

    static func dayCount(_ days: Int) -> String {
        days == 1 ? L("1 天") : L("%@ 天", days)
    }

    /// The deadpan line printed above the barcode.
    func footer(for slide: WrappedStorySlide) -> String {
        switch slide {
        case .cover: return L("感谢你的每一次提交")
        case .tokens: return L("TOKEN 售出，概不退换")
        case .tools: return L("忠诚本身就是回报")
        case .models: return L("模型偶有幻觉，恕不负责")
        case .rhythm: return L("看来是 24 小时营业")
        case .days: return L("记得喝水")
        case .projects: return L("项目按现状售出，含 bug")
        case .achievements: return L("积分不可兑换现金")
        case .summary: return L("请保留此小票，绩效考核时出示")
        }
    }

    func weekdayName(_ index: Int) -> String {
        switch index {
        case 0: return L("周一")
        case 1: return L("周二")
        case 2: return L("周三")
        case 3: return L("周四")
        case 4: return L("周五")
        case 5: return L("周六")
        default: return L("周日")
        }
    }
}
