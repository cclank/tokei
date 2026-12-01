import Foundation

@main
struct NativeBrowsingCheck {
    static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let locale = Locale(identifier: "en_US_POSIX")
        let now = ISO8601DateFormatter().date(from: "2026-11-02T04:30:00Z")! // Nov 1 locally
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

        let grid = DashboardHeatmapDates()
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let year = grid.columns(days: 371, now: now, calendar: calendar, locale: locale)
        let dates = year.compactMap { $0 }
        precondition(dates.count == 371 && Set(dates).count == 371 && dates.last == "2026-11-01")
        precondition(year.count.isMultiple(of: 7), "Sunday ends a Monday-first column")
        precondition(grid.columns(days: 371, now: later, calendar: calendar, locale: locale).last! == "2026-11-02")
        precondition(grid.columns(days: 35, now: now, calendar: calendar, locale: locale).compactMap { $0 }.count == 35)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        precondition(grid.columns(days: 35, now: now, calendar: calendar, locale: locale).last! == "2026-11-02")
    }
}
