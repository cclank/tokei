import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct QuotaHistoryStoreCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-history-\(UUID().uuidString)")
        let fileURL = directory.appendingPathComponent("quota_history.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let store = QuotaHistoryStore(fileURL: fileURL)
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 82,
                claudeWeekRemaining: 61,
                claudeFableWeekRemaining: 17,
                codexWeekRemaining: 49,
                claudeModelTotals: ["claude-opus": 100],
                codexModelTotals: ["gpt-5": 200]
            ),
            at: base
        )
        let originalSnapshot = store.snapshot
        _ = originalSnapshot.fullSummary(tool: .codex, window: nil)
        _ = originalSnapshot.projection(since: base, tool: .codex, window: nil)
        try expect(store.points.count == 1, "first capture should create one point")
        try expect(store.points[0].claudeActivity.isEmpty, "first capture should establish a baseline")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 80.5,
                claudeWeekRemaining: 60.5,
                claudeFableWeekRemaining: 16.5,
                codexWeekRemaining: 48.5,
                codexReadingAt: 1800000025,
                codexWeekResetAt: 1800600000,
                claudeModelTotals: ["claude-opus": 130],
                codexModelTotals: ["gpt-5": 225]
            ),
            at: base.addingTimeInterval(30)
        )
        try expect(store.points[0].codexReadingAt == 1800000025 && store.points[0].codexWeekResetAt == 1800600000,
                   "the timestamp and deadline follow the same-minute weekly reading")
        try expect(originalSnapshot !== store.snapshot, "a same-minute edit must replace cached chart inputs")
        try expect(store.snapshot.projection(since: base, tool: .codex, window: nil).latestValues["周"] == 48.5,
                   "the updated projection must show the corrected reading")
        try expect(store.points.count == 1, "captures in one minute should merge")
        try expect(store.points[0].claudeFiveHourRemaining == 80.5, "same-minute quota should use latest value")
        try expect(store.points[0].claudeFableWeekRemaining == 16.5, "Fable quota should use latest value")
        try expect(store.points[0].claudeActivity == [
            QuotaModelActivity(model: "claude-opus", tokenDelta: 30),
        ], "same-minute model delta should be recorded")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 79,
                claudeWeekRemaining: 60,
                claudeFableWeekRemaining: 16,
                codexWeekRemaining: 48,
                claudeModelTotals: ["claude-opus": 150, "claude-sonnet": 10],
                codexModelTotals: ["gpt-5": 240]
            ),
            at: base.addingTimeInterval(65)
        )
        try expect(store.points.count == 2, "next minute should append a point")
        try expect(store.points[1].claudeActivity.map(\.model) == [
            "claude-opus", "claude-sonnet",
        ], "new and growing models should both be attributed")

        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 78,
                claudeWeekRemaining: 59,
                codexWeekRemaining: 47
            ),
            at: base.addingTimeInterval(125)
        )
        store.record(
            QuotaCapture(
                claudeFiveHourRemaining: 77,
                claudeWeekRemaining: 58,
                codexWeekRemaining: 46,
                claudeModelTotals: ["claude-opus": 170, "claude-sonnet": 10],
                codexModelTotals: ["gpt-5": 260]
            ),
            at: base.addingTimeInterval(185)
        )
        try expect(store.points.last?.claudeActivity == [
            QuotaModelActivity(model: "claude-opus", tokenDelta: 20),
        ], "a transient empty scan should not reset the activity baseline")

        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: fileURL)
        try expect(reloaded.points == store.points, "history should survive a reload")

        reloaded.record(
            QuotaCapture(
                claudeFiveHourRemaining: 100,
                claudeWeekRemaining: 100,
                claudeFableWeekRemaining: 100,
                codexWeekRemaining: 100
            ),
            at: base.addingTimeInterval(8 * 24 * 60 * 60)
        )
        try expect(reloaded.points.count == 1, "points outside retention should be pruned")
        reloaded.flushPendingWrites()

        let rollback = QuotaHistoryStore(fileURL: directory.appendingPathComponent("clock-history.json"))
        for (offset, value) in [(0, 90.0), (120, 70.0), (60, 80.0), (0, 85.0)] {
            rollback.record(QuotaCapture(codexWeekRemaining: value), at: base.addingTimeInterval(Double(offset)))
        }
        try expect(rollback.points.map(\.codexWeekRemaining) == [85, 80, 70],
                   "backward clock changes should update or insert the matching minute")
        try expect(rollback.points(since: base.addingTimeInterval(61)).count == 1,
                   "a range starting between samples should include just the later sample")
        rollback.flushPendingWrites()

        try checkProjection()
        try checkRecovery()
        try checkDailyConsumption()
        try checkAntigravity(base: base, directory: directory)
        print("quota history store checks passed")
    }

    private static func checkAntigravity(base: Date, directory: URL) throws {
        let file = directory.appendingPathComponent("antigravity-history.json")
        let legacy = """
        {"version":1,"points":[{"timestamp":1800000000,"claudeWeekRemaining":74,"claudeActivity":[],"codexActivity":[],"antigravityRemaining":{"antigravity-gemini-5h":0}}],
         "lastClaudeModelTotals":{},"lastCodexModelTotals":{},"hasClaudeBaseline":false,"hasCodexBaseline":false}
        """
        try Data(legacy.utf8).write(to: file)
        let store = QuotaHistoryStore(fileURL: file)
        try expect(store.points.count == 1, "existing history with old quota windows must load")
        let gemini = AntigravityHistoryWindow.geminiWeek.rawValue
        let fiveHour = "antigravity-gemini-5h"
        let thirdParty = AntigravityHistoryWindow.thirdPartyWeek.rawValue
        let argon = AntigravityHistoryWindow.argonWeek.rawValue
        store.record(QuotaCapture(antigravityRemaining: [gemini: 99, thirdParty: 100, argon: 99]), at: base)
        store.record(QuotaCapture(antigravityRemaining: [gemini: 95, thirdParty: -1, "invalid": .nan]),
                     at: base.addingTimeInterval(30))
        try expect(store.points.count == 1, "Antigravity updates aggregate by minute")
        try expect(store.points[0].claudeWeekRemaining == 74, "adding Antigravity preserves Claude history")
        try expect(store.points[0].antigravityRemaining?[gemini] == 95, "latest same-minute reading wins")
        try expect(store.points[0].antigravityRemaining?[thirdParty] == 100, "invalid partial reading cannot replace a valid value")
        try expect(store.points[0].antigravityRemaining?[fiveHour] == 0, "previously stored history is retained")
        try expect(AntigravityHistoryWindow.allCases.allSatisfy { $0.rawValue.hasSuffix("-weekly") },
                   "Antigravity history only offers weekly quotas")

        store.record(QuotaCapture(antigravityRemaining: [gemini: 90, thirdParty: 99, argon: 80]),
                     at: base.addingTimeInterval(60))
        store.record(QuotaCapture(), at: base.addingTimeInterval(120))
        try expect(store.points.count == 2, "missing quotas do not create fabricated samples")
        try expect(store.points[1].antigravityRemaining?[fiveHour] == nil, "missing windows stay unknown")
        let projection = QuotaHistoryProjection(points: store.points, tool: .antigravity,
                                                 selectedWindow: AntigravityHistoryWindow.geminiWeek.title)
        try expect(projection.windowNames == [AntigravityHistoryWindow.geminiWeek.title], "one selected quota pool per curve")
        try expect(projection.dropEvents.map(\.drop) == [5], "drops are calculated within the same pool")
        try expect(projection.activityEvents.isEmpty, "do not attribute other tools' tokens to Antigravity")
        let argonProjection = QuotaHistoryProjection(points: store.points, tool: .antigravity,
                                                      selectedWindow: AntigravityHistoryWindow.argonWeek.title)
        try expect(argonProjection.dropEvents.map(\.drop) == [19], "Argon stays separate from shared Gemini quota")

        store.record(QuotaCapture(antigravityRemaining: [gemini: 100, argon: 99]),
                     at: base.addingTimeInterval(180))
        let recovery = QuotaHistoryProjection.latestRecovery(from: store.points, tool: .antigravity,
                                                             selectedWindow: AntigravityHistoryWindow.geminiWeek.title)
        try expect(recovery?.remaining == 100 && recovery?.previousRemaining == 90, "recovery belongs to selected pool")
        let daily = QuotaHistoryProjection.dailyConsumption(from: store.points, tool: .antigravity)
        try expect(daily.first { $0.window == AntigravityHistoryWindow.geminiWeek.title }?.consumed == 5,
                   "refills do not subtract consumed quota")
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: file)
        try expect(reloaded.points == store.points, "Antigravity and legacy history survive reload together")
        let encoded = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        try expect(encoded["version"] as? Int == 1, "compatible extension keeps history schema version")
    }

    private static func checkRecovery() throws {
        let base = 1_800_000_000
        func codex(_ offset: Int, _ remaining: Double?) -> QuotaHistoryPoint {
            QuotaHistoryPoint(timestamp: base + offset, codexWeekRemaining: remaining)
        }
        let reset = codex(120, 100)
        let points = [
            codex(0, 0), codex(60, nil), reset, codex(180, 99),
            codex(3600, 98), codex(26 * 3600, 77),
        ]
        let projection = QuotaHistoryProjection(points: points, tool: .codex)
        try expect(projection.recoveryEvents.count == 1, "0 -> 100 must be a recovery across a missing reading")
        let recovery = projection.recoveryEvents[0]
        try expect(recovery.previousRemaining == 0 && recovery.remaining == 100 && recovery.isFullRecovery,
                   "recovery must preserve zero and the full-quota reading")
        try expect(projection.changeEvents.count == 4 && projection.dropEvents.count == 3,
                   "recent changes must include the recovery and subsequent usage")
        try expect(projection.chartSeries.flatMap(\.markers).filter { $0.kind == .recovery }.flatMap(\.data)
            .contains { $0.id == recovery.id && $0.activity.isEmpty },
                   "a recovery needs a chart marker even without token activity")
        try expect(projection.chartSeries.flatMap(\.line).contains { $0.remaining == 100 },
                   "line compaction must retain the recovery to 100")

        let now = Date(timeIntervalSince1970: TimeInterval(base + 26 * 3600))
        let start = now.addingTimeInterval(-24 * 3600)
        let visible = QuotaHistoryProjection(
            points: points.filter { TimeInterval($0.timestamp) >= start.timeIntervalSince1970 }, tool: .codex)
        try expect(visible.recoveryEvents.isEmpty, "yesterday's reset can fall outside the 24h chart")
        try expect(QuotaHistoryProjection.latestRecovery(from: points, tool: .codex)?.id == recovery.id,
                   "the latest-recovery notice must use the full retained history")
        let weekStart = now.addingTimeInterval(-7 * 24 * 3600)
        let week = QuotaHistoryProjection(
            points: points.filter { TimeInterval($0.timestamp) >= weekStart.timeIntervalSince1970 }, tool: .codex)
        try expect(week.recoveryEvents.first?.id == recovery.id, "the one-week chart must reveal that recovery")

        let partial = QuotaHistoryProjection(
            points: [codex(0, 40), codex(60, 41), codex(120, 65)], tool: .codex)
        try expect(partial.recoveryEvents.count == 1 && !partial.recoveryEvents[0].isFullRecovery,
                   "small rises stay quiet; a large partial rise must not be labelled full")
        try expect(QuotaHistoryProjection.latestRecovery(from: partial.points, tool: .codex)?.remaining == 65,
                   "the notice and visible events must use the same recovery rules")
        let topUp = QuotaHistoryProjection(points: [codex(0, 99), codex(60, 100)], tool: .codex)
        try expect(topUp.recoveryEvents.first?.isFullRecovery == true,
                   "a rise to exactly 100 must remain visible even below the large-rise threshold")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-quota-reset-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("quota_history.json")
        let store = QuotaHistoryStore(fileURL: url)
        store.record(QuotaCapture(codexWeekRemaining: 0), at: Date(timeIntervalSince1970: TimeInterval(base)))
        store.record(QuotaCapture(codexWeekRemaining: 100), at: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        store.flushPendingWrites()
        let reloaded = QuotaHistoryStore(fileURL: url)
        try expect(reloaded.points.map(\.codexWeekRemaining) == [0, 100],
                   "a recorded reset must survive a store reload without treating zero as missing")
    }

    private static func checkProjection() throws {
        try expect(
            QuotaHistoryTool.claude.rawValue == "Claude Code",
            "Claude quota history should use the full product name"
        )
        let base = 1_800_000_000
        let points = [
            historyPoint(base, 80, 60, 20, activity: []),
            historyPoint(base + 60, 80, 60, 20, activity: []),
            historyPoint(base + 120, 80, 60, 20, activity: []),
            historyPoint(
                base + 180,
                79,
                59.5,
                19.5,
                activity: [
                    QuotaModelActivity(model: "Claude Opus", tokenDelta: 300),
                    QuotaModelActivity(model: "Claude Fable", tokenDelta: 100),
                ]
            ),
            historyPoint(
                base + 240,
                79,
                59.5,
                19.5,
                activity: [
                    QuotaModelActivity(model: "Claude Fable", tokenDelta: 200),
                    QuotaModelActivity(model: "Claude Opus", tokenDelta: 600),
                ]
            ),
            historyPoint(base + 300, 79, 59.5, 19.5, activity: []),
        ]
        let projection = QuotaHistoryProjection(points: points, tool: .claude)

        try expect(projection.latestValues["5 小时"] == 79, "projection should keep the latest value")
        let groups = projection.chartSeries.flatMap(\.markers)
        let markers = groups.flatMap(\.data)
        try expect(groups.filter { $0.kind == .latest }.flatMap(\.data).count == 3, "each series should have one latest marker")
        try expect(projection.chartSeries.flatMap(\.line).count == 12, "flat plateaus should compact to transition edges")
        try expect(markers.count == 6, "activity and latest markers should be preserved")
        try expect(projection.dropEvents.count == 3, "drops should be detected for every Claude window")
        try expect(projection.activityEvents.count == 2, "detailed model activity should remain visible")
        try expect(projection.hoverSamples.count == 6, "every sampled minute should remain hoverable")
        let nearest = projection.nearestHoverSample(
            to: Date(timeIntervalSince1970: TimeInterval(base + 250))
        )
        try expect(nearest?.timestamp.timeIntervalSince1970 == TimeInterval(base + 240),
                   "hover should find the nearest sampled minute")
        try expect(nearest?.rows.map(\.window) == ["5 小时", "周 · 全部", "周 · Fable"],
                   "hover should include every available quota window")
        try expect(nearest?.activity.map(\.model) == ["Claude Fable", "Claude Opus"],
                   "hover should retain activity for the selected minute")

        let fableMarker = markers.first {
            $0.window == "周 · Fable" && !$0.activity.isEmpty
        }
        try expect(
            fableMarker?.activity.map(\.model) == ["Claude Fable"],
            "Fable markers should only include Fable activity"
        )
    }

    /// 每天用了多少额度（issue #85）。
    private static func checkDailyConsumption() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = 1_800_000_000 - 1_800_000_000 % 86_400
        let hour = 3600
        func codex(_ offset: Int, _ remaining: Double) -> QuotaHistoryPoint {
            QuotaHistoryPoint(timestamp: day + offset, codexWeekRemaining: remaining)
        }
        let points = [
            // 第一天：从 00:30 采到 23:30，82 → 75，用掉 7 个点
            codex(hour / 2, 82), codex(10 * hour, 80), codex(23 * hour + hour / 2, 75),
            // 第二天：75 → 72，回满到 97，再用到 90；中间 90 → 91 的小回升不算回满也不抵扣
            codex(24 * hour + hour / 2, 75), codex(30 * hour, 72), codex(31 * hour, 97),
            codex(40 * hour, 90), codex(41 * hour, 91), codex(47 * hour + hour / 2, 88),
            // 第三天：只在下午有采样，前一晚到中午的下降都记在这天，标「约」
            codex(62 * hour, 85),
        ]
        let rows = QuotaHistoryProjection.dailyConsumption(
            from: points, tool: .codex, calendar: calendar)
        try expect(rows.count == 3, "one row per calendar day: \(rows.count)")
        try expect(rows[2].consumed == 7 && rows[2].refills == 0 && rows[2].isComplete,
                   "day one uses 7 points and is fully sampled")
        try expect(rows[1].consumed == 3 + 7 + 3, "day two: drops add up, rises never offset them")
        try expect(rows[1].refills == 1, "only the jump to 97 is a refill, not 90 -> 91")
        try expect(rows[1].isComplete, "day two is sampled at both ends")
        try expect(rows[0].consumed == 3 && !rows[0].isComplete,
                   "a drop across an overnight gap makes the receiving day approximate")

        // 夜里没用、读数过期不留快照：空档里额度没动，两天都说得准
        let quietNight = QuotaHistoryProjection.dailyConsumption(
            from: [codex(hour / 2, 60), codex(18 * hour, 55), codex(34 * hour, 55),
                   codex(40 * hour, 50)],
            tool: .codex, calendar: calendar)
        try expect(quietNight.count == 2 && quietNight.allSatisfy(\.isComplete),
                   "an overnight gap without any drop is not approximate")
        try expect(quietNight[0].consumed == 5 && quietNight[1].consumed == 5,
                   "each day keeps its own drops")

        // 最早那天之前没有记录，开头缺采样时说不准
        let partialStart = QuotaHistoryProjection.dailyConsumption(
            from: [codex(12 * hour, 60), codex(20 * hour, 55)], tool: .codex, calendar: calendar)
        try expect(partialStart.count == 1 && !partialStart[0].isComplete,
                   "the oldest day starting late is approximate")
    }

    private static func historyPoint(
        _ timestamp: Int,
        _ fiveHour: Double,
        _ week: Double,
        _ fable: Double,
        activity: [QuotaModelActivity]
    ) -> QuotaHistoryPoint {
        QuotaHistoryPoint(
            timestamp: timestamp,
            claudeFiveHourRemaining: fiveHour,
            claudeWeekRemaining: week,
            claudeFableWeekRemaining: fable,
            codexWeekRemaining: 50,
            claudeActivity: activity,
            codexActivity: []
        )
    }

    private static func expect(
        _ condition: @autoclosure () -> Bool,
        _ message: String
    ) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
