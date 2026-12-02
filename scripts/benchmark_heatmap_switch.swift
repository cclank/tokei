import Foundation

// Compile this driver against either revision's DashboardHeatmapDates.swift.
@main
struct HeatmapSwitchBenchmark {
    static func main() throws {
        let cache = DashboardHeatmapDates()
        let now = Date(timeIntervalSince1970: 1_793_577_600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US_POSIX")
        let reference = DashboardHeatmapDates()
        let periods = [35, 371]
        let expected = periods.map { reference.columns(days: $0, now: now, calendar: calendar, locale: locale) }
        if CommandLine.arguments.contains("--dates") {
            FileHandle.standardOutput.write(try JSONEncoder().encode(expected))
            return
        }
        for cold in [true, false] {
            var samples: [Double] = []
            for i in 0..<205 {
                let rangeCache = cold ? DashboardHeatmapDates() : cache
                let start = DispatchTime.now().uptimeNanoseconds
                let month = rangeCache.columns(days: periods[0], now: now, calendar: calendar, locale: locale)
                let year = rangeCache.columns(days: periods[1], now: now, calendar: calendar, locale: locale)
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                precondition(month == expected[0] && year == expected[1])
                if i >= 5 { samples.append(Double(elapsed) / 1_000) }
            }
            samples.sort()
            let label = cold ? "new cache" : "revisit"
            print("\(label) (month + year), P50 \(samples[99]) µs, P95 \(samples[189]) µs")
        }
    }
}
