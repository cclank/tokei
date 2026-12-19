import Foundation

// BASELINE reproduces b5a8c7d's ProjectTrailView search/group/footer and dashboard date grid.
// Both executables use the same TrailProject records, queries, day and pins.
@main
struct NativePageBenchmark {
    static func main() {
        let iterations = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 40
        precondition(iterations > 0)
        let now = Date(timeIntervalSince1970: 1_793_577_600)
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let days = (0..<90).map { formatter.string(from: calendar.date(byAdding: .day, value: -$0, to: now)!) }
        let projects = (0..<1024).map { i in
            TrailProject(path: "/Team\(i % 8)/Project\(i)", name: "Toolkit \(i)",
                         last_active: days[(i * 13) % 90], sessions: 1, tokens: 100, cost: 0,
                         top_model: "codex", tools: ["codex"])
        }
        let pins = Set(projects.enumerated().filter { $0.offset.isMultiple(of: 19) }.map { $0.element.path })
        let queries = ["", "TEAM2/", "Toolkit 3", "project9"]
        #if !BASELINE
        let index = TrailProjectIndex(projects)
        let grid = DashboardHeatmapDates()
        #endif

        for scenario in ["project first display", "project search"] {
            measure(scenario, iterations: iterations) { i in
                let q = scenario == "project first display" ? "" : queries[i % queries.count].lowercased()
                #if BASELINE
                let matches = (q.isEmpty ? projects : projects.filter {
                    $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q)
                }).sorted {
                    let a = pins.contains($0.path), b = pins.contains($1.path)
                    return a != b ? a : $0.last_active > $1.last_active
                }
                let today = calendar.startOfDay(for: now)
                let groups = Dictionary(grouping: matches) { p -> TrailProjectIndex.Group in
                    if pins.contains(p.path) { return .pinned }
                    guard let date = formatter.date(from: p.last_active) else { return .dormant }
                    let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 999
                    if age == 0 { return .today }
                    if age <= 7 { return .week }
                    return age <= 14 ? .earlier : .dormant
                }
                let earliest = projects.compactMap { formatter.date(from: $0.last_active) }.min().map(formatter.string(from:))
                #else
                let current = scenario == "project first display" ? TrailProjectIndex(projects) : index
                let display = current.display(query: q, pins: pins, now: now)
                let groups = display.groups
                let earliest: String? = display.earliest
                #endif
                return TrailProjectIndex.Group.allCases.enumerated().reduce(earliest?.utf8.count ?? 0) { sum, item in
                    sum + (item.offset + 1) * (groups[item.element]?.count ?? 0)
                }
            }
        }

        measure("year heatmap dates", iterations: iterations) { _ in
            #if BASELINE
            let start = calendar.date(byAdding: .day, value: -370, to: now)!
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            let offset = (calendar.component(.weekday, from: start) + 5) % 7
            var labels = [String?](repeating: nil, count: offset + 371)
            for i in 0..<371 {
                if let date = calendar.date(byAdding: .day, value: i, to: start) {
                    labels[offset + i] = fmt.string(from: date)
                }
            }
            #else
            let labels = grid.columns(days: 371, now: now)
            #endif
            return labels.count + (labels.last.flatMap { $0 }?.utf8.count ?? 0)
        }

        L10n.forcedLanguage = .en
        let names = (0..<64).map { "codex-model-\($0)" }
        precondition(L("今天") != "今天", "Run with Tokei's localization tables available")
        measure("64 model labels", iterations: iterations) { _ in
            names.reduce(0) { $0 + L10n.data($1).utf8.count }
        }
    }

    static func measure(_ name: String, iterations: Int, _ operation: (Int) -> Int) {
        var samples: [Double] = []
        var checksum = 0
        for i in 0..<(iterations + 5) {
            let start = DispatchTime.now().uptimeNanoseconds
            checksum += operation(i)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            if i >= 5 { samples.append(Double(elapsed) / 1e6) }
        }
        samples.sort()
        let p95 = samples[Int(ceil(Double(iterations) * 0.95)) - 1]
        print("\(name) | P95 \(String(format: "%.5f", p95)) ms | checksum \(checksum)")
    }
}
