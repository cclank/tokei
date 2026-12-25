import Foundation

// The wording of the story: highlights, the summary selection, the caption and every receipt as
// text. Each remark is picked by a rule on the person's own numbers, so the same data and
// settings always print the same receipts.
//
// Privacy is applied here and nowhere else. With `hideProjects`, no project name is produced;
// with `hideCosts`, no amount, cost ranking, coffee comparison, money badge or cost-based joke
// is produced, and badge counts leave the money category out.

// MARK: - Highlights

extension WrappedStoryData {
    var scopeLabel: String {
        if scope.devices > 1 { return L("%@ 台设备", String(scope.devices)) }
        return includesCursor ? L("本机") + " + Grok Build" : L("本机")
    }

    var cursorOnlyLabel: String? {
        guard wrapped.total_tokens == 0, scope.cursorAccount > 0 else { return nil }
        return L("Grok Build 账号（另计）") + "  " + Self.grouped(scope.cursorAccount) + " tokens"
    }

    private var dailyCoverage: String? {
        guard scope.partialDays, wrapped.total_tokens > 0 else { return nil }
        let percentage = Self.percent(months.reduce(0, +), of: wrapped.total_tokens)
        guard percentage < 100 else { return L("明细与汇总有差异") }
        return L("逐日明细覆盖 %@", Self.coveragePercent(percentage))
    }

    private static func coveragePercent(_ value: Double) -> String {
        if value >= 99.95 && value < 100 { return ">99.9%" }
        return String(format: "%.1f%%", value)
    }

    static func dayCount(_ days: Int) -> String {
        days == 1 ? L("1 天") : L("%@ 天", days)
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

    func personalityName(_ kind: WrappedPersonality) -> String {
        switch kind {
        case .nightOwl: return L("夜猫子")
        case .earlyBird: return L("早起鸟")
        case .weekendWarrior: return L("周末战士")
        case .modelExplorer: return L("模型探索家")
        case .toolLoyalist: return L("工具死忠")
        case .marathoner: return L("马拉松选手")
        case .steady: return L("稳健派")
        }
    }

    /// The number behind the label, as a printed sentence. It states when or how tokens were
    /// used, and nothing about the person's hours or habits.
    func personalityStat() -> String {
        let (kind, stat) = personality
        switch kind {
        case .nightOwl: return L("%@ 的 token 用在 22:00 到次日 05:00 之间", Self.percentText(stat))
        case .earlyBird: return L("%@ 的 token 用在 05:00 到 09:00 之间", Self.percentText(stat))
        case .weekendWarrior: return L("%@ 的 token 用在周末", Self.percentText(stat))
        case .modelExplorer: return L("全年用过 %@ 个模型", Int(stat))
        case .toolLoyalist: return L("%@ 的 token 都交给了 %@", Self.percentText(stat), tools.first?.name ?? "")
        case .marathoner: return L("最长连续 %@ 有用量", Self.dayCount(Int(stat)))
        case .steady: return L("全年 %@ 天有用量，没有哪一项特别突出", wrapped.active_days)
        }
    }

    private func personalityRemark() -> String {
        switch personality.kind {
        case .nightOwl: return L("夜越深，终端越亮。")
        case .earlyBird: return L("天刚亮，token 已经在跑了。")
        case .weekendWarrior: return L("周末也没让终端闲着。")
        case .modelExplorer: return L("货比三家，才知道谁最合手。")
        case .toolLoyalist: return L("认准了就不换。")
        case .marathoner: return L("连续用量，耐力惊人。")
        case .steady: return L("按自己的节奏来。")
        }
    }

    /// One fact, or nil when the data does not support it or the privacy settings hide it.
    func highlight(_ id: WrappedHighlight, options: WrappedStoryOptions,
                   text: WrappedStoryText = WrappedStoryText()) -> WrappedHighlightValue? {
        func value(_ label: String, _ value: String, _ sentence: String) -> WrappedHighlightValue {
            WrappedHighlightValue(id: id, label: label, value: value, sentence: sentence)
        }
        switch id {
        case .tokens:
            guard wrapped.total_tokens > 0 else { return nil }
            let tokens = text.tokens(wrapped.total_tokens)
            return value(L("token 总量"), tokens, L("我在 %@ 年用了 %@ token。", String(year), tokens))
        case .activeDays:
            guard wrapped.active_days > 0 else { return nil }
            return value(L("活跃天数"), "\(wrapped.active_days)",
                         L("这一年我有 %@ 天在用 AI 写代码。", wrapped.active_days))
        case .personality:
            guard wrapped.total_tokens > 0, peakHour != nil || personality.kind != .steady else { return nil }
            let name = personalityName(personality.kind)
            return value(L("编程人格"), name, L("我的编程人格是「%@」。", name))
        case .topTool:
            guard let top = tools.first, toolTokens == wrapped.total_tokens else { return nil }
            return value(L("年度最常用工具"), top.name, L("我最常用的工具是 %@。", top.name))
        case .busiestMonth:
            guard let month = busiestMonth else { return nil }
            let name = month.toDate ? L("%@（本月至今）", text.month(month.month)) : text.month(month.month)
            return value(L("最忙的月份"), name,
                         L("%@ 是我最忙的月份，占全年的 %@。", name, Self.percentText(month.share)))
        case .dayRatio:
            guard let ratio = dayRatio else { return nil }
            let multiple = Self.timesText(ratio.ratio, inSentence: true)
            return value(L("最猛的一天"), Self.timesText(ratio.ratio),
                         L("%@ 那天，我的 token 用量是平日的 %@。", text.day(ratio.date), multiple))
        case .cacheReuse:
            guard splitTokens == wrapped.total_tokens, let share = cacheReuse else { return nil }
            return value(L("缓存复用"), Self.percentText(share),
                         L("我的 token 有 %@ 是缓存复用。", Self.percentText(share)))
        case .streak:
            guard wrapped.streak_max >= 2 else { return nil }
            let days = Self.dayCount(wrapped.streak_max)
            return value(L("最长连续"), days, L("我最长连续用了 %@。", days))
        case .yearChange:
            guard let change = yearChange, change.tokens != 0 else { return nil }
            let previous = String(change.previousYear)
            let amount = Self.percentText(abs(change.tokens))
            let sentence: String
            switch (change.tokens >= 0, change.toDate) {
            case (true, false): sentence = L("我的 token 用量比 %@ 年多了 %@。", previous, amount)
            case (true, true): sentence = L("我的 token 用量比 %@ 年同期多了 %@。", previous, amount)
            case (false, false): sentence = L("我的 token 用量比 %@ 年少了 %@。", previous, amount)
            case (false, true): sentence = L("我的 token 用量比 %@ 年同期少了 %@。", previous, amount)
            }
            return value(change.toDate ? L("对比 %@ 年同期", previous) : L("对比 %@ 年", previous),
                         Self.changeText(change.tokens), sentence)
        case .topModel:
            // A leading model is only claimed when the model breakdown covers the whole year.
            guard let top = models.first, modelTokens >= wrapped.total_tokens else { return nil }
            let name = text.model(top.name)
            return value(L("本命模型"), name, L("我用得最多的模型是 %@。", name))
        case .projectFocus:
            guard let focus = projectFocus else { return nil }
            let share = Self.percentText(focus.share)
            return focus.projects <= 1
                ? value(L("项目专注度"), share, L("我的项目 token 全在一个项目里。"))
                : value(L("前两个项目占比"), share, L("我的前两个项目占了全部项目 token 的 %@。", share))
        case .output:
            guard splitTokens == wrapped.total_tokens, outputTokens > 0 else { return nil }
            let tokens = text.tokens(outputTokens)
            return value(L("输出 token"), tokens, L("AI 为我生成了 %@ 输出 token。", tokens))
        case .peakHour:
            guard timedTokens == wrapped.total_tokens, let hour = peakHour else { return nil }
            return value(L("高峰时段"), Self.hourText(hour), L("我的用量高峰在 %@。", Self.hourText(hour)))
        case .cost:
            guard !options.hideCosts, let usd else { return nil }
            let amount = Self.usd(usd.total)
            return usd.partial
                ? value(L("API 估算小计（部分）"), amount, L("按 API 价格估算，有美元记录的部分约 %@。", amount))
                : value(L("API 估算合计"), amount, L("按 API 价格估算约 %@。", amount))
        }
    }

    /// Every fact that can be shown under these settings, in a fixed order.
    func highlights(options: WrappedStoryOptions, text: WrappedStoryText = WrappedStoryText()) -> [WrappedHighlightValue] {
        WrappedHighlight.allCases.compactMap { highlight($0, options: options, text: text) }
    }

    /// The strongest reliable discovery, which opens the story. The first rule that holds wins:
    /// a year-over-year change of 25% or more, a biggest day at least 3x the usual one, a month
    /// with a quarter of the year (once three months have usage, so a year that has barely
    /// started does not lead with its only month), cache reuse of 60% or more, two projects
    /// holding 75% or more of project tokens, and otherwise the year's total.
    var lead: WrappedHighlight {
        if let change = yearChange, abs(change.tokens) >= 25 { return .yearChange }
        if let ratio = dayRatio, ratio.ratio >= 3 { return .dayRatio }
        if let month = busiestMonth, month.share >= 25, months.filter({ $0 > 0 }).count >= 3 { return .busiestMonth }
        if splitTokens == wrapped.total_tokens, let reuse = cacheReuse, reuse >= 60 { return .cacheReuse }
        if let focus = projectFocus, focus.projects >= 2, focus.share >= 75 { return .projectFocus }
        return .tokens
    }

    /// Why the opening number is interesting, in the blue pen.
    private func leadRemark(text: WrappedStoryText) -> String? {
        switch lead {
        case .yearChange:
            return (yearChange?.tokens ?? 0) >= 0 ? L("去年的你，大概想不到。") : L("少而精，也是一种进步。")
        case .dayRatio:
            return dayRatio.map { L("平日一天大约 %@ token，那天显然不平常。", $0.usualText(text)) }
        case .busiestMonth: return L("那个月到底在赶什么？")
        case .cacheReuse: return L("能复用的，绝不重算。")
        case .projectFocus: return L("心思都花在了刀刃上。")
        default:
            let rate = Self.percentText(attendance)
            if attendance >= 75 { return L("出勤率 %@，比健身房会员卡勤快多了。", rate) }
            if attendance >= 40 { return L("出勤率 %@，细水长流。", rate) }
            return L("出勤率 %@，贵精不贵多。", rate)
        }
    }

    // MARK: - Summary selection

    /// Order in which facts are offered as supporting stats. Cost is never picked automatically.
    private static let supportingOrder: [WrappedHighlight] = [
        .tokens, .activeDays, .personality, .topTool, .busiestMonth, .dayRatio, .cacheReuse, .streak,
        .yearChange, .topModel, .projectFocus, .output, .peakHour,
    ]

    /// A useful starting point: the opening discovery as the headline, the first three other
    /// facts as supporting stats, and the first earned badge.
    func automaticSelection(options: WrappedStoryOptions) -> WrappedSummarySelection {
        let available = Set(highlights(options: options).map(\.id))
        let headline = available.contains(lead) ? lead : .tokens
        let stats = Self.supportingOrder.filter { $0 != headline && available.contains($0) }.prefix(3)
        return WrappedSummarySelection(headline: headline, stats: Array(stats),
                                       badge: achievements(options).first?.title ?? "")
    }

    /// The person's selection made safe for these settings: a pick that is hidden or no longer
    /// has data is replaced by the next automatic one, so nothing private is shown and no gap
    /// is left. Fewer than three stats are kept when fewer qualify.
    func resolved(_ selection: WrappedSummarySelection?, options: WrappedStoryOptions) -> WrappedSummarySelection {
        let automatic = automaticSelection(options: options)
        guard var chosen = selection else { return automatic }
        let available = Set(highlights(options: options).map(\.id))
        if !available.contains(chosen.headline) { chosen.headline = automatic.headline }
        let wanted = min(3, chosen.stats.count)
        var stats: [WrappedHighlight] = []
        for id in chosen.stats + Self.supportingOrder
        where stats.count < wanted && id != chosen.headline && available.contains(id) && !stats.contains(id) {
            stats.append(id)
        }
        chosen.stats = stats
        if !chosen.badge.isEmpty, !achievements(options).contains(where: { $0.title == chosen.badge }) {
            chosen.badge = automatic.badge
        }
        return chosen
    }

    /// A short first-person caption built from the selected highlights. Nothing is posted
    /// anywhere: the person copies it, edits it, and pastes it where they like.
    func caption(selection: WrappedSummarySelection?, options: WrappedStoryOptions,
                 text: WrappedStoryText = WrappedStoryText()) -> String {
        let chosen = resolved(selection, options: options)
        var lines = [L("我的 %@ 年 AI 编程小票，由 Tokei 打印。", String(year))]
        if scope.devices > 1 { lines.append(scopeLabel) }
        if let headline = highlight(chosen.headline, options: options, text: text) { lines.append(headline.sentence) }
        let stats = chosen.stats.compactMap { highlight($0, options: options, text: text) }
            .map { L("%@：%@", $0.label, $0.value) }
        if !stats.isEmpty { lines.append(stats.joined(separator: " · ")) }
        if let dailyCoverage { lines.append(dailyCoverage) }
        lines.append("#TokeiWrapped")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Receipts

extension WrappedStoryData {
    /// Slides that have something to show under these settings, in story order.
    func slides(_ options: WrappedStoryOptions) -> [WrappedStorySlide] {
        slides.filter { $0 != .achievements || !achievements(options).isEmpty }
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
        case .months: return L("月结清单，概不赊账")
        case .projects: return L("项目按现状售出，含 bug")
        case .achievements: return L("积分不可兑换现金")
        case .summary: return L("请保留此小票，绩效考核时出示")
        }
    }

    private func coverage(_ tokens: Int) -> String? {
        let percent = Self.percent(tokens, of: wrapped.total_tokens)
        return tokens < wrapped.total_tokens
            ? L("明细覆盖 %@ 的 token", scope.devices > 1 ? Self.coveragePercent(percent) : Self.percentText(percent)) : nil
    }

    private func shareValue(_ item: WrappedStoryShare, _ text: WrappedStoryText) -> String {
        "\(text.tokens(item.tokens)) \(Self.percentText(item.share))"
    }

    private func nameInNote(_ name: String) -> String {
        name.count > 22 ? name.prefix(14) + "…" + name.suffix(6) : name
    }

    /// One receipt as text, for these settings. `selection` only matters for the summary.
    func page(for slide: WrappedStorySlide, options: WrappedStoryOptions,
              selection: WrappedSummarySelection? = nil,
              text: WrappedStoryText = WrappedStoryText()) -> WrappedReceiptPage {
        typealias Row = WrappedReceiptPage.Row
        var page = WrappedReceiptPage(slide: slide, label: "", hero: "", footer: footer(for: slide))
        let w = wrapped
        switch slide {
        case .cover:
            let opening = highlight(lead, options: options, text: text)
            page.label = L("我的 %@ 年度回顾", String(year))
            page.hero = text.tokens(w.total_tokens)
            page.heroSuffix = "TOKENS"
            page.heroSize = 66
            if !options.hideCosts {
                page.estimate = AnnualEstimate(usd: w.total_cost, partial: hasNonUSDCost, forSharing: true)
            }
            page.caption = lead == .tokens ? nil : opening?.sentence
            page.note = leadRemark(text: text)
            let end = isClosed ? "12/31" : (today.map { $0.dropFirst(5).replacingOccurrences(of: "-", with: "/") } ?? "12/31")
            page.rows = [Row(name: L("期间"), value: "01/01 – \(end)"),
                         Row(name: L("活跃天数"), value: "\(w.active_days) / \(daysInYear)")]
            page.rows.append(Row(name: L("token 总量"), value: Self.grouped(w.total_tokens), bold: true))
            // Partial histories carry an explicit coverage note under the chart.
            if let high = weeks.max(), high > 0 {
                page.chart = .init(bars: weeks.map { Double($0) / Double(high) }, marked: weeks.firstIndex(of: high),
                                   ticks: [1: "01", 13: "04", 26: "07", 39: "10", 51: "12"])
            }
            if toolCount > 0 { page.rows.append(Row(name: L("工具"), value: "\(toolCount)")) }
            if scope.cursorAccount > 0 {
                page.rows.append(Row(name: L("Grok Build 账号（另计）"), value: Self.grouped(scope.cursorAccount)))
            }
            page.stamp = isClosed ? L("年度结清") : L("仍在计数")

        case .tokens:
            let outputOnly = includesCopilot && toolCount == 1
            if outputTokens > 0 {
                page.label = L("AI 为你生成的输出")
                page.hero = text.tokens(outputTokens)
                page.caption = L("输出 token，推理只算一次")
                page.rows.append(Row(name: L("token 总量"), value: text.tokens(w.total_tokens), bold: true))
            } else {
                page.label = L("今年烧掉的 token")
                page.hero = text.tokens(w.total_tokens)
            }
            if let split, !outputOnly {
                func amount(_ count: Int?, _ percent: Double) -> String {
                    let share = Self.percentText(percent)
                    return count.map { text.tokens($0) + "  " + share } ?? share
                }
                page.rows += [
                    Row(name: L("缓存读取"), value: amount(scope.split?.read, split.cacheRead), circled: split.cacheRead >= 50),
                    Row(name: L("输入"), value: amount(scope.split?.input, split.input)),
                    Row(name: L("输出"), value: amount(scope.split?.output, split.output)),
                    Row(name: L("缓存写入"), value: amount(scope.split?.write, split.cacheWrite)),
                ]
                if let partial = coverage(splitTokens) {
                    page.caveats.append(partial)
                } else if split.cacheRead >= 50 {
                    page.note = L("%@ 是缓存复用，很环保。", Self.percentText(split.cacheRead))
                } else if split.output > 0, split.output <= 5 {
                    page.note = L("每写 1 个 token，要先读 %@ 个。",
                                  Self.grouped(Int(((100 - split.output) / split.output).rounded())))
                }
            }
            // Disclosures come before the fun facts: when space is short the last lines go first.
            var asides: [String] = []
            if copiesOfWarAndPeace >= 1 {
                asides.append(L("≈ %@ 字，约 %@ 部《战争与和平》", text.tokens(Int(words)),
                                Self.grouped(copiesOfWarAndPeace)))
            }
            if !options.hideCosts {
                if let usd {
                    // The row's own label says it is an API estimate, and when it is partial.
                    page.extra.append(Row(name: usd.partial ? L("API 估算小计（部分）") : L("API 估算合计"),
                                          value: Self.usd(usd.total), bold: true))
                    if usd.partial { page.caveats.append(L("部分费用没有美元记录，未计入")) }
                    page.caveats.append(L("按 API 价格估算"))
                    if comparesCosts(options),
                       let coffees = Int(exactly: (Self.roundedUSD(usd.total) / Self.coffeePrice).rounded()),
                       coffees >= 10 {
                        asides.append(L("≈ %@ 杯咖啡", Self.grouped(coffees)))
                        page.coffeeRing = true
                    }
                } else if costUnavailable {
                    page.extra.append(Row(name: L("费用"), value: L("暂无美元数据")))
                }
            }
            page.caveats += asides

        case .tools:
            page.label = toolTokens < w.total_tokens ? L("工具") : L("年度最常用工具")
            page.hero = tools.first?.name ?? L("未归属工具")
            page.heroSize = 42
            let largest = max(tools.map(\.share).max() ?? 100, 1)
            page.rows = tools.map { Row(name: $0.name, value: shareValue($0, text), bar: $0.share / largest) }
            if scope.devices > 1 && toolTokens < w.total_tokens {
                page.rows.append(Row(name: L("未归属工具"), value: text.tokens(w.total_tokens - toolTokens)))
            }
            switch toolEvolution {
            case let .switched(month, from, to, changes):
                page.note = L("%@起，%@ 超过了 %@。", text.month(month), to, from)
                page.extra.append(Row(name: L("领先工具更替"), value: "\(changes)"))
            case let .steady(tool, months):
                page.note = L("%@ 连续 %@ 个月领跑。", tool, months)
            case nil:
                if toolTokens >= w.total_tokens, let top = tools.first {
                    if toolCount == 1 { page.note = L("从一而终，别无二心。") }
                    else if top.share >= 50 {
                        page.note = toolCount >= 3 ? L("试了 %@ 个工具，真爱只有一个。", toolCount)
                                                   : L("嘴上说都试试，心里只有它。")
                    } else { page.note = L("%@ 个工具雨露均沾，谁也不得罪。", toolCount) }
                }
            }
            if toolCount > 0 {
                let prefix = toolTokens < w.total_tokens ? "≥ " : ""
                page.extra.insert(Row(name: L("工具"), value: prefix + "\(toolCount)"), at: 0)
            }
            if includesCursor { page.caveats.append(L("Grok Build 按账号统计，跨设备只计一次")) }
            if let partial = coverage(toolTokens) { page.caveats.append(partial) }

        case .models:
            let rows = modelRows { L("另外 %@ 个", $0) }
            let largest = max(rows.map(\.share).max() ?? 100, 1)
            page.label = modelTokens < w.total_tokens ? L("模型") : L("本命模型")
            page.hero = models.first.map { text.model($0.name) } ?? L("未归属模型")
            page.heroSize = 56
            page.heroKeepCase = true
            page.rows = rows.enumerated().map { index, item in
                Row(name: index < modelsListed ? text.model(item.name) : item.name, value: shareValue(item, text),
                    bold: index == 0, bar: item.share / largest, keepNameCase: index < modelsListed)
            }
            let ranksCosts = comparesCosts(options)
            if let partial = coverage(modelTokens) {
                page.rows.append(Row(name: L("未归属模型"), value: text.tokens(w.total_tokens - modelTokens)))
                page.caveats.append(partial)
            } else if let top = models.first {
                if models.count == 1 { page.note = L("全年只用一个模型，够专一。") }
                else if ranksCosts, let costliest = costliestModel, costliest.name != top.name {
                    page.note = L("%@ 用得不算最多，账单却最高。品味不便宜。", nameInNote(text.model(costliest.name)))
                } else if top.share >= 70 {
                    page.note = L("%@ 包办了 %@，其他模型都在坐冷板凳。", nameInNote(text.model(top.name)), Self.percentText(top.share))
                } else if models.count >= 8 { page.note = L("换过 %@ 个模型，还在找对的那个？", models.count) }
                else { page.note = L("%@ 领跑，但你没把鸡蛋放在一个篮子里。", nameInNote(text.model(top.name))) }
            }
            if ranksCosts, let costliest = costliestModel {
                page.extra.append(Row(name: text.model(costliest.name), value: Self.usd(costliest.cost),
                                      bold: true, circled: true, keepNameCase: true))
                page.caveats.append(L("账单最高") + " · " + L("按 API 价格估算"))
            }
            if !models.isEmpty {
                let prefix = modelTokens < w.total_tokens ? "≥ " : ""
                page.extra.append(Row(name: L("模型数"), value: prefix + "\(models.count)"))
            }

        case .rhythm:
            page.label = L("编程人格")
            page.hero = personalityName(personality.kind)
            page.heroSize = 56
            page.caption = personalityStat()
            page.note = personalityRemark()
            if let hour = peakHour {
                let most = Double(w.hours[hour])
                page.chart = .init(bars: w.hours.map { Double($0) / most },
                                   marked: hour, ticks: [0: "00", 6: "06", 12: "12", 18: "18", 23: "23"])
                page.rows.append(Row(name: L("高峰时段"), value: Self.hourText(hour), bold: true))
                if timedTokens < w.total_tokens {
                    let percent = Self.percent(timedTokens, of: w.total_tokens)
                    page.caveats.append(L("有时段记录的 token 占 %@", scope.devices > 1
                        ? Self.coveragePercent(percent) : Self.percentText(percent)))
                } else if timedTokens > w.total_tokens {
                    page.caveats.append(L("明细与汇总有差异"))
                }
            }
            if let weekday = busiestWeekday { page.rows.append(Row(name: L("最忙的星期"), value: weekdayName(weekday))) }
            if let weekend = weekendShare { page.rows.append(Row(name: L("周末占比"), value: Self.percentText(weekend))) }
            if let late = lateShare { page.rows.append(Row(name: L("深夜占比"), value: Self.percentText(late))) }

        case .days:
            let peaks: [WrappedStoryDay] = days.isEmpty
                ? (w.peak_days ?? []).prefix(3).map { WrappedStoryDay(date: $0.date, tokens: $0.tokens) }
                : Array(days.sorted { ($0.tokens ?? 0, $1.date) > ($1.tokens ?? 0, $0.date) }.prefix(3))
            page.label = L("最猛的一天")
            if let peak = highlight(.dayRatio, options: options, text: text) {
                page.hero = peak.value
                page.caption = peak.sentence
            } else {
                page.hero = text.day(peaks.first?.date ?? "")
                page.heroSize = 80
                if !days.isEmpty {
                    page.caveats.append(L("有用量的日子不足 %@ 天，暂不与平日比较", Self.minimumDaysForUsualDay))
                }
            }
            page.rows = peaks.enumerated().map { index, day in
                Row(name: "\(index + 1). \(text.day(day.date))", value: text.tokens(day.tokens ?? 0), bold: index == 0)
            }
            if let ratio = dayRatio { page.rows.append(Row(name: L("平日的一天"), value: ratio.usualText(text))) }
            if let first = peaks.first { page.note = L("不管 %@ 那天上线了什么，希望它没出事。", text.day(first.date)) }
            page.extra.append(Row(name: L("最长连续"), value: Self.dayCount(w.streak_max), circled: w.streak_max >= 7))
            if !isClosed, w.streak_cur > 0 {
                page.extra.append(Row(name: L("当前连续"), value: Self.dayCount(w.streak_cur)))
            }

        case .months:
            page.label = L("最忙的月份")
            page.heroSize = 80
            if let month = busiestMonth {
                page.hero = text.month(month.month)
                let tokens = text.tokens(month.tokens), share = Self.percentText(month.share)
                page.caption = month.toDate ? L("%@ token，占全年的 %@（本月至今）", tokens, share)
                                            : L("%@ token，占全年的 %@", tokens, share)
                let most = Double(max(months.max() ?? 1, 1))
                page.chart = .init(bars: months.map { Double($0) / most }, marked: month.month - 1,
                                   ticks: [0: "1", 2: "3", 5: "6", 8: "9", 11: "12"])
            }
            page.note = L("那个月到底在赶什么？")
            if let change = yearChange {
                let previous = String(change.previousYear)
                page.rows.append(Row(name: change.toDate ? L("对比 %@ 年同期", previous) : L("对比 %@ 年", previous),
                                     value: Self.changeText(change.tokens), bold: true, circled: true))
                let days = change.activeDays
                page.rows.append(Row(name: L("活跃天数变化"), value: (days >= 0 ? "+" : "−") + "\(abs(days))"))
                if change.toDate, !change.through.isEmpty {
                    page.caveats.append(L("与去年同期比较，截至 %@", text.day(change.through)))
                }
            } else if let previous = previousYear, previous.year == year - 1 {
                if !previous.first_day.isEmpty && !previous.first_day.hasPrefix("\(previous.year)-01-") {
                    page.caveats.append(L("%@ 年的记录从 %@ 开始", String(previous.year), text.day(previous.first_day)))
                } else if previous.tokens <= 0 && previous.tokens_to_date <= 0 {
                    page.caveats.append(L("没有 %@ 年的记录，不作比较", String(previous.year)))
                }
            }

        case .projects:
            let rows = projectRows { L("另外 %@ 个", $0) }
            let listed = projectsListed
            func name(_ index: Int) -> String {
                index < listed && options.hideProjects ? Self.maskedProject(index) : rows[index].name
            }
            page.label = L("项目专注度")
            if let focus = projectFocus {
                page.hero = Self.percentText(focus.share)
                page.caption = focus.projects <= 1 ? L("项目 token 全在一个项目里") : L("前两个项目占全部项目 token")
            } else {
                page.hero = text.tokens(projectTokens)
                page.caption = L("已列出的项目 token")
            }
            page.rows = rows.indices.map { index in
                Row(name: name(index), value: hasProjectTotal ? shareValue(rows[index], text) : text.tokens(rows[index].tokens),
                    bold: index == 0,
                    keepNameCase: index < listed && !options.hideProjects)
            }
            if options.hideProjects {
                page.note = L("项目名已隐藏，你自己心里有数。")
            } else if !scope.partialProjects, let top = rows.first {
                if hasProjectTotal, top.share >= 50 { page.note = L("%@ 占了 %@，绝对主角。", nameInNote(top.name), Self.percentText(top.share)) }
                else if projectCount >= 10 { page.note = L("碰过 %@ 个项目，都写完了吗？", projectCount) }
                else { page.note = L("%@ 是今年的心头好。", nameInNote(top.name)) }
            }
            page.extra.append(Row(name: L("项目数"), value: (scope.partialProjects ? "≥ " : "") + "\(projectCount)"))
            if scope.partialProjects { page.caveats.append(L("仅统计有明细的项目")) }
            if w.max_projs_day > 0 { page.extra.append(Row(name: L("单日最多项目"), value: "\(w.max_projs_day)")) }
            if let tokens = w.project_tokens, let partial = coverage(tokens) { page.caveats.append(partial) }

        case .achievements:
            let earned = achievements(options)
            let categories = achievementCategories(options)
            page.label = L("积分卡")
            page.hero = "\(earned.count)"
            page.heroSuffix = "/ \(categories)"
            page.caption = L("已解锁成就")
            page.rows = earned.map { badge in
                // Money badges print the dollar total in Wrapped's own form.
                let detail = Self.costBadges[badge.title] != nil
                    ? "≈" + Self.usd(w.total_cost) : text.badgeDetail(badge)
                return Row(name: "✓  " + text.badgeTitle(badge.title), value: detail, bold: true)
            }
            if earned.contains(where: { Self.costBadges[$0.title] != nil }) {
                page.caveats.append(L("按 API 价格估算"))
            }
            if earned.count == categories { page.note = L("全部成就解锁，集齐了！") }
            else if earned.count >= 5 { page.note = L("解锁 %@ 个，快成收藏家了。", earned.count) }
            else if !earned.isEmpty { page.note = L("解锁 %@ 个，明年继续。", earned.count) }
            if earned.count >= 5, earned.count <= 10 { page.stamp = L("VIP 会员") }

        case .summary:
            let chosen = resolved(selection, options: options)
            let headline = highlight(chosen.headline, options: options, text: text)
            page.label = L("我的 %@ 年度回顾", String(year))
            page.hero = headline?.value ?? text.tokens(w.total_tokens)
            page.heroSize = 80
            page.heroKeepCase = [.topModel, .topTool].contains(chosen.headline)
            page.caption = page.heroKeepCase ? headline?.label : headline?.sentence
            page.rows = chosen.stats.compactMap { highlight($0, options: options, text: text) }.map {
                Row(name: $0.label, value: $0.value, bold: true, keepValueCase: $0.id == .topModel)
            }
            page.note = isClosed ? L("好年。%@ 再来一张？", String(year + 1)) : L("这一年还没结束，小票还会变长。")
            page.stamp = chosen.badge.isEmpty ? L("以 token 付讫") : text.badgeTitle(chosen.badge)
            if ([chosen.headline] + chosen.stats).contains(.cost) || Self.costBadges[chosen.badge] != nil {
                page.caveats.append(L("按 API 价格估算"))
            }
        }
        if [.cover, .days, .months, .summary].contains(slide), let dailyCoverage {
            page.caveats.append(dailyCoverage)
        }
        return page
    }
}
