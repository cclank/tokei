import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

private func window(
    id: String,
    title: String,
    remaining: Double?,
    reset: Int?,
    scope: String? = nil
) -> ProviderQuotaWindow {
    ProviderQuotaWindow(
        id: id,
        title: title,
        used_pct: remaining.map { 100 - $0 },
        remaining_pct: remaining,
        reset: reset,
        window_minutes: id.hasSuffix("-weekly") ? 10080 : 300,
        detail: nil,
        usage_known: remaining != nil,
        scope: scope
    )
}

@main
struct AntigravityAccountMonitorCheck {
    static func main() throws {
        L10n.forcedLanguage = .zh
        let baseEpoch = 1_800_000_000
        let now = Date(timeIntervalSince1970: TimeInterval(baseEpoch))

        // 1. Decode ProviderQuotaStat with other_accounts & remaining_pct
        let json = Data("""
        {
          "available": true,
          "plan": "Google AI Pro",
          "account": "li_demo_3@gmail.com",
          "windows": [
            {"id": "antigravity-gemini-weekly", "title": "Gemini 周", "used_pct": 2, "reset": 1800500000},
            {"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 5, "reset": 1800010000}
          ],
          "other_accounts": [
            {
              "account": "ka_demo_3@gmail.com",
              "plan": "Google AI Pro",
              "updated": 1799999000,
              "windows": [
                {"id": "antigravity-gemini-weekly", "title": "Gemini 周", "used_pct": 53, "remaining_pct": 47, "reset": 1800400000},
                {"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 100, "remaining_pct": 0, "reset": 1800004860}
              ]
            }
          ]
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(ProviderQuotaStat.self, from: json)
        try expect(decoded.other_accounts.count == 1, "decoded one other_accounts entry")
        try expect(decoded.other_accounts[0].account == "ka_demo_3@gmail.com", "decoded account email")
        try expect(decoded.other_accounts[0].window(id: "antigravity-gemini-weekly")?.resolvedRemainingPct == 47,
                   "decoded remaining_pct")
        try expect(AntigravityAccountMonitor.shortPlanName("Google AI Pro") == "Pro", "shortPlanName Pro")
        try expect(AntigravityAccountMonitor.shortPlanName("Google AI Ultra") == "Ultra", "shortPlanName Ultra")
        try expect(AntigravityAccountMonitor.shortPlanName("Free Tier") == "Free", "shortPlanName Free")
        try expect(AntigravityAccountMonitor.shortPlanName(nil) == nil, "shortPlanName nil")

        let legacyJSON = Data("""
        {"available": true, "account": "solo@gmail.com", "windows": []}
        """.utf8)
        let legacyDecoded = try JSONDecoder().decode(ProviderQuotaStat.self, from: legacyJSON)
        try expect(legacyDecoded.other_accounts.isEmpty, "missing other_accounts decodes as empty")

        // 2. Evaluate statuses & priority sorting across 4 accounts
        let recoveredSnap = AntigravityAccountSnapshot(
            account: "wo_demo_1@gmail.com",
            plan: "Google AI Pro",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 82, reset: baseEpoch + 400_000),
                window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 0, reset: baseEpoch - 120),
                window(id: "antigravity-3p-weekly", title: "Claude/GPT 周", remaining: 90, reset: baseEpoch + 400_000),
                window(id: "antigravity-3p-5h", title: "Claude/GPT 5h", remaining: 100, reset: nil),
            ],
            updated: baseEpoch - 5_000
        )
        let availableSnap = AntigravityAccountSnapshot(
            account: "av_demo_2@gmail.com",
            plan: "Google AI Pro",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 75, reset: baseEpoch + 300_000),
                window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 60, reset: baseEpoch + 3_600),
            ],
            updated: baseEpoch - 2_000
        )
        let coolingSlowSnap = AntigravityAccountSnapshot(
            account: "sl_demo_4@gmail.com",
            plan: "Google AI Pro",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 60, reset: baseEpoch + 300_000),
                window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 0, reset: baseEpoch + 7_200),
            ],
            updated: baseEpoch - 1_500
        )
        let coolingFastClaudeSnap = AntigravityAccountSnapshot(
            account: "ka_demo_3@gmail.com",
            plan: "Google AI Pro",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 47, reset: baseEpoch + 300_000),
                window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 80, reset: baseEpoch + 5_000),
                window(id: "antigravity-3p-weekly", title: "Claude/GPT 周", remaining: 50, reset: baseEpoch + 300_000),
                window(id: "antigravity-3p-5h", title: "Claude/GPT 5h", remaining: 0, reset: baseEpoch + 4_860),
            ],
            updated: baseEpoch - 1_000
        )
        let weeklyExhaustedSnap = AntigravityAccountSnapshot(
            account: "de_demo_9@gmail.com",
            plan: "Google AI Pro",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 0, reset: baseEpoch + 250_000),
                window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 0, reset: baseEpoch - 600),
            ],
            updated: baseEpoch - 8_000
        )

        let sorted = AntigravityAccountMonitor.sorted(
            [weeklyExhaustedSnap, coolingSlowSnap, availableSnap, coolingFastClaudeSnap, recoveredSnap],
            now: now
        )
        try expect(
            sorted.map(\.snapshot.account) == [
                "wo_demo_1@gmail.com",
                "av_demo_2@gmail.com",
                "ka_demo_3@gmail.com",
                "sl_demo_4@gmail.com",
                "de_demo_9@gmail.com",
            ],
            "sorted order must be recovered -> available -> fastest cooling -> slowest cooling -> weekly exhausted, got \(sorted.map(\.snapshot.account))"
        )
        try expect(sorted[0].badgeText == "预计已恢复", "recovered badge: \(sorted[0].badgeText)")
        try expect(sorted[1].badgeText == "上次可用", "available badge: \(sorted[1].badgeText)")
        try expect(sorted[2].badgeText == "1h 21m", "cooling countdown: \(sorted[2].badgeText)")
        try expect(sorted[2].detailRows.contains(where: { $0.id == "antigravity-3p-5h" }),
                   "depleted Claude/GPT 5h must appear in expanded details")
        try expect(sorted[4].badgeText.hasPrefix("周耗尽 · "), "weekly exhausted badge: \(sorted[4].badgeText)")
        try expect(sorted[4].detailRows.first(where: { $0.id == "antigravity-gemini-5h" })?.value == "受周额度限制",
                   "weekly exhausted 5h row explains weekly block")

        // When weekly reset passes, weekly-exhausted transitions to recovered
        let afterWeeklyReset = Date(timeIntervalSince1970: TimeInterval(baseEpoch + 250_010))
        let weeklyRecovered = AntigravityAccountMonitor.evaluate(weeklyExhaustedSnap, now: afterWeeklyReset)
        if case .recovered(let resetWindows) = weeklyRecovered.status {
            try expect(resetWindows.contains(where: { $0.id == "antigravity-gemini-weekly" }),
                       "weekly reset should mark gemini-weekly as recovered")
        } else {
            throw TestFailure.assertion("expected weeklyExhaustedSnap to recover after weekly reset")
        }

        // 3. Recovery notifications & persistent deduplication
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-ag-notif-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let stateURL = tmpDir.appendingPathComponent("recovery_state.json")
        let suiteName = "com.tokei.ag-notif-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var noReading = recoveredSnap
        noReading.windows = []
        try expect(AntigravityAccountMonitor.evaluate(noReading, now: now).status == .unknown,
                   "absent readings cannot be labeled available")
        var delivered: [AntigravityRecoveryNotice] = []
        let dualRecoveredSnap = AntigravityAccountSnapshot(
            account: "ka_demo_3@gmail.com",
            plan: "Google AI Pro",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 47, reset: baseEpoch + 300_000),
                window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 0, reset: baseEpoch - 30),
                window(id: "antigravity-3p-5h", title: "Claude/GPT 5h", remaining: 0, reset: baseEpoch - 30),
            ],
            updated: baseEpoch - 3600
        )

        // Disabled setting suppresses delivery & leaves dedupe unrecorded
        defaults.set(false, forKey: AntigravityRecoveryNotifier.enabledKey)
        let disabledNotifier = AntigravityRecoveryNotifier(
            stateURL: stateURL,
            defaults: defaults,
            deliver: { delivered.append($0) }
        )
        let suppressed = disabledNotifier.process(
            otherAccounts: [dualRecoveredSnap, availableSnap, weeklyExhaustedSnap],
            now: now
        )
        try expect(suppressed.isEmpty && delivered.isEmpty, "disabled toggle must suppress notifications")

        // Both history and notifications require separate opt-in.
        defaults.removeObject(forKey: AntigravityRecoveryNotifier.enabledKey)
        let notifier = AntigravityRecoveryNotifier(
            stateURL: stateURL,
            defaults: defaults,
            deliver: { delivered.append($0) }
        )
        try expect(!notifier.enabled, "recovery notifications default to off")
        defaults.set(true, forKey: AntigravityRecoveryNotifier.enabledKey)
        try expect(!notifier.enabled, "no notices without history")
        defaults.set(true, forKey: AntigravityRecoveryNotifier.historyKey)
        try expect(notifier.enabled, "explicit opt-in enables notifications")
        let outdated = notifier.process(otherAccounts: [dualRecoveredSnap], now: now.addingTimeInterval(3600))
        try expect(outdated.isEmpty, "no stale reminders after waking")
        let firstBatch = notifier.process(
            otherAccounts: [dualRecoveredSnap, availableSnap, weeklyExhaustedSnap],
            now: now
        )
        try expect(firstBatch.count == 1 && delivered.count == 1,
                   "only dualRecoveredSnap should trigger (available & weeklyExhausted must not)")
        let notice = firstBatch[0]
        let state = try String(contentsOf: stateURL, encoding: .utf8)
        try expect(!state.contains("@gmail.com"), "dedupe state must not contain email")
        try expect(notice.title == "Tokei · Antigravity 预计重置", "notice title: \(notice.title)")
        try expect(notice.body.contains("ka•••_3@gmail.com") && !notice.body.contains("ka_demo_3@gmail.com"),
                   "notice body must use masked email: \(notice.body)")
        try expect(notice.body.contains("Gemini 5h") && notice.body.contains("Claude/GPT 5h"),
                   "notice body must combine reset windows: \(notice.body)")

        // Same instance & newly constructed instance after restart must deduplicate
        let duplicate = notifier.process(otherAccounts: [dualRecoveredSnap], now: now.addingTimeInterval(30))
        try expect(duplicate.isEmpty, "same window must not notify twice in memory")

        var reloadedDelivered: [AntigravityRecoveryNotice] = []
        let reloadedNotifier = AntigravityRecoveryNotifier(
            stateURL: stateURL,
            defaults: defaults,
            deliver: { reloadedDelivered.append($0) }
        )
        let afterRestart = reloadedNotifier.process(otherAccounts: [dualRecoveredSnap], now: now.addingTimeInterval(60))
        try expect(afterRestart.isEmpty && reloadedDelivered.isEmpty,
                   "reloaded notifier must preserve dedupe state across restarts")

        // New reset window for same account notifies again
        var nextCycleSnap = dualRecoveredSnap
        nextCycleSnap.windows = [
            window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 42, reset: baseEpoch + 300_000),
            window(id: "antigravity-gemini-5h", title: "Gemini 5h", remaining: 0, reset: baseEpoch + 18_000),
        ]
        let nextCycleTime = Date(timeIntervalSince1970: TimeInterval(baseEpoch + 18_010))
        let secondBatch = reloadedNotifier.process(otherAccounts: [nextCycleSnap], now: nextCycleTime)
        try expect(secondBatch.count == 1 && reloadedDelivered.count == 1,
                   "new reset cycle for same account must notify once")

        // English localization formats cleanly
        L10n.forcedLanguage = .en
        let enSnap = AntigravityAccountSnapshot(
            account: "en_demo_user@gmail.com",
            windows: [
                window(id: "antigravity-gemini-weekly", title: "Gemini 周", remaining: 0, reset: baseEpoch - 10),
            ],
            updated: baseEpoch - 100
        )
        let enNotices = reloadedNotifier.process(otherAccounts: [enSnap], now: now)
        try expect(enNotices.count == 1, "English notice emitted")
        try expect(enNotices[0].body.contains("Gemini weekly"),
                   "English notice localizes window title: \(enNotices[0].body)")

        print("antigravity account monitor checks passed")
    }
}
