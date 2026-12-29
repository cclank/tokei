import Foundation

/// The year-end story: Wrapped data for one calendar year, laid out as a run of receipt slips.
/// This file holds the data, the insight rules and the wording only, so it can be checked
/// without SwiftUI. Every string that can reach a picture or a caption is produced here, which
/// is what lets the tests prove that hidden names and costs do not leak.
enum WrappedStory {
    /// Opt-in preview for tests and screenshots, independent of the year picker.
    static let seasonOverrideKey = "TOKEI_WRAPPED_STORY"
    static let dismissedYearKey = "wrappedStoryBannerDismissedYear"

    /// The year the story covers. January still belongs to the year that just ended.
    static func year(on date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> Int {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let year = parts.year ?? 0
        return parts.month == 1 ? year - 1 : year
    }

    /// Local calendar days, including January 7. The permanent entry has no cutoff.
    static func isInSeason(on date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian),
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        return parts.month == 12 || (parts.month == 1 && (parts.day ?? 8) <= 7)
            || environment[seasonOverrideKey] == "1"
    }

    /// Opening or dismissing a review acknowledges that review year, including
    /// on a January relaunch. Browsing an archive must not silence another year.
    static func reminderYear(dismissedYear: Int, on date: Date = Date(),
                             calendar: Calendar = Calendar(identifier: .gregorian),
                             environment: [String: String] = ProcessInfo.processInfo.environment) -> Int? {
        guard isInSeason(on: date, calendar: calendar, environment: environment) else { return nil }
        let current = year(on: date, calendar: calendar)
        return current > dismissedYear ? current : nil
    }

    /// True once the story's year is over, which decides the stamp on the cover.
    static func isClosed(year: Int, on date: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        (calendar.dateComponents([.year], from: date).year ?? year) > year
    }

    /// Years offered by the year selector, newest first: every year with usage, and always the
    /// year the story defaults to, so the current year can be opened before it has any data.
    static func selectableYears(_ known: [Int], defaultYear: Int) -> [Int] {
        Array(Set(known.filter { $0 > 2000 } + [defaultYear])).sorted(by: >)
    }

    /// In January the newest data may already be for the new year.
    static func selectedYear(_ picked: Int?, years: [Int], defaultYear: Int = year()) -> Int {
        if let picked, years.contains(picked) { return picked }
        return years.contains(defaultYear) ? defaultYear : (years.first ?? defaultYear)
    }
}

/// One model row of the dashboard payload, reduced to what the story needs.
struct WrappedStoryModelRow: Decodable {
    var name: String? = nil
    var cost: Double? = nil
    var cost_unverified: Bool? = nil
    var cost_cny: Double? = nil
    var tool: String
    var `in`: Int? = nil
    var out: Int? = nil
    var cr: Int? = nil
    var cw: Int? = nil
    var reason: Int? = nil
    var tokens: Int? = nil

    /// Match the collector's model_tokens. In these four tools reasoning is a subset of output.
    var outputTokens: Int {
        let included = ["codex", "codex_reserve", "openclaw", "musecode"].contains(tool)
        return max(0, out ?? 0) + (included ? 0 : max(0, reason ?? 0))
    }
}

/// The dashboard counts cost-only dates as active, even without a token breakdown.
struct WrappedStoryDay: Decodable, Equatable {
    var date: String
    var tokens: Int? = nil
    var total: Double? = nil
}

/// Last year's totals: for the whole year, and through the same local month and day as today.
struct WrappedStoryPreviousYear: Decodable, Equatable {
    var year: Int
    var tokens = 0
    var active_days = 0
    var tokens_to_date = 0
    var active_days_to_date = 0
    var through = ""
    var first_day = ""

    private enum CodingKeys: String, CodingKey {
        case year, tokens, active_days, tokens_to_date, active_days_to_date, through, first_day
    }

    /// Only the year is required: a missing figure is an absent baseline, not a failed story.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        year = try values.decode(Int.self, forKey: .year)
        tokens = try values.decodeIfPresent(Int.self, forKey: .tokens) ?? 0
        active_days = try values.decodeIfPresent(Int.self, forKey: .active_days) ?? 0
        tokens_to_date = try values.decodeIfPresent(Int.self, forKey: .tokens_to_date) ?? 0
        active_days_to_date = try values.decodeIfPresent(Int.self, forKey: .active_days_to_date) ?? 0
        through = try values.decodeIfPresent(String.self, forKey: .through) ?? ""
        first_day = try values.decodeIfPresent(String.self, forKey: .first_day) ?? ""
    }
}

struct WrappedStoryContext: Decodable {
    var today: String? = nil
    var previous_year: WrappedStoryPreviousYear? = nil
}

/// `usage.30s.py --dashboard --period <year>`, read for the story. Everything after `wrapped`
/// is optional, so payloads saved by older versions still open; their newer insights are
/// simply left out.
struct WrappedStoryPayload: Decodable {
    var models: [WrappedStoryModelRow]
    var wrapped: WrappedData
    var tool_tokens: [String: Int]? = nil
    var daily: [WrappedStoryDay]? = nil
    var tool_months: [String: [Int]]? = nil
    var story: WrappedStoryContext? = nil
    var wrapped_years: [Int]? = nil
    var cursor_account_tokens: Int? = nil
}

enum WrappedStorySlide: String, CaseIterable, Identifiable {
    case cover, tokens, tools, models, rhythm, days, months, projects, achievements, summary
    var id: String { rawValue }
}

/// The two pictures a receipt can be saved as. Both are 1080 pixels wide at 3x.
enum WrappedReceiptFormat: String, CaseIterable, Identifiable {
    /// 9:16, 1080 x 1920.
    case story
    /// 4:5, 1080 x 1350.
    case feed

    var id: String { rawValue }
    var width: Double { 360 }
    var height: Double { self == .story ? 640 : 450 }
}

/// What the person has chosen to leave out of pictures and captions, and the picture's shape.
/// Both privacy switches start on for every visit to the story.
struct WrappedStoryOptions: Hashable {
    var hideProjects = true
    var hideCosts = true
    var format: WrappedReceiptFormat = .story
}

/// Display format can carry over. A private look, export permissions and
/// free-form text belong to one visit and one year only.
struct WrappedSharingState {
    var options = WrappedStoryOptions()
    var revealed = false
    var captionDraft: String?
    // The first local look can include a clearly marked, non-printing estimate.
    // An explicit request for the sharing preview must show only shared pixels.
    var showLocalEstimate = true

    // Looking at a private project name must not mark an already shareable
    // dollar amount as private.
    var showsPrivatePrice: Bool { options.hideCosts && (revealed || showLocalEstimate) }

    var shown: WrappedStoryOptions {
        revealed ? WrappedStoryOptions(hideProjects: false, hideCosts: false, format: options.format) : options
    }

    mutating func resetPrivacy() {
        self = WrappedSharingState(options: WrappedStoryOptions(format: options.format))
    }

    mutating func changePrivacy(_ key: WritableKeyPath<WrappedStoryOptions, Bool>) {
        revealed = false
        captionDraft = nil
        if key == \.hideCosts { showLocalEstimate = false }
        options[keyPath: key].toggle()
    }
}

/// Pausing the last slide and finishing the story are different states.
struct WrappedStoryPlayback {
    private(set) var index = 0
    private(set) var finished = false
    var playing = true

    /// Return from the posters by slip identity. The privacy defaults can
    /// remove a money-only page, so an old numerical index is not sufficient.
    static func opening(resume: WrappedStorySlide?, slides: [WrappedStorySlide]) -> Self {
        var state = Self(playing: resume == nil)
        guard let resume, let position = slides.firstIndex(of: resume) else { return state }
        state.jump(to: position, count: slides.count)
        return state
    }

    mutating func move(_ step: Int, count: Int) {
        guard count > 0 else { return }
        let current = min(index, count - 1)
        index = min(max(current + step, 0), count - 1)
        finished = false
    }

    /// Go straight to a slip, e.g. from a thumbnail or the "summary" shortcut.
    mutating func jump(to target: Int, count: Int) {
        guard count > 0 else { return }
        index = min(max(target, 0), count - 1)
        finished = false
    }

    /// A cost-only badge page disappears when the person masks prices.
    /// Preserve the page they were looking at rather than its old number.
    mutating func reconcile(from old: [WrappedStorySlide], to new: [WrappedStorySlide]) {
        guard !new.isEmpty else { return }
        if old.indices.contains(index), let position = new.firstIndex(of: old[index]) {
            index = position
            if position != new.count - 1 { finished = false }
        } else {
            jump(to: index, count: new.count)
        }
    }

    mutating func advance(count: Int) {
        guard count > 0, playing else { return }
        if index < count - 1 {
            move(1, count: count)
        } else {
            finished = true
            playing = false
        }
    }

    mutating func toggle() {
        if finished {
            index = 0
            finished = false
        }
        playing.toggle()
    }
}

/// Numbers every load of a year, so an answer that arrives late (the person has already picked
/// another year) is recognised and dropped instead of replacing the newer selection.
struct WrappedStoryRequests {
    private(set) var latest = 0

    mutating func begin() -> Int {
        latest += 1
        return latest
    }

    func isCurrent(_ request: Int) -> Bool { request == latest }
}

/// An export must never overwrite another image or mix private and redacted sets.
enum WrappedStoryFiles {
    private static func unique(_ url: URL, write: (URL) throws -> Void) throws -> URL {
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var candidate = url
        var number = 1
        while true {
            do {
                try write(candidate)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                number += 1
                let name = "\(stem) \(number)" + (ext.isEmpty ? "" : "." + ext)
                candidate = url.deletingLastPathComponent().appendingPathComponent(name)
            }
        }
    }

    static func save(_ bytes: Data, to url: URL) throws -> URL {
        try unique(url) { try bytes.write(to: $0, options: .withoutOverwriting) }
    }

    static func saveSet(into parent: URL, year: Int, render: (URL) throws -> Void) throws -> URL {
        let fm = FileManager.default
        let staging = parent.appendingPathComponent(".tokei-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try render(staging)
            let folder = parent.appendingPathComponent("Tokei Wrapped \(year)", isDirectory: true)
            return try unique(folder) { try fm.moveItem(at: staging, to: $0) }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}

struct WrappedStoryShare: Identifiable, Equatable {
    var name: String
    var tokens: Int
    /// Percent of the whole, 0...100.
    var share: Double
    var id: String { name }
}

/// How numbers, dates and names are spelled. The app supplies its own formatters; the checks
/// use the plain defaults, so the rules can be tested without the app's language tables.
struct WrappedStoryText {
    var tokens: (Int) -> String = WrappedStoryText.plainTokens
    /// "2026-07-21" as a short month and day.
    var day: (String) -> String = { $0 }
    /// 1...12 as a month name.
    var month: (Int) -> String = { String($0) }
    var model: (String) -> String = { $0 }
    var badgeTitle: (String) -> String = { $0 }
    var badgeDetail: (WrappedAchievement) -> String = { $0.desc }

    static func plainTokens(_ value: Int) -> String {
        let v = Double(value)
        if v >= 1_000_000_000 { return String(format: "%.1fB", v / 1_000_000_000) }
        if v >= 1_000_000 { return String(format: "%.1fM", v / 1_000_000) }
        if v >= 1_000 { return String(format: "%.0fK", v / 1_000) }
        return String(value)
    }
}

// MARK: - Insight values

/// The biggest day measured against a usual one.
struct WrappedDayRatio: Equatable {
    var date: String
    var tokens: Int
    /// Median tokens across the days that had any usage.
    var usual: Double
    var ratio: Double

    func usualText(_ text: WrappedStoryText) -> String {
        if usual < 1000 && usual.rounded() != usual { return String(format: "%.1f", usual) }
        return text.tokens(Int(usual.rounded()))
    }
}

struct WrappedBusiestMonth: Equatable {
    /// 1...12.
    var month: Int
    var tokens: Int
    /// Percent of the selected year's tokens.
    var share: Double
    /// True while that month is still running.
    var toDate: Bool
}

enum WrappedToolEvolution: Equatable {
    /// The leading tool changed between two adjacent months that both have reliable usage.
    case switched(month: Int, from: String, to: String, changes: Int)
    /// One tool led every month that has reliable usage.
    case steady(tool: String, months: Int)
}

struct WrappedYearChange: Equatable {
    var previousYear: Int
    /// Percent change in tokens against the baseline, which is never zero.
    var tokens: Double
    var activeDays: Int
    /// True when a year in progress is compared with the same stretch of last year.
    var toDate: Bool
    /// The last day of the baseline stretch, when `toDate`.
    var through: String
}

/// An earned label for how the year's usage is shaped. See `WrappedStoryData.personality`.
enum WrappedPersonality: String, CaseIterable {
    case nightOwl, earlyBird, weekendWarrior, modelExplorer, toolLoyalist, marathoner, steady
}

/// A single fact that can be the summary's headline, one of its supporting stats, or a line of
/// the caption.
enum WrappedHighlight: String, CaseIterable, Codable, Identifiable {
    case tokens, activeDays, personality, topTool, busiestMonth, dayRatio, cacheReuse, streak
    case yearChange, topModel, projectFocus, output, peakHour, cost
    var id: String { rawValue }
}

struct WrappedHighlightValue: Equatable, Identifiable {
    var id: WrappedHighlight
    var label: String
    var value: String
    /// A first-person sentence for captions and the cover.
    var sentence: String
}

/// What the person picked for the final receipt. `badge` is an achievement title, or empty for
/// no badge.
struct WrappedSummarySelection: Codable, Hashable {
    var headline: WrappedHighlight
    var stats: [WrappedHighlight]
    var badge: String

    /// Replacing one picker should preserve the other stats. Swap two existing
    /// choices rather than inserting and dropping the last choice.
    mutating func setStat(_ value: WrappedHighlight?, at index: Int) {
        guard (0..<3).contains(index) else { return }
        guard let value else {
            if stats.indices.contains(index) { stats.remove(at: index) }
            return
        }
        guard value != headline else { return }
        if let other = stats.firstIndex(of: value) {
            if stats.indices.contains(index) { stats.swapAt(index, other) }
        } else if stats.indices.contains(index) {
            stats[index] = value
        } else {
            stats.append(value)
        }
    }

    mutating func setHeadline(_ value: WrappedHighlight) {
        if let other = stats.firstIndex(of: value) { stats[other] = headline }
        headline = value
    }
}

/// Annual prices and coffee comparisons use the USD subtotal exclusively.
/// Non-USD entries only affect the label and the scope of shared comparisons.
struct AnnualEstimate: Equatable {
    let label: String
    let amount: String
    let comparison: String?
    var lines: [String] { [label, amount, comparison].compactMap { $0 } }

    init?(usd value: Double, partial: Bool = false, forSharing: Bool = false) {
        guard value.isFinite, value > 0 else { return nil }
        let dollars = WrappedStoryData.roundedUSD(value)
        amount = WrappedStoryData.usd(dollars)
        if partial {
            label = forSharing ? L("API 估算小计（部分）") : L("API 美元估价")
        } else {
            label = L("API 估价")
        }
        guard !(forSharing && partial),
              let count = Int(exactly: (dollars / WrappedStoryData.coffeePrice).rounded()) else {
            comparison = nil
            return
        }
        let cups = dollars < WrappedStoryData.coffeePrice ? L("不到 1 杯咖啡")
            : count == 1 ? L("≈ 1 杯咖啡") : L("≈ %@ 杯咖啡", WrappedStoryData.grouped(count))
        comparison = cups + " · " + L("US$4/杯")
    }
}

/// One receipt, as text. The view lays this out for either picture format; nothing else is
/// drawn, so `allText` is everything a viewer of the picture can read.
struct WrappedReceiptPage: Equatable {
    struct Row: Equatable {
        var name: String
        var value: String
        var bold = false
        var circled = false
        /// 0...1 for a bar under the row.
        var bar: Double? = nil
        /// Names of projects and models keep their own spelling.
        var keepNameCase = false
        var keepValueCase = false
    }

    struct Chart: Equatable {
        /// 0...1 per bar.
        var bars: [Double]
        var marked: Int?
        /// Bar index to label. January and midnight are both bar zero.
        var ticks: [Int: String]

        var tickLabels: [String] { bars.indices.compactMap { ticks[$0] } }
    }

    var slide: WrappedStorySlide
    var label: String
    var hero: String
    /// Point size of the hero in the 9:16 picture.
    var heroSize: Double = 92
    var heroKeepCase = false
    /// Small text set beside the hero, e.g. "/ 13".
    var heroSuffix: String? = nil
    var estimate: AnnualEstimate? = nil
    /// The printed sentence under the hero that says what the number is.
    var caption: String? = nil
    var rows: [Row] = []
    var chart: Chart? = nil
    /// The blue margin note.
    var note: String? = nil
    /// Supporting rows under a second rule. The 4:5 picture drops these first.
    var extra: [Row] = []
    /// Small printed disclosures: partial coverage, estimates, the basis of a comparison.
    var caveats: [String] = []
    var stamp: String? = nil
    var footer: String
    /// A ring left by a cup, next to a coffee comparison.
    var coffeeRing = false

    var allText: [String] {
        let headings: [String?] = [label, hero, heroSuffix, caption, note, stamp, footer]
        var lines = headings.compactMap { $0 }
        if let estimate { lines.append(contentsOf: estimate.lines) }
        for row in rows + extra {
            lines.append(row.name)
            lines.append(row.value)
        }
        lines.append(contentsOf: caveats)
        if let chart { lines.append(contentsOf: chart.tickLabels) }
        return lines
    }
}

/// Derived from the active dashboard snapshot. This context is never persisted or synced.
struct WrappedStoryScope {
    var devices = 1
    var split: (input: Int, output: Int, read: Int, write: Int)?
    var partialProjects = false
    var cursorAccount = 0
    var partialDays = false
}

struct WrappedStoryData {
    /// Categories the collector can award (token, cost, streak, single day, projects per day,
    /// focus, breadth, all hours, loop, night, morning, weekend, tenure).
    static let achievementCategories = 13
    static let wordsPerToken = 0.6
    static let wordsInWarAndPeace = 587_287.0
    static let coffeePrice = 4.0
    /// A "usual day" needs at least this many days with usage behind it.
    static let minimumDaysForUsualDay = 14
    /// A month counts towards tool evolution only if it holds at least this share of the year.
    static let minimumMonthShare = 2.0
    /// Badges about money. They are left out, and not counted, when costs are hidden.
    static let costBadges = ["破千刀": "US$1K", "破万刀": "US$10K", "十万刀": "US$100K"] // l10n-ignore

    let year: Int
    let wrapped: WrappedData
    let scope: WrappedStoryScope
    /// Tools by token share, largest first, with small ones folded into one "others" row.
    let tools: [WrappedStoryShare]
    let toolCount: Int
    /// Every model by token share, largest first. Names are as the collector wrote them.
    let models: [WrappedStoryShare]
    /// The model with the largest US dollar bill at API prices. Nil when no model has one.
    let costliestModel: (name: String, cost: Double)?
    let hasNonUSDCost: Bool
    let includesCopilot: Bool
    let includesCursor: Bool
    let modelTokens: Int
    let splitTokens: Int
    let toolTokens: Int
    /// Output tokens across the known breakdown, with reasoning counted once.
    let outputTokens: Int
    /// Percent of tokens by kind: input, output (with reasoning), cache read, cache write.
    let split: (input: Double, output: Double, cacheRead: Double, cacheWrite: Double)?
    let isClosed: Bool
    /// Days with usage, oldest first.
    let days: [WrappedStoryDay]
    let costOnlyDays: [WrappedStoryDay]
    /// Tokens per calendar month, January first. Empty when the payload has no daily rows.
    let months: [Int]
    /// Seven-day bins starting on January 1. Build once per payload so changing
    /// a privacy switch or flipping the roll never reparses a year of dates.
    let weeks: [Int]
    /// Monthly tokens per tool, by display name.
    let toolMonths: [String: [Int]]
    let previousYear: WrappedStoryPreviousYear?
    /// The collector's local date when the payload was built.
    let today: String?
    let knownYears: [Int]

    init(payload: WrappedStoryPayload, year: Int, isClosed: Bool, othersName: String,
         scope: WrappedStoryScope = .init()) {
        self.scope = scope
        self.year = year
        self.isClosed = isClosed
        wrapped = payload.wrapped
        hasNonUSDCost = (payload.wrapped.cost_cny ?? 0) > 0 ||
            payload.models.contains { $0.tool != "grok_bot" && ($0.cost_cny ?? 0) > 0 }

        var byTool: [String: Int] = [:]
        var byModel: [String: (tokens: Int, cost: Double)] = [:]
        var input = 0, output = 0, cacheRead = 0, cacheWrite = 0
        // Grok Bot rows are account-level figures that the Wrapped totals do not include.
        for row in payload.models where row.tool != "grok_bot" {
            let reads = max(0, row.in ?? 0), writes = row.outputTokens
            let cached = max(0, row.cr ?? 0), created = max(0, row.cw ?? 0)
            let tokens = max(0, row.tokens ?? (reads + writes + cached + created))
            guard tokens > 0 else { continue }
            byTool[Self.toolName(row.tool), default: 0] += tokens
            let model = row.name.map(Self.modelName) ?? Self.toolName(row.tool)
            byModel[model, default: (0, 0)].tokens += tokens
            // Only US dollar amounts are ranked. A charge recorded in another currency has no
            // dollar figure for the same usage, and is never converted or relabelled.
            byModel[model, default: (0, 0)].cost += max(0, row.cost ?? 0)
            input += reads
            output += writes
            cacheRead += cached
            cacheWrite += created
        }
        // Per-tool ledger totals survive deletion of the underlying sessions.
        // Older saved payloads only have the model breakdown.
        if let totals = payload.tool_tokens, !totals.isEmpty {
            byTool.removeAll()
            for (key, value) in totals where key != "grok_bot" && value > 0 {
                byTool[Self.toolName(key), default: 0] += value
            }
        }
        includesCopilot = byTool[Self.toolName("copilot")] != nil
        includesCursor = byTool[Self.toolName("cursor")] != nil
        toolTokens = byTool.values.reduce(0, +)
        let toolTotal = max(toolTokens, payload.wrapped.total_tokens)
        let ranked = byTool.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        toolCount = ranked.count
        let listed = ranked.count == 5 ? 5 : 4
        var rows = ranked.prefix(listed).map {
            WrappedStoryShare(name: $0.key, tokens: $0.value, share: Self.percent($0.value, of: toolTotal))
        }
        let rest = ranked.dropFirst(listed).reduce(0) { $0 + $1.value }
        if rest > 0 {
            rows.append(WrappedStoryShare(name: othersName, tokens: rest, share: Self.percent(rest, of: toolTotal)))
        }
        tools = rows

        modelTokens = byModel.values.reduce(0) { $0 + $1.tokens }
        let modelTotal = max(modelTokens, payload.wrapped.total_tokens)
        models = byModel
            .sorted { $0.value.tokens != $1.value.tokens ? $0.value.tokens > $1.value.tokens : $0.key < $1.key }
            .map { WrappedStoryShare(name: $0.key, tokens: $0.value.tokens,
                                     share: Self.percent($0.value.tokens, of: modelTotal)) }
        // Archived ledger totals can outlive individual model rows. Only name
        // a winner when both the tokens and the rounded model charges reconcile.
        let modelCost = byModel.values.reduce(0.0) { $0 + $1.cost }
        let roundingTolerance = 0.005 * Double(payload.models.count + 1)
        if !hasNonUSDCost, !payload.models.contains(where: { $0.cost_unverified == true }),
           modelTokens == payload.wrapped.total_tokens, payload.wrapped.total_cost > 0,
           abs(modelCost - payload.wrapped.total_cost) <= roundingTolerance {
            costliestModel = byModel.filter { $0.value.cost > 0 }
                .max { $0.value.cost != $1.value.cost ? $0.value.cost < $1.value.cost : $0.key > $1.key }
                .map { ($0.key, $0.value.cost) }
        } else {
            costliestModel = nil
        }

        if let totals = scope.split {
            input = totals.input
            output = totals.output
            cacheRead = totals.read
            cacheWrite = totals.write
        }
        outputTokens = output
        splitTokens = input + output + cacheRead + cacheWrite
        let splitTotal = splitTokens
        split = splitTotal > 0
            ? (Self.percent(input, of: splitTotal), Self.percent(output, of: splitTotal),
               Self.percent(cacheRead, of: splitTotal), Self.percent(cacheWrite, of: splitTotal))
            : nil

        // Only days inside the selected local Gregorian year count, whatever the payload holds.
        let prefix = String(format: "%04d-", year)
        costOnlyDays = (payload.daily ?? []).filter { day in
            (day.tokens ?? 0) == 0 && (day.total ?? 0) > 0 && day.date.hasPrefix(prefix)
        }
        days = (payload.daily ?? [])
            .filter { ($0.tokens ?? 0) > 0 && $0.date.count == 10 && $0.date.hasPrefix(prefix) }
            .sorted { $0.date < $1.date }
        var monthly = Array(repeating: 0, count: 12)
        var weekly = Array(repeating: 0, count: 53)
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        for day in days {
            if let month = Int(day.date.dropFirst(5).prefix(2)), (1...12).contains(month) {
                monthly[month - 1] += day.tokens ?? 0
                guard day.date.dropFirst(7).first == "-", let date = Int(day.date.suffix(2)),
                      (1...lengths[month - 1]).contains(date) else { continue }
                let offset = lengths.prefix(month - 1).reduce(0, +) + date - 1
                weekly[offset / 7] += day.tokens ?? 0
            }
        }
        months = days.isEmpty ? [] : monthly
        let dated = weekly.reduce(0, +)
        weeks = dated == payload.wrapped.total_tokens || (scope.partialDays && dated < payload.wrapped.total_tokens)
            ? weekly : []
        var perTool: [String: [Int]] = [:]
        for (key, values) in payload.tool_months ?? [:] where key != "grok_bot" && values.count == 12 {
            let name = Self.toolName(key)
            var merged = perTool[name] ?? Array(repeating: 0, count: 12)
            for month in 0..<12 { merged[month] += max(0, values[month]) }
            perTool[name] = merged
        }
        toolMonths = perTool
        previousYear = payload.story?.previous_year
        today = payload.story?.today
        knownYears = payload.wrapped_years ?? []
    }

    // MARK: - Derived figures

    var daysInYear: Int {
        (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 366 : 365
    }

    /// Share of the year's days with any activity, 0...100.
    var attendance: Double { Self.percent(wrapped.active_days, of: daysInYear) }

    /// Models by token share: the top four, then one row for everything else. Five models are
    /// simply listed, so the last row never reads "1 others".
    var modelsListed: Int { models.count == 5 ? 5 : min(models.count, 4) }

    func modelRows(othersName: (Int) -> String) -> [WrappedStoryShare] {
        let listed = modelsListed
        var rows = Array(models.prefix(listed))
        let rest = models.dropFirst(listed)
        let tokens = rest.reduce(0) { $0 + $1.tokens }
        if tokens > 0 {
            rows.append(WrappedStoryShare(name: othersName(rest.count), tokens: tokens,
                                          share: rest.reduce(0) { $0 + $1.share }))
        }
        return rows
    }

    var peakHour: Int? {
        guard wrapped.hours.count == 24, let most = wrapped.hours.max(), most > 0 else { return nil }
        return wrapped.hours.firstIndex(of: most)
    }

    var timedTokens: Int { wrapped.hours.reduce(0, +) }

    /// 0 is Monday, matching the collector's weekday buckets.
    var busiestWeekday: Int? {
        guard wrapped.weekday.count == 7, let most = wrapped.weekday.max(), most > 0 else { return nil }
        return wrapped.weekday.firstIndex(of: most)
    }

    var weekendShare: Double? {
        guard wrapped.weekday.count == 7 else { return nil }
        let total = wrapped.weekday.reduce(0, +)
        return total > 0 ? Self.percent(wrapped.weekday[5] + wrapped.weekday[6], of: total) : nil
    }

    /// Share of tokens recorded from 22:00 to 04:59. It describes when tokens were used, which
    /// with automated agents says nothing about when anyone was awake.
    var lateShare: Double? {
        guard wrapped.hours.count == 24 else { return nil }
        let total = wrapped.hours.reduce(0, +)
        let late = [22, 23, 0, 1, 2, 3, 4].reduce(0) { $0 + wrapped.hours[$1] }
        return total > 0 ? Self.percent(late, of: total) : nil
    }

    /// Share of tokens recorded from 05:00 to 08:59.
    var earlyShare: Double? {
        guard wrapped.hours.count == 24 else { return nil }
        let total = wrapped.hours.reduce(0, +)
        return total > 0 ? Self.percent(wrapped.hours[5...8].reduce(0, +), of: total) : nil
    }

    var words: Double { Double(outputTokens) * Self.wordsPerToken }
    var copiesOfWarAndPeace: Int { Int((words / Self.wordsInWarAndPeace).rounded()) }

    /// How many projects get a row of their own: four, or all five when there are exactly five,
    /// so the last row never reads "1 others".
    var projectsListed: Int {
        min(wrapped.projects.count, projectCount == 5 ? 5 : 4)
    }

    /// Tokens attributed to any project, including the long tail the payload does not list.
    var projectTokens: Int {
        max(wrapped.project_tokens ?? 0, wrapped.projects.reduce(0) { $0 + $1.tokens })
    }

    /// Projects by token share: the top ones, then one row for everything else.
    func projectRows(othersName: (Int) -> String) -> [WrappedStoryShare] {
        let listed = wrapped.projects.prefix(projectsListed)
        let total = projectTokens
        guard total > 0 else { return [] }
        var rows = listed.map { WrappedStoryShare(name: $0.name, tokens: $0.tokens, share: Self.percent($0.tokens, of: total)) }
        let rest = total - listed.reduce(0) { $0 + $1.tokens }
        let others = (scope.partialProjects ? wrapped.projects.count : projectCount) - listed.count
        if rest > 0, others > 0 {
            rows.append(WrappedStoryShare(name: othersName(others), tokens: rest, share: Self.percent(rest, of: total)))
        }
        return rows
    }

    var projectCount: Int { max(wrapped.project_count ?? 0, wrapped.projects.count) }

    /// Old snapshots can contain only the first eight projects. Without a
    /// denominator or proof the list is complete, show absolute counts only.
    var hasProjectTotal: Bool {
        !scope.partialProjects && ((wrapped.project_tokens ?? 0) > 0 || wrapped.project_count == wrapped.projects.count)
    }

    /// Slides that have something to show, in story order.
    var slides: [WrappedStorySlide] {
        guard wrapped.total_tokens > 0 else { return [] }
        return WrappedStorySlide.allCases.filter { slide in
            switch slide {
            case .cover, .tokens, .summary: return true
            case .tools: return !tools.isEmpty || scope.devices > 1
            case .models: return !models.isEmpty || scope.devices > 1
            case .rhythm: return peakHour != nil || personality.kind != .steady
            case .days: return !(wrapped.peak_days ?? []).isEmpty || !days.isEmpty
            case .months: return busiestMonth != nil
            case .projects: return !wrapped.projects.isEmpty && projectTokens > 0
            case .achievements: return !wrapped.achievements.isEmpty
            }
        }
    }

    // MARK: - Insights

    static func activeDayMedian(_ values: [Int]) -> Double? {
        guard values.count >= minimumDaysForUsualDay else { return nil }
        let sorted = values.sorted()
        return (Double(sorted[(sorted.count - 1) / 2]) + Double(sorted[sorted.count / 2])) / 2
    }

    /// Biggest day against the usual one: peak daily tokens over the median of the days that
    /// had usage. Skipped for short histories, where a median says little.
    var dayRatio: WrappedDayRatio? {
        guard let usual = Self.activeDayMedian(days.compactMap(\.tokens)) else { return nil }
        // Ties go to the earliest day.
        guard usual > 0, let peak = days.max(by: { ($0.tokens ?? 0, $1.date) < ($1.tokens ?? 0, $0.date) }),
              let tokens = peak.tokens else { return nil }
        return WrappedDayRatio(date: peak.date, tokens: tokens, usual: usual, ratio: Double(tokens) / usual)
    }

    /// The month with the most tokens. Ties go to the earlier month.
    var busiestMonth: WrappedBusiestMonth? {
        guard months.count == 12, let most = months.max(), most > 0,
              let index = months.firstIndex(of: most) else { return nil }
        let running = !isClosed && today.map { $0.hasPrefix(String(format: "%04d-%02d", year, index + 1)) } == true
        let denominator = scope.partialDays ? wrapped.total_tokens : months.reduce(0, +)
        return WrappedBusiestMonth(month: index + 1, tokens: most,
                                   share: Self.percent(most, of: denominator), toDate: running)
    }

    /// When the leading tool changed, from monthly totals per tool. A month takes part only if
    /// it has a reliable amount of usage and one tool clearly ahead; a change is only claimed
    /// between two such months that are next to each other on the calendar. The annual ranking
    /// alone never establishes a switch.
    var toolEvolution: WrappedToolEvolution? {
        let total = toolMonths.values.reduce(0) { $0 + $1.reduce(0, +) }
        guard total > 0 else { return nil }
        var leaders: [Int: String] = [:]
        for month in 0..<12 {
            let counts: [(String, Int)] = toolMonths.map { ($0.key, $0.value[month]) }
            var ranked = counts.filter { $0.1 > 0 }
            ranked.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            let monthTotal = ranked.reduce(0) { $0 + $1.1 }
            guard Self.percent(monthTotal, of: total) >= Self.minimumMonthShare, let first = ranked.first else { continue }
            if ranked.count > 1, ranked[1].1 == first.1 { continue }  // a tie has no leader
            leaders[month] = first.0
        }
        var changes: [(month: Int, from: String, to: String)] = []
        for month in 1..<12 {
            if let before = leaders[month - 1], let after = leaders[month], before != after {
                changes.append((month + 1, before, after))
            }
        }
        if let last = changes.last {
            return .switched(month: last.month, from: last.from, to: last.to, changes: changes.count)
        }
        let distinct = Set(leaders.values)
        if leaders.count >= 2, distinct.count == 1, let tool = distinct.first,
           let start = leaders.keys.min(), let end = leaders.keys.max(), end - start + 1 == leaders.count {
            return .steady(tool: tool, months: leaders.count)
        }
        return nil
    }

    /// Cache-read share of the tokens whose breakdown is known.
    var cacheReuse: Double? {
        guard let split, split.cacheRead > 0 else { return nil }
        return split.cacheRead
    }

    /// The top two projects' share of all project-attributed tokens.
    var projectFocus: (share: Double, projects: Int)? {
        let total = projectTokens
        guard hasProjectTotal, total > 0, !wrapped.projects.isEmpty else { return nil }
        let top = wrapped.projects.prefix(2).reduce(0) { $0 + $1.tokens }
        guard wrapped.projects.count > 1 || top == total else { return nil }
        return (min(100, Self.percent(top, of: total)), wrapped.projects.count == 1 ? 1 : projectCount)
    }

    /// This year against last year. A finished year is compared with the whole of the one
    /// before; a year in progress with the same stretch of last year. Without a baseline there
    /// is no comparison at all, so missing history is never shown as zero growth.
    var yearChange: WrappedYearChange? {
        guard let previous = previousYear, previous.year == year - 1, wrapped.total_tokens > 0 else { return nil }
        let toDate = !isClosed
        let baseTokens = toDate ? previous.tokens_to_date : previous.tokens
        let baseDays = toDate ? previous.active_days_to_date : previous.active_days
        guard baseTokens > 0, baseDays > 0, wrapped.active_days > 0,
              previous.first_day.hasPrefix("\(previous.year)-01-") else { return nil }
        if toDate {
            guard let today, today.hasPrefix("\(year)-"), today.count == 10 else { return nil }
            let suffix = today.suffix(5)
            let end = suffix == "02-29" ? "02-28" : String(suffix)
            guard previous.through == "\(previous.year)-\(end)", previous.first_day <= previous.through else { return nil }
        }
        let change = (Double(wrapped.total_tokens) - Double(baseTokens)) / Double(baseTokens) * 100
        return WrappedYearChange(
            previousYear: previous.year, tokens: change, activeDays: wrapped.active_days - baseDays,
            toDate: toDate, through: previous.through)
    }

    /// An earned label. Each candidate has a threshold; the one furthest past its threshold
    /// wins, ties go to the order below, and a year that crosses none of them is "steady".
    ///
    /// - night owl: 30% or more of tokens between 22:00 and 04:59
    /// - early bird: 12% or more between 05:00 and 08:59 (the achievement's rule)
    /// - weekend warrior: 30% or more at weekends (the achievement's rule)
    /// - model explorer: 8 or more models
    /// - tool loyalist: one tool with 80% or more of all tokens
    /// - marathoner: a streak of 30 days or more (the "iron" achievement's rule)
    var personality: (kind: WrappedPersonality, stat: Double) {
        let fullTools = toolTokens >= wrapped.total_tokens
        let candidates: [(WrappedPersonality, Double, Double)] = [
            (.nightOwl, timedTokens == wrapped.total_tokens ? lateShare ?? 0 : 0, 30),
            (.earlyBird, timedTokens == wrapped.total_tokens ? earlyShare ?? 0 : 0, 12),
            (.weekendWarrior, scope.devices == 1 || wrapped.weekday.reduce(0, +) == wrapped.total_tokens
                ? weekendShare ?? 0 : 0, 30),
            (.modelExplorer, Double(models.count), 8),
            (.toolLoyalist, fullTools ? (tools.first?.share ?? 0) : 0, 80),
            (.marathoner, Double(wrapped.streak_max), 30),
        ]
        var best: (WrappedPersonality, Double, Double)? = nil
        for candidate in candidates where candidate.1 >= candidate.2 {
            if best == nil || candidate.1 / candidate.2 > best!.1 / best!.2 { best = candidate }
        }
        return best.map { ($0.0, $0.1) } ?? (.steady, attendance)
    }

    // MARK: - Money

    /// The year's cost in US dollars at API prices, or nil when there is no dollar figure.
    /// `partial` means some usage was charged in another currency with no dollar amount recorded
    /// for it. Those charges are left out, never converted, and the dollar figure is a subtotal.
    var usd: (total: Double, partial: Bool)? {
        wrapped.total_cost > 0 ? (wrapped.total_cost, hasNonUSDCost) : nil
    }

    /// Usage was charged, but none of it has a dollar figure. A zero would be false.
    var costUnavailable: Bool { wrapped.total_cost <= 0 && hasNonUSDCost }

    var personalEstimate: AnnualEstimate? {
        AnnualEstimate(usd: wrapped.total_cost, partial: hasNonUSDCost)
    }

    /// Rankings and comparisons need the whole bill in one currency.
    func comparesCosts(_ options: WrappedStoryOptions) -> Bool {
        !options.hideCosts && usd?.partial == false
    }

    /// Use the displayed cents for comparisons, including merged device totals
    /// that still have sub-cent precision. Keep tiny charges for the <US$0.01 label.
    static func roundedUSD(_ value: Double) -> Double {
        guard value >= 0.005, value < 1e14, var decimal = Decimal(string: String(value)) else { return value }
        var cents = Decimal()
        NSDecimalRound(&cents, &decimal, 2, .plain)
        return NSDecimalNumber(decimal: cents).doubleValue
    }

    /// Every amount in Wrapped is written this way, in every language and region.
    static func usd(_ value: Double) -> String {
        if value > 0, value < 0.005 { return "<US$0.01" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.roundingMode = .halfUp
        return "US$" + (formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value))
    }

    /// Badges that may be shown. With costs hidden the money badges are gone, and so is their
    /// category, so the count gives nothing away.
    func achievements(_ options: WrappedStoryOptions) -> [WrappedAchievement] {
        comparesCosts(options) ? wrapped.achievements : wrapped.achievements.filter { Self.costBadges[$0.title] == nil }
    }

    func achievementCategories(_ options: WrappedStoryOptions) -> Int {
        Self.achievementCategories - (options.hideCosts || hasNonUSDCost ? 1 : 0)
    }

    // MARK: - Helpers

    static func percent(_ part: Int, of whole: Int) -> Double {
        whole > 0 ? Double(part) / Double(whole) * 100 : 0
    }

    /// "79%" for any language; the sign travels with the number so templates stay free of bare "%".
    static func percentText(_ value: Double) -> String {
        if value > 0, value < 0.5 { return "<1%" }
        if value >= 99.5, value < 100 { return ">99%" }
        return "\(Int(value.rounded()))%"
    }

    /// Keep the compact multiplication sign in headlines. Localize the unit in sentences.
    static func timesText(_ ratio: Double, inSentence: Bool = false) -> String {
        let value = ratio >= 100 ? grouped(Int(ratio.rounded())) : String(format: "%.1f", ratio)
        return inSentence ? L("%@×", value) : value + "×"
    }

    /// "+212%" or "−18%".
    static func changeText(_ percent: Double) -> String {
        if percent == 0 { return "0%" }
        return (percent > 0 ? "+" : "−") + percentText(abs(percent))
    }

    static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func hourText(_ hour: Int) -> String { String(format: "%02d:00", hour) }

    /// "A", "B", ... for projects whose names are hidden.
    static func maskedProject(_ index: Int) -> String {
        L("匿名项目 %@", String(UnicodeScalar(UInt8(65 + min(index, 25)))))
    }

    /// Tool labels the collector appends to model names, as in "GPT-5 (Codex)".
    private static let modelSuffixes: Set<String> = [
        "Codex", "Codex Reserve", "Command Code", "Reasonix", "TRAE Code CLI", "Gemini", "Grok Build", "Hermes", "Kimi Code", "Muse Code",
        "OpenClaw", "OpenCode", "Pi", "Prime Agent", "Qoder", "QoderWork", "Qwen Code", "Qoder CLI", "Qoder CN",
        "ZCode", "MiMoCode", "DevEco Code", "Devin", "MiniMax Code", "WorkBuddy", "WorkBuddy Intl.", "CodeBuddy",
        "DeepSeek Harness", "GitHub Copilot", "Cursor", "Grok Build CLI",
    ]

    /// The model itself, without the tool it was used through, so that one model reached from
    /// two tools counts once. Placeholder names such as "合成 (Codex)" are left whole, since
    /// the app translates them as written.
    static func modelName(_ raw: String) -> String {
        guard raw.hasSuffix(")"), let open = raw.range(of: " (", options: .backwards) else { return raw }
        let base = String(raw[..<open.lowerBound])
        let suffix = String(raw[open.upperBound...].dropLast())
        let placeholder = base.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) }
        return base.isEmpty || placeholder || !modelSuffixes.contains(suffix) ? raw : base
    }

    static func toolName(_ key: String) -> String {
        switch key {
        case "claude": return "Claude Code"
        case "codex", "codex_reserve": return "Codex"
        case "gemini": return "Gemini"
        case "cursor": return L("Grok Build 账号")
        case "antigravity": return "Antigravity"
        case "grok": return "Grok Build CLI"
        case "hermes": return "Hermes"
        case "openclaw": return "OpenClaw"
        case "opencode": return "OpenCode"
        case "zcode": return "ZCode"
        case "mimocode": return "MiMoCode"
        case "deveco": return "DevEco Code"
        case "devin": return "Devin"
        case "minimax": return "MiniMax Code"
        case "qwencode": return "Qwen Code"
        case "kimicode": return "Kimi Code"
        case "musecode": return "Muse Code"
        case "cmdcode": return "Command Code"
        case "reasonix": return "Reasonix"
        case "trae_cli": return "TRAE Code CLI"
        case "copilot": return "GitHub Copilot"
        case "pi": return "Pi"
        case "prime_agent": return "Prime Agent"
        case "workbuddy": return "WorkBuddy"
        case "workbuddy_ai": return "WorkBuddy Intl."
        case "codebuddy": return "CodeBuddy"
        case "deepseek_harness": return "DeepSeek Harness"
        case "qoder", "qoder_ide": return "Qoder"
        case "qoderwork": return "QoderWork"
        case "qodercli": return "Qoder CLI"
        case "qodercli_cn": return "Qoder CN"
        default: return key
        }
    }
}
