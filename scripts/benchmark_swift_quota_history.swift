import Foundation

// Build with -O. BASELINE uses the three operations in cce382d's makeFrame().
@main
struct QuotaHistoryBenchmark {
    static func main() {
        let count = 7 * 24 * 60
        let end = 1_793_750_400 // A week spanning the New York fall clock change.
        let points = (0..<count).map { index in
            QuotaHistoryPoint(
                timestamp: end - (count - index - 1) * 60,
                codexWeekRemaining: Double(1000 - index % 1000) / 10,
                codexActivity: [.init(model: "Codex \(index % 3)", tokenDelta: 10)],
                antigravityRemaining: ["antigravity-gemini-weekly": Double(100 - index % 101)]
            )
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let iterations = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 40
        precondition(iterations > 0)
        let compareTools = CommandLine.arguments.contains("--switch-tools")
        for initialTool in compareTools ? [.codex] : [QuotaHistoryTool.codex, .antigravity] {
            let scenarios = CommandLine.arguments.contains("--week")
                ? ["full week"] : (compareTools ? ["tool switch"] : ["new snapshot", "range switch", "same inputs"])
            for scenario in scenarios {
                var times: [Double] = []
                var checksum = 0
                #if !BASELINE
                var snapshot = QuotaHistorySnapshot(sortedPoints: points)
                #endif
                for i in 0..<(iterations + 5) {
                    let tool = compareTools && i.isMultiple(of: 2) ? QuotaHistoryTool.antigravity : initialTool
                    let window = tool == .antigravity ? AntigravityHistoryWindow.geminiWeek.title : nil
                    let hours = scenario == "full week" ? 168 : (scenario == "range switch" && i.isMultiple(of: 2) ? 1 : 24)
                    let start = Date(timeIntervalSince1970: Double(end - hours * 3600 + 1))
                    let t0 = DispatchTime.now().uptimeNanoseconds
                    #if BASELINE
                    let first = points.firstAtOrAfter(Int(start.timeIntervalSince1970))
                    let curve = QuotaHistoryProjection(points: Array(points[first...]), tool: tool, selectedWindow: window)
                    let recovery = QuotaHistoryProjection.latestRecovery(from: points, tool: tool, selectedWindow: window)
                    let daily = QuotaHistoryProjection.dailyConsumption(from: points, tool: tool, calendar: calendar)
                    #else
                    if scenario == "new snapshot" || scenario == "full week" {
                        snapshot = QuotaHistorySnapshot(sortedPoints: points)
                    }
                    let summary = snapshot.fullSummary(tool: tool, window: window, calendar: calendar)
                    let curve = snapshot.projection(since: start, tool: tool, window: window)
                    let recovery = summary.latestRecovery
                    let daily = summary.daily
                    #endif
                    let elapsed = DispatchTime.now().uptimeNanoseconds - t0
                    if i >= 5 { times.append(Double(elapsed) / 1_000_000) }
                    #if BASELINE || PREVIOUS_SERIES
                    checksum += curve.lineData.count + curve.markerData.count
                    #else
                    for series in curve.chartSeries {
                        checksum += series.line.count
                        for group in series.markers { checksum += group.data.count }
                    }
                    #endif
                    checksum += curve.hoverSamples.count
                    checksum += Int(recovery?.remaining ?? 0)
                    for day in daily {
                        checksum += Int((day.consumed * 100).rounded()) + day.refills + (day.isComplete ? 1 : 0)
                    }
                }
                times.sort()
                let p95 = times[Int(ceil(Double(iterations) * 0.95)) - 1]
                if CommandLine.arguments.contains("--timings") {
                    rawTimes("frame", initialTool, times, checksum)
                }
                print("\(initialTool.rawValue) | \(scenario) | P95 \(String(format: "%.4f", p95)) ms | checksum \(checksum)")
            }
        }
        if CommandLine.arguments.contains("--timings") {
            let tool = QuotaHistoryTool.antigravity, window = AntigravityHistoryWindow.geminiWeek.title
            profile("daily", iterations: iterations, operation: {
                QuotaHistoryProjection.dailyConsumption(from: points, tool: tool, calendar: calendar)
            }, checksum: { rows in rows.reduce(0) { $0 + Int(($1.consumed * 100).rounded()) + $1.refills } })
            profile("recovery", iterations: iterations, operation: {
                QuotaHistoryProjection.latestRecovery(from: points, tool: tool, selectedWindow: window)
            }, checksum: { $0.map { Int($0.timestamp.timeIntervalSince1970) } ?? 0 })
            profile("projection", iterations: iterations, operation: {
                QuotaHistoryProjection(points: points, tool: tool, selectedWindow: window)
            }, checksum: { $0.hoverSamples.count + $0.changeEvents.count })
        }
    }

    private static func profile<T>(_ name: String, iterations: Int, operation: () -> T, checksum: (T) -> Int) {
        var times: [Double] = [], sum = 0
        for i in 0..<(iterations + 5) {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = operation()
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if i >= 5 { times.append(Double(elapsed) / 1e6) }
            sum += checksum(result)
        }
        rawTimes(name, .antigravity, times, sum)
    }

    private static func rawTimes(_ name: String, _ tool: QuotaHistoryTool, _ times: [Double], _ checksum: Int) {
        let samples = times.map { String(format: "%.6f", $0) }.joined(separator: ",")
        print("samples|\(tool.rawValue)|\(name)|\(checksum)|\(samples)")
    }
}
