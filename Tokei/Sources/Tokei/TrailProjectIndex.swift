import Foundation

struct TrailProject: Codable, Identifiable {
    var path: String
    var name: String
    var last_active: String
    var sessions: Int
    var tokens: Int
    var cost_cny: Double? = nil
    var cost: Double
    var top_model: String
    var tools: [String]
    var ports: [Int]?
    var id: String { path }
}

/// One index per collector result. Only the view queries its date and search caches.
final class TrailProjectIndex {
    enum Group: CaseIterable { case pinned, today, week, earlier, dormant }

    struct Display {
        let groups: [Group: [TrailProject]]
        let ages: [String: Int]
        let earliest: String
    }

    private struct Entry {
        let project: TrailProject
        let name: String
        let path: String
    }

    private let entries: [Entry]
    private let dateStrings: Set<String>
    var count: Int { entries.count }
    private var dates: (day: Date, calendar: Calendar, locale: Locale, ages: [String: Int], earliest: String)?
    private var lastSearch: (query: String, pins: Set<String>, display: Display)?

    init(_ projects: [TrailProject]) {
        entries = projects.sorted { $0.last_active > $1.last_active }.map {
            Entry(project: $0, name: $0.name.lowercased(), path: $0.path.lowercased())
        }
        dateStrings = Set(projects.map(\.last_active))
    }

    func display(query: String, pins: Set<String>, now: Date = Date(),
                 calendar: Calendar = .current, locale: Locale = .current) -> Display {
        let today = calendar.startOfDay(for: now)
        if dates?.day != today || dates?.calendar != calendar || dates?.locale != locale {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            var ages: [String: Int] = [:]
            var first: Date?
            for key in dateStrings {
                guard let date = formatter.date(from: key) else { continue }
                ages[key] = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day
                first = min(first ?? date, date)
            }
            dates = (today, calendar, locale, ages, first.map(formatter.string(from:)) ?? "?")
            lastSearch = nil
        }
        let q = query.lowercased()
        if let lastSearch, lastSearch.query == q, lastSearch.pins == pins { return lastSearch.display }
        let ages = dates?.ages ?? [:]
        var groups: [Group: [TrailProject]] = [:]
        for entry in entries where q.isEmpty || entry.name.contains(q) || entry.path.contains(q) {
            let p = entry.project
            let group: Group
            if pins.contains(p.path) {
                group = .pinned
            } else {
                switch ages[p.last_active] ?? Int.max {
                case 0: group = .today
                case ...7: group = .week
                case 8...14: group = .earlier
                default: group = .dormant
                }
            }
            groups[group, default: []].append(p)
        }
        let result = Display(groups: groups, ages: ages, earliest: dates?.earliest ?? "?")
        lastSearch = (q, pins, result)
        return result
    }
}
