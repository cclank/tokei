import Foundation

enum DataLoader {
    static var calls = 0
    static func runScriptRaw(args: [String], timeout: Double) -> (stdoutData: Data, exitCode: Int32, timedOut: Bool) {
        calls += 1
        return (Data(), 1, false)
    }
}

@main
struct QuotaDetailCheck {
    static func main() throws {
        func expect(_ value: @autoclosure () -> Bool, _ label: String) {
            precondition(value(), label)
        }
        let json = #"{"tool":"claude","start":900,"end":1100,"used_pct":25,"tokens":100,"devices":{"synthetic":100},"approx":true,"current":true}"#
        let legacy = try JSONDecoder().decode(QuotaCycle.self, from: Data(json.utf8))
        expect(legacy.window == nil && !legacy.isMonthly, "legacy weekly cycle without window")
        let monthly = try JSONDecoder().decode(QuotaCycle.self, from: Data(String(json.dropLast()).appending(#","window":"month","cost":12.5}"#).utf8))
        expect(monthly.isMonthly && monthly.costLabel == "$12.50", "monthly window preserves cost")
        let monthlyRoundTrip = try JSONDecoder().decode(QuotaCycle.self, from: JSONEncoder().encode(monthly))
        expect(monthlyRoundTrip.window == "month", "monthly window survives cache round trip")
        expect(legacy.cost == nil && legacy.costLabel == nil && legacy.projectedCost == nil, "legacy missing cost")
        let null = try JSONDecoder().decode(QuotaCycle.self, from: Data(String(json.dropLast()).appending(#","cost":null}"#).utf8))
        expect(null.cost == nil, "null cost compatibility")
        var numeric = try JSONDecoder().decode(QuotaCycle.self, from: Data(String(json.dropLast()).appending(#","cost":12.5}"#).utf8))
        expect(numeric.costLabel == "$12.50" && numeric.projectedCost == 50, "scalar cost and projection")
        for invalid in ["true", #""12.5""#, "1e400", "NaN", "Infinity"] {
            let data = Data(String(json.dropLast()).appending(#","cost":"# + invalid + "}").utf8)
            expect((try? JSONDecoder().decode(QuotaCycle.self, from: data)) == nil, "reject invalid cost \(invalid)")
        }
        numeric.cost = 0
        expect(numeric.costLabel == "$0.00" && numeric.projectedCost == nil, "zero remains visible without projection")
        for invalid in [-1.0, Double.nan, Double.infinity] {
            numeric.cost = invalid
            expect(numeric.costLabel == nil && numeric.projectedCost == nil, "no invalid cost display")
        }
        numeric.cost = Double.greatestFiniteMagnitude
        numeric.used_pct = 3
        expect(numeric.projectedCost == nil, "overflowing projection hidden")
        var antigravity = legacy
        antigravity.tool = "antigravity"
        antigravity.window = "week"
        antigravity.window_id = "antigravity-gemini-weekly"
        antigravity.window_title = "Gemini 周"
        antigravity.usage_scope = "local"
        antigravity.cost = 12.5
        antigravity.projection_available = true
        var local = antigravity
        local.tokens = 200_000_000
        local.synced_usage = SyncedAntigravityWeek(
            account_scope: "A", tokens: 800_000_000, cost: 50, devices: ["本机": 200_000_000, "B": 600_000_000],
            used_pct: 20, projection_available: true, partial: false)
        let decodedLocal = try JSONDecoder().decode(QuotaCycle.self, from: JSONEncoder().encode(local))
        let shared = decodedLocal.includingPeers(for: "A")
        expect(shared.projectedTotal == 4_000_000_000 && shared.projectedCost == 250 &&
               shared.deviceBreakdown.count == 2 && shared.usage_scope == "synced", "matched account estimate")
        expect(decodedLocal.includingPeers(for: nil).tokens == 200_000_000 &&
               decodedLocal.includingPeers(for: "B").tokens == 200_000_000, "local and switched accounts")
        var history = QuotaCycleGroup()
        history.add(decodedLocal)
        local.current = false
        history.add(local)
        expect(history.includingPeers(for: "A").peakTokens == 800_000_000 &&
               history.includingPeers(for: nil).peakTokens == 200_000_000, "rescale historical week bars")
        local.current = true
        local.synced_usage = SyncedAntigravityWeek(
            account_scope: "A", tokens: 300, cost: 1, devices: ["本机": 100, "B": 200],
            used_pct: 20, projection_available: true, partial: true)
        let partial = local.includingPeers(for: "A")
        expect(partial.approx && partial.projectedTotal == nil && partial.projectedCost == nil,
               "partial coverage cannot project an account total")
        expect(antigravity.window == "week" && antigravity.projectedTotal == 400,
               "Antigravity uses the same weekly projection as the other tools")
        expect(antigravity.projectedCost == 50, "Antigravity price projection uses the same quota denominator")
        var refilled = antigravity
        refilled.start = 970
        refilled.tokens = 30
        refilled.cost = 2.5
        refilled.inferred_refill = true
        var prior = antigravity
        prior.current = false
        prior.end = refilled.start
        prior.projection_available = false
        let split = try JSONDecoder().decode([QuotaCycle].self, from: JSONEncoder().encode([refilled, prior]))
        let splitGroup = QuotaCycleIndex(split).group(for: "antigravity", window: antigravity.window_id)
        expect(splitGroup?.current?.inferred_refill == true && splitGroup?.current?.projectedTotal == 120 &&
               splitGroup?.current?.projectedCost == 10 && splitGroup?.completed.first?.end == 970 &&
               splitGroup?.completed.first?.inferred_refill == nil, "only post-refill usage drives the estimate")
        var cached = antigravity
        cached.cached_reading_at = 980
        let agRoundTrip = try JSONDecoder().decode(QuotaCycle.self, from: JSONEncoder().encode(cached))
        expect(agRoundTrip.cached_reading_at == 980 && agRoundTrip.used_pct == 25 &&
               agRoundTrip.projectedTotal == nil && agRoundTrip.projectedCost == nil,
               "last confirmed quota retains its timestamp and cannot drive a live forecast")
        expect(agRoundTrip.window_id == antigravity.window_id && agRoundTrip.usage_scope == "local",
               "pool identity and source scope survive cache reload")
        antigravity.projection_available = false
        expect(antigravity.projectedTotal == nil && antigravity.projectedCost == nil,
               "stale or incomplete readings cannot produce a forecast")
        antigravity.projection_available = true
        antigravity.used_pct = 2.99
        expect(antigravity.projectedTotal == 3344, "Antigravity projects immediately below three percent")
        expect(abs((antigravity.projectedCost ?? 0) - 418.0602) < 0.001, "early cost uses the same observed ratio")
        antigravity.used_pct = 0.5
        expect(antigravity.projectedTotal == 20000 && antigravity.projectedCost == 2500,
               "small positive readings produce direct token and cost estimates")
        for invalid in [0.0, -1.0, 101.0, Double.nan, Double.infinity] {
            antigravity.used_pct = invalid
            expect(antigravity.projectedTotal == nil && antigravity.projectedCost == nil,
                   "zero and invalid quota readings never produce nonfinite estimates")
        }
        var otherTool = legacy
        otherTool.used_pct = 2.99
        otherTool.cost = 12.5
        expect(otherTool.projectedTotal == nil && otherTool.projectedCost == nil,
               "existing thresholds for the other tools remain intact")
        antigravity.used_pct = 3
        antigravity.tokens = Int.max
        expect(antigravity.projectedTotal == nil, "large token projection never traps")
        let p = QuotaDetailPayload(daily: [], cycles: [legacy], devices: [], missing: [], now: 1000)
        expect(p.currentCycle(for: "claude", endingAt: 1100, at: 1000) != nil, "matching reset")
        expect(p.currentCycle(for: "claude", endingAt: 1160, at: 1000) != nil, "tolerate positive 60-second drift")
        expect(p.currentCycle(for: "claude", endingAt: 1040, at: 1000) != nil, "tolerate negative 60-second drift")
        expect(p.currentCycle(for: "claude", endingAt: 1220, at: 1000) != nil, "tolerate 120-second boundary")
        expect(p.currentCycle(for: "claude", endingAt: 1221, at: 1000) == nil, "reject more than 120-second drift")
        expect(p.currentCycle(for: "claude", endingAt: 1300, at: 1000) == nil, "reject different reset")
        expect(p.currentCycle(for: "claude", endingAt: 1160, at: 1120) == nil, "expired cycle cannot match a live reset within tolerance")
        expect(p.currentCycle(for: "claude", endingAt: nil, at: 1000) == nil, "missing reset")
        expect(p.currentCycle(for: "claude", endingAt: 1100, at: 1100) == nil, "expired reset")
        expect(p.currentCycle(for: "claude", endingAt: 1100, at: 899) == nil, "future cycle")
        expect(p.currentCycle(for: "codex", endingAt: 1100, at: 1000) == nil, "other tool")
        var early = legacy
        early.current = false
        early.start = 100
        var late = early
        late.start = 200
        late.tokens = 350
        var otherPool = antigravity
        otherPool.window_id = "another"
        otherPool.end = 1350
        let grouped = QuotaDetailPayload(daily: [], cycles: [early, antigravity, late, legacy, otherPool],
                                         devices: [], missing: [], now: 1000)
        var wide = early
        wide.start = Int.min
        wide.end = Int.max
        expect(wide.durationDays.isFinite && !QuotaCycleIndex([wide]).group(for: "claude")!.hasShortWeek,
               "building a group tolerates outlying legacy timestamps")
        let bytes = try JSONEncoder().encode(grouped)
        let wire = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        expect(Set(wire.keys) == ["daily", "cycles", "devices", "missing", "now"], "stable snapshot format")
        let decoded = try JSONDecoder().decode(QuotaDetailPayload.self, from: bytes)
        let group = decoded.cycleIndex.group(for: "claude")!
        expect(decoded.cycleIndex.tools == ["antigravity", "claude"], "provider order")
        expect(group.completed.map(\.start) == [200, 100] && group.current?.start == 900, "sort and current")
        expect(group.peakTokens == 350 && group.hasShortWeek, "history display scale")
        expect(decoded.cycleIndex.antigravityWindows == [antigravity.window_id!, "another"], "pool choices")
        expect(decoded.currentCycle(for: "antigravity", endingAt: 1350, window: "another", at: 1000) != nil,
               "menu bar matches the selected pool")
        expect(decoded.currentCycle(for: "antigravity", endingAt: 1350, window: antigravity.window_id, at: 1000) == nil,
               "another pool cannot supply the reset")

        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let before = try Data(contentsOf: url)
        let restored = QuotaDetailRepository(fileURL: url)
        let deadline = Date().addingTimeInterval(3)
        while restored.payload == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        expect(restored.payload != nil, "asynchronous local snapshot must be delivered")
        expect(restored.payload?.cycles.first?.used_pct == nil,
               "a legacy cached peak is not shown as a current reading")
        expect(restored.payload?.cycles.first?.tokens == 100,
               "restoring the cache keeps recorded usage")
        QuotaDetailRepository.fixtureMode = true
        if CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "no-fixture" {
            QuotaDetailRepository.fixtureURL = nil
            let repository = QuotaDetailRepository.shared
            repository.load()
            repository.load(force: true)
            expect(repository.payload == nil && DataLoader.calls == 0 && !repository.refreshing,
                   "offline shared repository cannot read a synthetic live home cache or collect")
            let after = try Data(contentsOf: url)
            expect(after == before, "no-fixture path never writes")
            print("quota detail checks passed: no-fixture offline isolation")
            return
        }
        QuotaDetailRepository.fixtureURL = url
        let repository = QuotaDetailRepository.shared
        expect(repository.payload != nil, "shared fixture loads")
        repository.load()
        repository.load(force: true)
        expect(DataLoader.calls == 0 && !repository.refreshing, "read-only fixture cannot collect")
        let after = try Data(contentsOf: url)
        expect(after == before, "fixture never overwritten")
        let absent = QuotaDetailRepository(fileURL: url.appendingPathComponent("missing"), readOnly: true)
        absent.load(force: true)
        expect(absent.payload == nil && DataLoader.calls == 0, "absent fixture does not fall back")
        print("quota detail checks passed: optional scalar compatibility, malformed costs, finite display, 120-second live reset matching, read-only repository")
    }
}
