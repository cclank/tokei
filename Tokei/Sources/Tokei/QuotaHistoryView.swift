import Charts
import SwiftUI

private extension QuotaHistoryTool {
    var tint: Color {
        switch self {
        case .claude: return Theme.claude
        case .codex: return Theme.codex
        case .antigravity: return Theme.gemini
        }
    }
}

private enum QuotaHistorySpan: Int, CaseIterable, Identifiable {
    case hour = 1
    case sixHours = 6
    case day = 24
    case week = 168
    case month = 720
    case year = 8760

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .hour: return "1h"
        case .sixHours: return "6h"
        case .day: return "24h"
        case .week: return L("1周")
        case .month: return L("1月")
        case .year: return L("1年")
        }
    }
    /// 额度% 快照只留 7 天,再长的跨度没有曲线可画,改用账本里的每日消耗。
    var showsDailyTokens: Bool { self == .month || self == .year }
    var days: Int { max(rawValue / 24, 1) }
}

private struct QuotaHistoryFrame {
    var now: Date
    var reference: Date
    var start: Date
    var projection: QuotaHistoryProjection
    var latestRecovery: QuotaChangeEvent?
    /// 每天用了多少额度。取本机留着的全部快照（最多 7 天），不跟着上面的跨度走，
    /// 否则选 24h 时只剩今天和半个昨天。
    var daily: [QuotaDailyConsumption]
}

struct QuotaHistoryView: View {
    private static let collapsedCycleLimit = 8

    @ObservedObject var history: QuotaHistoryStore
    let onLoad: () -> Void
    var measuring = false
    var antigravity: ProviderQuotaStat?
    var mergeAntigravityWeeks = false
    @State private var selectedAccount: String?

    private var accountIDs: [String] {
        let current = (antigravity?.accounts ?? []).compactMap { $0.historyID }
        return Array(Set(history.snapshot.antigravityIDs + current)).sorted()
    }

    private var accountID: String {
        let ids = accountIDs
        if let selectedAccount, ids.contains(selectedAccount) { return selectedAccount }
        let current = (antigravity?.accounts ?? []).filter { !$0.stale }.compactMap { $0.historyID }
        return current.sorted().first ?? ids.first(where: { !$0.isEmpty }) ?? ""
    }

    private func accountTitle(_ id: String) -> String {
        if id.isEmpty { return L("未归属") }
        return antigravity?.accounts?.first(where: { $0.historyID == id })?.account ?? String(id.prefix(8))
    }

    @ObservedObject private var detail = QuotaDetailRepository.shared
    @State private var tool: QuotaHistoryTool = .claude
    @State private var span: QuotaHistorySpan = .day
    @State private var adjusted: QuotaViewport?

    private var viewport: QuotaViewport {
        adjusted ?? QuotaViewport(duration: Double(span.rawValue * 3600))
    }

    private func select(_ preset: QuotaHistorySpan) {
        adjusted = nil
        span = preset
    }

    private var navigation: Binding<QuotaViewport> {
        Binding(get: { viewport }, set: { value in
            if value.end == nil, let preset = QuotaHistorySpan.allCases.first(where: {
                Double($0.rawValue * 3600) == value.duration
            }) {
                select(preset)
            } else {
                adjusted = value
            }
        })
    }
    @State private var antigravityWindow: AntigravityHistoryWindow = .geminiWeek
    @State private var cycleTool: String?
    @State private var antigravityCycleWindow: AntigravityHistoryWindow = .geminiWeek
    @State private var showEmptyShortWeeks = false
    @State private var expandedCycleHistory: Set<String> = []

    /// 有周期数据的工具,固定顺序 —— 免得刷新一次卡片就换个位置。
    private var cycleTools: [String] {
        let tools = detail.payload?.cycleIndex.tools ?? []
        return antigravity?.hasMixedUsage == true && antigravityCycleWindows.isEmpty
            ? tools.filter { $0 != "antigravity" } : tools
    }

    private var visibleCycleTools: [String] {
        let available = cycleTools
        guard let cycleTool, available.contains(cycleTool) else { return available }
        return [cycleTool]
    }

    private var antigravityCycleWindows: [AntigravityHistoryWindow] {
        guard let index = detail.payload?.cycleIndex else { return [] }
        return AntigravityHistoryWindow.allCases.filter { window in
            if antigravity?.hasMixedUsage == true {
                return index.group(for: "antigravity", window: window.rawValue)?.completed.isEmpty == false
            }
            return index.antigravityWindows.contains(window.rawValue)
        }
    }

    private var selectedAntigravityCycleWindow: AntigravityHistoryWindow {
        let windows = antigravityCycleWindows
        return windows.contains(antigravityCycleWindow) ? antigravityCycleWindow : windows.first ?? .geminiWeek
    }

    private var antigravityCyclePicker: some View {
        Picker("Antigravity", selection: Binding(
            get: { selectedAntigravityCycleWindow }, set: { antigravityCycleWindow = $0 }
        )) {
            ForEach(antigravityCycleWindows) { window in Text(L(window.title)).tag(window) }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            cycleSection
            controls
            if span.showsDailyTokens {
                dailyTokensSection
            } else {
                quotaCurveSection
            }
            footnote
        }
        .onAppear(perform: measuring ? nil : onLoad)
    }

    @ViewBuilder
    private var quotaCurveSection: some View {
        let frame = makeFrame()
        Card(tint: tool.tint, liftsOnHover: false) {
            VStack(alignment: .leading, spacing: 12) {
                if tool == .antigravity {
                    if accountIDs.count > 1 {
                        Picker("Antigravity", selection: Binding(get: { accountID }, set: { selectedAccount = $0 })) {
                            ForEach(accountIDs, id: \.self) { id in Text(verbatim: accountTitle(id)).tag(id) }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .frame(maxWidth: 340, alignment: .leading)
                    }
                    Picker("Antigravity", selection: $antigravityWindow) {
                        ForEach(AntigravityHistoryWindow.allCases) { window in
                            Text(L(window.title)).tag(window)
                        }
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
                summary(frame.projection)
                chartControls(frame)
                if history.points.isEmpty {
                    emptyState
                } else if measuring {
                    Color.clear.frame(height: QuotaHistoryChart.height)
                } else {
                    // Keep the input region mounted even when panning through a gap.
                    quotaChart(frame)
                        .overlay {
                            if frame.projection.chartSeries.isEmpty {
                                Text(L("所选时间段没有额度记录"))
                                    .allowsHitTesting(false)
                            }
                        }
                }
                if let recovery = frame.latestRecovery {
                    recoveryNotice(recovery, start: frame.start)
                }
            }
        }
        dailyConsumptionSection(frame.daily)
        changesSection(frame.projection)
        if tool != .antigravity { activitySection(frame.projection) }
    }

    private func recoveryNotice(_ event: QuotaChangeEvent, start: Date) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.up.circle.fill")
                .foregroundStyle(seriesColor(for: event.window))
            VStack(alignment: .leading, spacing: 3) {
                Text(event.isFullRecovery ? L("最近回满") : L("最近回升"))
                    .font(.system(size: Theme.fontSize(10.5), weight: .semibold))
                    .foregroundStyle(Theme.tPrimary)
                Text("\(Self.eventTimeFormatter.string(from: event.timestamp)) · \(L(event.window)) · \(String(format: "%.0f%% → %.0f%%", event.previousRemaining, event.remaining))")
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Theme.tSecondary)
            }
            Spacer(minLength: 4)
            if event.timestamp < start {
                Button(L("查看曲线")) { select(.week) }
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(tool.tint)
            }
        }
        .padding(10)
        .background(tool.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// 每天用掉了周额度的多少个百分点（issue #85）。Codex 看周额度，Claude 看周 · 全部。
    @ViewBuilder
    private func dailyConsumptionSection(_ daily: [QuotaDailyConsumption]) -> some View {
        let window = tool == .antigravity ? antigravityWindow.title
            : tool == .codex ? tool.windowNames[0] : tool.windowNames[1]
        let rows = Array(daily.filter { $0.window == window }.prefix(7))
        if !rows.isEmpty {
            let largest = max(rows.map(\.consumed).max() ?? 0, 0.1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("每天用了多少额度"))
                        .font(.system(size: Theme.fontSize(12), weight: .bold))
                        .foregroundStyle(Theme.tPrimary)
                    Text(L(window))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                        .foregroundStyle(tool.tint)
                }
                ForEach(rows) { row in
                    HStack(spacing: 8) {
                        Text(Calendar.current.isDateInToday(row.dayStart)
                             ? L("今天") : Self.dayFormatter.string(from: row.dayStart))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: 40, alignment: .leading)
                        GeometryReader { proxy in
                            Capsule()
                                .fill(seriesColor(for: row.window).opacity(row.isComplete ? 0.85 : 0.4))
                                .frame(width: max(2, proxy.size.width * CGFloat(row.consumed / largest)))
                        }
                        .frame(width: 96, height: 7)
                        Text(row.isComplete
                             ? String(format: "%.1f%%", row.consumed)
                             : L("约 %@", String(format: "%.1f%%", row.consumed)))
                            .font(.system(size: Theme.fontSize(10.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.tPrimary)
                            .frame(width: 64, alignment: .trailing)
                        if row.refills > 0 {
                            Text(L("回满 ×%@", row.refills))
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Theme.tTertiary)
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    private var footnote: some View {
        Text(span.showsDailyTokens
             ? L("长跨度画的是每日真实 token 消耗，已合并所有设备的账本（CLI 清理旧日志也不缩水）；额度百分比快照只保留 7 天，画不了这么长。")
             : tool == .antigravity
             ? L("Antigravity 额度来自本机定时快照；不同额度窗口分别记录，缺失或过期读数会跳过。历史从开始采集后逐步积累。")
             : L("额度曲线来自本机定时快照；每日用量是当天剩余额度下降之和，回满不抵扣，当天有一头没采到的标「约」；模型标记来自同一分钟内本地会话 token 增量，仅表示相关活动，不等同于官方逐模型扣费归因。"))
            .font(.system(size: Theme.fontSize(9.5)))
            .foregroundStyle(Theme.tTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 额度周期消耗

    private var cycleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            cycleHeader
            if antigravity?.hasMixedUsage == true && (cycleTool == nil || cycleTool == "antigravity") {
                Text(L("Antigravity 周额度按账号记录。本周期的本机 Token 无法区分账号，暂不预测。"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if detail.payload == nil {
                Card(tint: Theme.codex) { cyclePlaceholder(L("正在读取额度周期…")) }
            } else if visibleCycleTools.isEmpty {
                Card(tint: Theme.codex) {
                    cyclePlaceholder(L("所有订阅的额度重置时间都拿不到，定位不了周期"))
                }
            } else {
                ForEach(visibleCycleTools, id: \.self) { tool in
                    cycleGroup(tool)
                }
            }
            if cycleTool == nil {
                ForEach(missingTools, id: \.self) { tool in
                    Text(missingHint(tool))
                        .font(.system(size: Theme.fontSize(9)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var cycleHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("一个额度周期用了多少"))
                    .font(.system(size: Theme.fontSize(14), weight: .bold))
                    .foregroundStyle(Theme.tPrimary)
                Text(cycleSubtitle)
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer()
            if cycleTools.count > 1 {
                Picker("", selection: $cycleTool) {
                    Text(L("全部")).tag(String?.none)
                    ForEach(cycleTools, id: \.self) { tool in
                        Text(cycleName(tool)).tag(String?.some(tool))
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 150)
                .controlSize(.mini)
            }
        }
    }

    private var cycleSubtitle: String {
        var text = L("从上次额度回满算到下次回满")
        // Antigravity matches devices per account and per pool. Its card owns the count.
        if let devices = detail.payload?.devices, devices.count > 1, !visibleCycleTools.contains("antigravity") {
            text += L(" · %@ 台设备已合并", devices.count)
        }
        // 首屏是上次落盘的缓存,刷新完会自己变,标出来免得误当成实时值。
        if detail.refreshing && detail.payload != nil {
            text += L(" · 更新中")
        }
        return text
    }

    /// 一个 harness 一块:当前周期和历史周期共用同一张卡片。
    @ViewBuilder
    private func cycleGroup(_ tool: String) -> some View {
        let window = tool == "antigravity" ? selectedAntigravityCycleWindow.rawValue : nil
        if let original = detail.payload?.cycleIndex.group(for: tool, window: window) {
            let canMerge = tool == "antigravity" && mergeAntigravityWeeks &&
                antigravity?.hasMixedUsage == false && antigravity?.stale == false
            let group = original.includingPeers(for: canMerge ? antigravity?.historyID : nil)
            // The detail cache may predate the latest account switch.
            let current = tool == "antigravity" && antigravity?.hasMixedUsage == true ? nil : group.current
            Card(tint: cycleTint(tool)) {
                VStack(alignment: .leading, spacing: 12) {
                    if tool == "antigravity" { antigravityCyclePicker }
                    if let current { cycleCard(current) }
                    if !group.completed.isEmpty {
                        if current != nil { Divider().overlay(cycleTint(tool).opacity(0.18)) }
                        completedCyclesSection(tool, group)
                    }
                }
            }
        }
    }

    /// 拿不到额度读数的工具 —— 周期切不出来,得告诉用户怎么把它找回来。
    private var missingTools: [String] {
        detail.payload?.missing ?? []
    }

    private func missingHint(_ tool: String) -> String {
        switch tool {
        case "claude":
            return L("Claude Code 还没有周额度卡片：可打开 Claude Desktop 的 Usage 页面，")
                + L("或在设置的「隐私与额度」开启 Claude Code CLI 额度查询。")
        case "grok":
            return L("Grok 还没有额度卡片：登录一次 grok.com 让 Tokei 抓到额度读数。")
        default:
            return L("Codex 还没有周额度卡片：跑一次 codex 让它刷新额度读数。")
        }
    }

    private func cycleCard(_ cycle: QuotaCycle) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(cycle.tool == "antigravity"
                     ? "Antigravity · \(L10n.data(cycle.window_title ?? ""))"
                     : cycle.isMonthly ? L("%@ 月额度", cycleName(cycle.tool))
                     : L("%@ 周额度", cycleName(cycle.tool)))
                    .font(.system(size: Theme.fontSize(12), weight: .bold))
                    .foregroundStyle(cycleTint(cycle.tool))
                Spacer()
                Text(L("%@ 后回满", Fmt.countdown(cycle.end)))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            if let used = cycle.used_pct {
                cycleProgress(used, tint: cycleTint(cycle.tool), cachedAt: cycle.cached_reading_at)
            } else {
                Text(L("暂未获取到额度数据"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cycle.usage_scope == "local" ? L("本机本周期已用") : L("这个周期已经用了"))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text((cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens))
                            .font(.system(size: Theme.fontSize(25), weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.tPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text("tokens")
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                    }
                    HStack(spacing: 6) {
                        if let cost = cycle.costLabel {
                            Text("≈ \(cost)")
                                .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tSecondary)
                                .help(L("按 API 价估算；缺少完整明细时，周期首尾按 token 占比分摊"))
                        }
                        Text(Fmt.grouped(cycle.tokens))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                    }
                }
                Spacer()
                if let projected = cycle.projectedTotal {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(cycle.usage_scope == "local" ? L("额度用满时本机约") : L("用满额度约"))
                            .font(.system(size: Theme.fontSize(9.5)))
                            .foregroundStyle(Theme.tTertiary)
                        Text(Fmt.human(projected))
                            .font(.system(size: Theme.fontSize(17), weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.tSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        if let projectedCost = cycle.projectedCost {
                            Text(String(format: "≈ $%.0f", projectedCost))
                                .font(.system(size: Theme.fontSize(10), design: .monospaced))
                                .foregroundStyle(Theme.tTertiary)
                        }
                    }
                    .help(L("按本周期已记录用量与额度比例折算，估算随模型组合和设备覆盖变化。"))
                }
            }
            if cycle.deviceBreakdown.count > 1 {
                Text(cycle.deviceBreakdown
                        .map { "\(L10n.data($0.name)) \(Fmt.human($0.tokens))" }
                        .joined(separator: "  ·  "))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if cycle.usage_scope == "synced" || cycle.usage_scope == "partial" {
                Text(cycle.usage_scope == "partial"
                     ? L("部分设备未匹配或尚未同步，暂不预测。")
                     : L("已合并同一账号的 %@ 台设备，重复记录只计一次。", cycle.devices.count))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if cycle.usage_scope == "local" {
                Text(cycle.inferred_refill == true
                     ? L("额度提前回升，约从 %@ 起算本机用量。额度为账号级读数。", Fmt.reset(cycle.start))
                     : L("Antigravity 的 Token 和成本来自本机会话，额度为账号级读数。"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func cycleProgress(_ used: Double, tint: Color, cachedAt: Int?) -> some View {
        HStack(spacing: 8) {
            GeometryReader { geometry in
                let ratio = min(max(used, 0), 100) / 100
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(tint.opacity(0.85))
                        .frame(width: geometry.size.width * ratio)
                }
            }
            .frame(height: 7)
            if let cachedAt {
                Text(L("上次读到 · %@", Fmt.reset(cachedAt)))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize()
            }
            Text(L("已用 %@%%", String(format: "%.0f", used)))
                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 62, alignment: .trailing)
        }
    }

    private func completedCyclesSection(
        _ tool: String,
        _ group: QuotaCycleGroup
    ) -> some View {
        let cycles = group.completed
        let expanded = expandedCycleHistory.contains(tool)
        let regular = cycles.filter { !$0.isEmptyShortWeek }
        let emptyCount = cycles.count - regular.count
        let listed = showEmptyShortWeeks ? cycles : regular
        let visibleCycles = expanded ? listed : Array(listed.prefix(Self.collapsedCycleLimit))
        let hiddenCount = max(0, listed.count - Self.collapsedCycleLimit)
        return VStack(alignment: .leading, spacing: 6) {
            Text(cycles.allSatisfy { $0.usage_scope == "local" } ? L("本机过去几个周期") :
                 group.current != nil ? L("过去几个周期") : L("%@ 过去几个周期", cycleName(tool)))
                .font(.system(size: Theme.fontSize(11), weight: .semibold))
                .foregroundStyle(Theme.tSecondary)
            if group.hasShortWeek {
                Text(L("额度提前回满时，周期可能不足 7 天。建议比较时长相近的周期。"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(visibleCycles) { cycle in
                HStack(spacing: 8) {
                    Text("\(Fmt.day(cycle.start)) → \(Fmt.day(cycle.end))")
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 92, alignment: .leading)
                    Text(L("%@天", String(format: "%.1f", cycle.durationDays)))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 38, alignment: .trailing)
                    GeometryReader { geometry in
                        Capsule()
                            .fill(cycleTint(tool).opacity(0.55))
                            .frame(
                                width: geometry.size.width
                                    * CGFloat(cycle.tokens) / CGFloat(group.peakTokens)
                            )
                    }
                    .frame(height: 7)
                    if tool == "antigravity" && mergeAntigravityWeeks {
                        Image(systemName: cycle.usage_scope == "local" ? "desktopcomputer" : "rectangle.connected.to.line.below")
                            .font(.system(size: Theme.fontSize(9)))
                            .foregroundStyle(Theme.tTertiary)
                            .help(cycle.deviceBreakdown.map { "\(L10n.data($0.name)) \(Fmt.human($0.tokens))" }
                                .joined(separator: " · "))
                    }
                    Text((cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.tSecondary)
                        .frame(width: 52, alignment: .trailing)
                    Text(cycle.costLabel.map { "≈ \($0)" } ?? "—")
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                        .frame(width: 66, alignment: .trailing)
                        .minimumScaleFactor(0.7)
                        .help(cycle.costLabel.map { L("这个周期约花了 %@", $0) } ?? "")
                    // 按最宽的「用到100%」留列宽：译文（使用率 100%）更长，写死 52 会截成「…」
                    ZStack(alignment: .trailing) {
                        Text(L("用到%@%%", "100")).hidden()
                        Text(cycle.used_pct.map { L("用到%@%%", String(format: "%.0f", $0)) } ?? "—")
                    }
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 52, alignment: .trailing)
                }
            }
            if emptyCount > 0 {
                Button {
                    showEmptyShortWeeks.toggle()
                    if showEmptyShortWeeks { expandedCycleHistory.insert(tool) }
                } label: {
                    Label(showEmptyShortWeeks ? L("隐藏无消耗的短周期") : L("显示 %@ 个无消耗的短周期", emptyCount),
                          systemImage: showEmptyShortWeeks ? "eye.slash" : "eye")
                }
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                .foregroundStyle(cycleTint(tool))
                .buttonStyle(.plain)
            }
            if hiddenCount > 0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if expanded {
                            expandedCycleHistory.remove(tool)
                        } else {
                            expandedCycleHistory.insert(tool)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        Text(expanded ? L("收起更早周期") : L("查看更早的 %@ 个周期", hiddenCount))
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                    .foregroundStyle(cycleTint(tool).opacity(0.9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
    }

    private func cycleName(_ tool: String) -> String {
        switch tool {
        case "antigravity": return "Antigravity"
        case "claude": return "Claude Code"
        case "grok": return "Grok"
        default: return "Codex"
        }
    }

    private func cycleTint(_ tool: String) -> Color {
        switch tool {
        case "antigravity": return Theme.gemini
        case "claude": return Theme.claude
        case "grok": return Theme.grok
        default: return Theme.codex
        }
    }

    private func cyclePlaceholder(_ text: String) -> some View {
        HStack {
            Spacer()
            Text(text)
                .font(.system(size: Theme.fontSize(11)))
                .foregroundStyle(Theme.tTertiary)
            Spacer()
        }
        .frame(height: 58)
    }

    // MARK: - 长跨度每日消耗

    private var dailyTokensSection: some View {
        let data = detail.payload?.dailyCharts.series(span == .year ? .year : .month) ?? QuotaDailySeries()
        return Card(tint: Theme.codex) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    dailyStat("Claude Code", data.claude, Theme.claude)
                    dailyStat("Codex", data.codex, Theme.codex)
                    dailyStat("Grok", data.grok, Theme.grok)
                    dailyStat(L("合计"), data.claude + data.codex + data.grok, Theme.tPrimary)
                }
                if !data.hasRows {
                    dailyEmpty
                } else {
                    QuotaDailyChart(data: data)
                }
            }
        }
    }

    private func dailyStat(_ title: String, _ tokens: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tTertiary)
            Text(Fmt.human(tokens))
                .font(.system(size: Theme.fontSize(19), weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(Fmt.grouped(tokens))
                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dailyEmpty: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: Theme.fontSize(24)))
                .foregroundStyle(Theme.codex.opacity(0.8))
            Text(L("账本里还没有这个区间的用量"))
                .font(.system(size: Theme.fontSize(12), weight: .semibold))
                .foregroundStyle(Theme.tSecondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("额度轨迹"))
                    .font(.system(size: Theme.fontSize(14), weight: .bold))
                    .foregroundStyle(Theme.tPrimary)
                Text(span.showsDailyTokens ? L("按天聚合 · 真实 token 消耗") : L("按分钟聚合 · 剩余额度"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer()
            if !span.showsDailyTokens {
                Picker("", selection: $tool) {
                    ForEach(QuotaHistoryTool.allCases) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 136)
                .controlSize(.mini)
            }
            Picker("", selection: Binding<QuotaHistorySpan?>(
                get: { adjusted == nil ? span : nil },
                set: { if let preset = $0 { select(preset) } }
            )) {
                ForEach(QuotaHistorySpan.allCases.filter { tool != .antigravity || !$0.showsDailyTokens }) { span in
                    Text(span.label).tag(Optional(span))
                }
                if adjusted != nil { Text(L("自定")).tag(QuotaHistorySpan?.none) }
            }
            .pickerStyle(.segmented)
            .frame(width: tool == .antigravity ? 148 : 216)
            .controlSize(.mini)
        }
    }

    private func chartControls(_ frame: QuotaHistoryFrame) -> some View {
        HStack(spacing: 10) {
            Button {
                navigation.wrappedValue = viewport.transformed(shift: -0.8, now: frame.reference)
            } label: { Label(L("向前平移"), systemImage: "chevron.left") }
            .disabled(frame.start <= frame.reference.addingTimeInterval(-QuotaViewport.maximum))
            Text(Self.eventTimeFormatter.string(from: frame.start) + " – " +
                 Self.eventTimeFormatter.string(from: frame.now))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Button {
                navigation.wrappedValue = viewport.transformed(shift: 0.8, now: frame.reference)
            } label: { Label(L("向后平移"), systemImage: "chevron.right") }
            .disabled(viewport.end == nil)
            Spacer()
            Button {
                navigation.wrappedValue = viewport.transformed(scale: 0.5, now: frame.reference)
            } label: { Label(L("缩小"), systemImage: "minus.magnifyingglass") }
            .disabled(viewport.duration >= QuotaViewport.maximum)
            Button {
                navigation.wrappedValue = viewport.transformed(scale: 2, now: frame.reference)
            } label: { Label(L("放大"), systemImage: "plus.magnifyingglass") }
            .disabled(viewport.duration <= QuotaViewport.minimum)
            Button(L("重置视图")) { select(.day) }
        }
        .font(.system(size: Theme.fontSize(10.5)))
        .foregroundStyle(Theme.tSecondary)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(L("双指开合缩放，横滑或拖动平移，双击恢复最近 24 小时"))
    }

    private func summary(_ projection: QuotaHistoryProjection) -> some View {
        HStack(spacing: 13) {
            ForEach(projection.windowNames, id: \.self) { window in
                quotaSummary(
                    title: viewport.end == nil ? summaryTitle(for: window) : L("区间末 · %@", L(window)),
                    value: projection.latestValues[window],
                    tint: seriesColor(for: window)
                )
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("采样点"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
                Text("\(projection.points.count)")
                    .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.tPrimary)
            }
            Spacer()
            if let largest = projection.largestDrop {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(L("最大区间下降"))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                    Text(String(format: "-%.1f%% / %dmin", largest.drop, largest.durationMinutes))
                        .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                        .foregroundStyle(seriesColor(for: largest.window))
                }
            }
        }
    }

    private func quotaSummary(title: String, value: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tTertiary)
            Text(value.map { String(format: "%.1f%%", $0) } ?? "—")
                .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                .foregroundStyle(value.map { $0 <= 15 ? Color.red : tint } ?? Theme.tTertiary)
        }
    }

    private func quotaChart(_ frame: QuotaHistoryFrame) -> some View {
        QuotaHistoryChart(
            projection: frame.projection,
            start: frame.start,
            end: frame.now,
            viewport: navigation, referenceTime: frame.reference,
            colors: Dictionary(
                uniqueKeysWithValues: frame.projection.windowNames.map {
                    ($0, seriesColor(for: $0))
                }
            )
        )
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: Theme.fontSize(24)))
                .foregroundStyle(tool.tint.opacity(0.8))
            Text(L("正在开始记录额度轨迹"))
                .font(.system(size: Theme.fontSize(12), weight: .semibold))
                .foregroundStyle(Theme.tSecondary)
            Text(L("Tokei 每 30 秒刷新，曲线按分钟聚合。保持应用运行后，这里会逐步出现数据。"))
                .font(.system(size: Theme.fontSize(10)))
                .foregroundStyle(Theme.tTertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
    }

    private func changesSection(_ projection: QuotaHistoryProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("最近额度变化"))
                .font(.system(size: Theme.fontSize(12), weight: .bold))
                .foregroundStyle(Theme.tPrimary)
            if projection.changeEvents.isEmpty {
                Text(L("当前时间范围内还没有检测到明显额度变化"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
            } else {
                ForEach(Array(projection.changeEvents.prefix(8))) { event in
                    HStack(spacing: 8) {
                        let showDate = viewport.duration > 86400 || viewport.end != nil
                        Text((showDate ? Self.eventTimeFormatter : Self.timeFormatter)
                            .string(from: event.timestamp))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: showDate ? 78 : 40, alignment: .leading)
                        // 列宽按这个工具最长的窗口名来定：中文 42 点够用，
                        // 译文（Semaine · Fable）会折成两行，各行也要对齐。
                        ZStack(alignment: .leading) {
                            ForEach(tool.windowNames, id: \.self) { Text(L($0)).hidden() }
                            Text(L(event.window))
                                .foregroundStyle(tool.tint)
                        }
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 42, alignment: .leading)
                        Text(String(format: "%+.1f%%", event.change))
                            .font(.system(size: Theme.fontSize(10.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(event.isRecovery ? seriesColor(for: event.window) : Theme.tPrimary)
                            .frame(width: 62, alignment: .trailing)
                        Text(event.isRecovery
                             ? (event.isFullRecovery ? L("回满") : L("回升"))
                             : L("%@ 分钟", event.durationMinutes))
                            .font(.system(size: Theme.fontSize(9.5)))
                            .foregroundStyle(Theme.tTertiary)
                        activityText(event.activity)
                        Spacer()
                    }
                }
            }
        }
    }

    private func activitySection(_ projection: QuotaHistoryProjection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("模型活动标记"))
                .font(.system(size: Theme.fontSize(12), weight: .bold))
                .foregroundStyle(Theme.tPrimary)
            if projection.activityEvents.isEmpty {
                Text(L("尚未检测到该工具的模型 token 增量"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
            } else {
                ForEach(Array(projection.activityEvents.prefix(8))) { event in
                    HStack(spacing: 8) {
                        Text(Self.eventTimeFormatter.string(
                            from: Date(timeIntervalSince1970: TimeInterval(event.timestamp))
                        ))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: 86, alignment: .leading)
                        activityText(event.activity)
                        Spacer()
                    }
                }
            }
        }
    }

    private func activityText(_ activity: [QuotaModelActivity]) -> some View {
        Text(activity.map { "\($0.model) +\(Fmt.human($0.tokenDelta))" }.joined(separator: " · "))
            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            .foregroundStyle(Theme.tSecondary)
            .lineLimit(1)
    }

    private func makeFrame() -> QuotaHistoryFrame {
        let reference = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60)
        let range = viewport.bounds(now: reference)
        let start = range.lowerBound
        let now = range.upperBound
        let window = tool == .antigravity ? antigravityWindow.title : nil
        let snapshot = tool == .antigravity ? history.snapshot.antigravitySnapshot(for: accountID) : history.snapshot
        let summary = snapshot.fullSummary(tool: tool, window: window)
        return QuotaHistoryFrame(
            now: now, reference: reference,
            start: start,
            projection: snapshot.projection(since: start, through: now, tool: tool, window: window),
            latestRecovery: viewport.end == nil ? summary.latestRecovery : nil,
            daily: summary.daily
        )
    }

    private func seriesColor(for window: String) -> Color {
        switch (tool, window) {
        case (.claude, "5 小时"): // l10n-ignore
            return Color(red: 1.00, green: 0.43, blue: 0.28)
        case (.claude, "周 · 全部"): // l10n-ignore
            return Color(red: 0.66, green: 0.55, blue: 1.00)
        case (.claude, "周 · Fable"): // l10n-ignore
            return Color(red: 1.00, green: 0.72, blue: 0.16)
        case (.codex, "周"): // l10n-ignore
            return Theme.codex
        case (.antigravity, "Claude/GPT 周"): // l10n-ignore
            return Theme.claude
        default:
            return tool.tint
        }
    }

    private func summaryTitle(for window: String) -> String {
        window == "5 小时" ? L("5h 剩余") : L("%@剩余", L(window)) // l10n-ignore
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return formatter
    }()

    private static let eventTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

}

/// 长跨度下画每日真实 token 消耗:额度% 快照只保留 7 天,月/年区间没有曲线可画。
private struct QuotaDailyChart: View {
    let data: QuotaDailySeries

    var body: some View {
        Chart(data.bars) { bar in
            BarMark(
                x: .value(L("日期"), bar.day, unit: .day),
                y: .value("Token", bar.tokens)
            )
            .foregroundStyle(by: .value(L("工具"), bar.tool))
        }
        .chartForegroundStyleScale(
            domain: ["Claude Code", "Codex", "Grok"],
            range: [Theme.claude, Theme.codex, Theme.grok]
        )
        .chartLegend(position: .top, alignment: .trailing, spacing: 10)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: data.strideDays)) { _ in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(Fmt.human(tokens))
                    }
                }
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
            }
        }
        .frame(height: 235)
        .chartOverlay { proxy in
            DailyHoverOverlay(proxy: proxy, pointsByDay: data.pointsByDay)
        }
    }
}

private struct DailyHoverOverlay: View {
    let proxy: ChartProxy
    let pointsByDay: [Date: QuotaDailyPoint]
    @State private var selectedDay: Date?

    var body: some View {
        GeometryReader { geometry in
            let plot = geometry[proxy.plotAreaFrame]
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        guard plot.contains(location),
                              let date: Date = proxy.value(atX: location.x - plot.minX)
                        else {
                            selectedDay = nil
                            return
                        }
                        let day = Calendar.current.startOfDay(for: date)
                        if selectedDay != day { selectedDay = day }
                    case .ended:
                        selectedDay = nil
                    }
                }
            if let selectedDay, let point = pointsByDay[selectedDay] {
                hoverBubble(point, plot: plot)
            }
        }
    }

    private func hoverBubble(_ point: QuotaDailyPoint, plot: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(point.d)
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tPrimary)
            hoverRow("Claude Code", point.c, Theme.claude)
            hoverRow("Codex", point.x, Theme.codex)
            hoverRow("Grok", point.g, Theme.grok)
            Text(L("合计 %@", Fmt.grouped(point.total)))
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .frame(width: 150, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.96))
                .shadow(color: Color.black.opacity(0.32), radius: 5, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .offset(x: plot.minX + 6, y: plot.minY + 4)
        .allowsHitTesting(false)
    }

    private func hoverRow(_ title: String, _ tokens: Int, _ tint: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 5, height: 5)
            Text(title)
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tSecondary)
            Spacer(minLength: 4)
            Text(Fmt.human(tokens))
                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tPrimary)
        }
    }

}

/// Owns hover state so pointer movement redraws only the chart, not the parent
/// page and its complete history projection.
private struct QuotaHistoryChart: View {
    let projection: QuotaHistoryProjection
    let start: Date
    let end: Date
    @Binding var viewport: QuotaViewport
    let referenceTime: Date
    @State private var pointer = QuotaPointer()
    let colors: [String: Color]

    static let height: CGFloat = 235

    @ChartContentBuilder
    private var recoveryMark: some ChartContent {
        if let recovery = projection.recoveryEvents.first {
            RuleMark(x: .value(L("时间"), recovery.timestamp))
                .foregroundStyle((colors[recovery.window] ?? Theme.codex).opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .annotation(position: .top, alignment: .center) {
                    Text(recovery.isFullRecovery ? L("回满") : L("回升"))
                        .font(.system(size: Theme.fontSize(9), weight: .semibold))
                        .foregroundStyle(colors[recovery.window] ?? Theme.codex)
                }
        }
    }

    private var compatibleChart: some View {
        Chart {
            ForEach(projection.chartSeries) { series in
                let title = L(series.window)
                ForEach(series.line) { item in
                    LineMark(x: .value(L("时间"), item.timestamp), y: .value(L("剩余额度"), item.remaining),
                             series: .value(L("额度窗口"), title))
                }
                    .foregroundStyle(by: .value(L("额度窗口"), title))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            ForEach(projection.chartSeries) { series in
                let title = L(series.window)
                ForEach(series.markers) { group in
                    ForEach(group.data) { item in
                        PointMark(x: .value(L("活动时间"), item.timestamp), y: .value(L("活动额度"), item.remaining))
                    }
                        .foregroundStyle(by: .value(L("额度窗口"), title))
                        .symbol(group.kind == .recovery ? .diamond : .circle)
                        .symbolSize(group.kind == .recovery ? 64 : (group.kind == .latest ? 16 : 8))
                        .opacity(group.kind == .activity ? 0.62 : 1)
                }
            }
            recoveryMark
        }
    }

    #if compiler(>=6.0)
    @available(macOS 15, *)
    private var vectorChart: some View {
        Chart {
            ForEach(projection.chartSeries) { series in
                let title = L(series.window)
                LinePlot(series.line, x: .value(L("时间"), \.timestamp), y: .value(L("剩余额度"), \.remaining),
                         series: .value(L("额度窗口"), title))
                    .foregroundStyle(by: .value(L("额度窗口"), title))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            }
            ForEach(projection.chartSeries) { series in
                let title = L(series.window)
                ForEach(series.markers) { group in
                    PointPlot(group.data, x: .value(L("活动时间"), \.timestamp), y: .value(L("活动额度"), \.remaining))
                        .foregroundStyle(by: .value(L("额度窗口"), title))
                        .symbol(group.kind == .recovery ? .diamond : .circle)
                        .symbolSize(group.kind == .recovery ? 64 : (group.kind == .latest ? 16 : 8))
                        .opacity(group.kind == .activity ? 0.62 : 1)
                }
            }
            recoveryMark
        }
    }
    #endif

    @ViewBuilder
    private var plot: some View {
        #if compiler(>=6.0)
        if #available(macOS 15, *) {
            vectorChart
        } else {
            compatibleChart
        }
        #else
        compatibleChart
        #endif
    }

    private var axisTicks: [Date] {
        let seconds = end.timeIntervalSince(start)
        let step = [900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800]
            .first { Double($0) * 6 >= seconds } ?? 172800
        let origin = Calendar.current.startOfDay(for: start)
        let first = ceil(start.timeIntervalSince(origin) / Double(step)) * Double(step)
        // Leave enough room for the rightmost date label instead of showing an ellipsis.
        return stride(from: first, through: end.timeIntervalSince(origin) - seconds * 0.07, by: Double(step)).map {
            origin.addingTimeInterval($0)
        }
    }

    var body: some View {
        plot
        .transaction { $0.animation = nil }
        .chartXScale(domain: start ... end, range: .plotDimension(padding: 0))
        .chartYScale(domain: 0 ... 100, range: .plotDimension(padding: 5))
        // 图例显示译名；颜色仍按数据里的窗口标识取，两边同一个顺序对上。
        .chartForegroundStyleScale(
            domain: projection.windowNames.map { L($0) },
            range: projection.windowNames.map { colors[$0] ?? Theme.claude }
        )
        .chartLegend(position: .top, alignment: .trailing, spacing: 10)
        .chartXAxis {
            AxisMarks(values: axisTicks) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                AxisTick().foregroundStyle(Color.white.opacity(0.18))
                AxisValueLabel(
                    format: end.timeIntervalSince(start) > 3 * 86400
                        ? .dateTime.month(.twoDigits).day(.twoDigits)
                        : .dateTime.hour().minute()
                )
                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let number = value.as(Int.self) {
                        Text("\(number)%")
                    }
                }
                .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
            }
        }
        .frame(height: Self.height)
        .chartOverlay { proxy in
            QuotaHoverOverlay(viewport: $viewport, referenceTime: referenceTime, pointer: pointer,
                              proxy: proxy, projection: projection, colors: colors, start: start, end: end)
        }
    }
}

private struct QuotaHoverOverlay: View {
    @Binding var viewport: QuotaViewport
    let referenceTime: Date
    let pointer: QuotaPointer
    let proxy: ChartProxy
    let projection: QuotaHistoryProjection
    let colors: [String: Color]
    let start: Date
    let end: Date
    @State private var hover: (sample: QuotaHoverSample, x: CGFloat)?

    var body: some View {
        GeometryReader { geometry in
            let plot = geometry[proxy.plotAreaFrame]
            Rectangle()
                .fill(.clear)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        pointer.fraction = plot.contains(location) && plot.width > 0
                            ? (location.x - plot.minX) / plot.width : nil
                        guard plot.contains(location),
                              let date: Date = proxy.value(atX: location.x - plot.minX),
                              let sample = projection.nearestHoverSample(to: date),
                              let x = proxy.position(forX: sample.timestamp)
                        else {
                            hover = nil
                            return
                        }
                        let position = x + plot.minX
                        if hover?.sample != sample || hover?.x != position {
                            hover = (sample: sample, x: position)
                        }
                    case .ended:
                        pointer.fraction = nil
                        hover = nil
                    }
                }
            if !OffscreenRender.suppressTips {
                QuotaInputRegion(viewport: $viewport, now: referenceTime, pointer: pointer)
                    .frame(width: plot.width, height: plot.height)
                    .position(x: plot.midX, y: plot.midY)
                    .allowsHitTesting(false)
            }
            if let hover {
                hoverBubble(at: hover, plot: plot)
            }
        }
        .onChange(of: start) { _ in hover = nil }
        .onChange(of: end) { _ in hover = nil }
        .onChange(of: projection.windowNames) { _ in hover = nil }
    }

    @ViewBuilder
    private func hoverBubble(
        at hover: (sample: QuotaHoverSample, x: CGFloat),
        plot: CGRect
    ) -> some View {
        if !hover.sample.rows.isEmpty {
            let bubbleWidth: CGFloat = 154
            let rightmost = max(plot.minX, plot.maxX - bubbleWidth)
            let anchor = min(
                max(hover.x - bubbleWidth / 2, plot.minX),
                rightmost
            )
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 1, height: plot.height)
                    .position(x: hover.x, y: plot.midY)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.timeFormatter.string(from: hover.sample.timestamp))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tPrimary)
                    ForEach(hover.sample.rows) { row in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(colors[row.window] ?? Theme.claude)
                                .frame(width: 5, height: 5)
                            Text(L(row.window))
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Theme.tSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(String(format: "%.1f%%", row.remaining))
                                .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tPrimary)
                        }
                    }
                    if !hover.sample.activity.isEmpty {
                        Text(
                            hover.sample.activity
                                .map { "\($0.model) +\(Fmt.human($0.tokenDelta))" }
                                .joined(separator: " · ")
                        )
                        .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(width: bubbleWidth, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.96))
                        .shadow(color: Color.black.opacity(0.32), radius: 5, y: 2)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .offset(x: anchor, y: plot.minY + 4)
                .allowsHitTesting(false)
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
}
