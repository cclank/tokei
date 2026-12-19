import Foundation

@main
struct QuotaHistorySnapshotCheck {
    static func main() {
        let idA = String(repeating: "a", count: 64)
        let idB = String(repeating: "b", count: 64)
        let key = AntigravityHistoryWindow.geminiWeek.rawValue
        let title = AntigravityHistoryWindow.geminiWeek.title
        let accounts = QuotaHistorySnapshot(sortedPoints: [
            QuotaHistoryPoint(timestamp: 0, antigravityRemaining: [key: 35]),
            QuotaHistoryPoint(timestamp: 60, antigravityRemaining: [idA + ":" + key: 90, idB + ":" + key: 10]),
            QuotaHistoryPoint(timestamp: 120, antigravityRemaining: [idA + ":" + key: 80, idB + ":" + key: 5]),
        ])
        precondition(accounts.antigravityIDs == ["", idA, idB])
        func value(_ id: String, _ end: TimeInterval) -> Double? {
            accounts.antigravitySnapshot(for: id).projection(since: .distantPast,
                through: Date(timeIntervalSince1970: end), tool: .antigravity, window: title).latestValues[title]
        }
        precondition(value(idA, 60) == 90 && value(idA, 120) == 80 && value(idA, 60) == 90)
        precondition(value(idB, 120) == 5 && value("", 120) == 35)
        precondition(accounts.antigravitySnapshot(for: idB).points.count == 2)
        // A full week may repeat the same keys in every minute. Keep distinct
        // late arrivals, ignore malformed IDs and never index five-hour windows.
        let idC = String(repeating: "c", count: 64)
        let idD = String(repeating: "d", count: 64)
        let frequent = [idA + ":" + key: 90.0, idB + ":" + key: 15.0,
                        idD + ":antigravity-gemini-5h": 60.0, "bad:" + key: 22.0]
        var weekRows = (0..<10080).map { QuotaHistoryPoint(timestamp: $0 * 60, antigravityRemaining: frequent) }
        weekRows.append(QuotaHistoryPoint(timestamp: 604800, antigravityRemaining: [idC + ":" + key: 47]))
        let accountWeek = QuotaHistorySnapshot(sortedPoints: weekRows)
        precondition(accountWeek.antigravityIDs == [idA, idB, idC])
        precondition(accountWeek.antigravitySnapshot(for: idA).points.count == 10080)
        precondition(accountWeek.antigravitySnapshot(for: idC).points.first?.antigravityRemaining?[key] == 47)
        precondition(accountWeek.antigravitySnapshot(for: idB).points.last?.antigravityRemaining?[key] == 15)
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

        // A single-window scalar reference checks every daily field for sparse and
        // dense provider windows across midnight and the fall clock change.
        let stamps = ["2026-10-31T21:00:00Z", "2026-11-01T04:30:00Z", "2026-11-01T06:30:00Z",
                      "2026-11-02T05:30:00Z", "2026-11-03T17:00:00Z"].map { Int(iso.date(from: $0)!.timeIntervalSince1970) }
        let pools = AntigravityHistoryWindow.allCases
        let readings: [[Double?]] = [[nil, 80, 40], [40, .nan, 60], [20, 75, 0],
                                     [100, 101, nil], [15, 0, 80]]
        let mixed = zip(stamps, readings).map { stamp, values in
            var point = QuotaHistoryPoint(timestamp: stamp)
            var dict = ["unknown-provider-window": 0.0]
            for (pool, value) in zip(pools, values) { dict[pool.rawValue] = value }
            point.antigravityRemaining = dict
            return point
        }
        let mixedRows = QuotaHistoryProjection.dailyConsumption(from: mixed.reversed(), tool: .antigravity, calendar: ny)
        precondition(Set(mixedRows.map(\.window)) == Set(pools.map(\.title)))
        for (index, pool) in pools.enumerated() {
            let scalar = zip(stamps, readings).compactMap { stamp, values -> QuotaHistoryPoint? in
                guard let value = values[index], value.isFinite, (0...100).contains(value) else { return nil }
                return .init(timestamp: stamp, codexWeekRemaining: value)
            }
            let expected = QuotaHistoryProjection.dailyConsumption(from: scalar, tool: .codex, calendar: ny)
            let rows = mixedRows.filter { $0.window == pool.title }
            precondition(rows.map(\.dayStart) == expected.map(\.dayStart) && rows.map(\.consumed) == expected.map(\.consumed))
            precondition(rows.map(\.refills) == expected.map(\.refills) && rows.map(\.isComplete) == expected.map(\.isComplete))
            let curve = QuotaHistoryProjection(points: mixed, tool: .antigravity, selectedWindow: pool.title)
            precondition(curve.points.map(\.timestamp) == scalar.map(\.timestamp))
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
            precondition(curve.chartSeries.map(\.window) == [window.title])
            precondition(curve.latestValues[window.title] == (window == gemini ? 90 : 5))
            precondition(summary.latestRecovery?.remaining == (window == gemini ? 90 : nil))
        }
        let codex = snapshot.projection(since: .distantPast, tool: .codex, window: nil)
        precondition(codex.latestValues == ["周": 60])
        precondition(codex.largestDrop?.id == codex.dropEvents.max(by: { $0.drop < $1.drop })?.id)
        // A recovery that also has new model activity and is the latest minute gets one diamond.
        let overlapping = QuotaHistoryProjection(points: [
            .init(timestamp: 0, claudeFiveHourRemaining: 2, claudeWeekRemaining: 50),
            .init(timestamp: 60, claudeFiveHourRemaining: 100, claudeWeekRemaining: 49,
                  claudeActivity: [.init(model: "Claude", tokenDelta: 1)])
        ], tool: .claude)
        precondition(overlapping.chartSeries.map(\.window) == Array(QuotaHistoryTool.claude.windowNames.prefix(2)))
        precondition(overlapping.chartSeries.map { $0.markers.map(\.kind) } == [[.recovery], [.latest]])
        precondition(overlapping.chartSeries.allSatisfy { $0.markers[0].data.count == 1 })
        precondition(overlapping.hoverSamples.last?.rows.map(\.remaining) == [100, 49])

        let sparse: [QuotaHistoryPoint] = [
            .init(timestamp: 0, claudeWeekRemaining: 3),
            .init(timestamp: 60, claudeFiveHourRemaining: 30),
            .init(timestamp: 120, claudeFiveHourRemaining: 70),
            .init(timestamp: 180, claudeFiveHourRemaining: 100, claudeWeekRemaining: 90),
            .init(timestamp: 240, claudeFiveHourRemaining: 98)
        ]
        let tied = QuotaHistoryProjection.latestRecovery(from: sparse, tool: .claude)
        precondition(tied?.window == "周 · 全部" && tied?.durationMinutes == 3 && tied?.previousRemaining == 3)
        let five = QuotaHistoryProjection.latestRecovery(from: sparse, tool: .claude, selectedWindow: "5 小时")
        precondition(five?.remaining == 100 && five?.previousRemaining == 70)
        precondition(QuotaHistoryProjection.latestRecovery(from: sparse, tool: .codex) == nil)

        let names = [[" A ", "b"], ["B", "a"], ["  "], ["A", "b"], ["A"], [" a "], []]
        let activity = names.enumerated().map { i, names in
            QuotaHistoryPoint(timestamp: i * 60, codexWeekRemaining: 75,
                              codexActivity: names.map { .init(model: $0, tokenDelta: 1) })
        }
        let modelSeries = QuotaHistoryProjection(points: activity, tool: .codex).chartSeries[0]
        precondition(modelSeries.markers.first?.kind == .activity)
        precondition(modelSeries.markers.first?.data.map { Int($0.timestamp.timeIntervalSince1970) } == [0, 180, 240])

        let minutes = 7 * 24 * 60
        let week = (0..<minutes).map { i in
            QuotaHistoryPoint(timestamp: i * 60, codexWeekRemaining: Double(1000 - i % 1000) / 10,
                              codexActivity: [.init(model: "Codex \(i % 3)", tokenDelta: 10)],
                              antigravityRemaining: [gemini.rawValue: Double(100 - i % 101)])
        }
        let dense = QuotaHistoryProjection(points: week, tool: .codex)
        let series = dense.chartSeries[0]
        precondition(series.line.count == minutes && dense.hoverSamples.count == minutes)
        precondition(series.markers.map(\.kind) == [.activity, .latest, .recovery])
        precondition(series.markers.map { $0.data.count } == [minutes - 11, 1, 10])
        let markers = series.markers.flatMap(\.data).sorted { $0.timestamp < $1.timestamp }
        precondition(markers.map(\.timestamp) == series.line.map(\.timestamp))
        precondition(markers.map(\.remaining) == week.map { $0.codexWeekRemaining! })
        let geminiWeek = QuotaHistoryProjection(points: week, tool: .antigravity, selectedWindow: gemini.title)
        let geminiSeries = geminiWeek.chartSeries[0]
        precondition(geminiSeries.line.count == minutes && geminiWeek.hoverSamples.count == minutes)
        precondition(geminiSeries.markers.map(\.kind) == [.latest, .recovery])
        precondition(geminiSeries.markers.map { $0.data.count } == [1, 99])
        print("quota history snapshot checks passed")
    }
}
