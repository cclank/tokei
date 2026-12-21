import Foundation

// Stand-in for the app's lookup: the Chinese source text with its arguments filled in.
func L(_ key: String, _ args: Any...) -> String {
    var text = key
    for arg in args {
        guard let range = text.range(of: "%@") else { break }
        text.replaceSubrange(range, with: "\(arg)")
    }
    return text
}

@main struct WrappedStoryCheck {
    static func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    static func data(models: String, wrapped: String, year: Int = 2026) throws -> WrappedStoryData {
        let payload = try JSONDecoder().decode(
            WrappedStoryPayload.self, from: Data(#"{"models": \#(models), "wrapped": \#(wrapped)}"#.utf8))
        return WrappedStoryData(payload: payload, year: year, isClosed: false, othersName: "其他")
    }

    static let wrapped = """
    {"total_tokens":1000,"total_cost":400,"active_days":292,"streak_max":46,"streak_cur":2,
     "busiest":{"date":"2026-07-21","tokens":300},
     "peak_days":[{"date":"2026-07-21","tokens":300}],
     "top_model":{"name":"Opus","tokens":700},
     "hours":[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,9,1],
     "weekday":[10,40,10,10,10,10,10],
     "projects":[{"name":"alpha","tokens":600,"cost":1},{"name":"beta","tokens":100,"cost":1}],
     "max_projs_day":2,"project_count":12,"project_tokens":1000,"night_share":0,"first_day":"2026-01-01",
     "achievements":[{"icon":"a","title":"铁人","desc":"连续 46 天","tint":"coral"}],"period":"2026"}
    """

    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!

        // The story belongs to the year that is ending, and January still shows it.
        precondition(WrappedStory.year(on: date(2026, 12, 21), calendar: calendar) == 2026)
        precondition(WrappedStory.year(on: date(2027, 1, 15), calendar: calendar) == 2026)
        precondition(WrappedStory.year(on: date(2027, 2, 1), calendar: calendar) == 2027)
        precondition(WrappedStory.isInSeason(on: date(2026, 12, 1), calendar: calendar, environment: [:]))
        precondition(WrappedStory.isInSeason(on: date(2027, 1, 31), calendar: calendar, environment: [:]))
        precondition(!WrappedStory.isInSeason(on: date(2026, 6, 1), calendar: calendar, environment: [:]))
        precondition(WrappedStory.isInSeason(on: date(2026, 6, 1), calendar: calendar,
                                             environment: [WrappedStory.seasonOverrideKey: "1"]))
        precondition(!WrappedStory.isClosed(year: 2026, on: date(2026, 12, 31), calendar: calendar))
        precondition(WrappedStory.isClosed(year: 2026, on: date(2027, 1, 1), calendar: calendar))

        // Tools: both Codex pools are one tool, Grok Bot is left out, the tail folds into "others".
        let models = """
        [{"name":"Opus","cost":12.5,"tool":"claude","in":100,"out":10,"cr":480,"cw":10,"reason":0,"tokens":600},
         {"name":"GPT (Codex)","cost":3,"tool":"codex","in":50,"out":20,"cr":30,"reason":20,"tokens":100},
         {"name":"GPT (Codex Reserve)","tool":"codex_reserve","in":40,"out":10,"cr":50,"tokens":100},
         {"name":"Flash (Gemini)","tool":"gemini","in":90,"out":10,"tokens":100},
         {"name":"Sonnet (Hermes)","tool":"hermes","in":45,"out":5,"tokens":50},
         {"name":"Opus","cost":1.5,"tool":"pi","in":27,"out":3,"tokens":30},
         {"tool":"zcode","in":18,"out":2,"tokens":20},
         {"name":"Grok","tool":"grok_bot","in":9000,"out":9000,"tokens":18000}]
        """
        let story = try data(models: models, wrapped: wrapped)
        precondition(story.tools.map(\.name) == ["Claude Code", "Codex", "Gemini", "Hermes", "其他"])
        precondition(story.tools.map(\.tokens) == [600, 200, 100, 50, 50] && story.toolCount == 6)
        precondition(story.tools.map { $0.share.rounded() } == [60, 20, 10, 5, 5])
        // 370 in, 60 out (Codex reasoning is already inside its output), 560 cache read, 10 cache write.
        let split = story.split!
        precondition([split.input, split.output, split.cacheRead, split.cacheWrite].map { $0.rounded() } == [37, 6, 56, 1])
        precondition(story.peakHour == 22 && story.busiestWeekday == 1 && story.weekendShare?.rounded() == 20)
        precondition(story.daysInYear == 365 && story.attendance.rounded() == 80)
        // Models: the tool suffix is dropped, so one model reached through two tools is counted
        // once. A row without a name falls back to its tool, and Grok Bot is left out.
        precondition(story.models.map(\.name) == ["Opus", "GPT", "Flash", "Sonnet", "ZCode"])
        precondition(story.models.map(\.tokens) == [630, 200, 100, 50, 20])
        // Opus is both the most used and the costliest here, so the remark is about the spread.
        precondition(story.costliestModel?.name == "Opus" && story.costliestModel?.cost == 14)
        // Exactly five models are all listed; a sixth folds the tail into one row.
        let modelRows = story.modelRows { "另外 \($0) 个" }
        precondition(modelRows.map(\.name) == story.models.map(\.name))
        precondition(modelRows.map { $0.share.rounded() } == [63, 20, 10, 5, 2])
        let sixModels = try data(models: """
        [{"name":"a","cost":1,"tool":"pi","tokens":50},{"name":"b","cost":9,"tool":"pi","tokens":20},
         {"name":"c","tool":"pi","tokens":10},{"name":"d","tool":"pi","tokens":10},
         {"name":"e","tool":"pi","tokens":6},{"name":"f","tool":"pi","tokens":4}]
        """, wrapped: wrapped)
        let six = sixModels.modelRows { "另外 \($0) 个" }
        precondition(six.map(\.name) == ["a", "b", "c", "d", "另外 2 个"] && six.map(\.tokens) == [50, 20, 10, 10, 10])
        // The biggest bill can belong to a model that was not used the most, and that gets said.
        precondition(sixModels.costliestModel?.name == "b" && sixModels.costliestModel?.cost == 9)
        precondition(sixModels.note(for: .models) == "b 用得不算最多，账单却最高。品味不便宜。")
        precondition(WrappedStoryData.modelName("GPT-5 (Codex Reserve)") == "GPT-5")
        precondition(WrappedStoryData.modelName("Opus 4 (1M)") == "Opus 4 (1M)")
        precondition(WrappedStoryData.modelName("合成 (Codex)") == "合成 (Codex)")
        precondition(story.note(for: .models) == "Opus 领跑，但你没把鸡蛋放在一个篮子里。")
        precondition(story.coffees == 100 && story.projectCount == 12)
        let rows = story.projectRows { "另外 \($0) 个" }
        precondition(rows.map(\.name) == ["alpha", "beta", "另外 10 个"] && rows.map(\.tokens) == [600, 100, 300])
        precondition(story.slides == WrappedStorySlide.allCases)

        // Remarks follow the numbers.
        precondition(story.note(for: .cover) == "出勤率 80%，比健身房会员卡勤快多了。")
        precondition(story.note(for: .tokens) == "56% 是缓存复用，很环保。")
        precondition(story.note(for: .tools) == "试了 6 个工具，真爱只有一个。")
        precondition(story.note(for: .rhythm) == "别人 22:00 准备睡觉，你打开了终端。")
        precondition(story.note(for: .projects) == "alpha 占了 60%，绝对主角。")
        precondition(story.note(for: .projects, hideProjects: true) == "项目名已隐藏，你自己心里有数。")
        precondition(story.note(for: .achievements) == "解锁 1 个，明年继续。")
        precondition(story.note(for: .summary) == "好年。2027 再来一张？")
        precondition(story.streakNote == "连续 46 天没休息，敬你。" && story.coffeeNote == "= 100 杯咖啡，你还好吗？")

        // A quieter year: one tool, no cache, little output, a short streak, no projects or badges.
        let quiet = try data(models: #"[{"tool":"gemini","in":98,"out":2,"tokens":100}]"#, wrapped: """
        {"total_tokens":100,"total_cost":8,"active_days":36,"streak_max":3,"streak_cur":0,
         "busiest":{"date":"","tokens":0},"top_model":{"name":"-","tokens":0},
         "hours":[0,0,0,0,0,0,5,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],"weekday":[],
         "projects":[],"max_projs_day":0,"night_share":0,"first_day":"","achievements":[],"period":"2024"}
        """, year: 2024)
        precondition(quiet.slides == [.cover, .tokens, .tools, .models, .rhythm, .summary])
        precondition(quiet.models.map(\.name) == ["Gemini"] && quiet.costliestModel == nil)
        precondition(quiet.note(for: .models) == "全年只用一个模型，够专一。")
        precondition(quiet.daysInYear == 366 && quiet.note(for: .cover) == "出勤率 10%，贵精不贵多。")
        precondition(quiet.note(for: .tokens) == "每写 1 个 token，要先读 49 个。")
        precondition(quiet.note(for: .tools) == "从一而终，别无二心。")
        precondition(quiet.note(for: .rhythm) == "06:00 就开工，早起的鸟儿有 token 吃。")
        precondition(quiet.streakNote == nil && quiet.coffeeNote == nil)
        precondition(quiet.busiestWeekday == nil && quiet.weekendShare == nil)

        // No usage at all: nothing to print.
        let empty = try data(models: "[]", wrapped: """
        {"total_tokens":0,"total_cost":0,"active_days":0,"streak_max":0,"streak_cur":0,
         "busiest":{"date":"","tokens":0},"top_model":{"name":"-","tokens":0},"hours":[],"weekday":[],
         "projects":[],"max_projs_day":0,"night_share":0,"first_day":"","achievements":[],"period":"2026"}
        """)
        precondition(empty.slides.isEmpty && empty.tools.isEmpty && empty.models.isEmpty && empty.split == nil)

        // Reasoning is a subset of output on these tools even in rows without a token total.
        for tool in ["codex", "codex_reserve", "openclaw", "musecode"] {
            let sample = try data(models: """
            [{"tool":"\(tool)","in":80,"out":20,"reason":10}]
            """, wrapped: wrapped)
            precondition(sample.tools.first?.tokens == 100 && sample.split?.output == 20)
        }
        let separate = try data(models: #"[{"tool":"gemini","in":80,"out":10,"reason":10}]"#, wrapped: wrapped)
        precondition(separate.split?.output == 20 && separate.tools.first?.tokens == 100)

        // A model table may cover only the live fraction of the retained tool totals.
        var payload = try JSONDecoder().decode(WrappedStoryPayload.self, from: Data("""
        {"tool_tokens":{"claude":10,"copilot":900,"codex":70,"codex_reserve":20},
         "models":[{"name":"Opus","tool":"claude","in":10,"tokens":10}],"wrapped":\(wrapped)}
        """.utf8))
        let archived = WrappedStoryData(payload: payload, year: 2026, isClosed: true, othersName: "其他")
        precondition(archived.tools.map(\.name) == ["GitHub Copilot", "Codex", "Claude Code"])
        precondition(archived.includesCopilot && archived.toolTokens == 1000 && archived.modelTokens == 10)
        precondition(archived.models.first?.share == 1 && archived.note(for: .models) == nil)
        precondition(archived.splitTokens == 10)
        precondition(WrappedStoryData.percentText(0.2) == "<1%" && WrappedStoryData.percentText(99.8) == ">99%")

        payload.tool_tokens = nil
        payload.wrapped.cost_cny = 131
        payload.models = [
            WrappedStoryModelRow(name: "A", cost: 9, cost_cny: 1, tool: "claude", tokens: 500),
            WrappedStoryModelRow(name: "B (OpenCode)", cost: 3, cost_cny: 70, tool: "opencode", tokens: 300),
            WrappedStoryModelRow(name: "B (DeepSeek Harness)", cost_cny: 60, tool: "deepseek_harness", tokens: 200)
        ]
        let mixed = WrappedStoryData(payload: payload, year: 2026, isClosed: false, othersName: "其他")
        precondition(mixed.costliestModel?.name == "A" && mixed.costliestModel?.cost == 9)
        precondition(mixed.costliestCNYModel?.name == "B" && mixed.costliestCNYModel?.cost == 130)
        precondition(mixed.coffeeNote == nil)

        var playback = WrappedStoryPlayback()
        playback.move(8, count: 9)
        playback.toggle()
        playback.toggle()
        precondition(playback.index == 8 && playback.playing && !playback.finished)
        playback.advance(count: 9)
        precondition(playback.index == 8 && !playback.playing && playback.finished)
        playback.toggle()
        precondition(playback.index == 0 && playback.playing)
        playback.move(8, count: 9)
        playback.move(-1, count: 4)
        precondition(playback.index == 2)

        try checkExports()
    }

    static func checkExports() throws {
        let fm = FileManager.default
        let parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: parent) }
        let image = parent.appendingPathComponent("projects.png")
        let original = try WrappedStoryFiles.save(Data([1]), to: image)
        let next = try WrappedStoryFiles.save(Data([2]), to: image)
        let originalData = try Data(contentsOf: original)
        precondition(original != next && originalData == Data([1]))
        let first = try WrappedStoryFiles.saveSet(into: parent, year: 2026) {
            try Data([1]).write(to: $0.appendingPathComponent("6-private.png"))
        }
        let second = try WrappedStoryFiles.saveSet(into: parent, year: 2026) {
            try Data([2]).write(to: $0.appendingPathComponent("7-hidden.png"))
        }
        precondition(first != second)
        let exported = try fm.contentsOfDirectory(atPath: second.path)
        precondition(exported == ["7-hidden.png"])
        let before = try fm.contentsOfDirectory(atPath: parent.path).sorted()
        do {
            _ = try WrappedStoryFiles.saveSet(into: parent, year: 2026) {
                try Data([3]).write(to: $0.appendingPathComponent("unfinished.png"))
                throw CocoaError(.fileWriteUnknown)
            }
            preconditionFailure("A failed batch should not be published")
        } catch CocoaError.fileWriteUnknown {}
        let after = try fm.contentsOfDirectory(atPath: parent.path).sorted()
        precondition(before == after)
    }
}
