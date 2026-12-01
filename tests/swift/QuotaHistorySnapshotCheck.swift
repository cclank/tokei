import Foundation

@main
struct QuotaHistorySnapshotCheck {
    static func main() {
        let iso = ISO8601DateFormatter()
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        var utc = ny
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        for stamps in [
            ["2026-03-08T04:30:00Z", "2026-03-08T05:30:00Z", "2026-03-09T03:30:00Z", "2026-03-09T04:30:00Z"],
            ["2026-11-01T03:30:00Z", "2026-11-01T04:30:00Z", "2026-11-02T04:30:00Z", "2026-11-02T05:30:00Z"]
        ] {
            let dates = stamps.map { iso.date(from: $0)! }
            let points = zip(dates, [90.0, 80, 60, 50]).map { date, remaining in
                QuotaHistoryPoint(timestamp: Int(date.timeIntervalSince1970), codexWeekRemaining: remaining)
            }
            let snapshot = QuotaHistorySnapshot(sortedPoints: points)
            let local = snapshot.fullSummary(tool: .codex, window: nil, calendar: ny).daily
            precondition(local.map(\.consumed) == [10, 30, 0])
            precondition(local.map(\.isComplete) == [true, true, false])
            let universal = snapshot.fullSummary(tool: .codex, window: nil, calendar: utc).daily
            precondition(universal.map(\.consumed) == [30, 10])
            let shuffled = QuotaHistoryProjection.dailyConsumption(from: points.reversed(), tool: .codex, calendar: ny)
            precondition(shuffled.map(\.id) == local.map(\.id) && shuffled.map(\.consumed) == local.map(\.consumed))
            precondition(snapshot.projection(since: dates[0], tool: .codex, window: nil).points.count == 4)
            precondition(snapshot.projection(since: dates[1], tool: .codex, window: nil).points.count == 3)
            precondition(snapshot.projection(since: dates[1].addingTimeInterval(1), tool: .codex, window: nil).points.count == 2)
            precondition(snapshot.projection(since: dates[3].addingTimeInterval(1), tool: .codex, window: nil).points.isEmpty)
        }

        let gemini = AntigravityHistoryWindow.geminiWeek
        let thirdParty = AntigravityHistoryWindow.thirdPartyWeek
        let samples = [
            QuotaHistoryPoint(timestamp: 0, codexWeekRemaining: 80,
                              antigravityRemaining: [gemini.rawValue: 10, thirdParty.rawValue: 40]),
            QuotaHistoryPoint(timestamp: 60, codexWeekRemaining: 70, antigravityRemaining: [gemini.rawValue: 90]),
            QuotaHistoryPoint(timestamp: 120, codexWeekRemaining: 60, antigravityRemaining: [thirdParty.rawValue: 5])
        ]
        let snapshot = QuotaHistorySnapshot(sortedPoints: samples)
        for window in [gemini, thirdParty, gemini] {
            let summary = snapshot.fullSummary(tool: .antigravity, window: window.title)
            let curve = snapshot.projection(since: .distantPast, tool: .antigravity, window: window.title)
            precondition(curve.points.count == 2 && curve.hoverSamples.count == 2)
            precondition(curve.markerData.allSatisfy { $0.window == window.title })
            precondition(curve.latestValues[window.title] == (window == gemini ? 90 : 5))
            precondition(summary.latestRecovery?.remaining == (window == gemini ? 90 : nil))
        }
        let codex = snapshot.projection(since: .distantPast, tool: .codex, window: nil)
        precondition(codex.latestValues == ["周": 60])
        precondition(codex.largestDrop?.id == codex.dropEvents.max(by: { $0.drop < $1.drop })?.id)
        print("quota history snapshot checks passed")
    }
}
