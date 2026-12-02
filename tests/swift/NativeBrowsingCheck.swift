import Foundation

@main
struct NativeBrowsingCheck {
    static func checkProjectStream() {
        let rows = Data(String(repeating: "项目", count: 20_000).utf8)
        let ports = Data("{\"/work\":[8000]}\n".utf8)
        let pipe = Pipe()
        let received = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let writer = pipe.fileHandleForWriting
            writer.write(rows.prefix(1))
            writer.write(rows.dropFirst())
            writer.write(Data([0x0A]))
            precondition(received.wait(timeout: .now() + 10) == .success)
            writer.write(ports)
            writer.closeFile()
        }
        var count = 0
        let result = ProjectTrailOutput.readPorts(from: pipe.fileHandleForReading) { first in
            precondition(first == rows)
            count += 1
            received.signal()
        }
        precondition(result == ports && count == 1)
        for suffix in ["", "\n", "\n{}\n"] {
            let pipe = Pipe()
            pipe.fileHandleForWriting.write(Data(("[]" + suffix).utf8))
            pipe.fileHandleForWriting.closeFile()
            var first: Data?
            let tail = ProjectTrailOutput.readPorts(from: pipe.fileHandleForReading) { first = $0 }
            precondition(first == Data("[]".utf8))
            precondition(tail == Data(suffix.dropFirst().utf8))
        }
    }

    static func checkAccountUpdates() {
        let pipe = Pipe()
        let received = DispatchSemaphore(value: 0)
        let update = Data("{\"account\":\"测试\"}".utf8)
        let final = Data(("{\"payload\":\"" + String(repeating: "x", count: 100_000) + "\"}\n").utf8)
        DispatchQueue.global().async {
            let writer = pipe.fileHandleForWriting
            writer.write(Data("antig".utf8))
            writer.write(Data("ravity\t".utf8) + update + Data("\n".utf8))
            precondition(received.wait(timeout: .now() + 10) == .success)
            writer.write(Data("antigravity\t{}\n".utf8) + final)
            writer.closeFile()
        }
        var updates = [Data]()
        let result = UsageRefreshOutput.read(from: pipe.fileHandleForReading) { quota in
            updates.append(quota)
            received.signal()
        }
        precondition(updates == [update, Data("{}".utf8)] && result == final)
        let legacy = Pipe()
        legacy.fileHandleForWriting.write(Data("{}".utf8))
        legacy.fileHandleForWriting.closeFile()
        let snapshot = UsageRefreshOutput.read(from: legacy.fileHandleForReading) { _ in
            preconditionFailure("Legacy collector has no preview")
        }
        precondition(snapshot == Data("{}".utf8))
    }

    static func checkCollectorPipes() {
        let output = Pipe(), errors = Pipe()
        let acknowledged = DispatchSemaphore(value: 0)
        let diagnostic = Data(repeating: 65, count: 1_000_000)
        let json = Data("{\"token\":\"测试\"}".utf8)
        DispatchQueue.global().async {
            errors.fileHandleForWriting.write(diagnostic)
            output.fileHandleForWriting.write(Data("antigravity\t{}\n".utf8))
            precondition(acknowledged.wait(timeout: .now() + 5) == .success)
            output.fileHandleForWriting.write(json)
            output.fileHandleForWriting.closeFile()
            errors.fileHandleForWriting.closeFile()
        }
        let result = CollectorPipeReader.read(stdout: output.fileHandleForReading, stderr: errors.fileHandleForReading) { pipe in
            UsageRefreshOutput.read(from: pipe) { data in
                precondition(data == Data("{}".utf8))
                acknowledged.signal()
            }
        }
        precondition(result.stdout == json && result.stderr == diagnostic)
    }

    static func checkHeatmapGrid() {
        for count in [35, 371] {
            for leading in 0..<7 {
                let dates = Array<String?>(repeating: nil, count: leading) + (0..<count).map { String($0) }
                for rtl in [false, true] {
                    let layout = HeatmapGridLayout(dates: dates, month: count == 35, rightToLeft: rtl)
                    let columns = count / 7 + (leading == 0 ? 0 : 1)
                    precondition(layout.slotCount == columns * 7)
                    precondition(layout.size.width == CGFloat(columns) * layout.cellSize + CGFloat(columns - 1) * layout.gap)
                    precondition(layout.size.height == 7 * layout.cellSize + 6 * layout.gap)
                    let firstX = layout.rect(at: 0).minX
                    precondition(firstX == (rtl ? layout.size.width - layout.cellSize : 0))
                    for index in 0..<layout.slotCount {
                        let rect = layout.rect(at: index)
                        let expected = dates.indices.contains(index) ? dates[index] : nil
                        precondition(layout.date(at: rect.origin) == expected)
                        precondition(layout.date(at: CGPoint(x: rect.midX, y: rect.midY)) == expected)
                        precondition(layout.date(at: CGPoint(x: rect.maxX, y: rect.midY)) == nil)
                        precondition(layout.date(at: CGPoint(x: rect.midX, y: rect.maxY)) == nil)
                    }
                    precondition(layout.date(at: CGPoint(x: -0.5, y: 0)) == nil)
                    precondition(layout.date(at: CGPoint(x: 0, y: -0.5)) == nil)
                }
            }
        }
        let empty = HeatmapGridLayout(dates: [], month: true, rightToLeft: true)
        precondition(empty.size.width == 0 && empty.date(at: .zero) == nil)
        for (tokens, level) in [(0, 0), (1, 1), (14, 1), (15, 2), (34, 2), (35, 3), (59, 3), (60, 4), (120, 4)] {
            precondition(HeatmapGridLayout.level(Double(tokens), maximum: 100) == level)
        }
        precondition(HeatmapGridLayout.level(20, maximum: 0) == 0)
    }

    static func main() {
        checkHeatmapGrid()
        checkAccountUpdates()
        checkCollectorPipes()
        checkProjectStream()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US_POSIX")
        let now = ISO8601DateFormatter().date(from: "2026-11-02T04:30:00Z")! // Nov 1 locally
        let zone = calendar.timeZone
        func runs(_ dates: [String], at stamp: String) -> (Int, Int) {
            DashboardStreak.runs(in: dates, now: ISO8601DateFormatter().date(from: stamp)!, timeZone: zone)
        }
        precondition(runs(["bad", "2026-03-07", "2026-03-08", "2026-03-09"], at: "2026-03-10T03:00:00Z") == (3, 3))
        precondition(runs(["2026-10-31", "2026-11-01", "2026-11-02"], at: "2026-11-04T05:00:00Z") == (3, 0))
        precondition(runs(["2024-02-28", "2024-02-29", "2024-03-01", "2024-03-04"], at: "2024-03-05T12:00:00Z") == (3, 1))
        precondition(runs(["2026-02-30", "2026-03-01bad", "2026-03-03"], at: "2026-03-03T15:00:00Z") == (1, 1))
        precondition(runs(["2026-01-02", "2026-1-1"], at: "2026-01-02T15:00:00Z") == (2, 2))
        precondition(runs([], at: "2026-11-01T00:00:00Z") == (0, 0))
        let stamps = ["2026-11-01", "2026-10-25", "2026-10-18", "bad", "2026-10-17", "2026-11-01"]
        let projects = stamps.enumerated().map { i, date in
            TrailProject(path: "/Work/\(i)", name: i == 1 ? "Café" : "Project",
                         last_active: date, sessions: 1, tokens: 1, cost: 0, top_model: "", tools: [])
        }
        let index = TrailProjectIndex(projects)
        func search(_ q: String = "", pins: Set<String> = [], at time: Date = now) -> TrailProjectIndex.Display {
            index.display(query: q, pins: pins, now: time, calendar: calendar, locale: locale)
        }
        let view = search(pins: ["/Work/3"])
        precondition(view.groups[.pinned]?.map(\.path) == ["/Work/3"])
        precondition(view.groups[.today]?.map(\.path) == ["/Work/0", "/Work/5"])
        precondition(view.groups[.week]?.map(\.path) == ["/Work/1"])
        precondition(view.groups[.earlier]?.map(\.path) == ["/Work/2"])
        precondition(view.groups[.dormant]?.map(\.path) == ["/Work/4"])
        precondition(view.ages["bad"] == nil && view.earliest == "2026-10-17")
        precondition(search("CAFÉ").groups[.week]?.count == 1)
        precondition(search("work/5").groups[.today]?.count == 1)
        precondition(search("missing").groups.isEmpty)
        let later = now.addingTimeInterval(3600)
        precondition(search(at: later).ages["2026-11-01"] == 1)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        precondition(search().ages["2026-11-01"] == 1)
        precondition(TrailProjectIndex([]).display(query: "", pins: []).earliest == "?")

        var chips = ChipFlowLayoutCache(sizes: [CGSize(width: 7, height: 2), CGSize(width: 3, height: 4),
                                               CGSize(width: 15, height: 3)])
        for _ in 0..<2 {
            chips.arrange(width: 12, spacing: 2)
            precondition(chips.height == 9 && chips.origins == [CGPoint(x: 0, y: 1),
                                                                 CGPoint(x: 9, y: 0), CGPoint(x: 0, y: 6)])
        }
        chips.arrange(width: nil, spacing: 2)
        precondition(chips.height == 4 && chips.origins.last == CGPoint(x: 14, y: 0.5))
        chips.arrange(width: 12, spacing: 3)
        precondition(chips.height == 15 && chips.origins.last == CGPoint(x: 0, y: 12))
        chips.arrange(width: 0, spacing: 0)
        precondition(chips.height == 9)
        var empty = ChipFlowLayoutCache(sizes: [])
        empty.arrange(width: nil, spacing: 4)
        precondition(empty.origins.isEmpty && empty.height == 0)

        let grid = DashboardHeatmapDates()
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let year = grid.columns(days: 371, now: now, calendar: calendar, locale: locale)
        let dates = year.compactMap { $0 }
        precondition(dates.count == 371 && Set(dates).count == 371 && dates.last == "2026-11-01")
        precondition(Array(grid.columns(days: 7, now: now, calendar: calendar, locale: locale).suffix(7))
                     == Array(year.suffix(7)))
        _ = grid.columns(days: 35, now: now, calendar: calendar, locale: locale)
        precondition(grid.columns(days: 371, now: now, calendar: calendar, locale: locale) == year)
        precondition(year.count.isMultiple(of: 7), "Sunday ends a Monday-first column")
        precondition(grid.columns(days: 371, now: later, calendar: calendar, locale: locale).last! == "2026-11-02")
        precondition(grid.columns(days: 35, now: now, calendar: calendar, locale: locale).compactMap { $0 }.count == 35)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        precondition(grid.columns(days: 35, now: now, calendar: calendar, locale: locale).last! == "2026-11-02")
    }
}
