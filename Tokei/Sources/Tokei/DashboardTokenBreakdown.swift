import Foundation

/// A range can retain its ledger totals even after its model rows disappear.
/// Keep the four token components independent of model attribution.
struct DashboardTokenBreakdown: Equatable {
    var input = 0
    var output = 0
    var read = 0
    var write = 0
    var components: Int { input + output + read + write }
    var recorded: Int?
    var total: Int { recorded ?? components }

    mutating func add(_ other: DashboardTokenBreakdown) {
        guard other.components == other.total else { return }
        input += other.input
        output += other.output
        read += other.read
        write += other.write
    }
}

extension Usage {
    /// Shared by DashboardView and the annual review. Account-only services
    /// (including Grok Bot) do not participate in device sums.
    func dashboardTools(_ key: RangeKey) -> [String: DashboardTokenBreakdown] {
        typealias Part = DashboardTokenBreakdown
        var result: [String: Part] = [:]
        func put(_ name: String, _ input: Int, _ output: Int, _ read: Int = 0, _ write: Int = 0,
                 recorded: Int? = nil) {
            let part = Part(input: input, output: output, read: read, write: write, recorded: recorded)
            if part.total > 0 { result[name] = part }
        }
        func token(_ name: String, _ r: TokenUsageRange, reasonIncluded: Bool = false) {
            put(name, r.in, r.out + (reasonIncluded ? 0 : r.reason), r.cr, r.cw,
                recorded: r.hasComponents ? nil : r.tokens)
        }
        let c = claude.ranges.get(key)
        put("claude", c.in, c.out, c.cr, c.cw)
        let x = codex.ranges.get(key)
        put("codex", x.in, x.out, x.cached)
        if let r = codex.reserveRanges?.get(key) { put("codex_reserve", r.in, r.out, r.cached) }
        let g = gemini.ranges.get(key)
        put("gemini", g.in, g.out + g.thoughts, g.cached)
        let b = grok.ranges.get(key)
        if b.usage_available { put("grok", b.in, b.out + b.reason, b.cr, b.cw, recorded: b.tokens) }
        let qw = qoderwork.ranges.get(key)
        put("qoderwork", qw.in, qw.out)
        let q = qoder.ranges.get(key)
        put("qoder", q.in, q.out, q.cached)
        let cli = qodercli.ranges.get(key)
        put("qodercli", cli.in, cli.out, cli.cr, cli.cw)
        let cn = qodercliCN.ranges.get(key)
        put("qodercli_cn", cn.in, cn.out, cn.cr, cn.cw)
        let h = hermes.ranges.get(key)
        put("hermes", h.in, h.out + h.reason, h.cr, h.cw)
        let claw = openclaw.ranges.get(key)
        put("openclaw", claw.in, claw.out, claw.cr, claw.cw)
        token("zcode", zcode.ranges.get(key))
        token("mimocode", mimocode.ranges.get(key))
        token("deveco", deveco.ranges.get(key))
        token("pi", pi.ranges.get(key))
        token("prime_agent", prime_agent.ranges.get(key))
        token("workbuddy", workbuddy.ranges.get(key))
        token("workbuddy_ai", workbuddyAI.ranges.get(key))
        token("codebuddy", codebuddy.ranges.get(key))
        token("deepseek_harness", deepseekHarness.ranges.get(key))
        token("opencode", opencode.ranges.get(key))
        token("qwencode", qwencode.ranges.get(key))
        token("kimicode", kimicode.ranges.get(key))
        token("musecode", musecode.ranges.get(key), reasonIncluded: true)
        token("cmdcode", cmdcode.ranges.get(key))
        token("reasonix", reasonix.ranges.get(key))
        token("trae_cli", trae_cli.ranges.get(key))
        token("copilot", copilot.ranges.get(key))
        token("devin", devin.ranges.get(key))
        token("minimax", minimax.ranges.get(key))
        return result
    }
}
