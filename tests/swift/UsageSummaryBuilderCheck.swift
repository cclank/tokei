import Foundation
import AppKit
import SwiftUI

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

@main
struct UsageSummaryBuilderCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        // ImageRenderer needs an AppKit app instance (same as --shot).
        _ = NSApplication.shared
        try checkAccountMask()

        let usage = try decodeFixture(Self.fixtureJSON)
        let models = try JSONDecoder().decode([TokenModelStat].self, from: Data(
            #"[{"name":"a","in":81,"cr":10,"out":9,"requests":4},{"name":"b","tokens":51}]"#.utf8))
        try expect(models[0].requests == 4 && models[1].requests == nil,
                   "keep model call counts optional for older history")
        let allVisible = UsageToolVisibility.allVisible
        let staleReserveQuota = try JSONDecoder().decode(
            CodexReserveQuota.self,
            from: Data(#"{"used_percent":42,"stale":true}"#.utf8)
        )
        try expect(staleReserveQuota.usedPercent == 42 && staleReserveQuota.stale == true,
                   "reserve stale flag must decode")
        let legacyReserveQuota = try JSONDecoder().decode(
            CodexReserveQuota.self,
            from: Data(#"{"used_percent":42}"#.utf8)
        )
        try expect(legacyReserveQuota.stale == nil,
                   "reserve quota without stale must remain decoder-compatible")

        let todayText = UsageSummaryBuilder.text(
            usage: usage, range: .today, visibility: allVisible, updated: "12:34"
        )
        try expect(todayText.contains("Tokei 用量 · 今日"), "period label missing: \(todayText)")
        try expect(todayText.contains("Claude Code"), "claude line missing: \(todayText)")
        try expect(todayText.contains("$1.25"), "claude cost missing: \(todayText)")
        try expect(todayText.contains("Codex"), "codex line missing: \(todayText)")
        try expect(todayText.contains("$0.50"), "codex cost missing: \(todayText)")
        try expect(todayText.contains("Luna Reserve"), "reserve line missing: \(todayText)")
        try expect(todayText.contains("$0.25"), "reserve cost missing: \(todayText)")
        try expect(todayText.contains("合计"), "total line missing: \(todayText)")
        // Claude 1.25 + Codex 0.50 + Luna Reserve 0.25 + Gemini 0.10
        try expect(todayText.contains("$2.10"), "total cost wrong: \(todayText)")
        try expect(todayText.contains("更新于 12:34"), "updated missing: \(todayText)")
        try expect(!todayText.contains("更新于 更新"), "must not double-prefix bare time: \(todayText)")
        try expect(todayText.contains("Gemini"), "gemini should appear when visible: \(todayText)")
        try expect(todayText.contains("$0.10") || todayText.contains("$0.1"),
                   "gemini cost missing: \(todayText)")
        try expect(todayText.contains("CodeBuddy"), "codebuddy line missing: \(todayText)")
        try expect(todayText.contains("2.75 Credits"), "codebuddy credits missing: \(todayText)")

        var mixed = usage
        mixed.deepseekHarness.ranges.today.cost = 0.31
        mixed.deepseekHarness.ranges.today.cost_cny = 5.02
        mixed.deepseekHarness.ranges.today.in = 100
        let nativeText = UsageSummaryBuilder.text(usage: mixed, range: .today,
                                                 visibility: allVisible)
        try expect(nativeText.contains("¥5.02"), "native CNY missing: \(nativeText)")
        try expect(nativeMoney(0.31, 5.02) == "$0.31 + ¥5.02", "currencies must stay separate")
        try expect(nativeMoney(0.0017) == "<$0.01", "a sub-cent cost must not read as $0.00")
        try expect(nativeMoney(0) == "$0.00", "zero stays zero")
        let nativeTotals = UsageSummaryBuilder.totals(for: UsageSummaryBuilder.toolLines(
            usage: mixed, range: .today, visibility: allVisible))
        try expect(nativeTotals.cost_cny == 5.02, "CNY total mismatch")
        let decoded = try JSONDecoder().decode(TokenUsageRange.self, from:
            Data(#"{"cost":0.31,"cost_cny":5.02}"#.utf8))
        try expect(decoded.cost == 0.31 && decoded.cost_cny == 5.02, "currency decoding mismatch")

        // Store path uses lastUpdated = "更新 HH:mm:ss" (main.swift); strip, don't nest.
        let storeStampText = UsageSummaryBuilder.text(
            usage: usage, range: .today, visibility: allVisible, updated: "更新 21:51:18"
        )
        try expect(storeStampText.contains("更新于 21:51:18"),
                   "store stamp should normalize: \(storeStampText)")
        try expect(!storeStampText.contains("更新于 更新"),
                   "must not double-prefix store lastUpdated: \(storeStampText)")
        try expect(UsageSummaryBuilder.formatUpdatedLine("更新 21:51:18") == "更新于 21:51:18",
                   "formatUpdatedLine store stamp")
        try expect(UsageSummaryBuilder.formatUpdatedLine("更新于 09:00") == "更新于 09:00",
                   "formatUpdatedLine already-prefixed")
        try expect(UsageSummaryBuilder.formatUpdatedLine("加载中…") == nil,
                   "loading stamp omitted")

        // Devin 卡片的复制按钮按 toolID "devin" 取这一行。
        let devinLine = UsageSummaryBuilder.line(
            forToolID: "devin", usage: usage, range: .today, visibility: allVisible
        )
        try expect(devinLine != nil, "devin line must resolve by toolID")
        try expect(devinLine?.name == "Devin", "devin line name")
        try expect(devinLine?.tokens == 59200, "devin line tokens")
        try expect(devinLine?.sessions == 1, "devin line sessions")
        try expect(todayText.contains("Devin"), "devin line missing: \(todayText)")

        // MiniMax Code 同理，按 toolID "minimax" 取；额度不进复制文本。
        let miniMaxLine = UsageSummaryBuilder.line(
            forToolID: "minimax", usage: usage, range: .today, visibility: allVisible
        )
        try expect(miniMaxLine?.name == "MiniMax Code", "minimax line name")
        try expect(miniMaxLine?.tokens == 145303, "minimax line tokens")
        try expect(miniMaxLine?.sessions == 5, "minimax line sessions")
        try expect(usage.minimax.quota.available, "minimax quota decodes alongside ranges")

        var localUsage = usage
        localUsage.reasonix.ranges.today = TokenUsageRange(in: 30, out: 15, cr: 60, cw: 10, reason: 5, requests: 2)
        localUsage.trae_cli.ranges.today = TokenUsageRange(in: 681, out: 112, cr: 59648, reason: 9, sessions: 1)
        let rx = UsageSummaryBuilder.line(forToolID: "reasonix", usage: localUsage, range: .today, visibility: allVisible)
        let trae = UsageSummaryBuilder.line(forToolID: "trae_cli", usage: localUsage, range: .today, visibility: allVisible)
        try expect(rx?.tokens == 120 && rx?.calls == 2 && rx?.sessions == 0,
                   "Reasonix preserves recorded requests without inventing sessions")
        try expect(trae?.tokens == 60450 && trae?.sessions == 1, "TRAE counters must not include reasoning twice")
        var localHidden = allVisible
        localHidden.reasonix = false
        localHidden.traeCLI = false
        try expect(!UsageSummaryBuilder.toolLines(usage: localUsage, range: .today, visibility: localHidden)
            .contains { $0.id == "reasonix" || $0.id == "trae_cli" }, "hidden tools stay out of shares")

        var devEcoUsage = usage
        devEcoUsage.deveco.ranges.today = TokenUsageRange(in: 100, sessions: 1)
        let missingCost = UsageSummaryBuilder.line(forToolID: "deveco", usage: devEcoUsage, range: .today, visibility: allVisible)
        try expect(missingCost != nil && missingCost?.cost == nil, "DevEco missing cost stays unknown")
        devEcoUsage.deveco.ranges.today.has_recorded_cost = true
        let free = UsageSummaryBuilder.line(forToolID: "deveco", usage: devEcoUsage, range: .today, visibility: allVisible)
        try expect(free?.cost == 0, "DevEco shares recorded zero cost")

        var museUsage = usage
        museUsage.muse.ranges["today"] = MuseRange(input: 900, output: 120, count: 2, speed_count: 1, tps: 100, ttft: 1.8)
        museUsage.muse.snapshot_total = 3000000
        let museLine = UsageSummaryBuilder.line(forToolID: "muse", usage: museUsage, range: .today, visibility: allVisible)
        try expect(museLine?.tokens == 1020 && museLine?.calls == 2 && museLine?.cost == nil,
                   "Muse shares only selected replies, excluding account totals")
        try expect(museLine?.extra == nil && museLine?.estimatedTPS == 100 && museLine?.ttft == 1.8,
                   "Muse speed must appear once, separately from credits or generic information")
        try expect(UsageSummaryBuilder.line(forToolID: "muse", usage: museUsage, range: .today,
                                            visibility: UsageToolVisibility()) == nil, "Muse must default to hidden")

        var copilotUsage = usage
        var copilotRanges = TokenUsageRanges.empty
        copilotRanges.today = TokenUsageRange(in: 100, out: 13, cr: 50, cw: 10, reason: 7, cost: 0.5, credits: 2, sessions: 1, coverage: "output_only")
        copilotUsage.copilot = TokenUsageStat(ranges: copilotRanges)
        let coverageLabels: [(AppLanguage, String)] = [(.en, "Output only"), (.fr, "Sortie uniquement"), (.ja, "出力のみ"), (.ko, "출력만")]
        for (language, label) in coverageLabels {
            L10n.forcedLanguage = language
            let localized = UsageSummaryBuilder.line(forToolID: "copilot", usage: copilotUsage, range: .today, visibility: allVisible)
            try expect(L("仅输出") == label && localized?.extra?.hasPrefix(label) == true, "Copilot shared output-only translation")
        }
        L10n.forcedLanguage = .zh
        let copilotLine = UsageSummaryBuilder.line(
            forToolID: "copilot", usage: copilotUsage, range: .today, visibility: allVisible
        )
        try expect(copilotLine?.tokens == 20, "copilot known output excludes ambiguous input/cache")
        try expect(copilotLine?.output == 13 && copilotLine?.reason == 7, "copilot exclusive output and reasoning")
        try expect(copilotLine?.input == nil && copilotLine?.cacheRead == nil && copilotLine?.cacheWrite == nil && copilotLine?.cost == nil, "copilot unknown cells omitted")
        try expect(copilotLine?.extra?.contains(L("仅输出")) == true, "copilot coverage is visible in overview and share")
        try expect(copilotLine?.extra?.contains("2 Premium Requests") == true, "copilot premium requests remain shareable")
        var hideCopilot = allVisible
        hideCopilot.copilot = false
        try expect(UsageSummaryBuilder.line(
            forToolID: "copilot", usage: copilotUsage, range: .today, visibility: hideCopilot
        ) == nil, "hidden copilot cannot enter share overview")

        // Cursor 卡片按 toolID "cursor" 取这一行。
        var cursorUsage = usage
        var cursorRanges = TokenUsageRanges.empty
        cursorRanges.today = TokenUsageRange(tokens: 50000, hit: 25.0, in: 30000, out: 10000, cr: 10000, cw: 0, reason: 0, cost: 0.85, requests: 42)
        cursorUsage.cursor.available = true
        cursorUsage.cursor.usage = TokenUsageStat(ranges: cursorRanges)

        let cursorLine = UsageSummaryBuilder.line(
            forToolID: "cursor", usage: cursorUsage, range: .today, visibility: allVisible
        )
        try expect(cursorLine != nil, "cursor line must resolve by toolID")
        try expect(cursorLine?.name == "Grok Build 账号", "cursor line name")
        try expect(cursorLine?.tokens == 50000, "cursor line tokens")
        try expect(cursorLine?.calls == 42, "cursor line requests")
        try expect(cursorLine?.cost == 0.85, "cursor line cost")

        // Provider account totals stay separately shareable and cannot inflate local totals.
        var accountUsage = cursorUsage
        accountUsage.zai.usage = TokenUsageStat(ranges: cursorRanges)
        let localLines = UsageSummaryBuilder.toolLines(usage: usage, range: .today, visibility: allVisible)
        let accountLines = UsageSummaryBuilder.toolLines(usage: accountUsage, range: .today, visibility: allVisible)
        try expect(accountLines.contains { $0.id == "cursor" }, "cursor must remain independently shareable")
        try expect(accountLines.contains { $0.id == "zai" }, "z.ai must remain independently shareable")
        try expect(UsageSummaryBuilder.totals(for: accountLines) == UsageSummaryBuilder.totals(for: localLines),
                   "provider account lines must not change any local overview total")
        var buildUsage = cursorUsage
        buildUsage.grok.ranges.today = try JSONDecoder().decode(GrokRange.self, from:
            Data(#"{"usage_available":true,"tokens":109,"in":50,"out":8,"cr":30,"cw":20,"reason":1}"#.utf8))
        let buildLines = UsageSummaryBuilder.toolLines(usage: buildUsage, range: .today, visibility: allVisible)
            .filter { $0.id == "cursor" || $0.id == "grok" }
        let cli = buildLines.first { $0.id == "grok" }
        try expect(cli?.name == "Grok Build CLI" && cli?.cacheWrite == 20 && cli?.tokens == 109,
                   "Grok Build CLI must include cache writes")
        try expect(UsageSummaryBuilder.totals(for: buildLines).tokens == 109,
                   "CLI usage must not be added twice through the account")
        buildUsage.grok.ranges.today = try JSONDecoder().decode(GrokRange.self, from:
            Data(#"{"usage_available":true,"tokens":200}"#.utf8))
        let totalOnly = UsageSummaryBuilder.line(forToolID: "grok", usage: buildUsage, range: .today, visibility: allVisible)
        try expect(totalOnly?.tokens == 200, "a metered total can arrive without a breakdown")
        buildUsage.grok.ranges.today = try JSONDecoder().decode(GrokRange.self, from:
            Data(#"{"tokens":500,"sessions":1}"#.utf8))
        let snapshot = UsageSummaryBuilder.line(forToolID: "grok", usage: buildUsage, range: .today, visibility: allVisible)
        try expect(snapshot?.sessions == 1 && snapshot?.tokens == nil, "context snapshot must not inflate totals")
        var hideAccounts = allVisible
        hideAccounts.cursor = false
        hideAccounts.zai = false
        let hiddenAccounts = UsageSummaryBuilder.toolLines(usage: accountUsage, range: .today, visibility: hideAccounts)
        try expect(!hiddenAccounts.contains { $0.id == "cursor" || $0.id == "zai" },
                   "hidden account usage must be omitted")

        // Grok Bot 卡片按 toolID "grok-bot" 取这一行（支持回退显示的区间）。
        var grokBotUsage = usage
        var grokBotRanges = QoderRanges.empty
        grokBotRanges.last_week = QoderRange(sessions: 0, calls: 38, turns: 38)
        grokBotUsage.grokBot.ranges = grokBotRanges

        let grokBotLine = UsageSummaryBuilder.line(
            forToolID: "grok-bot", usage: grokBotUsage, range: .lastWeek, visibility: allVisible
        )
        try expect(grokBotLine != nil, "grok-bot line must resolve for displayed range")
        try expect(grokBotLine?.name == "Grok Bot", "grok-bot line name")
        try expect(grokBotLine?.calls == 38, "grok-bot line calls")
        try expect(grokBotLine?.extra?.contains("38") == true, "grok-bot line extra messages")

        var hideDevin = allVisible
        hideDevin.devin = false
        try expect(!UsageSummaryBuilder.text(
            usage: usage, range: .today, visibility: hideDevin, updated: nil
        ).contains("Devin"), "hidden devin must be omitted")

        var hideGemini = allVisible
        hideGemini.gemini = false
        hideGemini.codebuddy = false
        let hiddenText = UsageSummaryBuilder.text(
            usage: usage, range: .today, visibility: hideGemini, updated: nil
        )
        try expect(!hiddenText.contains("Gemini"),
                   "hidden gemini must be omitted: \(hiddenText)")
        try expect(hiddenText.contains("Claude Code"), "claude still required: \(hiddenText)")
        try expect(hiddenText.contains("Codex"), "codex still required: \(hiddenText)")
        try expect(hiddenText.contains("Luna Reserve"), "reserve still required: \(hiddenText)")
        try expect(hiddenText.contains("$2.00"),
                   "total without gemini should be $2.00: \(hiddenText)")

        // Empty tools (OpenCode with zeros) must not dump noise.
        try expect(!todayText.contains("OpenCode"),
                   "zero-usage tools should be omitted: \(todayText)")

        // Week range uses week numbers from fixture.
        let weekText = UsageSummaryBuilder.text(
            usage: usage, range: .week, visibility: allVisible, updated: nil
        )
        try expect(weekText.contains("Tokei 用量 · 本周"), "week label: \(weekText)")
        try expect(weekText.contains("$3.00"), "week claude cost: \(weekText)")

        let lines = UsageSummaryBuilder.toolLines(
            usage: usage, range: .today, visibility: hideGemini
        )
        try expect(lines.map(\.name) == ["Claude Code", "Codex", "Luna Reserve", "Devin",
                                          "MiniMax Code"],
                   "tool order/names: \(lines.map(\.name))")
        try expect(lines.map(\.id) == ["claude", "codex", "codex_reserve", "devin", "minimax"],
                   "tool ids: \(lines.map(\.id))")
        try expect(lines[0].cost == 1.25, "claude cost value")
        try expect(lines[0].tokens == 1350, "claude tokens 1000+200+100+50")
        try expect(lines[0].input == 1000, "claude input detail")
        try expect(lines[0].output == 200, "claude output detail")
        try expect(lines[0].cacheRead == 100, "claude cache read")
        try expect(lines[1].cost == 0.50, "codex cost value")
        try expect(lines[1].tokens == 350, "codex tokens 100+50+200")
        try expect(lines[2].cost == 0.25, "reserve cost value")
        try expect(lines[2].tokens == 70, "reserve tokens 40+10+20")

        try expect(usage.openclaw.ranges.today.reason == 0,
                   "older OpenClaw snapshots without reason must decode as zero")
        let openClawYear = UsageSummaryBuilder.toolLines(
            usage: usage, range: .year, visibility: allVisible
        ).first(where: { $0.id == "openclaw" })
        try expect(openClawYear?.tokens == 7 && openClawYear?.reason == 7,
                   "OpenClaw reasoning tokens must survive decode and summary aggregation")

        let totals = UsageSummaryBuilder.totals(for: lines)
        try expect(totals.tools == 5, "totals tools")
        try expect(abs(totals.cost - 2.00) < 0.001, "totals cost")
        try expect(totals.input == 1140 + 17370 + 111819, "totals input incl. Devin + MiniMax")
        try expect(totals.output == 420 + 166 + 4630, "totals output incl. Devin + MiniMax")
        try expect(hiddenText.contains("输入") || UsageSummaryBuilder.text(
            usage: usage, range: .today, visibility: hideGemini
        ).contains("输入"), "text totals include input detail")

        // Generated share images (footer + per-tool).
        try MainActor.assumeIsolated {
            guard let copilotLine, let copilotPng = UsageShareImage.pngData(
                line: copilotLine, range: .today, updated: nil
            ) else { throw TestFailure.assertion("Copilot output-only share PNG missing") }
            try expect(copilotPng.count > 800 && copilotPng.starts(with: [0x89, 0x50, 0x4E, 0x47]), "Copilot output-only share PNG invalid")
            guard let png = UsageShareImage.pngData(
                usage: usage, range: .today, visibility: allVisible, updated: "更新 21:51:18"
            ) else {
                throw TestFailure.assertion("pngData returned nil")
            }
            try expect(png.count > 800, "png too small: \(png.count)")
            try expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]), "not a PNG")

            guard let hiddenPng = UsageShareImage.pngData(
                usage: usage, range: .today, visibility: hideGemini, updated: nil
            ) else {
                throw TestFailure.assertion("hidden png nil")
            }
            try expect(hiddenPng.count > 800, "hidden png too small")
            try expect(hiddenPng != png, "hidden vs all-visible images should differ")

            guard let codexLine = UsageSummaryBuilder.line(
                forToolID: "codex", usage: usage, range: .today, visibility: allVisible
            ) else {
                throw TestFailure.assertion("codex line missing")
            }
            guard let singlePng = UsageShareImage.pngData(
                line: codexLine, range: .today, updated: "更新 12:00:00"
            ) else {
                throw TestFailure.assertion("single-tool png nil")
            }
            try expect(singlePng.count > 800, "single png too small")
            try expect(singlePng != png, "single-tool image should differ from overview")

            let wrote = UsageShareImage.copyToPasteboard(
                line: codexLine, range: .today, updated: "更新 12:00:00"
            )
            try expect(wrote, "single-tool copyToPasteboard failed")
            let pb = NSPasteboard.general
            let hasImage = pb.canReadObject(forClasses: [NSImage.self], options: nil)
                || pb.data(forType: .png) != nil
            try expect(hasImage, "pasteboard should contain image/png")

            guard let cursorLine = cursorLine,
                  let cursorPng = UsageShareImage.pngData(line: cursorLine, range: .today) else {
                throw TestFailure.assertion("cursor pngData failed")
            }
            try expect(cursorPng.count > 800, "cursor png too small")
            try expect(cursorPng.starts(with: [0x89, 0x50, 0x4E, 0x47]), "cursor not a PNG")

            guard let grokBotLine = grokBotLine,
                  let grokBotPng = UsageShareImage.pngData(line: grokBotLine, range: .lastWeek) else {
                throw TestFailure.assertion("grok-bot pngData failed")
            }
            try expect(grokBotPng.count > 800, "grok-bot png too small")
            try expect(grokBotPng.starts(with: [0x89, 0x50, 0x4E, 0x47]), "grok-bot not a PNG")

            let cursorWrote = UsageShareImage.copyToPasteboard(line: cursorLine, range: .today)
            try expect(cursorWrote, "cursor copyToPasteboard failed")

            let grokWrote = UsageShareImage.copyToPasteboard(line: grokBotLine, range: .lastWeek)
            try expect(grokWrote, "grok-bot copyToPasteboard failed")
        }

        // 分享图按展示名取主题色；漏登记的工具会掉进默认灰（Muse/Kimi/Prime/DeepSeek 曾全灰）。
        let gray = NSColor(Theme.tTertiary)
        for name in ["Prime Agent", "DeepSeek Harness", "Kimi Code", "Muse Code", "Reasonix", "TRAE Code CLI",
                     "GitHub Copilot", "Cursor", "Grok Build 账号", "Grok Build CLI", "Grok Bot", "z.ai"] {
            let tint = NSColor(UsageShareImage.tint(for: name))
            try expect(!tint.isEqual(gray), "\(name) share tint must not be gray")
        }

        print("usage summary builder checks passed")
    }

    @MainActor
    private static func checkAccountMask() throws {
        func render(_ account: String) throws -> Data {
            let renderer = ImageRenderer(content: ProviderAccountLabel(account: account))
            guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).tiffRepresentation else {
                throw TestFailure.assertion("account label did not render")
            }
            return data
        }
        let cases = [
            ("abcdefg@example.com", "ab•••fg@example.com"), ("alice", "a•••e"),
            ("ab", "a•••"), ("x@example.com", "•••@example.com"), ("", ""),
            ("张小明", "张•••明"),
        ]
        for (account, masked) in cases {
            try expect(ProviderAccountLabel.masked(account) == masked, "incorrect partial account mask")
        }
        let first = try render("ab123fg@example.invalid")
        let second = try render("ab45678fg@example.invalid")
        try expect(first == second, "the initial card must conceal the middle of the account")
    }

    private static func decodeFixture(_ json: String) throws -> Usage {
        let data = Data(json.utf8)
        do {
            return try JSONDecoder().decode(Usage.self, from: data)
        } catch {
            throw TestFailure.assertion("fixture decode failed: \(error)")
        }
    }

    /// Minimal Usage JSON: today has Claude+Codex+Gemini; week has Claude only; rest empty.
    private static let fixtureJSON = """
    {
      "claude": {
        "ranges": {
          "today": {"hit": 40, "in": 1000, "out": 200, "cr": 100, "cw": 50, "cost": 1.25, "sessions": 2, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 40, "in": 3000, "out": 600, "cr": 300, "cw": 100, "cost": 3.0, "sessions": 5, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "session_name": "demo",
        "session_total": 2
      },
      "codex": {
        "ranges": {
          "today": {"hit": 20, "in": 100, "cached": 50, "out": 200, "reason": 10, "cost": 0.5, "sessions": 1, "models": []},
          "yesterday": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "reserve_ranges": {
          "today": {"hit": 20, "in": 40, "cached": 10, "out": 20, "reason": 5, "cost": 0.25, "sessions": 1, "models": []},
          "yesterday": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "cached": 0, "out": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        }
      },
      "gemini": {
        "ranges": {
          "today": {"hit": 10, "in": 80, "out": 20, "cached": 10, "thoughts": 5, "cost": 0.1, "sessions": 1, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 0, "sessions": 0, "models": []}
        }
      },
      "grok": {
        "ranges": {
          "today": {"tokens": 0, "sessions": 0},
          "yesterday": {"tokens": 0},
          "week": {"tokens": 0},
          "last_week": {"tokens": 0},
          "month": {"tokens": 0},
          "year": {"tokens": 0}
        }
      },
      "hermes": {
        "ranges": {
          "today": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        }
      },
      "openclaw": {
        "ranges": {
          "today": {"tasks": 0, "completed": 0, "failed": 0, "hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "week": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "last_week": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "month": {"tasks": 0, "completed": 0, "failed": 0, "models": []},
          "year": {"tasks": 0, "completed": 0, "failed": 0, "reason": 7, "models": []}
        }
      },
      "codebuddy": {
        "ranges": {
          "today": {"hit": 40, "in": 60, "out": 20, "cr": 40, "cw": 0, "reason": 0, "credits": 2.75, "sessions": 1, "models": [{"model_id": "fictional-codebuddy-model", "name": "Fictional CodeBuddy Model", "in": 60, "out": 20, "cr": 40, "cw": 0, "reason": 0, "cost": 0, "credits": 2.75}]},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "credits": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "credits": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "credits": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "credits": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "credits": 0, "sessions": 0, "models": []}
        }
      },
      "devin": {
        "ranges": {
          "today": {"hit": 70.5, "in": 17370, "out": 166, "cr": 41664, "cw": 0, "reason": 0, "cost": 0, "sessions": 1, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "quota": {"available": true, "plan": "Devin Free"}
      },
      "minimax": {
        "ranges": {
          "today": {"hit": 1.2, "in": 111819, "out": 4630, "cr": 1457, "cw": 27397, "reason": 0, "cost": 0, "sessions": 5, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        },
        "quota": {"available": true, "plan": "Token Plan"}
      },
      "opencode": {
        "ranges": {
          "today": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "yesterday": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "last_week": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "month": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []},
          "year": {"hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "reason": 0, "cost": 0, "sessions": 0, "models": []}
        }
      }
    }
    """
}
