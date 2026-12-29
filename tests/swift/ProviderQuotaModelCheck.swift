import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

@main
struct ProviderQuotaModelCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        if CommandLine.arguments.contains("--usage-stdin") {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let usage = try JSONDecoder().decode(Usage.self, from: data)
            try expect(!usage.cursor.available, "disabled Cursor should decode as unavailable")
            try expect(!usage.zed.available, "disabled Zed should decode as unavailable")
            try expect(!usage.kiro.available, "older usage snapshots do not include Kiro")
            try expect(!usage.sub2api.available, "disabled Sub2API should decode as unavailable")
            try expect(!usage.zai.available, "disabled z.ai should decode as unavailable")
            print("provider quota usage decode passed")
            return
        }
        let kiro = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data("""
        {"available":true,"plan":"Kiro Pro+",
         "windows":[{"id":"kiro-month","title":"月剩余","used_pct":73.519,
                     "remaining_label":"26.5%","detail":"529.62 Credits"}],
         "details":[{"label":"重置日期","value":"2027-01-01"}]}
        """.utf8))
        try expect(kiro.windows.first?.remaining_label == "26.5%" && kiro.usage == nil,
                   "Kiro fractional credit balance must stay separate from tokens")
        try expect(kiro.details.first?.value == "2027-01-01" && kiro.windows.first?.reset == nil,
                   "Kiro calendar dates have no invented reset time")
        let data = Data("""
        {
          "available": true,
          "plan": "Pro",
          "account": "user@example.com",
          "windows": [
            {
              "id": "weekly",
              "title": "周额度",
              "used_pct": 35.5,
              "reset": 1788220800,
              "window_minutes": 10080,
              "detail": "35.5 / 100",
              "usage_known": true
            }
          ],
          "details": [
            {"label": "余额", "value": "$42.50", "secondary": "USD"}
          ],
          "usage": {
            "ranges": {
              "today": {"tokens": 205, "in": 140, "out": 25, "cr": 30, "cw": 10, "requests": 2, "cost": 0.15, "models": [{"name": "GPT-5.6 Sol", "tokens": 205}]},
              "yesterday": {}, "week": {}, "last_week": {},
              "month": {}, "year": {"coverage": "近30天"}
            }
          },
          "source": "fixture",
          "updated": 1787702400,
          "stale": false
        }
        """.utf8)
        let quota = try JSONDecoder().decode(ProviderQuotaStat.self, from: data)
        try expect(quota.available, "available")
        try expect(quota.plan == "Pro", "plan")
        try expect(quota.windows.first?.used_pct == 35.5, "window percent")
        try expect(quota.windows.first?.window_minutes == 10080, "window minutes")
        try expect(quota.details.first?.secondary == "USD", "detail secondary")
        try expect(quota.usage?.ranges.today.totalTokens == 205, "provider token total")
        try expect(quota.usage?.ranges.today.requests == 2, "provider request count")
        try expect(quota.usage?.ranges.today.models.first?.tokens == 205, "provider model tokens")
        try expect(quota.usage?.ranges.year.coverage == "近30天", "provider range coverage")

        let empty = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data("{}".utf8))
        try expect(!empty.available, "empty availability")
        try expect(empty.windows.isEmpty, "empty windows")
        try expect(empty.details.isEmpty, "empty details")

        let grokBot = try JSONDecoder().decode(GrokBotStat.self, from: Data("""
        {
          "ranges": {
            "today": {"sessions": 1, "calls": 2, "turns": 2, "tools": 1, "duration": 4},
            "yesterday": {}, "week": {}, "last_week": {},
            "month": {}, "year": {}
          },
          "quota": {
            "available": true,
            "plan": "X Premium+",
            "usage_fetch": {"status":"partial","reported_events":287,"received_events":230,"accepted_events":226},
            "windows": [{"id": "grok-bot-period", "title": "本周期额度", "used_pct": 12.5}]
          }
        }
        """.utf8))
        try expect(grokBot.quota.usage_fetch?.gapLabel?.contains("226 / 287") == true,
                   "Grok Bot counts unique records in this fetch only")
        let partialBill = try JSONDecoder().decode(GrokBotUsageFetch.self, from: Data("""
            {"status":"partial","reported_events":638,"accepted_events":0,
             "latest_day":"2026-12-26","billing_latest":"2026-12-26 09:18"}
            """.utf8))
        try expect(partialBill.billingLabel?.contains("2026-12-26 09:18") == true,
                   "Latest billing entry has its own date, independent of the quota meter")
        try expect(partialBill.gapLabel != nil && partialBill.gapLabel?.contains("0 / 638") == false,
                   "An empty metered response does not count as 638 missing requests")
        try expect(grokBot.quota.usage_fetch?.billingLabel == nil,
                   "Old snapshots should not invent a billing record")
        try expect(grokBot.ranges.today.calls == 2, "Grok Bot response count")
        try expect(grokBot.ranges.today.tools == 1, "Grok Bot tool count")
        try expect(grokBot.quota.windows.first?.used_pct == 12.5, "Grok Bot quota")

        let geminiRanges = try JSONDecoder().decode(GeminiRanges.self, from: Data("""
        {
          "today": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "models": [], "sessions": 0},
          "yesterday": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1},
          "week": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "models": [], "sessions": 0},
          "month": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1},
          "year": {"hit": 75, "in": 100, "out": 20, "cached": 30, "thoughts": 10, "cost": 1.25, "models": [], "sessions": 1}
        }
        """.utf8))
        try expect(!geminiRanges.get(.today).hasUsage,
                   "Gemini card should stay hidden when the selected range is empty")
        try expect(geminiRanges.get(.yesterday).hasUsage,
                   "Gemini card should appear when the selected range has usage")
        try expect(geminiRanges.get(.yesterday).totalTokens == 160,
                   "Gemini selected-range total")

        let historyQuota = try JSONDecoder().decode(ProviderQuotaStat.self, from: Data("""
        {"available":true,"stale":false,"windows":[
          {"id":"full","used_pct":0,"reset":2001},
          {"id":"empty","used_pct":100},
          {"id":"expired","used_pct":30,"reset":2000},
          {"id":"unknown","used_pct":0,"usage_known":false},
          {"id":"missing"},{"id":"invalid","used_pct":-1},
          {"id":"invalid-high","used_pct":101},{"id":"","used_pct":20}
        ]}
        """.utf8))
        let at = Date(timeIntervalSince1970: 2000)
        try expect(historyQuota.remainingByWindow(at: at) == ["full": 100, "empty": 0],
                   "only known, current quota readings may be recorded; retain real 0/100")
        var staleHistory = historyQuota
        staleHistory.stale = true
        try expect(staleHistory.remainingByWindow(at: at).isEmpty, "stale quotas cannot become fresh samples")
        staleHistory.stale = false
        staleHistory.available = false
        try expect(staleHistory.remainingByWindow(at: at).isEmpty, "unavailable quotas are skipped")

        print("provider quota model checks passed")
    }
}
