import Foundation

@main struct WrappedDataCheck {
    static func main() throws {
        let old = try JSONDecoder().decode(WrappedData.self, from: Data("""
        {"total_tokens":33800000000,"total_cost":0,"active_days":288,"streak_max":1,"streak_cur":1,
         "busiest":{"date":"","tokens":0},"top_model":{"name":"-","tokens":0},"hours":[],"weekday":[],
         "projects":[],"max_projs_day":0,"night_share":0,"first_day":"","period":"all",
         "achievements":[{"icon":"diamond.fill","title":"百亿先生","desc":"338 亿 token","tint":"gold"}]}
        """.utf8))
        var merged = old
        merged.total_tokens = 101_790_000_000
        merged.active_days = 294
        merged.total_cost = 10_010.99
        merged.streak_max = 30
        merged.busiest.tokens = 1_600_000_000
        merged.weekday = [1, 0, 0, 0, 0, 1, 0]
        merged.rebuildAchievements(sources: [old, WrappedData()], projectsByDay: ["d": ["a", "b", "b", "c"]])
        let rows = Dictionary(uniqueKeysWithValues: merged.achievements.map { ($0.title, $0) })
        precondition(rows["千亿先生"]?.tokens == merged.total_tokens && rows["百亿先生"] == nil)
        precondition(rows["元老"]?.desc == "294 天活跃" && rows["铁人"]?.desc == "连续 30 天")
        precondition(rows["破万刀"]?.desc == "≈$10,010")
        precondition(rows["周末战士"]?.desc == "周末占 50%" && rows["爆肝日"]?.tokens == merged.busiest.tokens)
        precondition(rows["多面手"]?.desc == "单日 3 个项目" && rows.count == 7)
        precondition(old.achievements.first?.title == "百亿先生")
        merged.period = "1d"
        merged.total_tokens = 999_999_999
        merged.active_days = 1
        merged.streak_max = 1
        merged.rebuildAchievements(sources: [], projectsByDay: [:])
        precondition(!merged.achievements.contains { ["元老", "千亿先生", "铁人"].contains($0.title) })
        for (threshold, expected) in [(1_000_000_000, "十亿先生"), (10_000_000_000, "百亿先生"),
                                      (100_000_000_000, "千亿先生"), (1_000_000_000_000, "万亿先生")] {
            merged.total_tokens = threshold
            merged.rebuildAchievements(sources: [], projectsByDay: [:])
            precondition(merged.achievements.first?.title == expected)
            precondition(merged.achievements.filter { $0.tint == "gold" }.count == 1)
        }
    }
}
