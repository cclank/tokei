import Foundation

// Stand-in for the app's lookup: the Chinese source text with its arguments filled in.
func L(_ key: String, _ args: Any...) -> String {
    var text = key
    for arg in args {
        guard let range = text.range(of: "%@") else { break }
        text.replaceSubrange(range, with: "\(arg)")
    }
    return text
}

@main struct WrappedStoryCheck {
    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    // A year of 1,000 tokens across seven model rows. Grok Bot is account-level and ignored.
    static let models: [[String: Any]] = [
        ["name": "Opus", "cost": 395.5, "tool": "claude", "in": 100, "out": 10, "cr": 480, "cw": 10, "reason": 0, "tokens": 600],
        ["name": "GPT (Codex)", "cost": 3, "tool": "codex", "in": 50, "out": 20, "cr": 30, "reason": 20, "tokens": 100],
        ["name": "GPT (Codex Reserve)", "tool": "codex_reserve", "in": 40, "out": 10, "cr": 50, "tokens": 100],
        ["name": "Flash (Gemini)", "tool": "gemini", "in": 90, "out": 10, "tokens": 100],
        ["name": "Sonnet (Hermes)", "tool": "hermes", "in": 45, "out": 5, "tokens": 50],
        ["name": "Opus", "cost": 1.5, "tool": "pi", "in": 27, "out": 3, "tokens": 30],
        ["tool": "zcode", "in": 18, "out": 2, "tokens": 20],
        ["name": "Grok", "tool": "grok_bot", "in": 9000, "out": 9000, "tokens": 18000],
    ]

    static let wrapped: [String: Any] = [
        "total_tokens": 1000, "total_cost": 400, "active_days": 292, "streak_max": 46, "streak_cur": 2,
        "busiest": ["date": "2026-07-21", "tokens": 300], "peak_days": [["date": "2026-07-21", "tokens": 300]],
        "top_model": ["name": "Opus", "tokens": 700],
        "hours": Array(repeating: 0, count: 22) + [900, 100], "weekday": [10, 40, 10, 10, 10, 10, 10],
        "projects": [["name": "alpha", "tokens": 600, "cost": 1], ["name": "beta", "tokens": 100, "cost": 1]],
        "max_projs_day": 2, "project_count": 12, "project_tokens": 1000, "night_share": 0, "first_day": "2026-01-01",
        "achievements": [["icon": "a", "title": "铁人", "desc": "连续 46 天", "tint": "coral"]], "period": "2026",
    ]

    /// A story from the base year with some fields replaced. `top` adds payload-level keys.
    static func story(_ changes: [String: Any] = [:], models: [[String: Any]]? = nil, top: [String: Any] = [:],
                      year: Int = 2026, closed: Bool = false, scope: WrappedStoryScope = .init()) -> WrappedStoryData {
        var payload: [String: Any] = ["models": models ?? Self.models,
                                      "wrapped": wrapped.merging(changes) { _, new in new }]
        payload.merge(top) { _, new in new }
        let decoded = try! JSONDecoder().decode(WrappedStoryPayload.self,
                                                from: JSONSerialization.data(withJSONObject: payload))
        return WrappedStoryData(payload: decoded, year: year, isClosed: closed, othersName: "其他", scope: scope)
    }

    static func days(_ tokens: [Int], from start: String = "2026-03-01") -> [[String: Any]] {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        let first = formatter.date(from: start)!
        return tokens.enumerated().map { index, value in
            ["date": formatter.string(from: first.addingTimeInterval(Double(index) * 86_400)), "tokens": value]
        }
    }

    /// Everything a picture or a caption of this story can say, for one privacy setting.
    static func everything(_ data: WrappedStoryData, _ options: WrappedStoryOptions,
                           selection: WrappedSummarySelection? = nil) -> String {
        let pages = data.slides(options).flatMap { data.page(for: $0, options: options, selection: selection).allText }
        return (pages + [data.caption(selection: selection, options: options)]).joined(separator: "\n")
    }

    static func main() throws {
        var receipt = WrappedReceiptPage(slide: .cover, label: "A", hero: "B", footer: "C")
        precondition(receipt.allText == ["A", "B", "C"])
        receipt.estimate = AnnualEstimate(usd: 4)
        receipt.rows = [.init(name: "D", value: "1")]
        receipt.extra = [.init(name: "E", value: "2")]
        receipt.caveats = ["F"]
        receipt.chart = .init(bars: [0, 1], marked: nil, ticks: [1: "H", 0: "G"])
        var expected = ["A", "B", "C"]
        expected.append(contentsOf: receipt.estimate!.lines)
        expected.append(contentsOf: ["D", "1", "E", "2", "F", "G", "H"])
        precondition(receipt.allText == expected)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let hidden = WrappedStoryOptions()
        let open = WrappedStoryOptions(hideProjects: false, hideCosts: false)

        // Missing dated, project or model detail must not reduce the shared annual counters.
        let merged = story(models: Array(models.prefix(3)),
                           top: ["daily": days([600, 391]), "tool_tokens": ["claude": 600, "codex": 400]],
                           scope: .init(devices: 3, split: (200, 70, 720, 10), partialProjects: true,
                                        cursorAccount: 250, partialDays: true))
        precondition(merged.scopeLabel == "3 台设备")
        precondition(merged.wrapped.total_tokens == 1000 && merged.splitTokens == 1000 && merged.toolTokens == 1000)
        precondition(merged.outputTokens == 70 && merged.modelTokens == 800 && !merged.hasProjectTotal)
        precondition(merged.weeks.reduce(0, +) == 991 && merged.months.reduce(0, +) == 991)
        for options in [open, hidden] {
            let cover = merged.page(for: .cover, options: options)
            precondition(cover.caveats.contains("逐日明细覆盖 99.1%"))
            precondition(cover.rows.contains { $0.name == "Grok Build 账号（另计）" && $0.value == "250" })
            let model = merged.page(for: .models, options: options)
            precondition(model.rows.contains { $0.name == "未归属模型" && $0.value == "200" })
            precondition(merged.page(for: .projects, options: options).caveats.contains("仅统计有明细的项目"))
            precondition(merged.caption(selection: nil, options: options).contains("3 台设备"))
        }
        precondition(!everything(merged, hidden).contains("alpha"))

        // MARK: Season, years, late answers, navigation
        precondition(WrappedStory.year(on: date(2026, 12, 21), calendar: calendar) == 2026)
        precondition(WrappedStory.year(on: date(2027, 1, 15), calendar: calendar) == 2026)
        precondition(WrappedStory.year(on: date(2027, 2, 1), calendar: calendar) == 2027)
        precondition(WrappedStory.isInSeason(on: date(2026, 12, 1), calendar: calendar, environment: [:]))
        let cutoff = calendar.startOfDay(for: date(2027, 1, 8))
        func reminder(_ day: Date, _ dismissed: Int = 0) -> Int? {
            WrappedStory.reminderYear(dismissedYear: dismissed, on: day, calendar: calendar, environment: [:])
        }
        precondition(reminder(date(2026, 11, 30)) == nil)
        precondition(reminder(date(2026, 12, 1)) == 2026)
        precondition(reminder(date(2026, 12, 31), 2026) == nil)
        precondition(reminder(date(2027, 1, 1), 2026) == nil)
        precondition(reminder(date(2027, 1, 1), 2025) == 2026)
        precondition(reminder(cutoff.addingTimeInterval(-1)) == 2026)
        precondition(reminder(cutoff) == nil && reminder(date(2027, 1, 31)) == nil)
        precondition(reminder(date(2027, 12, 1), 2026) == 2027)
        var taipei = calendar
        taipei.timeZone = TimeZone(identifier: "Asia/Taipei")!
        let localEnd = cutoff.addingTimeInterval(-8 * 3600)
        precondition(reminder(localEnd) == 2026)
        precondition(!WrappedStory.isInSeason(on: localEnd, calendar: taipei, environment: [:]))
        precondition(WrappedStory.isInSeason(on: localEnd.addingTimeInterval(-1), calendar: taipei, environment: [:]))
        precondition(!WrappedStory.isInSeason(on: date(2026, 6, 1), calendar: calendar, environment: [:]))
        precondition(WrappedStory.isInSeason(on: date(2026, 6, 1), calendar: calendar,
                                             environment: [WrappedStory.seasonOverrideKey: "1"]))
        precondition(!WrappedStory.isClosed(year: 2026, on: date(2026, 12, 31), calendar: calendar))
        precondition(WrappedStory.isClosed(year: 2026, on: date(2027, 1, 1), calendar: calendar))
        precondition(WrappedStory.selectableYears([2024, 2026, 2024, 0], defaultYear: 2027) == [2027, 2026, 2024])
        let january = WrappedStory.year(on: date(2027, 1, 15), calendar: calendar)
        precondition(WrappedStory.selectedYear(nil, years: [2027, 2026], defaultYear: january) == 2026)
        precondition(WrappedStory.selectedYear(2027, years: [2027, 2026], defaultYear: january) == 2027)
        precondition(WrappedStory.selectedYear(2024, years: [2027, 2026], defaultYear: january) == 2026)
        // Both switches start on, so each new share omits names and costs.
        precondition(hidden.hideProjects && hidden.hideCosts && hidden.format == .story)
        var share = WrappedSharingState(options: open, revealed: true, captionDraft: "Private name and price")
        share.changePrivacy(\.hideProjects)
        precondition(!share.revealed && share.captionDraft == nil && share.shown.hideProjects && !share.shown.hideCosts)
        share.options.format = .feed
        share.revealed = true
        precondition(!share.showsPrivatePrice)
        share.captionDraft = "Sensitive draft"
        share.resetPrivacy()
        precondition(share.shown == WrappedStoryOptions(format: .feed) && share.captionDraft == nil && !share.revealed)
        precondition(share.showsPrivatePrice)
        share.changePrivacy(\.hideCosts)
        precondition(!share.showsPrivatePrice && !share.options.hideCosts)
        share.changePrivacy(\.hideCosts)
        precondition(!share.showsPrivatePrice && share.options.hideCosts)
        share.revealed = true
        precondition(share.showsPrivatePrice)
        // An answer for a year the person has moved away from is recognised as stale.
        var requests = WrappedStoryRequests()
        let first = requests.begin(), second = requests.begin()
        precondition(!requests.isCurrent(first) && requests.isCurrent(second))
        // New visits start with the annual total, returning from the gallery
        // stays paused on the same slip (or the safe cover if it disappeared).
        var playback = WrappedStoryPlayback.opening(resume: nil, slides: [.cover, .summary])
        precondition(playback.index == 0 && playback.playing)
        var resumed = WrappedStoryPlayback.opening(resume: .summary, slides: [.cover, .summary])
        resumed.advance(count: 2)
        precondition(resumed.index == 1 && !resumed.playing && !resumed.finished)
        resumed.toggle()
        resumed.advance(count: 2)
        precondition(resumed.finished && !resumed.playing)
        let maskedReturn = WrappedStoryPlayback.opening(resume: .achievements, slides: [.cover, .summary])
        precondition(maskedReturn.index == 0 && !maskedReturn.playing)
        playback.advance(count: 0)
        precondition(!playback.finished && playback.index == 0)
        playback.jump(to: 99, count: 10)
        precondition(playback.index == 9 && !playback.finished)
        playback.advance(count: 10)
        precondition(playback.finished && !playback.playing)
        playback.jump(to: 2, count: 10)
        precondition(playback.index == 2 && !playback.finished)
        playback.reconcile(from: [.cover, .achievements, .summary], to: [.cover, .summary])
        precondition(playback.index == 1)
        playback.reconcile(from: [.cover, .summary], to: [.cover, .achievements, .summary])
        precondition(playback.index == 2)
        playback.toggle()
        playback.toggle()
        precondition(playback.index == 2 && !playback.finished)

        // MARK: Tools, models and the token breakdown
        let base = story()
        precondition(base.tools.map(\.name) == ["Claude Code", "Codex", "Gemini", "Hermes", "其他"])
        precondition(base.tools.map(\.tokens) == [600, 200, 100, 50, 50] && base.toolCount == 6)
        // 370 in, 60 out (Codex reasoning is already inside its output), 560 cache read, 10 cache write.
        let split = base.split!
        precondition([split.input, split.output, split.cacheRead, split.cacheWrite].map { $0.rounded() } == [37, 6, 56, 1])
        precondition(base.outputTokens == 60 && base.cacheReuse?.rounded() == 56)
        // The tool suffix is dropped, so one model reached through two tools is counted once.
        precondition(base.models.map(\.name) == ["Opus", "GPT", "Flash", "Sonnet", "ZCode"])
        precondition(base.models.map(\.tokens) == [630, 200, 100, 50, 20])
        precondition(base.costliestModel?.name == "Opus" && base.costliestModel?.cost == 397)
        precondition(WrappedStoryData.modelName("GPT-5 (Codex Reserve)") == "GPT-5")
        precondition(WrappedStoryData.modelName("Opus 4 (1M)") == "Opus 4 (1M)")
        precondition(WrappedStoryData.modelName("合成 (Codex)") == "合成 (Codex)")
        // A payload saved before the newer fields existed still opens, without the newer insights.
        precondition(base.days.isEmpty && base.months.isEmpty && base.toolMonths.isEmpty)
        precondition(base.dayRatio == nil && base.busiestMonth == nil && base.toolEvolution == nil && base.yearChange == nil)
        precondition(base.slides == [.cover, .tokens, .tools, .models, .rhythm, .days, .projects, .achievements, .summary])
        precondition(base.lead == .tokens)
        precondition(base.page(for: .cover, options: hidden).note == "出勤率 80%，比健身房会员卡勤快多了。")

        // MARK: Biggest day against the usual one
        // Fourteen days of 10 and one of 173: the median is 10, so that day is 17.3x.
        let busy = story(top: ["daily": days(Array(repeating: 10, count: 7) + [173] + Array(repeating: 10, count: 7))])
        let ratio = busy.dayRatio!
        precondition(ratio.date == "2026-03-08" && ratio.tokens == 173 && ratio.usual == 10)
        precondition(WrappedStoryData.timesText(ratio.ratio) == "17.3×" && WrappedStoryData.timesText(120.4) == "120×")
        precondition(busy.lead == .dayRatio)
        let cover = busy.page(for: .cover, options: hidden)
        precondition(cover.hero == WrappedStoryText().tokens(busy.wrapped.total_tokens) && cover.heroSuffix == "TOKENS")
        precondition(cover.caption == "2026-03-08 那天，我的 token 用量是平日的 17.3×。")
        precondition(cover.chart == nil) // incomplete daily coverage
        let leapSkyline = story(["total_tokens": 30], top: ["daily": [
            ["date": "2024-02-29", "tokens": 10], ["date": "2024-12-31", "tokens": 20]]], year: 2024)
        let skyline = leapSkyline.page(for: .cover, options: hidden).chart!
        precondition(skyline.bars.count == 53 && skyline.bars[8] == 0.5 && skyline.marked == 52)
        precondition(cover.note == "平日一天大约 10 token，那天显然不平常。")
        precondition(busy.page(for: .days, options: hidden).rows.last?.name == "平日的一天")
        // Thirteen days are too few for a usual day; a day outside the year is not counted at all.
        let short = story(top: ["daily": days(Array(repeating: 10, count: 12) + [500])
                                         + [["date": "2025-12-31", "tokens": 9999], ["date": "2027-01-01", "tokens": 9999]]])
        precondition(short.days.count == 13 && short.dayRatio == nil)
        precondition(short.page(for: .days, options: hidden).caveats == ["有用量的日子不足 14 天，暂不与平日比较"])
        // An even count takes the mean of the two middle days; equal peaks go to the earlier day.
        let even = story(top: ["daily": days([4, 8, 50, 50] + Array(repeating: 6, count: 10))])
        precondition(even.dayRatio?.usual == 6 && even.dayRatio?.date == "2026-03-03")
        let half = story(top: ["daily": days(Array(repeating: 1, count: 7) + Array(repeating: 2, count: 6) + [3])])
        precondition(half.dayRatio?.usual == 1.5 && half.dayRatio?.ratio == 2 && half.lead != .dayRatio)
        precondition(half.page(for: .days, options: hidden).rows.last?.value == "1.5")

        // MARK: Busiest month
        let monthly = days([5, 5], from: "2026-02-01") + days([30], from: "2026-06-10") + days([30], from: "2026-11-02")
        let year = story(top: ["daily": monthly, "story": ["today": "2026-11-20"]])
        precondition(year.months == [0, 10, 0, 0, 0, 30, 0, 0, 0, 0, 30, 0])
        // June and November tie: the earlier month wins, and it is not the month in progress.
        precondition(year.busiestMonth == WrappedBusiestMonth(month: 6, tokens: 30, share: 300.0 / 7, toDate: false))
        let running = story(top: ["daily": days([5], from: "2026-06-10") + days([30], from: "2026-11-02"),
                                  "story": ["today": "2026-11-20"]])
        precondition(running.busiestMonth?.month == 11 && running.busiestMonth?.toDate == true)
        precondition(running.page(for: .months, options: hidden).caption?.hasSuffix("（本月至今）") == true)
        precondition(running.highlight(.busiestMonth, options: hidden)?.sentence.contains("本月至今") == true)
        let finished = story(top: ["daily": days([30], from: "2026-11-02"), "story": ["today": "2027-01-03"]], closed: true)
        precondition(finished.busiestMonth?.toDate == false && finished.slides.contains(.months))
        // A month only opens the story once three months have usage: a year's only month is no discovery.
        precondition(finished.lead == .tokens && year.lead == .busiestMonth)

        // MARK: When the leading tool changed
        func months(_ pairs: [Int: Int]) -> [Int] { (1...12).map { pairs[$0] ?? 0 } }
        let switched = story(top: ["tool_months": [
            "claude": months([5: 90, 6: 80, 7: 70, 8: 30, 9: 20]),
            "codex": months([5: 10, 6: 20, 7: 30, 8: 70, 9: 80]), "codex_reserve": months([8: 5])]])
        precondition(switched.toolEvolution == .switched(month: 8, from: "Claude Code", to: "Codex", changes: 1))
        precondition(switched.page(for: .tools, options: hidden).note == "8起，Codex 超过了 Claude Code。")
        let steady = story(top: ["tool_months": ["claude": months([1: 60, 2: 60, 3: 60]), "pi": months([1: 10, 2: 59])]])
        precondition(steady.toolEvolution == .steady(tool: "Claude Code", months: 3))
        // A gap between the months, a tied month and a month with too little usage establish nothing.
        let gap = story(top: ["tool_months": ["claude": months([3: 90, 6: 10]), "codex": months([3: 10, 6: 90])]])
        precondition(gap.toolEvolution == nil)
        precondition(story(top: ["tool_months": ["claude": months([1: 50, 3: 50])]]).toolEvolution == nil)
        precondition(story(top: ["tool_months": ["claude": months([1: 50, 2: 10, 3: 50]),
                                                  "codex": months([2: 10])]]).toolEvolution == nil)
        let tied = story(top: ["tool_months": ["claude": months([3: 90, 4: 50]), "codex": months([3: 10, 4: 50])]])
        precondition(tied.toolEvolution == nil)
        let thin = story(top: ["tool_months": ["claude": months([3: 900, 4: 1]), "codex": months([3: 100, 4: 9])]])
        precondition(thin.toolEvolution == nil)
        // The annual ranking alone never does: Codex leads the year here, with no monthly data.
        precondition(story(top: ["tool_tokens": ["codex": 900, "claude": 100]]).toolEvolution == nil)

        // MARK: Year over year
        func previous(_ fields: [String: Any]) -> [String: Any] {
            ["story": ["today": "2026-06-30", "previous_year": ["year": 2025].merging(fields) { _, new in new }]]
        }
        // A year in progress is compared with the same stretch of last year, not all of it.
        let growing = story(top: previous(["tokens": 4000, "active_days": 300, "tokens_to_date": 400,
                                           "active_days_to_date": 250, "through": "2025-06-30", "first_day": "2025-01-02"]))
        let change = growing.yearChange!
        precondition(change.toDate && change.tokens == 150 && change.activeDays == 42)
        precondition(growing.lead == .yearChange && WrappedStoryData.changeText(change.tokens) == "+150%")
        precondition(growing.highlight(.yearChange, options: hidden)?.sentence == "我的 token 用量比 2025 年同期多了 150%。")
        // A finished year is compared with the whole of the one before.
        let closed = story(top: previous(["tokens": 4000, "active_days": 300, "tokens_to_date": 400,
                                          "first_day": "2025-01-04"]), closed: true)
        precondition(closed.yearChange?.toDate == false && closed.yearChange?.tokens == -75)
        precondition(WrappedStoryData.changeText(-75) == "−75%")
        precondition(closed.highlight(.yearChange, options: hidden)?.sentence == "我的 token 用量比 2025 年少了 75%。")
        // No baseline is no comparison. It is never reported as zero growth, and never leads.
        let noHistory = story(top: previous([:]).merging(["daily": days([30], from: "2026-11-02")]) { _, new in new })
        precondition(noHistory.yearChange == nil && noHistory.highlight(.yearChange, options: open) == nil)
        precondition(noHistory.page(for: .months, options: hidden).caveats == ["没有 2025 年的记录，不作比较"])
        precondition(!everything(noHistory, open).contains("+0%") && !everything(noHistory, open).contains("−0%"))
        precondition(story(top: previous(["tokens": 500, "tokens_to_date": 0])).yearChange == nil)
        let late = story(top: previous(["tokens": 12, "active_days": 1, "first_day": "2025-09-04"]), closed: true)
        precondition(late.yearChange == nil && late.lead != .yearChange)
        precondition(late.page(for: .months, options: hidden).caveats == ["2025 年的记录从 2025-09-04 开始"])
        precondition(!late.caption(selection: nil, options: hidden).contains("2025"))
        let missingDays = story(top: previous(["tokens": 5, "first_day": "2025-01-15"]), closed: true)
        precondition(missingDays.yearChange == nil)
        let leap: [String: Any] = ["story": ["today": "2028-02-29", "previous_year": [
            "year": 2027, "through": "2027-02-28", "first_day": "2027-01-14",
            "tokens_to_date": 250, "active_days_to_date": 12]]]
        precondition(story(top: leap, year: 2028).yearChange?.tokens == 300)
        precondition(story(year: 2024).daysInYear == 366 && base.daysInYear == 365)

        // MARK: Coding personality
        func hours(_ pairs: [Int: Int]) -> [Int] { (0..<24).map { pairs[$0] ?? 0 } }
        // The base year peaks at 22:00 with every token late, far past the night threshold.
        precondition(base.personality.kind == .nightOwl && base.lateShare == 100)
        precondition(base.personalityStat() == "100% 的 token 用在 22:00 到次日 05:00 之间")
        let quietModels: [[String: Any]] = [["name": "Opus", "tool": "claude", "in": 500, "out": 100, "tokens": 600],
                                            ["name": "Flash (Gemini)", "tool": "gemini", "in": 300, "out": 100, "tokens": 400]]
        let plain = story(["hours": hours([10: 5, 14: 5]), "weekday": [2, 2, 2, 2, 2, 0, 0], "streak_max": 3],
                          models: quietModels)
        precondition(plain.personality.kind == .steady && plain.personalityName(.steady) == "稳健派")
        let weekend = story(["hours": hours([10: 5, 14: 5]), "weekday": [1, 1, 1, 1, 1, 3, 2], "streak_max": 3],
                            models: quietModels)
        precondition(weekend.personality.kind == .weekendWarrior && weekend.personality.stat == 50)
        // Early share 12% is exactly on its threshold, like a 30-day streak: the earlier rule wins the tie.
        let tieBreak = story(["hours": hours([6: 120, 12: 880]), "weekday": [2, 2, 2, 2, 2, 0, 0], "streak_max": 30],
                             models: quietModels)
        precondition(tieBreak.personality.kind == .earlyBird)
        let partialHours = story(["hours": hours([23: 5]), "streak_max": 1], models: quietModels)
        precondition(partialHours.personality.kind == .steady)
        precondition(partialHours.highlight(.peakHour, options: open) == nil)
        precondition(partialHours.page(for: .rhythm, options: open).caveats == ["有时段记录的 token 占 1%"])
        let loyal = story(["hours": hours([12: 9]), "weekday": [2, 2, 2, 2, 2, 0, 0], "streak_max": 3],
                          models: [["name": "Opus", "tool": "claude", "in": 900, "out": 100, "tokens": 1000]])
        precondition(loyal.personality.kind == .toolLoyalist && loyal.personalityStat() == "100% 的 token 都交给了 Claude Code")
        // The remark and the supporting sentence say when tokens were used, never how anyone lives.
        for slept in ["睡", "休息", "作息"] { precondition(!everything(base, open).contains(slept)) }

        // MARK: Project focus
        // Two listed projects hold 700 of the 1,000 project tokens; the long tail stays in the denominator.
        precondition(base.projectFocus?.share == 70 && base.projectFocus?.projects == 12)
        let focus = base.page(for: .projects, options: hidden)
        precondition(focus.hero == "70%" && focus.caption == "前两个项目占全部项目 token")
        precondition(focus.rows.map(\.name) == ["匿名项目 A", "匿名项目 B", "另外 10 个"] && focus.note == "项目名已隐藏，你自己心里有数。")
        let single = story(["projects": [["name": "only", "tokens": 80, "cost": 0]], "project_count": 1, "project_tokens": 80])
        precondition(single.projectFocus?.share == 100 && single.highlight(.projectFocus, options: hidden)?.sentence == "我的项目 token 全在一个项目里。")
        let unattributed = story(["projects": [[String: Any]](), "project_count": 0, "project_tokens": 0])
        precondition(unattributed.projectFocus == nil && !unattributed.slides.contains(.projects))
        precondition(unattributed.highlight(.projectFocus, options: open) == nil)
        let truncated = story(["project_tokens": NSNull()])
        precondition(truncated.projectFocus == nil && truncated.lead != .projectFocus)
        precondition(!truncated.page(for: .projects, options: open).allText.joined().contains("%"))

        // MARK: Money is US dollars only
        precondition(WrappedStoryData.usd(1234.56) == "US$1,234.56" && WrappedStoryData.usd(0.001) == "<US$0.01")
        precondition(WrappedStoryData.usd(25.5) == "US$25.50" && WrappedStoryData.usd(0) == "US$0.00")
        precondition(base.usd?.total == 400 && base.usd?.partial == false && base.comparesCosts(open) && !base.comparesCosts(hidden))
        precondition(base.page(for: .cover, options: hidden).estimate == nil)
        let coverEstimate = base.page(for: .cover, options: open).estimate
        precondition(coverEstimate?.amount == "US$400.00" && coverEstimate?.comparison == "≈ 100 杯咖啡 · US$4/杯")
        precondition(base.personalEstimate == coverEstimate)
        precondition(AnnualEstimate(usd: .nan) == nil && AnnualEstimate(usd: .infinity) == nil && AnnualEstimate(usd: -5) == nil)
        precondition(AnnualEstimate(usd: 0.001)?.amount == "<US$0.01")
        precondition(AnnualEstimate(usd: 1.005)?.amount == "US$1.01")
        precondition(AnnualEstimate(usd: 3.99)?.comparison == "不到 1 杯咖啡 · US$4/杯")
        precondition(AnnualEstimate(usd: 3.995)?.comparison == "≈ 1 杯咖啡 · US$4/杯")
        precondition(AnnualEstimate(usd: 5.995) == AnnualEstimate(usd: 6))
        precondition(AnnualEstimate(usd: 5.994)?.comparison == "≈ 1 杯咖啡 · US$4/杯")
        precondition(AnnualEstimate(usd: 6)?.comparison == "≈ 2 杯咖啡 · US$4/杯")
        let dollars = everything(base, open)
        precondition(dollars.contains("US$400.00") && dollars.contains("≈ 100 杯咖啡") && dollars.contains("账单最高"))
        // Some usage charged in another currency: the dollar figure is a labelled subtotal, and
        // nothing is ranked or compared. The other currency is never shown, added or converted.
        let mixed = story(["cost_cny": 47.2], models: models + [["name": "DeepSeek", "tool": "opencode", "cost_cny": 47.2,
                                                                 "in": 1, "out": 1, "tokens": 2]])
        precondition(mixed.personalEstimate?.amount == "US$400.00")
        precondition(mixed.personalEstimate?.comparison == "≈ 100 杯咖啡 · US$4/杯")
        let reported = story(["total_cost": 98558.10, "cost_cny": 29.5465462])
        precondition(reported.personalEstimate?.lines == ["API 美元估价", "US$98,558.10", "≈ 24,640 杯咖啡 · US$4/杯"])
        precondition(mixed.page(for: .cover, options: open).estimate?.amount == "US$400.00")
        precondition(mixed.page(for: .cover, options: open).estimate?.comparison == nil)
        let partial = everything(mixed, open)
        precondition(mixed.usd?.partial == true && !mixed.comparesCosts(open))
        precondition(partial.contains("API 估算小计（部分）") && partial.contains("部分费用没有美元记录，未计入"))
        precondition(!partial.contains("咖啡") && !partial.contains("账单最高") && !partial.contains("品味不便宜"))
        let rowOnly = story(models: [["tool":"opencode", "tokens":1000, "cost":400, "cost_cny":100]])
        precondition(rowOnly.usd?.partial == true && rowOnly.costliestModel == nil)
        precondition(story(["total_cost": 950]).costliestModel == nil)
        // No dollar figure at all: say so. A zero would be false.
        let yuanOnly = story(["total_cost": 0, "cost_cny": 47.2],
                             models: [["name": "DeepSeek", "tool": "opencode", "cost_cny": 47.2, "in": 600, "out": 400, "tokens": 1000]])
        precondition(yuanOnly.personalEstimate == nil)
        precondition(yuanOnly.page(for: .cover, options: open).estimate == nil)
        let unavailable = everything(yuanOnly, open)
        precondition(yuanOnly.usd == nil && yuanOnly.costUnavailable && yuanOnly.costliestModel == nil)
        precondition(unavailable.contains("暂无美元数据") && !unavailable.contains("US$") && yuanOnly.highlight(.cost, options: open) == nil)
        for text in [dollars, partial, unavailable] {
            for other in ["¥", "CN", "CNY", "HK$", "€", "47.2"] { precondition(!text.contains(other), other) }
        }
        // Free usage with no charge in any currency has nothing to say about cost.
        precondition(!everything(story(["total_cost": 0]), open).contains("US$"))

        // MARK: Privacy: the four combinations
        let badges: [[String: Any]] = ["百亿先生", "破千刀", "铁人", "爆肝日", "多线作战", "专一", "广撒网", "永动机",
                                       "Loop滴神", "夜猫子", "早起鸟", "周末战士", "元老"]
            .map { ["icon": "a", "title": $0, "desc": $0 == "破千刀" ? "≈$1,234" : "说明", "tint": "x"] }
        let secret = story(["achievements": badges, "total_cost": 1234.5,
                            "projects": [["name": "secret-client", "tokens": 600, "cost": 1],
                                         ["name": "side-hustle", "tokens": 300, "cost": 1]],
                            "peak_days": [["date": "2026-07-21", "tokens": 300, "projects": ["secret-client"]]],
                            "day_projects": ["2026-07-21": ["secret-client"]]],
                           top: ["daily": days(Array(repeating: 10, count: 7) + [173] + Array(repeating: 10, count: 7)),
                                 "tool_months": ["claude": months([3: 600]), "codex": months([3: 200])]])
        let costly = WrappedSummarySelection(headline: .cost, stats: [.cost, .tokens, .topModel], badge: "破千刀")
        for hideProjects in [true, false] {
            for hideCosts in [true, false] {
                let options = WrappedStoryOptions(hideProjects: hideProjects, hideCosts: hideCosts)
                // The person's own picks are included, so a cost headline or badge cannot slip through.
                let text = everything(secret, options, selection: costly)
                precondition(text.contains("secret-client") == !hideProjects && text.contains("side-hustle") == !hideProjects)
                for money in ["US$", "$", "咖啡", "破千刀", "账单", "API 估算", "不便宜"] {
                    precondition(!hideCosts || !text.contains(money), "\(money) leaked with costs hidden")
                }
                precondition(text.contains("US$1,234.50") == !hideCosts)
                // The badge count gives nothing away: the money category is not counted at all.
                let card = secret.page(for: .achievements, options: options)
                precondition(card.hero == (hideCosts ? "12" : "13") && card.heroSuffix == (hideCosts ? "/ 12" : "/ 13"))
                precondition(card.rows.count == (hideCosts ? 12 : 13) && card.note == "全部成就解锁，集齐了！")
                precondition(card.rows.contains { $0.value == "≈US$1,234.50" } == !hideCosts)
                // A hidden pick is replaced by a safe one, and the rest of the selection is kept.
                let chosen = secret.resolved(costly, options: options)
                precondition((chosen.headline == .cost) == !hideCosts && (chosen.badge == "破千刀") == !hideCosts)
                precondition(Set(chosen.stats).count == chosen.stats.count && !chosen.stats.contains(chosen.headline))
                // Three were asked for, so three are shown; a hidden one never stays among them.
                precondition(chosen.stats.count == 3 && !(hideCosts && chosen.stats.contains(.cost)))
                // The same data and settings always print the same receipts.
                precondition(secret.slides(options).allSatisfy {
                    secret.page(for: $0, options: options, selection: costly) == secret.page(for: $0, options: options, selection: costly)
                })
            }
        }
        // With only a money badge earned, hiding costs leaves no badge slip and no badge at all.
        let onlyMoney = story(["achievements": [["icon": "a", "title": "破千刀", "desc": "≈$1,234", "tint": "green"]]])
        precondition(onlyMoney.slides(open).contains(.achievements) && !onlyMoney.slides(hidden).contains(.achievements))
        precondition(onlyMoney.automaticSelection(options: hidden).badge.isEmpty)
        precondition(onlyMoney.page(for: .summary, options: hidden).stamp == "以 token 付讫")

        // MARK: The final receipt and the caption
        let automatic = busy.automaticSelection(options: hidden)
        precondition(automatic.headline == .dayRatio && automatic.stats == [.tokens, .activeDays, .personality]
                     && automatic.badge == "铁人")
        let summary = busy.page(for: .summary, options: hidden)
        precondition(summary.label == "我的 2026 年度回顾" && summary.hero == "17.3×" && summary.caption == cover.caption)
        var edits = automatic
        edits.setStat(.topTool, at: 0)
        precondition(edits.stats == [.topTool, .activeDays, .personality])
        edits.setStat(.personality, at: 1)
        precondition(edits.stats == [.topTool, .personality, .activeDays])
        edits.setHeadline(.topTool)
        precondition(edits.headline == .topTool && edits.stats == [.dayRatio, .personality, .activeDays])
        edits.setStat(nil, at: 1)
        precondition(edits.stats == [.dayRatio, .activeDays])
        precondition(summary.rows.map(\.name) == ["token 总量", "活跃天数", "编程人格"] && summary.stamp == "铁人")
        // The person's picks win, repeats are dropped, and "no badge" is respected.
        let picked = WrappedSummarySelection(headline: .topTool, stats: [.streak, .streak, .topTool, .peakHour], badge: "")
        let mine = busy.page(for: .summary, options: hidden, selection: picked)
        precondition(mine.hero == "Claude Code" && mine.heroKeepCase && mine.rows.map(\.name) == ["最长连续", "高峰时段", "token 总量"])
        precondition(mine.stamp == "以 token 付讫")
        // Fewer stats are shown when fewer are asked for or qualify.
        precondition(busy.resolved(WrappedSummarySelection(headline: .tokens, stats: [.streak], badge: ""), options: hidden).stats == [.streak])
        let caption = busy.caption(selection: nil, options: hidden)
        precondition(caption == """
        我的 2026 年 AI 编程小票，由 Tokei 打印。
        2026-03-08 那天，我的 token 用量是平日的 17.3×。
        token 总量：1K · 活跃天数：292 · 编程人格：夜猫子
        #TokeiWrapped
        """, caption)
        // A caption made with costs showing starts over safely once costs are hidden.
        let priced = WrappedSummarySelection(headline: .cost, stats: [.tokens], badge: "")
        precondition(busy.caption(selection: priced, options: open).contains("按 API 价格估算约 US$400.00。"))
        precondition(!busy.caption(selection: priced, options: hidden).contains("US$"))

        // MARK: Sparse and empty years
        let quiet = story(["total_tokens": 100, "total_cost": 8, "active_days": 36, "streak_max": 3, "streak_cur": 0,
                           "peak_days": [[String: Any]](), "hours": hours([6: 5]), "weekday": [Int](),
                           "projects": [[String: Any]](), "achievements": [[String: Any]](),
                           "project_count": 0, "project_tokens": 0],
                          models: [["tool": "gemini", "in": 98, "out": 2, "tokens": 100]], year: 2024)
        precondition(quiet.slides == [.cover, .tokens, .tools, .models, .rhythm, .summary])
        precondition(quiet.page(for: .cover, options: hidden).note == "出勤率 10%，贵精不贵多。")
        precondition(quiet.page(for: .tokens, options: hidden).note == "每写 1 个 token，要先读 49 个。")
        precondition(quiet.page(for: .tools, options: hidden).note == "从一而终，别无二心。")
        precondition(quiet.page(for: .models, options: hidden).note == "全年只用一个模型，够专一。")
        precondition(quiet.busiestWeekday == nil && quiet.weekendShare == nil && quiet.automaticSelection(options: hidden).badge.isEmpty)
        let empty = story(["total_tokens": 0, "total_cost": 0, "active_days": 0, "streak_max": 0,
                           "peak_days": [[String: Any]](), "hours": [Int](), "weekday": [Int](),
                           "projects": [[String: Any]](), "achievements": [[String: Any]]()], models: [])
        precondition(empty.slides.isEmpty && empty.slides(open).isEmpty && empty.tools.isEmpty && empty.split == nil)
        precondition(empty.highlights(options: open).isEmpty)

        // MARK: Partial coverage and disclosures that stay
        // Reasoning is a subset of output on these tools even in rows without a token total.
        let reasoning = story(models: [["name": "GPT (Codex)", "tool": "codex", "in": 10, "out": 5, "reason": 5],
                                       ["name": "Opus", "tool": "claude", "in": 10, "out": 5, "reason": 5]])
        precondition(reasoning.outputTokens == 15 && reasoning.splitTokens == 35)
        // A model table may cover only the live fraction of the retained tool totals.
        let retained = story(top: ["tool_tokens": ["claude": 600, "hermes": 400]])
        precondition(retained.tools.map(\.name) == ["Claude Code", "Hermes"] && retained.toolTokens == 1000)
        let cursor = story(models: [
            ["name": "Grok 4.7 (Cursor)", "tool": "cursor", "in": 20, "out": 10, "cr": 670, "tokens": 700],
            ["name": "Grok 4.7 (Grok Build)", "tool": "grok", "in": 300, "tokens": 300]
        ], top: ["tool_tokens": ["cursor": 700, "grok": 300],
                 "tool_months": ["cursor": [700] + Array(repeating: 0, count: 11)]])
        precondition(cursor.includesCursor && !retained.includesCursor)
        precondition(cursor.tools.map(\.name) == ["Grok Build 账号", "Grok Build CLI"] && cursor.toolTokens == 1000)
        precondition(cursor.toolMonths["Grok Build 账号"]?.first == 700)
        precondition(cursor.models.map(\.name) == ["Grok 4.7"] && cursor.modelTokens == 1000)
        precondition(cursor.page(for: .tools, options: hidden).caveats.contains("Grok Build 按账号统计，跨设备只计一次"))
        let covered = story(["total_tokens": 2000])
        precondition(covered.page(for: .models, options: open).caveats.contains("明细覆盖 50% 的 token"))
        precondition(covered.page(for: .models, options: open).note == nil && covered.highlight(.topModel, options: open) == nil)
        let tiny = story(models: [["tool": "pi", "in": 1, "cr": 8, "out": 1, "cost": 1]])
        precondition(tiny.lead == .tokens && tiny.costliestModel == nil)
        for id in [WrappedHighlight.output, .cacheReuse, .topTool, .topModel] {
            precondition(tiny.highlight(id, options: open) == nil)
        }
        precondition(tiny.page(for: .tokens, options: open).caveats.contains("明细覆盖 1% 的 token"))
        // Copilot reports output only; the receipt keeps saying so.
        let copilot = story(models: [["name": "GPT (GitHub Copilot)", "tool": "copilot", "out": 900, "reason": 100]])
        precondition(copilot.includesCopilot && copilot.outputTokens == 1000 && copilot.page(for: .tokens, options: open).rows.count == 1)
        // Very long names are kept whole in the text; the view cuts them to fit.
        let long = String(repeating: "client-project-", count: 12)
        let named = story(["projects": [["name": long, "tokens": 600, "cost": 1]], "project_count": 1, "project_tokens": 600])
        precondition(named.page(for: .projects, options: open).rows.first?.name == long)
        precondition(!everything(named, hidden).contains("client-project"))
        print("Wrapped story rules passed")
    }
}
