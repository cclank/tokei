import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

@main
struct FmtTimeCheck {
    static func checkLabels(benchmark: Bool) throws {
        try expect(RoutedEstimate.unresolved("路由模型未识别"), "collector label is recognized before translation")
        try expect(RoutedEstimate.unresolved("group/auto"), "unresolved group")
        try expect(!RoutedEstimate.unresolved("GPT-6 Astra"), "priced model")
        try expect(RoutedEstimate.label(0, unresolved: true) == "—", "unknown routes are not free")
        try expect(RoutedEstimate.label(0, unresolved: false) == "$0.00", "known zero is retained")
        try expect(RoutedEstimate.label(0.01, unresolved: true) == "$0.01", "independent search fee")
        try expect(RoutedEstimate.label(0.001, unresolved: true) == "<$0.01", "known sub-cent fee")
        func reference(_ date: Int, _ pattern: String) -> String {
            let formatter = DateFormatter()
            formatter.dateFormat = pattern
            return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
        }
        func referenceCount(_ n: Int) -> String {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.groupingSeparator = ","
            f.usesGroupingSeparator = true
            return f.string(from: NSNumber(value: n)) ?? String(n)
        }

        // Exercise repeated refreshes, DST, negative counts and a timezone change within one process.
        for zone in ["Asia/Shanghai", "America/Los_Angeles", "UTC"] {
            NSTimeZone.default = TimeZone(identifier: zone)!
            for date in [0, 1_730_624_400, 1_792_731_180] {
                try expect(Fmt.reset(date) == reference(date, "MM-dd HH:mm"), "reset label")
                try expect(Fmt.day(date) == reference(date, "MM-dd"), "day label")
            }
            for value in [Int.min, -1234, 0, 12, 234_567_890, Int.max] {
                try expect(Fmt.grouped(value) == referenceCount(value), "grouped label")
            }
        }
        try expect(Fmt.day(nil) == "?" && Fmt.reset(nil) == "?", "missing date")
        if !benchmark { return }
        func labels(cached: Bool) -> [String] {
            (0..<52).flatMap { i -> [String] in
                let start = 1_792_731_180 - i * 604800, end = start + 604800
                return cached ? [Fmt.day(start), Fmt.day(end), Fmt.reset(end), Fmt.grouped(i * 59321)]
                              : [reference(start, "MM-dd"), reference(end, "MM-dd"),
                                 reference(end, "MM-dd HH:mm"), referenceCount(i * 59321)]
            }
        }
        let expected = labels(cached: false)
        var old = [Double](), new = [Double]()
        for i in 0..<105 {
            for cached in [i.isMultiple(of: 2), !i.isMultiple(of: 2)] {
                let start = DispatchTime.now().uptimeNanoseconds
                let actual = labels(cached: cached)
                let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                try expect(actual == expected, "every displayed label matches")
                if i >= 5 {
                    if cached { new.append(ms) } else { old.append(ms) }
                }
            }
        }
        for (name, values) in [("fresh", old), ("reused", new)] {
            let sorted = values.sorted()
            print(String(format: "%@, 52 cycles P50 %.3f ms P95 %.3f ms", name, sorted[49], sorted[94]))
        }
    }

    static func main() throws {
        L10n.forcedLanguage = .zh
        // 2026-10-23 04:53 UTC
        let expiry = 1_792_731_180
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        try expect(Fmt.localTime(expiry) == "10-22 21:53", "到期时间按系统时区显示，不再固定北京时间")
        NSTimeZone.default = TimeZone(identifier: "Asia/Shanghai")!
        try expect(Fmt.localTime(expiry) == "10-23 12:53", "换个时区跟着变")
        try expect(Fmt.localTimeZoneCaption().hasPrefix("本地 · "), "列表上注明是本地时区")

        let now = Date(timeIntervalSince1970: TimeInterval(expiry))
        try expect(Fmt.remaining(expiry, now: now.addingTimeInterval(-(16 * 86400 + 6 * 3600 + 120))) == "16d6h",
                   "十几天后到期按天显示")
        try expect(Fmt.remaining(expiry, now: now.addingTimeInterval(-(26 * 3600 + 5 * 60))) == "26h5m",
                   "两天以内同额度行的写法")
        try expect(Fmt.remaining(expiry, now: now.addingTimeInterval(-30)) == "1m", "不足一分钟也不显示 0m")
        try expect(Fmt.remaining(expiry, now: now.addingTimeInterval(60)) == "已到期", "过了就是已到期")
        try checkLabels(benchmark: CommandLine.arguments.contains("--benchmark"))
        print("fmt time checks passed")
    }
}
