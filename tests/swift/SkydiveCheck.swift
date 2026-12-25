import Foundation

@main
struct SkydiveCheck {
    static func main() throws {
        let blob = Data(#"{"ranges":{"today":{"seconds":2149.551,"sessions":5,"tasks":11}}}"#.utf8)
        let stat = try JSONDecoder().decode(SkydiveStat.self, from: blob)
        precondition(stat.hasActivity && stat.get(.today).duration == "35m50s")
        precondition(stat.get(.lastWeek).sessions == 0 && !SkydiveStat().hasActivity)
        let seconds = stat.get(.today).seconds
        L10n.forcedLanguage = .zh
        let now = Date(timeIntervalSince1970: 100)
        let empty = CodexRange()
        let ranges = CodexRanges(today: empty, yesterday: empty, week: empty, last_week: empty,
                                 month: empty, year: empty)
        var enterprise = CodexStat(ranges: ranges, plan: "enterprise")
        precondition(!enterprise.hasQuotaData)
        enterprise.monthlyQuota = CodexMonthlyQuota(remaining: 87, reset: 900, below_one: false, stale: false)
        let stored = try JSONEncoder().encode(enterprise)
        let monthly = try JSONDecoder().decode(CodexStat.self, from: stored)
        precondition(monthly.monthlyQuota?.remaining == 87 && monthly.hasQuotaData)
        precondition(monthly.p5 == nil && monthly.pw == nil && stat.sharedWeek(monthly, now: now) == nil)
        var codex = CodexStat(ranges: ranges, pw: 18, rw: 101)
        // Only the speed survives between snapshots. Changing the account
        // must change both the label and the calculation immediately.
        func basis(_ speed: SkydiveSpeed) -> SkydiveBasis {
            SkydiveBasis(plan: codex.subscription, speed: speed)
        }
        for value: String? in [nil, "", "unknown", "business", "edu_pro", "pro_max", "other_prolite"] {
            codex.plan = value
            precondition(codex.subscription == nil)
            precondition(!basis(.fastest).allowsSpeedSelection)
            precondition(basis(.fastest).estimate(seconds: seconds) == "2.4–11.9%")
        }
        codex.plan = "promax"
        precondition(codex.subscription == .pro500)
        precondition(basis(.standard).allowsSpeedSelection && basis(.fastest).allowsSpeedSelection)
        precondition(basis(.standard).label == "Pro 500 · 默认 · 25h/周")
        precondition(basis(.fastest).label == "Pro 500 · Fastest · 2.7h/周")
        precondition(basis(.standard).estimate(seconds: seconds) == "2.4%")
        precondition(basis(.fastest).estimate(seconds: seconds) == "22.1%")
        precondition(basis(.fastest).estimate(seconds: 9720) == "100.0%")
        precondition(basis(.standard).estimate(seconds: 0) == nil)
        // A downgrade or account switch must preserve history and Codex's
        // remaining quota without projecting either onto a Plus allowance.
        codex.plan = "  PLUS\n"
        precondition(codex.subscription == .plus && codex.subscription?.label == "Plus")
        precondition(codex.excludesSkydive && codex.hasQuotaData && codex.pw == 18)
        precondition(stat.hasActivity && stat.get(.today).seconds == seconds)
        precondition(stat.sharedWeek(codex, now: now) == nil)
        for speed in SkydiveSpeed.allCases {
            precondition(!basis(speed).allowsSpeedSelection)
            precondition(basis(speed).label == "Plus")
            precondition(basis(speed).estimate(seconds: seconds) == nil)
        }
        codex.plan = "  PROLITE\n"
        precondition(!codex.excludesSkydive)
        precondition(stat.sharedWeek(codex, now: now)?.remaining == 82)
        precondition(codex.subscription == .pro100)
        precondition(!basis(.standard).allowsSpeedSelection)
        precondition(basis(.fastest).label == "Pro 100 · 5h/周")
        precondition(basis(.fastest).estimate(seconds: seconds) == "11.9%")
        precondition(basis(.standard).estimate(seconds: .nan) == nil)
        codex.plan = "self_serve_business_prolite"
        precondition(codex.subscription == .businessPremium)
        precondition(!basis(.fastest).allowsSpeedSelection)
        precondition(basis(.fastest).estimate(seconds: 1) == "<0.1%")
        codex.plan = "pro"
        precondition(codex.subscription == .pro200)
        precondition(!basis(.fastest).allowsSpeedSelection)
        precondition(basis(.fastest).label == "Pro 200 · 10h/周")
        precondition(basis(.fastest).estimate(seconds: seconds) == "6.0%")
        precondition(basis(.standard).estimate(seconds: 2848.033) == "7.9%")
        let roundTrip = try JSONDecoder().decode(CodexStat.self, from: JSONEncoder().encode(codex))
        precondition(roundTrip.plan == "pro" && roundTrip.subscription == .pro200)

        let domain = "tokei.test.skydive.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        precondition(SkydiveSpeed.legacyDefault(prefs) == .standard)
        for old in ["standard", "pro100", "pro200", "pro500", "business", "invalid", "fastest"] {
            prefs.set(old, forKey: "skydiveEstimateBasis")
            let speed = SkydiveSpeed.legacyDefault(prefs)
            precondition(speed == (old == "fastest" ? .fastest : .standard))
            precondition(basis(speed).estimate(seconds: 3600) == "10.0%")
        }
        precondition(stat.sharedWeek(codex, now: now)?.remaining == 82)
        codex.pw_stale = true
        precondition(stat.sharedWeek(codex, now: now) == nil)
        codex.pw_stale = false
        codex.rw = 100
        precondition(stat.sharedWeek(codex, now: now) == nil)
        codex.rw = nil
        codex.pw = 0
        precondition(stat.sharedWeek(codex, now: now) == nil)
    }
}
