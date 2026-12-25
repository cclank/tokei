import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct PanelTypographyCheck {
    static func main() throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let suiteName = "com.tokei.tests.typography.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure.assertion("could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        try expect(PanelFontSize.small.scale == 1, "small should preserve current sizes")
        try expect(PanelFontSize.large.scale == 1.12, "large should use the bounded scale")
        try expect(PanelFontSize.large.label == "大", "large should have a user-facing label")
        try expect(PanelFontSize.allCases == [.small, .large], "only two sizes should be exposed")

        // The same instant can be Christmas already on just one of two devices.
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        let la = TimeZone(identifier: "America/Los_Angeles")!
        let iso = ISO8601DateFormatter()
        for year in [2026, 2027] {
            let start = iso.date(from: "\(year)-12-23T16:00:00Z")!
            let end = iso.date(from: "\(year)-12-25T16:00:00Z")!
            try expect(BrandHoliday.on(start.addingTimeInterval(-1), in: shanghai) == nil, "before Christmas Eve")
            try expect(BrandHoliday.on(start, in: shanghai) == .christmas, "start at local midnight")
            try expect(BrandHoliday.on(start, in: la) == nil, "still December 23 in California")
            try expect(BrandHoliday.on(end.addingTimeInterval(-1), in: shanghai) == .christmas, "all of Christmas Day")
            try expect(BrandHoliday.on(end, in: shanghai) == nil, "remove at midnight on December 26")
            try expect(BrandHoliday.on(end, in: la) == .christmas, "still December 25 in California")
        }

        print("panel typography checks passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool,
                               _ message: String) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
