import XCTest
@testable import Tokei

final class AnnualReviewTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-06-18T12:00:00Z")!

    private func usage(_ count: Int, attributed: Int) throws -> Usage {
        let zero: [String: Any] = [
            "hit": 0, "in": 0, "out": 0, "cr": 0, "cw": 0, "cached": 0,
            "reason": 0, "thoughts": 0, "tokens": 0, "cost": 0, "models": [],
            "sessions": 0, "tasks": 0, "completed": 0, "failed": 0
        ]
        let ranges = Dictionary(uniqueKeysWithValues: RangeKey.allCases.map { ($0.rawValue, zero) })
        var json: [String: Any] = [:]
        for tool in ["codex", "gemini", "grok", "hermes", "openclaw", "opencode"] {
            json[tool] = ["ranges": ranges]
        }
        json["claude"] = ["ranges": ranges, "session_name": "", "session_total": 0]
        var u = try Usage.decode(from: JSONSerialization.data(withJSONObject: json))
        u.claude.ranges.year = ClaudeRange(hit: 0, in: count / 2, out: count - count / 2, cr: 0, cw: 0,
            cost: Double(count) / 100, models: [ClaudeModelStat(name: "Opus", in: attributed,
                out: 0, cr: 0, cw: 0, cost: 0, pin: 0, pout: 0)])
        return u
    }

    private func peer(_ name: String, usage: Usage, daily: [DailyCost]? = nil) -> PeerDevice {
        PeerDevice(deviceId: name, lastSync: now, usage: usage,
                   dashboard: daily.map { PeerDashboardSnapshot(daily: $0) },
                   rangeBounds: ["year": RangeBoundary(start: "2026-01-01", end: "2027-01-01")])
    }

    private func day(_ date: String, _ tokens: Int) -> DailyCost {
        DailyCost(date: date, claude: 0, codex: 0, total: 0, tokens: tokens)
    }

    func testAnnualEstimateSurvivesLiveAndCachedLocalReadsOnly() throws {
        let original = try usage(400, attributed: 400)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        raw["_pricing"] = ["revision": 5]
        raw["_annual_estimate"] = ["year": 2026, "cost": 11.23, "cost_cny": 8, "other": 42]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let fresh = try XCTUnwrap(DataLoader.usageObject(from: data, local: true))
        XCTAssertNil(fresh["_pricing"])
        let hint = try XCTUnwrap(fresh["_annual_estimate"] as? [String: Any])
        XCTAssertEqual(Set(hint.keys), ["year", "cost", "cost_cny"])
        let cached = try JSONSerialization.data(withJSONObject: fresh)
        let read = try XCTUnwrap(DataLoader.usageObject(from: cached, local: true))
        let decoded = try Usage.decode(from: JSONSerialization.data(withJSONObject: read))
        XCTAssertEqual(AnnualReviewProjection.estimate(from: decoded, year: 2026), AnnualEstimate(usd: 11.23, partial: true))
        let peer = try XCTUnwrap(DataLoader.usageObject(from: cached, local: false))
        XCTAssertNil(peer["_annual_estimate"])
        let exported = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        XCTAssertNil(exported["_annual_estimate"])
    }

    func testReminderPricesUseDeviceLedgerAndRespectTheYear() throws {
        var local = try usage(400, attributed: 400)
        local.grok.ranges.year.cost = 8
        XCTAssertEqual(DashboardView.usageTotalCost(local, .year), 4)
        local.grok.ranges.year.usage_available = true
        local.opencode.ranges.year.cost_cny = 8
        XCTAssertEqual(DashboardView.usageTotalCost(local, .year), 12)
        let estimated = AnnualReviewProjection.estimate(from: local, year: 2026)
        XCTAssertEqual(estimated?.amount, "US$12.00")
        XCTAssertFalse(estimated?.lines.contains(where: { $0.contains("CNY") }) ?? true)
        XCTAssertEqual(estimated, AnnualEstimate(usd: 12, partial: true))

        let encoded = try JSONEncoder().encode(local)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["_annual_estimate"] = ["year": 2026, "cost": 11.23, "cost_cny": 8]
        let priced = try Usage.decode(from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(AnnualReviewProjection.estimate(from: priced, year: 2026), AnnualEstimate(usd: 11.23, partial: true))
        XCTAssertEqual(AnnualReviewProjection.estimate(from: priced, year: 2026, merged: true), estimated)
        XCTAssertNil(AnnualReviewProjection.estimate(from: priced, year: 2027))
        let reencoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(priced)) as? [String: Any])
        XCTAssertNil(reencoded["_annual_estimate"])
        let prior = DailyCost(date: "2025-12-31", claude: 5, codex: 3, cost_cny: 2, total: 8)
        let invalid = DailyCost(date: "2025-02-30", claude: 55, codex: 0, total: 55)
        let current = DailyCost(date: "2026-01-01", claude: 4, codex: 0, total: 4)
        let peer = peer("peer", usage: local, daily: [prior, invalid, current])
        let previous = AnnualReviewProjection.previousEstimate(year: 2025, local: [prior, current], peers: [peer])
        XCTAssertEqual(previous, AnnualEstimate(usd: 16, partial: true))
        let retained = AnnualLedgerPrice(year: 2025, cost: 8.12, cost_cny: 2)
        XCTAssertEqual(AnnualReviewProjection.previousEstimate(year: 2025, local: [prior], peers: [peer],
                                                               retained: retained), AnnualEstimate(usd: 16.12, partial: true))
        // With matching year counters the peer daily breakdown is not added again.
        XCTAssertEqual(AnnualReviewProjection.previousEstimate(year: 2026, local: [prior, current], peers: [peer]),
                       AnnualEstimate(usd: 16, partial: true))
        XCTAssertNil(AnnualReviewProjection.previousEstimate(year: 2024, local: [current], peers: [peer]))
    }

    func testOnlyUSDCostsCanAffectAnnualAmountAndCoffee() throws {
        var local = try usage(0, attributed: 0)
        local.deepseekHarness.ranges.year.cost_cny = 29.5465462
        XCTAssertNil(AnnualReviewProjection.estimate(from: local, year: 2026))
        local.claude.ranges.year.cost = 98_558.10
        let fresh = try XCTUnwrap(AnnualReviewProjection.estimate(from: local, year: 2026))
        XCTAssertEqual(fresh.amount, "US$98,558.10")
        local.deepseekHarness.ranges.year.cost_cny = 5000
        XCTAssertEqual(AnnualReviewProjection.estimate(from: local, year: 2026), fresh)
        let entry = AnnualLedgerPrice(year: 2026, cost: 0, cost_cny: 29.55)
        XCTAssertNil(AnnualReviewProjection.previousEstimate(year: 2026, local: [], peers: [], retained: entry))
    }

    func testFirstReservePeerHonorsCalendarBoundaries() throws {
        let local = try usage(100, attributed: 100)
        var remote = try usage(0, attributed: 0)
        var reserve = remote.codex.ranges
        reserve.year = CodexRange(in: 16, cached: 4, cost: 2)
        reserve.all = CodexRange(in: 80, cached: 10, cost: 10)
        remote.codex.reserveRanges = reserve
        var remotePeer = peer("other", usage: remote)
        remotePeer.rangeBounds["all"] = RangeBoundary(start: nil, end: nil)
        let combined = SyncManager.merge(local: local, peers: [remotePeer], now: now)
        XCTAssertEqual(DashboardView.usageTotalTokens(combined, .year), 120)
        XCTAssertEqual(DashboardView.usageTotalCost(combined, .year), 3)
        XCTAssertEqual(combined.codex.reserveRanges?.all?.tokens, 90)
        remotePeer.rangeBounds["year"] = RangeBoundary(start: "2025-01-01", end: "2026-01-01")
        let stale = SyncManager.merge(local: local, peers: [remotePeer], now: now)
        XCTAssertEqual(DashboardView.usageTotalTokens(stale, .year), 100)
        XCTAssertEqual(DashboardView.usageTotalCost(stale, .year), 1)
        XCTAssertEqual(stale.codex.reserveRanges?.all?.tokens, 90)
    }

    func testDashboardSkipsInflatedModelRowsBeforeMergingLegacyYearAndAll() throws {
        var local = try usage(600, attributed: 600)
        var bad = peer("extra", usage: try usage(300, attributed: 400))
        var missing = peer("summary", usage: try usage(100, attributed: 0))
        local.claude.ranges.all = nil
        bad.usage.claude.ranges.all = nil
        missing.usage.claude.ranges.all = nil
        let bounds = SyncManager.currentRangeBounds(now: now)[.all]
        bad.rangeBounds["all"] = bounds
        missing.rangeBounds["all"] = bounds
        let combined = SyncManager.merge(local: local, peers: [bad, missing], now: now)
        for key: RangeKey in [.year, .all] {
            XCTAssertEqual(DashboardView.usageTotalTokens(combined, key), 1000)
            XCTAssertEqual(DashboardView.usageTotalCost(combined, key), 10)
            XCTAssertEqual(combined.claude.ranges.get(key).models.map(\.total), [600])
        }
        XCTAssertEqual(bad.usage.claude.ranges.year.models.map(\.total), [400])
        let valid = SyncManager.merge(local: local, peers: [peer("ok", usage: try usage(20, attributed: 20))], now: now)
        XCTAssertEqual(valid.claude.ranges.year.models.map(\.total), [620])
    }

    func testLegacyClaudeRecoveryUsesOnlyVerifiedDaysFromMatchingDevice() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = SyncConfig(device_id: "local", sync_dir: dir.path)
        let file = dir.appendingPathComponent("peer.json")
        var remote = try usage(1000, attributed: 0)
        let model = ClaudeModelStat(name: "Opus", in: 700, out: 600, cr: 0, cw: 0,
                                    cost: 13, pin: 5, pout: 20)
        remote.claude.ranges.year.models = [model]
        remote.claude.ranges.all = remote.claude.ranges.year
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(remote)) as? [String: Any])
        raw["_ts"] = Int(now.timeIntervalSince1970)
        func day(_ amount: Int, modelIn: Int, modelOut: Int, cost: Double) -> [String: Any] {
            ["in": amount, "out": amount, "cr": 0, "cw": 0, "cost": Double(amount) / 50,
             "models": ["claude-raw": ["in": modelIn, "out": modelOut, "cr": 0, "cw": 0, "cost": cost]]]
        }
        let good = day(200, modelIn: 200, modelOut: 200, cost: 4)
        let inflated = day(300, modelIn: 500, modelOut: 400, cost: 9)
        raw["_ledger"] = ["tools": ["claude": ["2026-03-01": good, "2026-03-02": inflated]]]
        let original = try JSONSerialization.data(withJSONObject: raw)
        try original.write(to: file)
        let report = SyncManager.loadPeers(config: config)
        XCTAssertTrue(report.issues.isEmpty)
        let peer = try XCTUnwrap(report.peers.first)
        for key: RangeKey in [.year, .all] {
            let r = peer.usage.claude.ranges.get(key)
            XCTAssertEqual(r.tokens, 1000)
            XCTAssertEqual(r.cost, 10)
            XCTAssertEqual(r.models.map(\.total), [400])
            XCTAssertEqual(r.models.first?.name, "Opus")
            XCTAssertEqual(r.models.first?.cost, 4)
        }
        XCTAssertEqual(try Data(contentsOf: file), original)
        // A different snapshot cannot be spliced into this year's usage.
        raw["_ledger"] = ["tools": ["claude": ["2026-03-01": good]]]
        try JSONSerialization.data(withJSONObject: raw).write(to: file)
        let peers = SyncManager.loadPeers(config: config).peers
        let merged = SyncManager.merge(local: try usage(0, attributed: 0), peers: peers, now: now)
        XCTAssertEqual(merged.claude.ranges.year.tokens, 1000)
        XCTAssertEqual(merged.claude.ranges.year.models.reduce(0) { $0 + $1.total }, 0)
    }

    func testHistoricalModelCostsDoNotDistortTotalsOrRankings() throws {
        var local = try usage(0, attributed: 0)
        let model = try JSONDecoder().decode(TokenModelStat.self, from: Data(
            #"{"name":"Model","in":700,"cr":200,"out":100,"reason":10,"cost":7}"#.utf8))
        local.codex.ranges.year = CodexRange(in: 700, cached: 200, out: 100, reason: 10, cost: 4, models: [model])
        let rows = DashboardView.usageModels(from: local, period: .year)
        XCTAssertEqual(rows.map(\.tokens), [1000])
        XCTAssertEqual(rows.first?.cost_unverified, true)
        let summary = DashboardView.wrappedData(from: local, period: .year, models: rows, fallback: nil)
        XCTAssertEqual(summary.total_cost, 4)
        XCTAssertEqual(summary.total_tokens, 1000)
        local.codex.ranges.year.models[0].cost = 4
        XCTAssertNotEqual(DashboardView.usageModels(from: local, period: .year).first?.cost_unverified, true)
        local.codex.ranges.year.models.removeAll()
        XCTAssertTrue(DashboardView.usageModels(from: local, period: .year).isEmpty)
        XCTAssertEqual(DashboardView.usageTotalTokens(local, .year), 1000)
    }

    func testOneSnapshotForAllFormats() throws {
        let local = try usage(600, attributed: 600)
        let payload = WrappedStoryPayload(models: [], wrapped: WrappedData(total_tokens: 600, active_days: 1),
            tool_tokens: ["claude": 600], daily: [.init(date: "2026-01-01", tokens: 600)], cursor_account_tokens: 250)
        // The overcount and shortfall cancel globally. Validating only the merged model list loses this signal.
        let peers = [
            peer("one", usage: try usage(300, attributed: 400),
                 daily: [day("2026-01-01", 80), day("2026-01-02", 220), day("2026-02-30", 1),
                         day("2025-12-31", 500), day("2026-12-31", 80)]),
            peer("two", usage: try usage(100, attributed: 0))
        ]
        let combined = SyncManager.merge(local: local, peers: peers, now: now)
        let story = AnnualReviewProjection.make(payload, year: 2026, peers: peers,
                                                local: local, combined: combined, now: now)
        let poster = AnnualPoster.snapshot(story)
        XCTAssertEqual(story.scope.devices, 3)
        XCTAssertEqual(story.scope.cursorAccount, 250)
        XCTAssertEqual(story.wrapped.total_tokens, 1000)
        XCTAssertEqual(poster.total, DashboardView.usageTotalTokens(combined, .year))
        XCTAssertEqual(poster.total, story.wrapped.total_tokens)
        XCTAssertEqual(story.wrapped.total_cost, 10)
        XCTAssertEqual(story.toolTokens, 1000)
        XCTAssertEqual(story.splitTokens, 1000)
        XCTAssertEqual(story.outputTokens, 500)
        XCTAssertEqual(story.modelTokens, 600)
        XCTAssertEqual(story.wrapped.active_days, 2)
        XCTAssertEqual(story.wrapped.active_days, poster.activeDays)
        XCTAssertEqual(story.wrapped.busiest.tokens, 680)
        XCTAssertEqual(story.weeks.reduce(0, +), 900)
        XCTAssertTrue(story.scope.partialDays && story.scope.partialProjects)
        let single = AnnualReviewProjection.make(payload, year: 2026, peers: [], local: local,
                                                 combined: combined, now: now)
        XCTAssertEqual(single.scope.devices, 1)
        XCTAssertEqual(single.wrapped.total_tokens, 600)
        XCTAssertEqual(single.outputTokens, 300)
    }

    func testHistoricalYearNeverInheritsPresentCounters() throws {
        let local = try usage(600, attributed: 600)
        let payload = WrappedStoryPayload(models: [], wrapped: WrappedData(total_tokens: 20, period: "2025"),
            tool_tokens: ["claude": 20], daily: [.init(date: "2025-12-31", tokens: 20)])
        let peers = [peer("one", usage: try usage(300, attributed: 300),
                          daily: [day("2025-12-31", 50), day("2026-01-01", 300)]),
                     peer("two", usage: try usage(100, attributed: 100))]
        let story = AnnualReviewProjection.make(payload, year: 2025, peers: peers, local: local,
            combined: SyncManager.merge(local: local, peers: peers, now: now), now: now)
        XCTAssertEqual(story.wrapped.total_tokens, 70)
        XCTAssertEqual(story.wrapped.active_days, 1)
        XCTAssertEqual(AnnualPoster.snapshot(story).total, 70)
        XCTAssertEqual(story.scope.devices, 2)
        XCTAssertEqual(story.toolTokens, 20)
        XCTAssertEqual(story.modelTokens, 0)
        XCTAssertEqual(story.wrapped.busiest.tokens, 70)
        XCTAssertTrue(story.slides.contains(.models))
        XCTAssertTrue(story.slides.contains(.tools))
    }

    func testReasoningAndLegacyTotalsAreNotAddedTwice() throws {
        var local = try usage(0, attributed: 0)
        local.openclaw.ranges.year.out = 30
        local.openclaw.ranges.year.reason = 10
        local.prime_agent.ranges.year = TokenUsageRange(in: 20, out: 5, reason: 5)
        local.musecode.ranges.year = TokenUsageRange(out: 30, reason: 10)
        local.codex.ranges.year.out = 20
        local.codex.ranges.year.reason = 5
        local.qoderwork.ranges.year.in = 5
        local.qoderwork.ranges.year.out = 5
        local.pi.ranges.year = TokenUsageRange(tokens: 80)
        let tools = local.dashboardTools(.year)
        XCTAssertEqual(tools["openclaw"]?.total, 30)
        XCTAssertEqual(tools["prime_agent"]?.total, 30)
        XCTAssertEqual(tools["musecode"]?.total, 30)
        XCTAssertEqual(tools["codex"]?.total, 20)
        XCTAssertEqual(tools["qoderwork"]?.total, 10)
        XCTAssertEqual(tools["pi"]?.components, 0)
        XCTAssertEqual(DashboardView.usageTotalTokens(local, .year), 200)
    }

    func testLocalLogWinsOverLastModelAndShorterSnapshot() throws {
        var local = try usage(100, attributed: 70)
        local.qoder.ranges.year.in = 40
        local.codex.ranges.year.out = 60
        let payload = WrappedStoryPayload(models: [
            .init(name: "Opus", tool: "claude", tokens: 100),
            .init(name: "First", tool: "qoder", tokens: 20),
            .init(name: "Second", tool: "qoder", tokens: 20)
        ], wrapped: WrappedData(total_tokens: 200), tool_tokens: ["claude": 100, "qoder_ide": 40, "codex": 60])
        let localStory = AnnualReviewProjection.make(payload, year: 2026, peers: [], local: local,
                                                      combined: nil, now: now)
        XCTAssertEqual(localStory.modelTokens, 140)
        XCTAssertEqual(localStory.models.count, 3)
        XCTAssertEqual(localStory.toolTokens, 200)
        let remote = try usage(0, attributed: 0)
        let peers = [peer("one", usage: local)]
        let combined = SyncManager.merge(local: remote, peers: peers, now: now)
        let merged = AnnualReviewProjection.make(.init(models: [], wrapped: WrappedData()), year: 2026,
                                                peers: peers, local: remote, combined: combined, now: now)
        XCTAssertEqual(merged.toolTokens, 200)
        XCTAssertEqual(merged.modelTokens, 70)
    }
}
