import Foundation

enum DataLoader {
    static func runScriptRaw(args: [String], timeout: Double) -> (stdout: String, stdoutData: Data, exitCode: Int32, timedOut: Bool) {
        fatalError("benchmark uses an in-memory snapshot")
    }
}

@main
struct SubscriptionBenchmark {
    static let tools = ["antigravity", "claude", "codex", "grok"]
    static let windows = ["gemini", "third-party", "argon"]

    static func main() throws {
        var cycles: [QuotaCycle] = []
        for i in 0..<52 {
            for tool in tools {
                for window in tool == "antigravity" ? windows.map({ Optional($0) }) : [nil] {
                    let start = 1_700_000_000 + ((i * 19) % 52) * 604800
                    cycles.append(QuotaCycle(tool: tool, start: start, end: start + (i == 8 ? 3600 : 604800),
                                             used_pct: 50, tokens: i * 101, cost: 1, devices: ["local": i],
                                             approx: false, current: i == 41, window_id: window))
                }
            }
        }
        let payload = QuotaDetailPayload(daily: [], cycles: cycles, devices: [], missing: [], now: 1_700_000_000)
        let encoded = try JSONEncoder().encode(payload)
        try measure("decode snapshot") { i in
            let decoded = try JSONDecoder().decode(QuotaDetailPayload.self, from: encoded)
            return decoded.cycles[i % decoded.cycles.count].tokens
        }
        measure("prepare visible cycle groups") { i in
            let window = windows[i % windows.count]
            #if BASELINE
            let present = Set(payload.cycles.map(\.tool))
            let displayed = tools.filter(present.contains)
            let pools = Set(payload.cycles.filter { $0.tool == "antigravity" }.compactMap(\.window_id))
            #else
            let displayed = payload.cycleIndex.tools
            let pools = payload.cycleIndex.antigravityWindows
            #endif
            var checksum = pools.count
            for tool in displayed {
                let pool = tool == "antigravity" ? window : nil
                #if BASELINE
                let current = payload.cycles.first { $0.tool == tool && $0.current && (pool == nil || $0.window_id == pool) }
                let past = payload.cycles.filter { $0.tool == tool && !$0.current && (pool == nil || $0.window_id == pool) }
                    .sorted { $0.start > $1.start }
                let peak = max(1, past.map(\.tokens).max() ?? 1)
                let uneven = past.contains { !$0.isMonthly && $0.durationDays < 6.5 }
                #else
                let group = payload.cycleIndex.group(for: tool, window: pool)!
                let current = group.current, past = group.completed, peak = group.peakTokens, uneven = group.hasShortWeek
                #endif
                checksum += (current?.tokens ?? 0) + peak + (uneven ? 1 : 0)
                checksum += past.prefix(8).reduce(0) { $0 + $1.tokens }
            }
            return checksum
        }
    }

    static func measure(_ name: String, _ operation: (Int) throws -> Int) rethrows {
        var times: [Double] = []
        var checksum = 0
        for i in 0..<210 {
            let start = DispatchTime.now().uptimeNanoseconds
            checksum += try operation(i)
            if i >= 10 { times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) }
        }
        times.sort()
        print("\(name) | P50 \(String(format: "%.5f", times[99])) | P95 \(String(format: "%.5f", times[189])) ms | \(checksum)")
    }
}
