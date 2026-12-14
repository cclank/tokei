import AppKit
import SwiftUI

@main
@MainActor
struct CodexTierLedgerCheck {
    static func main() async throws {
        L10n.forcedLanguage = .en
        let json = #"""
        {"name":"GPT-6.3 Astra","model_id":"astra","service_tiers":[
          {"tier":"fast","long_context":true,"requests":147,"cost":82.96,"pin":32,"pout":120,"pcr":1.6,"fallback":false,"threshold":272000},
          {"tier":"fast","long_context":false,"requests":540,"cost":96.34,"pin":16,"pout":80,"pcr":0.8,"fallback":false}]}
        """#
        var model = try JSONDecoder().decode(TokenModelStat.self, from: Data(json.utf8))
        let group = CodexTierGroup(model)!
        let fast = group.rows[0], long = group.rows[1]
        precondition(fast.label == "Fast" && long.label.contains("Long context"))
        precondition(group.share(long) == "147 of 687 requests (21%) · 46% of cost")
        precondition(long.notes.count == 2 && long.notes[0].contains("272K"))
        precondition(long.unit(1.6) == "$1.60" && fast.unit(16) == "$16")
        precondition(fast.unit(0) == "—")
        model.serviceTiers![0].threshold = nil
        precondition(CodexTierGroup(model)!.rows[1].notes.count == 1)
        model.serviceTiers = [fast.tier]
        model.pref = "GPT-5.5"
        let single = CodexTierGroup(model)!
        precondition(single.share(single.rows[0]) == "540 requests · ≈$96.34")
        precondition(single.rows[0].notes[0].contains("GPT-5.5"))
        let unknown = CodexServiceTier(tier: "unknown", long_context: false, fallback: true,
            requests: 0, cost: 12.30, pin: 0, pout: 0, pcr: 0)
        var tiny = CodexServiceTier(tier: "ultrafast", long_context: false, fallback: false,
            requests: 1, cost: 0.004, pin: 24, pout: 120, pcr: 1.2)
        let standard = CodexServiceTier(tier: "standard", long_context: false, fallback: false,
            requests: 7, cost: 0.90, pin: 8, pout: 40, pcr: 0.4)
        model.pref = nil
        model.serviceTiers = [unknown, tiny, long.tier, standard, fast.tier]
        let edge = CodexTierGroup(model)!
        precondition(edge.rows.map(\.tier.tier) == ["standard","fast","fast","ultrafast","unknown"])
        precondition(edge.rows[3].cost == "<$0.01" && edge.rows[4].requests == "—")
        precondition(edge.share(edge.rows[4]) == "6% of cost")
        precondition(edge.rows[4].unit(0) == "—" && edge.rows[4].estimated)
        tiny.requests += 10
        tiny.cost += 1
        precondition(tiny.sameRate(as: edge.rows[3].tier))
        let widths = CodexTierGroup.widths(counts: [1,2,1000,2000], width: 228)
        precondition(widths[0] == 3 && widths[1] == 3 && abs(widths[2] * 2 - widths[3]) < 0.001)
        precondition(abs(widths.reduce(0,+) + 6 - 228) < 0.001)
        precondition(CodexTierGroup.widths(counts: [], width: 228).isEmpty)
        let screen = CGRect(x: -1280, y: 80, width: 1280, height: 780)
        let frame = CGSize(width: 288, height: 165)
        let normal = CodexRatePlacement(row: CGRect(x: -900, y: 450, width: 228, height: 15),
                                        size: frame, screen: screen)
        precondition(!normal.onLeft && normal.frame.minX == -661 && normal.frame.midY == 457.5)
        let flipped = CodexRatePlacement(row: CGRect(x: -242, y: 838, width: 228, height: 15),
                                         size: frame, screen: screen)
        precondition(flipped.onLeft && flipped.frame.maxX == -253 && flipped.frame.maxY == screen.maxY)
        precondition(flipped.arrowY == 14.5)
        let presenter = CodexRatePresenter()
        presenter.hover(fast.id, true)
        precondition(presenter.active == nil)
        try await waitForSelection(fast.id, in: presenter)
        presenter.toggle(fast.id)
        presenter.hover(long.id, true)
        precondition(presenter.active == long.id && presenter.pinned == fast.id)
        presenter.hover(long.id, false)
        precondition(presenter.active == long.id)
        try await waitForSelection(fast.id, in: presenter)
        presenter.disappear(fast.id)
        precondition(presenter.pinned == fast.id)
        presenter.toggle(fast.id)
        precondition(presenter.pinned == nil)
        presenter.focus(long.id, true)
        precondition(presenter.handleKey(36) && presenter.pinned == long.id)
        precondition(presenter.handleKey(49) && presenter.pinned == nil)
        precondition(presenter.handleKey(53) && presenter.active == nil)
        presenter.toggle(long.id)
        presenter.reconcile([fast.id])
        precondition(presenter.pinned == nil && presenter.active == nil)
        presenter.hover(fast.id, true)
        presenter.reset()
        // Reset is a negative check. Give a stale hover time to fire before asserting.
        try await Task.sleep(nanoseconds: 170_000_000)
        precondition(presenter.active == nil && presenter.pinned == nil)
        print("Codex tier ledger checks passed")
    }

    // The hover task may start after this test yields the main actor on a busy runner.
    private static func waitForSelection(
        _ expected: CodexTierID, in presenter: CodexRatePresenter,
        file: StaticString = #file, line: UInt = #line
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while presenter.active != expected {
            precondition(clock.now < deadline, "Timed out waiting for the active tier", file: file, line: line)
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
