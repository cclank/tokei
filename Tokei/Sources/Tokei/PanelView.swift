import SwiftUI
import AppKit
import TokeiUpdateSecurity

final class AntigravityRefreshState: ObservableObject {
    @Published var quota: ProviderQuotaStat?

    func markStale() {
        guard var last = quota, !last.stale else { return }
        last.stale = true
        last.accounts = last.accounts?.map { account in
            var cached = account
            cached.stale = true
            return cached
        }
        quota = last
    }
}

private struct AntigravityRefreshView<Content: View>: View {
    @ObservedObject var state: AntigravityRefreshState
    @ViewBuilder var content: (ProviderQuotaStat?) -> Content

    var body: some View { content(state.quota) }
}

/// 额度行下面的「从上次重置到现在花了多少」。数据来自额度曲线页同一份周期统计，
/// 已合并所有设备；周期已经翻篇（还没刷到新周期）时不显示，免得算上旧周期的钱。
private struct CycleSpendRow: View {
    let tool: String
    let reset: Int?
    @ObservedObject private var cycleDetail = QuotaDetailRepository.shared

    var body: some View {
        if let cycle = cycleDetail.payload?.currentCycle(for: tool, endingAt: reset),
           let cost = cycle.costLabel {
            HStack(spacing: 5) {
                Text(L("本周期已花"))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(Theme.tSecondary)
                    .lineLimit(1)
                    .fixedSize()
                Text(L("自 %@", Fmt.day(cycle.start)))
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // 金额和 token 数不许折行，窄的时候让「自 xx-xx」去截断
                Text("≈ \(cost)")
                    .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.tPrimary)
                    .fixedSize()
                Text("· \(cycle.approx ? "≈" : "")\(Fmt.human(cycle.tokens))")
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize()
            }
            .help(Fmt.reset(cycle.start) + " → " + L("上次额度重置到现在，所有设备合计，按 API 价折算"))
        }
    }
}

private struct ObservedControls<Model: ObservableObject, Content: View>: View {
    @ObservedObject var model: Model
    @ViewBuilder var content: (Model) -> Content

    var body: some View { content(model) }
}

private struct UpdatePill: View {
    let visible: Bool
    @ObservedObject private var updater = Updater.shared
    @State private var updateSpin = false

    private var updateRing: some View {
        Circle()
            .strokeBorder(
                AngularGradient(colors: [.cyan, .blue, .purple, .cyan],
                               center: .center),
                lineWidth: 2
            )
            .frame(width: 26, height: 26)
    }

    @ViewBuilder
    var body: some View {
        switch updater.state {
        case .available(let tag, _, _):
            Button { updater.performUpdate() } label: {
                ZStack {
                    // 面板关着时退化成静态圆环。这棵视图树永不释放,
                    // repeatForever 会一直驱动 CoreAnimation 显示周期空烧 CPU。
                    if visible {
                        updateRing
                            .rotationEffect(.degrees(updateSpin ? 360 : 0))
                            .onAppear {
                                withAnimation(.linear(duration: 2.5).repeatForever(autoreverses: false)) {
                                    updateSpin = true
                                }
                            }
                            .onDisappear { updateSpin = false }
                    } else {
                        updateRing
                    }
                    Image(systemName: "arrow.up")
                        .font(.system(size: Theme.fontSize(10), weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .tip(L("升级 %@", tag))
        case .downloading(let p):
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.1), lineWidth: 2)
                    .frame(width: 26, height: 26)
                Circle()
                    .trim(from: 0, to: p)
                    .stroke(Color.cyan, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 26, height: 26)
                    .rotationEffect(.degrees(-90))
                Text("\(Int(p * 100))")
                    .font(.system(size: Theme.fontSize(7), weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.tSecondary)
            }
        case .installing:
            ZStack {
                Circle()
                    .strokeBorder(
                        AngularGradient(colors: [.clear, Theme.claude], center: .center),
                        lineWidth: 2
                    )
                    .frame(width: 26, height: 26)
                    .rotationEffect(.degrees(updateSpin ? 360 : 0))
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: Theme.fontSize(9), weight: .bold))
                    .foregroundStyle(Theme.claude)
            }
        case .failed:
            Button { updater.checkForUpdate(userInitiated: true) } label: {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(.red)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .tip(L("重试"))
        default:
            EmptyView()
        }
    }
}

struct PanelView: View {
    @ObservedObject var store: Store
    @ObservedObject var layout: PanelLayoutContext
    let scrollable: Bool
    private let measuring: Bool
    private let gridMeasurementCeiling: CGFloat?
    private let cardPrefixProbe: CardGridPrefixProbe?
    private let measuringSettingsColumn: SettingsColumn?
    @State private var sel: RangeKey
    @State private var customDates = false
    @State private var claudeModelsOpen = false
    @State private var tierPresenter = CodexRatePresenter()
    @State private var codexModelsOpen = false
    @State private var codexReserveModelsOpen = false
    @State private var codexResetCardsOpen = false
    @State private var geminiModelsOpen = false
    @State private var cursorModelsOpen = false
    @State private var zaiModelsOpen = false
    @State private var grokModelsOpen = false
    @State private var grokBotModelsOpen = false
    @State private var qoderCliModelsOpen = false
    @State private var qoderCliCNModelsOpen = false
    @State private var hermesModelsOpen = false
    @State private var zcodeModelsOpen = false
    @State private var mimocodeModelsOpen = false
    @State private var devecoModelsOpen = false
    @State private var piModelsOpen = false
    @State private var primeAgentModelsOpen = false
    @State private var workBuddyModelsOpen = false
    @State private var workBuddyAIModelsOpen = false
    @State private var codeBuddyModelsOpen = false
    @State private var deepSeekHarnessModelsOpen = false
    @State private var openCodeModelsOpen = false
    @State private var qwenCodeModelsOpen = false
    @State private var kimiCodeModelsOpen = false
    @State private var museCodeModelsOpen = false
    @State private var cmdCodeModelsOpen = false
    @State private var reasonixModelsOpen = false
    @State private var traeCLIModelsOpen = false
    @State private var devinModelsOpen = false
    @State private var miniMaxModelsOpen = false
    @State private var openClawModelsOpen = false
    @State private var expandedModels: Set<String> = []
    @State private var showAllAntigravityAccounts = false
    @State private var expandedAntigravityAccounts: Set<String> = []
    @State private var revealedAntigravityAccounts: Set<String> = []
    /// 离屏截图指定的起始页面，平时为卡片页。
    static var initialMode: PanelMode = .cards
    /// 离屏截图（--expand-models）时把按模型列表全部展开，方便检查明细行。
    static var expandModelsForShot = false
    @State private var mode: PanelMode
    @StateObject private var projectTrail = ProjectTrailStore()
    enum PanelMode: String { case cards, quotaHistory, dashboard, projects, settings }
    private let onOpenReview: ((Int) -> Void)?
    @AppStorage(WrappedStory.dismissedYearKey) private var storyBannerDismissedYear = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: Store, layout: PanelLayoutContext = PanelLayoutContext(), scrollable: Bool = true,
         measuring range: RangeKey? = nil, mode: PanelMode? = nil,
         gridMeasurementCeiling: CGFloat? = nil, cardPrefixProbe: CardGridPrefixProbe? = nil,
         settingsColumn: SettingsColumn? = nil, initialRange: RangeKey = .today,
         onOpenReview: ((Int) -> Void)? = nil) {
        self.onOpenReview = onOpenReview
        self.store = store
        self.layout = layout
        self.scrollable = scrollable
        measuring = range != nil
        self.cardPrefixProbe = range == nil ? nil : cardPrefixProbe
        self.gridMeasurementCeiling = range == nil ? nil : gridMeasurementCeiling
        measuringSettingsColumn = range == nil ? nil : settingsColumn
        _sel = State(initialValue: range ?? initialRange)
        _mode = State(initialValue: mode ?? Self.initialMode)
    }

    private enum ToolCardPresentation: Equatable {
        case standard
        case compactStatus
    }
    private struct ToolCardItem: Identifiable {
        let id: String
        let name: String
        let visible: Bool
        let active: Bool
        let tint: Color
        var presentation: ToolCardPresentation = .standard
        let makeContent: () -> AnyView

        init(id: String, name: String, visible: Bool, active: Bool, tint: Color,
             presentation: ToolCardPresentation = .standard, content: @autoclosure @escaping () -> AnyView) {
            self.id = id
            self.name = name
            self.visible = visible
            self.active = active
            self.tint = tint
            self.presentation = presentation
            makeContent = content
        }
    }
    @AppStorage("showClaude") private var showClaude = true
    @AppStorage("showCodex") private var showCodex = true
    @AppStorage("showSkydive") private var showSkydive = true
    @AppStorage("skydivePro500Speed") private var skydiveSpeed = SkydiveSpeed.legacyDefault()
    @AppStorage("showGemini") private var showGemini = true
    @AppStorage("showCursor") private var showCursor = false
    @AppStorage("showZed") private var showZed = false
    @AppStorage("showKiro") private var showKiro = false
    @State private var kiroConfigError = false
    @AppStorage("showSub2API") private var showSub2API = false
    @AppStorage("showZai") private var showZai = false
    @AppStorage("showGrok") private var showGrok = true
    @AppStorage("showGrokBot") private var showGrokBot = true
    @AppStorage("showDoubaoWork") private var showDoubaoWork = true
    @AppStorage("showQoderIde") private var showQoder = true
    @AppStorage("showQoderWork") private var showQoderWork = true
    private var sessionNames = LocalSessionCardNames()
    @AppStorage("showQoderCli") private var showQoderCli = true
    @AppStorage("showQoderCliCN") private var showQoderCliCN = true
    @AppStorage("showHermes") private var showHermes = true
    @AppStorage("showZcode") private var showZcode = true
    @AppStorage("showMimoCode") private var showMimoCode = true
    @AppStorage("showDevEcoCode") private var showDevEcoCode = true
    @AppStorage("showOpenClaw") private var showOpenClaw = true
    @AppStorage("showPi") private var showPi = true
    @AppStorage("showPrimeAgent") private var showPrimeAgent = true
    @AppStorage("showWorkBuddy") private var showWorkBuddy = true
    @AppStorage("showWorkBuddyAI") private var showWorkBuddyAI = true
    @AppStorage("showCodeBuddy") private var showCodeBuddy = true
    @AppStorage("showDeepSeekHarness") private var showDeepSeekHarness = true
    @AppStorage("showOpenCode") private var showOpenCode = true
    @AppStorage("showQwenCode") private var showQwenCode = true
    @AppStorage("showQwenWork") private var showQwenWork = true
    @AppStorage("showKimiCode") private var showKimiCode = true
    @AppStorage("showMuse") private var showMuse = false
    @State private var museConfigError = false
    @AppStorage("showMuseCode") private var showMuseCode = true
    @AppStorage("showCmdCode") private var showCmdCode = true
    @AppStorage("showReasonix") private var showReasonix = true
    @AppStorage("showTraeCLI") private var showTraeCLI = true
    @AppStorage("showCopilot") private var showCopilot = true
    @AppStorage("showDevin") private var showDevin = true
    @AppStorage("showMiniMax") private var showMiniMax = true
    /// 默认关闭：Grok 额度只读本地日志；开启后才用登录凭据请求实时账单接口。
    @AppStorage("grokLiveQuotaEnabled") private var grokLiveQuotaEnabled = false
    /// 默认关闭，显式授权后复用 Grok Bot 登录态查询官方额度。
    @AppStorage("grokBotQuotaEnabled") private var grokBotQuotaEnabled = false
    /// 默认关闭：开启后仅查询千问办公桌面端暴露在本机回环地址上的额度接口。
    @AppStorage("qwenWorkQuotaEnabled") private var qwenWorkQuotaEnabled = false
    @AppStorage(AntigravityRecoveryNotifier.historyKey) private var antigravityHistoryOn = false
    @AppStorage(AntigravityRecoveryNotifier.enabledKey) private var antigravityRecoveryNotifOn = false
    @AppStorage("doubaoWorkQuotaEnabled") private var doubaoWorkQuotaEnabled = false
    @AppStorage("openCodeGoQuotaEnabled") private var openCodeGoQuotaEnabled = false
    /// 默认关闭：仅在 Desktop 缓存不可用时复用 Claude Code CLI 登录态查询官方额度。
    @AppStorage("claudeCLIQuotaEnabled") private var claudeCLIQuotaEnabled = false
    @AppStorage(ActivityReporter.enabledKey) private var activityStatisticsEnabled = true
    /// 菜单栏额度来源（与显示卡片独立），每项是一个具体窗口。
    /// 只有历史上就默认开的 Claude 5h 与 Codex 周保持默认开，其余窗口默认关，避免抢占状态栏。
    @AppStorage(MenuBarQuotaSource.claude5h.defaultsKey) private var menuBarQuotaClaude5h = true
    @AppStorage(MenuBarQuotaSource.claudeWeek.defaultsKey) private var menuBarQuotaClaudeWeek = false
    @AppStorage(MenuBarQuotaSource.claudeFable.defaultsKey) private var menuBarQuotaClaudeFable = false
    @AppStorage(MenuBarQuotaSource.codex5h.defaultsKey) private var menuBarQuotaCodex5h = false
    @AppStorage(MenuBarQuotaSource.codexWeek.defaultsKey) private var menuBarQuotaCodexWeek = true
    @AppStorage(MenuBarQuotaSource.kimi5h.defaultsKey) private var menuBarQuotaKimi5h = false
    @AppStorage(MenuBarQuotaSource.kimiSubscription.defaultsKey) private var menuBarQuotaKimiSubscription = false
    @AppStorage(MenuBarQuotaSource.grok.defaultsKey) private var menuBarQuotaGrok = false
    @AppStorage(MenuBarQuotaSource.antigravityGeminiWeek.defaultsKey) private var menuBarQuotaAntigravityGeminiWeek = false
    @AppStorage(MenuBarQuotaSource.antigravityGemini5h.defaultsKey) private var menuBarQuotaAntigravityGemini5h = false
    @AppStorage(MenuBarQuotaSource.antigravityClaudeGPTWeek.defaultsKey) private var menuBarQuotaAntigravityClaudeGPTWeek = false
    @AppStorage(MenuBarQuotaSource.antigravityClaudeGPT5h.defaultsKey) private var menuBarQuotaAntigravityClaudeGPT5h = false
    @AppStorage(MenuBarQuotaSource.antigravityArgonWeek.defaultsKey) private var menuBarQuotaAntigravityArgonWeek = false
    @State private var copyFeedback = false
    @State private var copiedToolID: String?

    private var toolVisibility: UsageToolVisibility {
        UsageToolVisibility(
            claude: showClaude, codex: showCodex, skydive: showSkydive, gemini: showGemini,
            cursor: showCursor, zed: showZed, kiro: showKiro, sub2api: showSub2API, zai: showZai,
            grok: showGrok,
            grokBot: showGrokBot,
            doubaoWork: showDoubaoWork,
            qoder: showQoder, qoderwork: showQoderWork, qodercli: showQoderCli,
            qodercliCN: showQoderCliCN,
            hermes: showHermes, zcode: showZcode, mimocode: showMimoCode, deveco: showDevEcoCode,
            openclaw: showOpenClaw, pi: showPi, primeAgent: showPrimeAgent,
            workbuddy: showWorkBuddy, workbuddyAI: showWorkBuddyAI,
            codebuddy: showCodeBuddy,
            deepseekHarness: showDeepSeekHarness,
            opencode: showOpenCode, qwencode: showQwenCode, kimicode: showKimiCode,
            muse: showMuse, musecode: showMuseCode, cmdcode: showCmdCode,
            reasonix: showReasonix, traeCLI: showTraeCLI, copilot: showCopilot,
            devin: showDevin, minimax: showMiniMax
        )
    }

    private var visibleCount: Int {
        [showClaude, showCodex, showSkydive && store.usage?.skydive.hasActivity == true,
         showGemini, showCursor, showZed, showKiro, showSub2API, showZai,
         showGrok, showGrokBot, showDoubaoWork, showQoder, showQoderWork, showQoderCli, showQoderCliCN, showHermes,
         showZcode, showMimoCode, showDevEcoCode,
         showOpenClaw, showPi, showWorkBuddy, showWorkBuddyAI, showDeepSeekHarness,
         showCodeBuddy,
         showOpenCode, showQwenCode,
         showQwenWork, showKimiCode, showMuse, showMuseCode, showCmdCode, showReasonix, showTraeCLI,
         showCopilot, showPrimeAgent, showDevin,
         showMiniMax].filter { $0 }.count
    }
    private var hasMultipleDevices: Bool { store.syncEnabled && !store.peers.isEmpty }
    private var useWide: Bool { visibleCount > 2 }
    private var panelWidth: CGFloat { useWide ? 640 : Theme.panelWidth }
    private var settingsPanelWidth: CGFloat { 640 }
    private var settingsColumnWidth: CGFloat {
        (settingsPanelWidth - Theme.outerPad * 2 - 11) / 2
    }
    private var settingsMenuPickerWidth: CGFloat { settingsColumnWidth - 40 }

    private var maxPanelHeight: CGFloat {
        layout.contentSize.height
    }

    private var projectPanelHeight: CGFloat {
        let visibleRows = min(projectTrail.index?.count ?? 5, 7)
        return min(maxPanelHeight, min(720, max(360, 150 + CGFloat(visibleRows) * 84)))
    }

    private var debugSummary: String {
        guard !debugOutput.isEmpty else { return "" }
        let lines = debugOutput.components(separatedBy: .newlines)
        let exit = lines.first(where: { $0.hasPrefix("exit:") }) ?? ""
        let json = lines.first(where: { $0.hasPrefix("json:") }) ?? ""
        let errors = lines.first(where: { $0.hasPrefix("errors:") }) ?? ""
        return [exit, json, errors].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 每一页要多宽。首页随卡片数在窄版（322）与宽版之间变，其余页面有自己的下限。
    private func pageWidth(for mode: PanelMode) -> CGFloat {
        switch mode {
        case .settings, .quotaHistory: return settingsPanelWidth
        case .cards: return panelWidth
        case .dashboard, .projects: return max(panelWidth, 420)
        }
    }

    /// Use the already loaded dashboard counters. January's current-year
    /// counter belongs to the new year, so consult dated history instead.
    private var storyReminder: Int? {
        let now = Date()
        guard let year = WrappedStory.reminderYear(dismissedYear: storyBannerDismissedYear, on: now),
              let usage = store.usage else { return nil }
        if Calendar(identifier: .gregorian).component(.year, from: now) == year {
            return DashboardView.usageTotalTokens(usage, .year) > 0 ? year : nil
        }
        if store.localUsage?.annualPrice?.year == year ||
            DashboardRepository.shared.payload(for: .all)?.wrappedYears.contains(year) == true { return year }
        guard store.syncEnabled && store.showAllDevices else { return nil }
        let prefix = "\(year)-"
        return store.peers.contains { peer in
            peer.dashboard?.daily.contains { $0.tokens > 0 && $0.date.hasPrefix(prefix) } == true
        } ? year : nil
    }

    private func reminderEstimate(_ year: Int) -> AnnualEstimate? {
        guard let usage = store.usage else { return nil }
        if !WrappedStory.isClosed(year: year) {
            let range = RangeBoundary(start: "\(year)-01-01", end: "\(year + 1)-01-01")
            let merged = store.syncEnabled && store.showAllDevices && store.allDevicesUsage != nil &&
                store.peers.contains { $0.rangeBounds[RangeKey.year.rawValue] == range }
            return AnnualReviewProjection.estimate(from: usage, year: year, merged: merged)
        }
        // January's live counters have already reset. Never borrow them for
        // December, or trigger a new dashboard scan to decorate a reminder.
        let local = DashboardRepository.shared.payload(for: .all)?.days.rows ?? []
        let peers = store.syncEnabled && store.showAllDevices ? store.peers : []
        return AnnualReviewProjection.previousEstimate(year: year, local: local, peers: peers,
                                                       retained: store.localUsage?.annualPrice)
    }

    private func acknowledgeStory(_ year: Int) {
        guard !measuring, WrappedStory.reminderYear(dismissedYear: storyBannerDismissedYear) == year else { return }
        storyBannerDismissedYear = year
    }

    private func openWrappedStory(year: Int) {
        guard !measuring, let onOpenReview else { return }
        acknowledgeStory(year)
        onOpenReview(year)
    }

    var body: some View {
        let w = pageWidth(for: mode)
        Group {
            if scrollable {
                if mode == .projects {
                    projectPanelContent
                        .frame(width: w, height: projectPanelHeight)
                        .environment(\.colorScheme, .dark)
                        .id(appLanguage)
                } else {
                    // 换语言时整棵内容树重建：各页面是独立视图，输入不变时不会自己重算文案。
                    // 至少撑满画布：面板按最长的页签定高，内容短的页签里页脚贴到底边。
                    ScrollView(.vertical, showsIndicators: false) {
                        panelContent
                            .frame(minHeight: maxPanelHeight, alignment: .top)
                            .id(appLanguage)
                    }
                        .frame(width: w)
                        .frame(maxHeight: maxPanelHeight)
                        .environment(\.colorScheme, .dark)
                }
            } else {
                panelContent
                    .id(appLanguage)
                    .frame(width: w, alignment: .top)
                    // 量自然高度时不要让页脚 Spacer 和卡片撑满探针的高度提案。
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.colorScheme, .dark)
            }
        }
        .frame(
            width: scrollable ? layout.contentSize.width : nil,
            height: scrollable ? layout.contentSize.height : nil,
            alignment: .top
        )
        .background {
            if scrollable {
                // Leave the top edge on the native popover material, shared with
                // its arrow, then blend into the existing tinted panel background.
                Theme.bg
                    .background(VisualEffect())
                    .mask(alignment: .top) {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: 24)
                            Color.black
                        }
                    }
            } else if OffscreenRender.suppressTips {
                // ImageRenderer cannot draw an AppKit visual effect view.
                Theme.bg
            } else if !measuring {
                Theme.bg.background(VisualEffect())
            }
        }
        .modifier(CodexRateOverlay(presenter: tierPresenter,
                                   models: store.usage?.codex.ranges.get(sel).models ?? [],
                                   visible: scrollable && store.popoverVisible && showCodex && mode == .cards,
                                   range: sel))
        // 换到宽度不同的页面时，由 App 按新页面重新摆放弹窗（issue #105）。
        .onChange(of: mode) { next in
            customDates = false
            layout.pageDidChange(next.rawValue, width: pageWidth(for: next))
        }
    }

    private var projectPanelContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            ScrollView(.vertical, showsIndicators: true) {
                ProjectTrailView(store: projectTrail, measuring: measuring)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            footer
        }
        .padding(Theme.outerPad)
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            if customDates, let usage = store.usage {
                DateRangeUsageView(labels: ledgerLabels(for: usage), updated: store.lastUpdated) { customDates = false }
            } else if mode == .quotaHistory {
                QuotaHistoryView(history: store.quotaHistory, onLoad: store.loadQuotaDetail,
                                 measuring: measuring, antigravity: store.usage?.antigravity,
                                 mergeAntigravityWeeks: store.syncEnabled && store.showAllDevices &&
                                     store.syncManager.config?.sync_antigravity_weekly == true)
                    .onChange(of: store.usage?.antigravity.updated) { _ in
                        // A confirmed refill can keep the same weekly deadline.
                        guard !measuring, store.popoverVisible else { return }
                        store.loadQuotaDetail()
                    }
            } else if mode == .dashboard {
                DashboardView(store: store, measuring: measuring, onOpenStory: openWrappedStory)
            } else if mode == .projects {
                ProjectTrailView(store: projectTrail, measuring: measuring)
            } else if mode == .settings {
                settingsContent
            } else {
                if let year = storyReminder {
                    WrappedStoryBanner(year: year, estimate: reminderEstimate(year), onDismiss: {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { acknowledgeStory(year) }
                    }, action: { openWrappedStory(year: year) })
                    .transition(.opacity)
                }
                AntigravityRefreshView(state: store.antigravityUpdates) { quota in
                    usageCards(preview: quota)
                }
            }
            // 内容比面板短时由上面撑满画布，空出来的高度都给这个 Spacer，页脚贴到底边；
            // 内容长时它高度为 0，页脚照旧跟在内容末尾。量尺寸时不撑，不影响自然高度。
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                footer
            }
        }
        .padding(Theme.outerPad)
    }

    private func ledgerLabels(for usage: Usage) -> [String: (String, Color)] {
        var labels = Dictionary(uniqueKeysWithValues: toolCards(for: usage).map {
            ($0.id.replacingOccurrences(of: "-", with: "_"), ($0.name, $0.tint))
        })
        labels["qoder_ide"] = labels["qoder"]
        labels["codex_reserve"] = ("Luna Reserve", Theme.codex)
        labels["gemini"] = ("Gemini / Antigravity", Theme.gemini)
        return labels
    }

    private var dateRangeButton: some View {
        Button { customDates = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                if useWide { Text(L("自定义日期")) }
            }
            .font(.system(size: Theme.fontSize(11), weight: .medium))
            .padding(7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("自定义日期"))
        .tip(L("自定义日期"))
    }

    // MARK: - 品牌头部
    private var compactControls: Bool { pageWidth(for: mode) <= 420 }

    var header: some View {
        // Keep one header height when peer snapshots arrive after the panel opens.
        let compact = compactControls
        let scope = hasMultipleDevices && !customDates
        let showsTimer = !compact || !scope || mode != .cards
        return HStack(spacing: compact ? 5 : 9) {
            Button {
                if mode != .cards { withAnimation(.easeInOut(duration: 0.35)) { mode = .cards } }
            } label: {
                HStack(spacing: 9) {
                    if showsTimer {
                        Image(systemName: "timer")
                            .font(.system(size: Theme.fontSize(16), weight: .bold))
                            .foregroundStyle(Theme.brand)
                            .overlay { BrandDecoration() }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Tokei")
                            .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                            .tracking(0.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .overlay {
                                // In a narrow multi-device header the wordmark replaces the timer.
                                if !showsTimer { BrandDecoration(wordmark: true) }
                            }
                        if compact {
                            updateStamp
                        } else {
                            Text(L("知度 · AI 用量"))
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Theme.tTertiary)
                                .lineLimit(1)
                        }
                    }
                    .fixedSize(horizontal: !compact, vertical: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tip(L("主页"))
            UpdatePill(visible: store.popoverVisible)
            if store.syncFailStreak >= 3 {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(.orange)
                    .help(L("多设备同步已连续失败 %@ 次：%@\n%@", store.syncFailStreak, store.syncStatus, store.syncDetail))
            }
            Spacer(minLength: 0)
            if mode == .dashboard && !customDates && store.usage != nil { dateRangeButton }
            if scope { deviceScopePicker }
            if !compact { updateStamp }
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .projects ? .cards : .projects }
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .projects ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("项目足迹"))
            Button {
                mode = mode == .quotaHistory ? .cards : .quotaHistory
            } label: {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .quotaHistory ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("额度曲线"))
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .dashboard ? .cards : .dashboard }
            } label: {
                Image(systemName: "chart.bar")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .dashboard ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("数据面板"))
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { mode = mode == .settings ? .cards : .settings }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(mode == .settings ? Theme.claude : Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .tip(L("设置"))
        }
        .frame(minHeight: compact ? Theme.fontSize(30) : nil)
    }

    private var updateStamp: some View {
        Text(store.lastUpdated)
            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            .foregroundStyle(Theme.tTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .help(store.lastUpdated)
    }

    var deviceScopePicker: some View {
        Picker("", selection: $store.showAllDevices) {
            Text(L("本机")).tag(false)
            Text(L("全部")).tag(true)
        }
        .pickerStyle(.segmented)
        .frame(width: 92)
        .controlSize(.mini)
        .onChange(of: store.showAllDevices) { _ in store.applyDisplayMode() }
        .tip(L("数据范围"))
    }

    private func displayUsage(with preview: ProviderQuotaStat?) -> Usage? {
        guard let preview, var snapshot = store.usage else { return store.usage }
        // Do not insert, reorder or resize a card on each partial account response.
        // A warm panel already has a coherent snapshot. Publish its replacement once.
        if snapshot.antigravity.available || snapshot.antigravity.status != nil { return snapshot }
        snapshot.antigravity = preview
        return snapshot
    }

    @ViewBuilder
    private func usageCards(preview quota: ProviderQuotaStat?) -> some View {
        if let u = displayUsage(with: quota) {
            let cards = toolCards(for: u)
            HStack(spacing: 6) {
                SegmentedTabs(sel: $sel, compact: compactControls)
                dateRangeButton
            }
            toolCardsLayout(cards.filter { $0.visible && $0.active }, usage: u)
            inactiveToolsLine(cards)
        } else {
            if showGemini, let quota {
                Card(tint: Theme.gemini, liftsOnHover: false) {
                    VStack(alignment: .leading, spacing: 11) {
                        cardHead("Gemini / Antigravity", tint: Theme.gemini, toolID: "gemini")
                        geminiQuotaAccounts(quota)
                    }
                }
            }
            HStack(spacing: 8) {
                Spacer()
                if let error = store.loadError {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.claude)
                    Text(error)
                        .font(.system(size: Theme.fontSize(12), weight: .medium))
                        .foregroundStyle(Theme.tSecondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }
            .frame(height: 90)
        }
    }

    private func toolCards(for u: Usage) -> [ToolCardItem] {
        let cr = u.claude.ranges.get(sel), xr = u.codex.ranges.get(sel)
        let geminiRange = u.gemini.ranges.get(sel)
        let kr = u.grok.ranges.get(sel)
        let grokBotDisplay: (key: RangeKey, range: QoderRange, usage: TokenUsageRange) = {
            let selected = u.grokBot.ranges.get(sel)
            let selectedUsage = u.grokBot.quota.usage?.ranges.get(sel) ?? TokenUsageRange()
            if selected.sessions > 0 || selected.calls > 0 || selected.turns > 0 ||
                selectedUsage.totalTokens > 0 || selectedUsage.requests > 0 {
                return (sel, selected, selectedUsage)
            }
            for key in [RangeKey.today, .yesterday, .week, .lastWeek, .month, .year, .all]
                where key != sel {
                let candidate = u.grokBot.ranges.get(key)
                let candidateUsage = u.grokBot.quota.usage?.ranges.get(key) ?? TokenUsageRange()
                if candidate.sessions > 0 || candidate.calls > 0 || candidate.turns > 0 ||
                    candidateUsage.totalTokens > 0 || candidateUsage.requests > 0 {
                    return (key, candidate, candidateUsage)
                }
            }
            return (sel, selected, selectedUsage)
        }()
        let qr = u.qoder.ranges.get(sel), qwr = u.qoderwork.ranges.get(sel)
        let qclir = u.qodercli.ranges.get(sel), qclicnr = u.qodercliCN.ranges.get(sel)
        let hr = u.hermes.ranges.get(sel)
        let zr = u.zcode.ranges.get(sel), mr = u.mimocode.ranges.get(sel)
        let der = u.deveco.ranges.get(sel)
        let lr = u.openclaw.ranges.get(sel), pr = u.pi.ranges.get(sel)
        let par = u.prime_agent.ranges.get(sel)
        let wr = u.workbuddy.ranges.get(sel), wair = u.workbuddyAI.ranges.get(sel)
        let cbr = u.codebuddy.ranges.get(sel)
        let openCodeRange = u.opencode.ranges.get(sel)
        let openCodeGoQuota = (openCodeGoQuotaEnabled || Shot.isOffline) ? u.opencode.quota : nil
        let dshr = u.deepseekHarness.ranges.get(sel)
        let cursorUsage = u.cursor.usage?.ranges.get(sel) ?? TokenUsageRange()
        let zaiUsage = u.zai.usage?.ranges.get(sel) ?? TokenUsageRange()
        let qcr = u.qwencode.ranges.get(sel), kcr = u.kimicode.ranges.get(sel)
        let mcr = u.musecode.ranges.get(sel), ccr = u.cmdcode.ranges.get(sel)
        let rx = u.reasonix.ranges.get(sel), trae = u.trae_cli.ranges.get(sel)
        let cpr = u.copilot.ranges.get(sel)
        let dvr = u.devin.ranges.get(sel), mmr = u.minimax.ranges.get(sel)
        return [
            ToolCardItem(id: "claude", name: "Claude", visible: showClaude,
                         active: cr.hasUsage || u.claude.q5 != nil ||
                             u.claude.q7 != nil || u.claude.qf != nil,
                         tint: Theme.claude,
                         content: AnyView(claudeBlock(u.claude, cr))),
            ToolCardItem(id: "codex", name: "Codex", visible: showCodex,
                         active: xr.hasUsage || u.codex.reserveRanges?.get(sel).hasUsage == true ||
                             u.codex.hasQuotaData,
                         tint: Theme.codex, content: AnyView(codexBlock(u.codex, xr))),
            ToolCardItem(id: "skydive", name: "Skydive",
                         visible: showSkydive && (!u.codex.excludesSkydive || u.skydive.hasActivity),
                         active: u.skydive.hasActivity, tint: Theme.skydive,
                         content: AnyView(skydiveBlock(u.skydive, codex: u.codex))),
            ToolCardItem(id: "gemini", name: "Gemini", visible: showGemini,
                         active: geminiRange.hasUsage || u.antigravity.available || u.antigravity.status != nil,
                         tint: Theme.gemini,
                         content: AnyView(geminiBlock(geminiRange, profiles: u.gemini.profiles ?? [], quota: u.antigravity))),
            ToolCardItem(id: "cursor", name: L("Grok Build 账号"), visible: showCursor,
                         active: cursorUsage.totalTokens > 0 || cursorUsage.requests > 0 ||
                             u.cursor.status == "protected_login" ||
                             (u.cursor.available && (!u.cursor.windows.isEmpty || !u.cursor.details.isEmpty)),
                         tint: Theme.cursor,
                         presentation: cursorUsage.totalTokens > 0 || cursorUsage.requests > 0 ? .standard : .compactStatus,
                         content: AnyView(providerQuotaBlock(
                            L("Grok Build 账号"), quota: u.cursor, usage: cursorUsage,
                            modelsOpen: $cursorModelsOpen, tint: Theme.cursor,
                            toolID: "cursor",
                            setupHint: u.cursor.status == "protected_login"
                                ? L("桌面端登录信息已加密，暂时无法读取账号额度和用量。无需重新登录。")
                                : L("请先登录 Grok Build 桌面端（原 Cursor）。")))),
            ToolCardItem(id: "zed", name: "Zed", visible: showZed, active: showZed,
                         tint: Theme.zed, presentation: .compactStatus,
                         content: AnyView(providerQuotaBlock(
                            "Zed", quota: u.zed, tint: Theme.zed,
                            setupHint: L("请先在 Zed 中登录 GitHub，再到设置的「Provider 额度」中授权读取登录态。")))),
            ToolCardItem(id: "kiro", name: "Kiro", visible: showKiro, active: showKiro,
                         tint: Theme.kiro, presentation: .compactStatus,
                         content: AnyView(providerQuotaBlock(
                            "Kiro", quota: u.kiro, tint: Theme.kiro,
                            setupHint: kiroQuotaHint(u.kiro.status)))),
            ToolCardItem(id: "sub2api", name: "Sub2API", visible: showSub2API, active: showSub2API,
                         tint: Theme.sub2api, presentation: .compactStatus,
                         content: AnyView(providerQuotaBlock(
                            "Sub2API", quota: u.sub2api, tint: Theme.sub2api,
                            setupHint: L("请在设置的「Provider 额度」中保存 Base URL 与 Group API Key。")))),
            ToolCardItem(id: "zai", name: "z.ai / GLM", visible: showZai,
                         active: u.zai.available || zaiUsage.totalTokens > 0,
                         tint: Theme.zai,
                         presentation: zaiUsage.totalTokens > 0 ? .standard : .compactStatus,
                         content: AnyView(providerQuotaBlock(
                            "z.ai / GLM", quota: u.zai, usage: zaiUsage,
                            modelsOpen: $zaiModelsOpen, tint: Theme.zai,
                            toolID: "zai",
                            setupHint: L("请在设置的「Provider 额度」中选择区域并保存 API Key。")))),
            ToolCardItem(id: "grok", name: "Grok Build CLI", visible: showGrok,
                         active: kr.sessions > 0 || kr.usage_calls > 0 || u.grok.pct != nil,
                         tint: Theme.grok,
                         content: AnyView(grokBlock(u.grok, kr))),
            ToolCardItem(id: "grok-bot", name: "Grok Bot", visible: showGrokBot,
                         active: grokBotDisplay.range.sessions > 0 ||
                             grokBotDisplay.range.calls > 0 ||
                             grokBotDisplay.usage.totalTokens > 0 ||
                             grokBotDisplay.usage.requests > 0 ||
                             u.grokBot.quota.available,
                         tint: Theme.grokBot,
                         presentation: grokBotDisplay.range.sessions == 0 &&
                             grokBotDisplay.range.calls == 0 &&
                             grokBotDisplay.range.turns == 0 &&
                             grokBotDisplay.usage.totalTokens == 0 &&
                             grokBotDisplay.usage.requests == 0 &&
                             u.grokBot.quota.available
                             ? .compactStatus : .standard,
                         content: AnyView(grokBotBlock(
                            u.grokBot, grokBotDisplay.range, grokBotDisplay.usage,
                            displayedRange: grokBotDisplay.key))),
            ToolCardItem(id: "doubaowork", name: "Doubao Work", visible: showDoubaoWork,
                         active: u.doubaoWork.hasActivity, tint: Theme.doubaoWork,
                         content: AnyView(doubaoWorkBlock(u.doubaoWork.ranges.get(sel)))),
            ToolCardItem(id: "qoder", name: "Qoder Desktop", visible: showQoder,
                         active: qr.calls > 0 || qr.in + qr.cached + qr.out > 0 || u.qoder.billing?.ranges[sel.rawValue] != nil,
                         tint: Theme.qoder, content: AnyView(qoderIdeBlock(u.qoder, qr))),
            ToolCardItem(id: "qoderwork", name: "QoderWork", visible: showQoderWork,
                         active: qwr.calls > 0 || qwr.totalTokens > 0,
                         tint: Theme.qoderwork, content: AnyView(qoderworkBlock(u.qoderwork, qwr))),
            ToolCardItem(id: "qodercli", name: "Qoder CLI", visible: showQoderCli,
                         active: qclir.calls > 0 || qclir.totalTokens > 0,
                         tint: Theme.qodercli, content: AnyView(qodercliBlock(
                            u.qodercli, qclir, name: sessionNames.title(for: "qodercli", fallback: "Qoder CLI"),
                            toolID: "qodercli",
                            tint: Theme.qodercli, modelsOpen: $qoderCliModelsOpen))),
            ToolCardItem(id: "qodercli_cn", name: "Qoder CN", visible: showQoderCliCN,
                         active: qclicnr.calls > 0 || qclicnr.totalTokens > 0,
                         tint: Theme.qodercliCN, content: AnyView(qodercliBlock(
                            u.qodercliCN, qclicnr, name: sessionNames.title(for: "qodercli_cn", fallback: "Qoder CN"),
                            toolID: "qodercli_cn",
                            tint: Theme.qodercliCN, modelsOpen: $qoderCliCNModelsOpen))),
            ToolCardItem(id: "hermes", name: "Hermes", visible: showHermes, active: hr.sessions > 0,
                         tint: Theme.hermes, content: AnyView(hermesBlock(hr, modelsOpen: $hermesModelsOpen))),
            ToolCardItem(id: "zcode", name: "ZCode", visible: showZcode, active: zr.sessions > 0,
                         tint: Theme.zcode, content: AnyView(tokenUsageBlock(title: "ZCode", zr, tint: Theme.zcode, modelsOpen: $zcodeModelsOpen, toolID: "zcode"))),
            ToolCardItem(id: "mimocode", name: "MiMoCode", visible: showMimoCode, active: mr.sessions > 0,
                         tint: Theme.mimocode, content: AnyView(tokenUsageBlock(title: "MiMoCode", mr, tint: Theme.mimocode, modelsOpen: $mimocodeModelsOpen, toolID: "mimocode"))),
            ToolCardItem(id: "deveco", name: "DevEco Code", visible: showDevEcoCode, active: der.sessions > 0,
                         tint: Theme.deveco, content: AnyView(tokenUsageBlock(title: "DevEco Code", der, tint: Theme.deveco, modelsOpen: $devecoModelsOpen, toolID: "deveco"))),
            ToolCardItem(id: "openclaw", name: "OpenClaw", visible: showOpenClaw,
                         active: lr.tasks > 0 || lr.in + lr.out + lr.cr + lr.cw + lr.reason > 0,
                         tint: Theme.openclaw, content: AnyView(openclawBlock(lr, modelsOpen: $openClawModelsOpen))),
            ToolCardItem(id: "pi", name: "Pi", visible: showPi, active: pr.sessions > 0,
                         tint: Theme.pi, content: AnyView(tokenUsageBlock(
                            title: sessionNames.title(for: "pi", fallback: "Pi Coding Agent"), pr,
                            tint: Theme.pi, modelsOpen: $piModelsOpen, toolID: "pi"))),
            ToolCardItem(id: "prime_agent", name: "Prime Agent", visible: showPrimeAgent, active: par.sessions > 0,
                         tint: Theme.primeAgent, content: AnyView(tokenUsageBlock(title: "Prime Agent", par, tint: Theme.primeAgent, modelsOpen: $primeAgentModelsOpen, toolID: "prime_agent"))),
            ToolCardItem(id: "workbuddy", name: "WorkBuddy", visible: showWorkBuddy, active: wr.sessions > 0,
                         tint: Theme.workbuddy, content: AnyView(tokenUsageBlock(title: "WorkBuddy", wr, tint: Theme.workbuddy, modelsOpen: $workBuddyModelsOpen, showsCredits: true, toolID: "workbuddy"))),
            ToolCardItem(id: "workbuddy-ai", name: "WorkBuddy Intl.",
                         visible: showWorkBuddyAI, active: wair.sessions > 0,
                         tint: Theme.workbuddyAI,
                         content: AnyView(tokenUsageBlock(
                            title: "WorkBuddy Intl.", wair, tint: Theme.workbuddyAI,
                            modelsOpen: $workBuddyAIModelsOpen, showsCredits: true,
                            toolID: "workbuddy-ai"))),
            ToolCardItem(id: "codebuddy", name: "CodeBuddy", visible: showCodeBuddy,
                         active: cbr.sessions > 0 || cbr.totalTokens > 0 || cbr.credits > 0,
                         tint: Theme.codebuddy,
                         content: AnyView(tokenUsageBlock(
                            title: "CodeBuddy", cbr, tint: Theme.codebuddy,
                            modelsOpen: $codeBuddyModelsOpen, showsCost: false,
                            showsCredits: true, toolID: "codebuddy"))),
            ToolCardItem(id: "deepseek_harness", name: "DeepSeek Harness", visible: showDeepSeekHarness,
                         active: dshr.sessions > 0, tint: Theme.deepseekHarness,
                         content: AnyView(tokenUsageBlock(title: "DeepSeek Harness", dshr,
                                                          tint: Theme.deepseekHarness,
                                                          modelsOpen: $deepSeekHarnessModelsOpen,
                                                          inclusiveIO: true,
                                                          toolID: "deepseek_harness"))),
            ToolCardItem(id: "opencode", name: "OpenCode", visible: showOpenCode,
                         active: openCodeRange.sessions > 0 || openCodeGoQuota != nil,
                         tint: Theme.opencode,
                         content: AnyView(openCodeBlock(openCodeRange, quota: openCodeGoQuota))),
            ToolCardItem(id: "qwencode", name: "Qwen Code", visible: showQwenCode, active: qcr.sessions > 0,
                         tint: Theme.qwencode, content: AnyView(tokenUsageBlock(title: "Qwen Code", qcr, tint: Theme.qwencode, modelsOpen: $qwenCodeModelsOpen, toolID: "qwencode"))),
            ToolCardItem(id: "qwenwork", name: L("千问办公"), visible: showQwenWork,
                         active: qwenWorkQuotaEnabled || u.qwenwork.available ||
                             u.qwenwork.remaining != nil || !u.qwenwork.segments.isEmpty ||
                             u.qwenwork.shared != nil,
                         tint: Theme.qwenwork, content: AnyView(qwenWorkBlock(u.qwenwork))),
            ToolCardItem(id: "devin", name: "Devin", visible: showDevin,
                         active: dvr.sessions > 0 || u.devin.quota.available,
                         tint: Theme.devin,
                         content: AnyView(devinBlock(dvr, quota: u.devin.quota))),
            ToolCardItem(id: "minimax", name: "MiniMax Code", visible: showMiniMax,
                         active: mmr.sessions > 0 || u.minimax.quota.available,
                         tint: Theme.minimax,
                         content: AnyView(miniMaxBlock(mmr, quota: u.minimax.quota))),
            ToolCardItem(id: "kimicode", name: "Kimi Code", visible: showKimiCode,
                         active: kcr.sessions > 0 || u.kimicode.hasQuota || u.kimicode.hasStaleQuota,
                         tint: Theme.kimicode, content: AnyView(kimiCodeBlock(u.kimicode, kcr))),
            ToolCardItem(id: "muse", name: "Muse", visible: showMuse, active: showMuse,
                         tint: Theme.muse, content: AnyView(museBlock(u.muse))),
            ToolCardItem(id: "musecode", name: "Muse Code", visible: showMuseCode, active: mcr.sessions > 0,
                         tint: Theme.musecode, content: AnyView(tokenUsageBlock(title: "Muse Code", mcr, tint: Theme.musecode, modelsOpen: $museCodeModelsOpen, reasonIncludedInOutput: true, toolID: "musecode"))),
            ToolCardItem(id: "cmdcode", name: "Command Code", visible: showCmdCode, active: ccr.sessions > 0,
                         tint: Theme.cmdcode, content: AnyView(tokenUsageBlock(title: "Command Code", ccr, tint: Theme.cmdcode, modelsOpen: $cmdCodeModelsOpen, toolID: "cmdcode"))),
            ToolCardItem(id: "reasonix", name: "Reasonix", visible: showReasonix, active: rx.hasComponents,
                         tint: Theme.reasonix, content: AnyView(tokenUsageBlock(
                            title: "Reasonix", rx, tint: Theme.reasonix, modelsOpen: $reasonixModelsOpen,
                            showsRequests: true, toolID: "reasonix"))),
            ToolCardItem(id: "trae_cli", name: "TRAE Code CLI", visible: showTraeCLI, active: trae.hasComponents,
                         tint: Theme.traeCLI, content: AnyView(tokenUsageBlock(
                            title: "TRAE Code CLI", trae, tint: Theme.traeCLI, modelsOpen: $traeCLIModelsOpen,
                            toolID: "trae_cli"))),
            ToolCardItem(id: "copilot", name: "GitHub Copilot", visible: showCopilot,
                         active: cpr.sessions > 0 || cpr.credits > 0,
                         tint: Theme.copilot,
                         content: AnyView(copilotOutputBlock(cpr))),
        ]
    }

    @ViewBuilder
    private func toolCardsLayout(_ cards: [ToolCardItem], usage: Usage) -> some View {
        let ordered = UsageCardOrdering.sorted(cards) {
            UsageCardOrdering.tokens(for: $0.id, usage: usage, range: sel)
        }
        if useWide {
            EqualHeightGrid(columns: ordered.count == 1 ? 1 : 2, measurementCeiling: gridMeasurementCeiling)
                .cards(ordered, id: \.id, padding: Theme.cardPadding, probe: cardPrefixProbe) { item in
                    toolCard(item)
                }
        } else {
            VStack(spacing: 13) {
                ForEach(ordered) { item in
                    toolCard(item)
                }
            }
        }
    }

    private func toolCard(_ item: ToolCardItem) -> some View {
        // Scrolling under a stationary pointer must not animate each passing card.
        Card(tint: item.tint, wash: item.id == "muse" ? Theme.museWash : nil,
             liftsOnHover: false, content: item.makeContent)
            .id(cardContentIdentity(for: item))
    }

    private func cardContentIdentity(for item: ToolCardItem) -> String {
        let presentation = item.presentation == .compactStatus ? "compact" : "standard"
        return "\(item.id):\(presentation):\(sel.rawValue):\(store.syncEnabled):\(store.showAllDevices)"
    }

    // MARK: - Claude 卡片
    @ViewBuilder
    func claudeBlock(_ c: ClaudeStat, _ r: ClaudeRange) -> some View {
        let quotaState = SubscriptionQuotaState.resolve([
            (value: c.q5, stale: c.q5_stale),
            (value: c.q7, stale: c.q7_stale),
            (value: c.qf, stale: c.qf_stale),
        ])
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Claude Code", tint: Theme.claude, sessions: r.sessions, toolID: "claude")
            if r.hasUsage {
                let unresolved = r.models.contains { RoutedEstimate.unresolved($0.name) }
                CostHeadline(value: Fmt.human(r.in + r.out + r.cr + r.cw), caption: L("%@ 总量", sel.label), tint: Theme.claude)
                metricGrid([
                    .init("dollarsign.circle", L("≈成本"), RoutedEstimate.label(r.cost, unresolved: unresolved)),
                ], hit: r.hit, extra: [
                    .init("arrow.down", L("输入"), Fmt.human(r.in)),
                    .init("arrow.up", L("输出"), Fmt.human(r.out)),
                    .init("bolt.fill", L("缓存读"), Fmt.human(r.cr)),
                    .init("square.stack.3d.up.fill", L("缓存写"), Fmt.human(r.cw)),
                ] + perfMetrics(r.perf), tint: Theme.claude)
                if unresolved { unresolvedRouteNote }
                let models = r.models.filter { $0.name != "合成" } // l10n-ignore
                if !models.isEmpty {
                    modelDisclosure(models, open: $claudeModelsOpen, tint: Theme.claude) { m in
                        let denom = m.cr + m.cw + m.in
                        let hit = denom > 0 ? Double(m.cr) / Double(denom) * 100 : 0
                        return ModelRow(name: m.name, pin: m.pin, pout: m.pout, pcr: m.pcr ?? 0,
                                       cost: m.cost, total: m.total, hit: hit,
                                       tokIn: m.in, tokOut: m.out, tokCR: m.cr, tokCW: m.cw,
                                       perf: r.perf?.model(named: m.name),
                                       webSearches: m.web_searches ?? 0, webFetches: m.web_fetches ?? 0)
                    }
                }
            } else if quotaState != .unavailable {
                usageEmptyHint(recent: recentUsageHint { key in
                    let range = c.ranges.get(key)
                    return range.in + range.out + range.cr + range.cw
                })
            }

            if c.desktop_recorded_only == true {
                Text(L("Claude Desktop 仅统计本机留有日期和 Token 计数的回复。"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if quotaState != .unavailable {
                thinDivider
                if let q5 = c.q5 {
                    quotaRow(title: L("5h 剩余"), pct: 100 - q5, reset: c.q5_reset,
                             tint: Theme.claude, stale: c.q5_stale == true, dimWhenStale: false)
                }
                if let q7 = c.q7 {
                    quotaRow(title: L("周 · 全部剩余"), pct: 100 - q7, reset: c.q7_reset,
                             tint: Theme.claude, stale: c.q7_stale == true, dimWhenStale: false)
                    CycleSpendRow(tool: "claude", reset: c.q7_reset)
                }
                if let qf = c.qf {
                    quotaRow(title: L("周 · Fable 剩余"), pct: 100 - qf, reset: c.qf_reset,
                             tint: .orange, stale: c.qf_stale == true, dimWhenStale: false)
                }
                claudeQuotaStatus(c)
            } else if r.hasUsage {
                thinDivider
                quotaStateNotice(
                    title: L("暂未获取到额度数据"),
                    detail: claudeCLIQuotaEnabled
                        ? L("用量统计不受影响；登录态或网络恢复后会自动重试。")
                        : L("仅使用 CLI 时，可在「隐私与额度」开启 Claude Code CLI 额度查询。"),
                    source: L("Claude Code 额度缓存"),
                    updated: c.q_updated,
                    tint: Theme.claude
                )
            }
        }
    }

    // MARK: - Codex 卡片
    @ViewBuilder
    func codexBlock(_ x: CodexStat, _ r: CodexRange) -> some View {
        let reserve = x.reserveRanges?.get(sel)
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Codex", tint: Theme.codex, sessions: r.sessions, toolID: "codex")
            if r.hasUsage {
                let unresolved = r.models.contains { RoutedEstimate.unresolved($0.name) }
                let combined = store.syncEnabled && store.showAllDevices
                    && r.tokens > (store.localUsage?.codex.ranges.get(sel).tokens ?? r.tokens)
                CostHeadline(value: Fmt.human(r.tokens),
                             caption: combined ? L("%@ 总量 · 多设备会话", sel.label) : L("%@ 总量 · 本机会话", sel.label),
                             tint: Theme.codex)
                    .help(L("按所选日期汇总设备上的会话和已保存历史，可能与 Codex 账号累计不同。"))
                metricGrid([.init("dollarsign.circle", L("≈成本"), RoutedEstimate.label(r.cost, unresolved: unresolved))],
                    hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("arrow.down", L("输入"), Fmt.human(r.in)),
                        .init("bolt.fill", L("缓存读"), Fmt.human(r.cached)),
                        .init("arrow.up", L("输出"), Fmt.human(r.out)),
                    ]
                    if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
                    return items + perfMetrics(r.perf)
                }(), tint: Theme.codex)
                if unresolved { unresolvedRouteNote }
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: $codexModelsOpen, tint: Theme.codex,
                                         reasonIncludedInOutput: true, perf: r.perf)
                }
            } else if x.hasQuotaData && reserve?.hasUsage != true {
                usageEmptyHint(recent: recentUsageHint { key in
                    let range = x.ranges.get(key)
                    return range.in + range.out + range.reason
                })
            }
            if x.hasQuotaData {
                thinDivider
            }
            if let p5 = x.p5 {
                quotaRow(title: L("5h 剩余"), pct: 100 - p5, reset: x.r5,
                         tint: Theme.codex, stale: x.p5_stale == true)
            }
            if let pw = x.pw {
                quotaRow(title: L("周剩余"), pct: 100 - pw, reset: x.rw,
                         tint: Theme.codex, stale: x.pw_stale == true)
                CycleSpendRow(tool: "codex", reset: x.rw)
            }
            if let month = x.monthlyQuota {
                quotaRow(title: L("月剩余"), pct: month.remaining, reset: month.reset,
                         tint: Theme.codex, stale: month.stale, belowOne: month.below_one)
            }
            // Reserve 常驻:额度行跟 5h/周排在一起;按模型紧跟额度行,不跟重置卡/plan隔开。
            if let q = x.reserveQuota, let pct = q.usedPercent {
                quotaRow(title: L("Reserve 剩余"), pct: 100 - pct, detail: L("常规额度外"),
                         reset: q.resetsAt, tint: Theme.codex, stale: q.stale == true)
            }
            // Reserve 用量明细:只有按模型一行,紧跟额度行。
            if let reserve, reserve.hasUsage {
                codexReserveBlock(reserve)
            }
            if x.p5_stale == true || x.pw_stale == true || x.monthlyQuota?.stale == true || x.reserveQuota?.stale == true {
                let now = Int(Date().timeIntervalSince1970)
                let resetPassed = (x.p5_stale == true && (x.r5 ?? Int.max) < now)
                    || (x.pw_stale == true && (x.rw ?? Int.max) < now)
                    || x.reserveQuota?.stale == true
                staleQuotaFootnote(
                    updated: x.q_updated,
                    help: resetPassed
                        ? L("窗口重置后本机又用过 Codex，旧读数不再准确；等下一条额度记录更新。")
                        : L("当前展示最近一次成功结果；登录态或网络恢复后会自动刷新。"))
            }
            if let cards = x.reset_cards, cards.count > 0 {
                codexResetCardsRow(cards)
            }
            if let plan = x.subscription?.label ?? x.plan {
                HStack {
                    Text(L("套餐")).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(plan)
                        .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tSecondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.codex.opacity(0.16)))
                }
            }
            if r.hasUsage && !x.hasQuotaData {
                thinDivider
                quotaStateNotice(
                    title: L("暂未获取到额度数据"),
                    detail: L("用量统计不受影响；检测到订阅周期后会自动展示。"),
                    source: L("Codex 本地状态"),
                    updated: nil,
                    tint: Theme.codex
                )
            }
        }
    }

    // MARK: - Kimi Code 卡片
    // 额度来自官方 usages 接口,登录态由 Kimi Code CLI 自己刷新(有效期很短),
    // 因此这里必须能表达"读数已过期",而不是把上一次的百分比一直显示下去。
    @ViewBuilder
    func kimiCodeBlock(_ x: KimiCodeStat, _ r: TokenUsageRange) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Kimi Code", tint: Theme.kimicode, sessions: r.sessions, toolID: "kimicode")
            if r.sessions > 0 {
                CostHeadline(value: Fmt.human(r.in + r.out + r.cr + r.cw + r.reason),
                             caption: L("%@ 总量", sel.label), tint: Theme.kimicode)
                let metrics: [Metric] = {
                    var items = tokenUsageMetrics(r, showEmptyCacheWrite: false)
                    if r.requests > 0 {
                        items.append(.init("waveform", L("调用"), Fmt.human(r.requests)))
                    }
                    if let tools = r.tool_calls, tools > 0 {
                        items.append(.init("wrench.and.screwdriver", L("工具调用"), Fmt.human(tools)))
                    }
                    return items + perfMetrics(r.perf, speedHelp: r.perf.map {
                        L("按 %@ 次匹配的模型调用计算，输出 Token 总数除以解码总时长，排除首字等待和工具执行。", $0.n)
                    })
                }()
                metricGrid([], hit: r.hit, extra: metrics, tint: Theme.kimicode)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: $kimiCodeModelsOpen, tint: Theme.kimicode, perf: r.perf)
                }
            } else if x.hasQuota {
                usageEmptyHint(recent: recentUsageHint { key in
                    let range = x.ranges.get(key)
                    return range.in + range.out + range.cr + range.cw + range.reason
                })
            } else {
                emptyHint
            }
            if x.hasQuota || x.hasStaleQuota {
                thinDivider
            }
            if let p5 = x.p5 {
                quotaRow(title: L("5h 剩余"), pct: 100 - p5, reset: x.r5,
                         tint: Theme.kimicode, stale: x.p5_stale == true)
            }
            if let weekly = x.p7 {
                quotaRow(title: L("周剩余"), pct: 100 - weekly, reset: x.r7,
                         tint: Theme.kimicode, stale: x.p7_stale == true)
            }
            if let pw = x.pw {
                let title = x.subscription_period == "month" ? L("月剩余") :
                    x.subscription_period == "week" ? L("周剩余") : L("订阅额度剩余")
                quotaRow(title: title, pct: 100 - pw, reset: x.rw,
                         tint: Theme.kimicode, stale: x.pw_stale == true)
            }
            if x.hasStaleQuota {
                staleQuotaFootnote(
                    updated: x.q_updated,
                    help: L("Tokei 只读查询额度。登录过期时，请在 Kimi Code CLI 中恢复登录。"))
            }
            if let plan = x.plan, !plan.isEmpty {
                HStack {
                    Text(L("套餐")).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(plan.replacingOccurrences(of: "LEVEL_", with: ""))
                        .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tSecondary)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.kimicode.opacity(0.16)))
                }
            }
            if r.sessions > 0 && !x.hasQuota && !x.hasStaleQuota {
                thinDivider
                quotaStateNotice(
                    title: L("暂未获取到额度数据"),
                    detail: L("桌面端用量可直接统计。查询额度需要有效的 Kimi Code CLI 登录。"),
                    source: L("Kimi Code 本地登录态"),
                    updated: nil,
                    tint: Theme.kimicode
                )
            }
        }
    }

    @ViewBuilder
    func codexResetCardsRow(_ cards: CodexResetCards) -> some View {
        let expirations = cards.expires.sorted()
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                codexResetCardsOpen.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.codex)
                Text(L("重置卡"))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(Theme.tSecondary)
                Text(L("%@ 张", cards.count))
                    .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.tPrimary)
                Spacer(minLength: 4)
                if let nearest = expirations.first {
                    // 按系统时区显示，再带上还剩多久；单行放不下时略缩小，不折行
                    Text(L("%@ · %@后", Fmt.localTime(nearest), Fmt.remaining(nearest)))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Image(systemName: codexResetCardsOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expirations.first.map { L("最近一张 %@ 后到期", Fmt.remaining($0)) }
              ?? L("查看重置卡到期时间"))

        if codexResetCardsOpen {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(L("到期时间"))
                        .font(.system(size: Theme.fontSize(9.5), weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(Fmt.localTimeZoneCaption())
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .lineLimit(1)
                }
                ForEach(Array(expirations.enumerated()), id: \.offset) { index, expiry in
                    HStack(spacing: 7) {
                        Text("\(index + 1)")
                            .font(.system(size: Theme.fontSize(9), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.codex)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Theme.codex.opacity(0.14)))
                        Text(L("完整重置"))
                            .font(.system(size: Theme.fontSize(10.5), weight: .medium))
                            .foregroundStyle(Theme.tSecondary)
                        Spacer()
                        Text(L("%@ · %@后", Fmt.localTime(expiry), Fmt.remaining(expiry)))
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    // MARK: - Codex Luna Reserve 用量明细(额度行在上方跟 5h/周排在一起)
    // 明细只有按模型展开,没有顶层总量/成本大字:Reserve 只有 gpt-reserve 一个模型,
    // 顶层再摆一遍和按模型里完全重复。无用量时整个分区不显示(额度行常驻在上方)。
    @ViewBuilder
    func codexReserveBlock(_ r: CodexRange) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            tokenModelDisclosure(r.models, open: $codexReserveModelsOpen, tint: Theme.codex,
                                 reasonIncludedInOutput: true)
        }
    }

    // MARK: - Gemini / Antigravity 卡片
    @ViewBuilder
    func geminiBlock(
        _ r: GeminiRange,
        profiles: [GeminiProfileUsage],
        quota: ProviderQuotaStat
    ) -> some View {
        let usageLabel = sel.label
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Gemini / Antigravity", tint: Theme.gemini, sessions: r.sessions,
                     toolID: "gemini")
            if r.hasUsage {
                CostHeadline(value: Fmt.human(r.totalTokens), caption: L("%@ 总量", usageLabel), tint: Theme.gemini)
                metricGrid([.init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost))],
                    hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("arrow.down", L("输入"), Fmt.human(r.in)),
                        .init("arrow.up", L("输出"), Fmt.human(r.out)),
                        .init("bolt.fill", L("缓存"), Fmt.human(r.cached)),
                    ]
                    if r.thoughts > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.thoughts))) }
                    let speedHelp = L("共 %@ 个有效请求。回复与思考 token 合计 ÷ 流式时长合计。流式时长从首个 token 到结束，包含流中的思考时间。首个 token 前的等待见 TTFT。", r.perf?.n ?? 0)
                    return items + perfMetrics(r.perf, speedHelp: speedHelp)
                }(), tint: Theme.gemini)
                if !r.models.isEmpty {
                    modelDisclosure(r.models, open: $geminiModelsOpen, tint: Theme.gemini,
                                    periodLabel: usageLabel) { m in
                        let total = m.in + m.out + m.cached + m.thoughts
                        let denom = m.cached + m.in
                        let hit = denom > 0 ? Double(m.cached) / Double(denom) * 100 : 0
                        return ModelRow(name: m.name, pin: m.pin, pout: m.pout, pcr: m.pcr ?? 0,
                                        cost: m.cost, total: total, hit: hit,
                                        tokIn: m.in, tokOut: m.out, tokCR: m.cached, tokReason: m.thoughts,
                                        perf: r.perf?.model(named: m.name))
                    }
                }
            }
            ForEach(profiles, id: \.label) { profile in
                if let tokens = profile.tokens[sel.rawValue], tokens > 0 {
                    LabeledContent(profile.label ?? L("未归属"), value: "\(Fmt.human(tokens)) Token")
                        .font(.system(size: Theme.fontSize(10)))
                }
            }
            geminiQuotaAccounts(quota)
        }
    }

    @ViewBuilder
    private func geminiQuotaAccounts(_ quota: ProviderQuotaStat) -> some View {
        let activeAccounts = quota.accounts ?? [quota]
        let activeKeys = Set(activeAccounts.compactMap { account -> String? in
            if let email = account.account?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
                return email.lowercased()
            }
            if let id = account.account_id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                return id.lowercased()
            }
            return nil
        })
        let otherAccounts = quota.other_accounts.filter { snap in
            antigravityHistoryOn && !activeKeys.contains(snap.account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                && !activeKeys.contains(snap.id.lowercased())
        }
        let hasAvailableAccount = activeAccounts.contains(where: \.available)
        ForEach(Array(activeAccounts.enumerated()), id: \.offset) { _, account in
            let isLastAvailable = activeAccounts.count == 1
            if account.available {
                thinDivider
                providerQuotaContent(
                    account,
                    tint: Theme.gemini,
                    showCurrentBadge: isLastAvailable && !otherAccounts.isEmpty && !account.stale
                ) {
                    if isLastAvailable && !otherAccounts.isEmpty {
                        thinDivider
                        antigravityOtherAccountsSection(otherAccounts)
                    }
                }
            } else if account.status == "unavailable" {
                Text(L("暂时无法读取")).foregroundStyle(Theme.tTertiary)
            }
        }
        if (!hasAvailableAccount || activeAccounts.count > 1) && !otherAccounts.isEmpty {
            thinDivider
            antigravityOtherAccountsSection(otherAccounts)
        }
    }

    private func openCodeBlock(_ range: TokenUsageRange, quota: ProviderQuotaStat?) -> some View {
        let hasSessions = range.sessions > 0
        return VStack(alignment: .leading, spacing: 11) {
            if hasSessions || quota == nil {
                tokenUsageBlock(
                    title: "OpenCode", range, tint: Theme.opencode,
                    modelsOpen: $openCodeModelsOpen, toolID: "opencode"
                )
            } else {
                cardHead("OpenCode", tint: Theme.opencode)
            }
            if let quota {
                if hasSessions { thinDivider }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("订阅额度"))
                        .font(.system(size: Theme.fontSize(10), weight: .semibold))
                        .foregroundStyle(Theme.tSecondary)
                    if quota.available {
                        providerQuotaContent(openCodeQuotaForDisplay(quota), tint: Theme.opencode, expiresAtReset: true)
                    } else {
                        Text(openCodeGoQuotaMessage(quota.status))
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func openCodeQuotaForDisplay(_ quota: ProviderQuotaStat) -> ProviderQuotaStat {
        var display = quota
        display.windows = quota.windows.map { window in
            var displayWindow = window
            switch window.id {
            case "opencode-go-5h": displayWindow.title = "5h 剩余" // l10n-ignore
            case "opencode-go-weekly": displayWindow.title = "周剩余" // l10n-ignore
            case "opencode-go-monthly": displayWindow.title = "月剩余" // l10n-ignore
            default: break
            }
            return displayWindow
        }
        return display
    }

    private func openCodeGoQuotaMessage(_ status: String?) -> String {
        switch status {
        case "missing_key":
            return L("请打开已登录的 OpenCode。")
        case "invalid_key":
            return L("OpenCode Go 密钥验证失败。请检查 OpenCode 中配置的 Go 密钥。")
        case "no_subscription":
            return L("此密钥无权查询 OpenCode Go 额度。请检查密钥权限和 Go 或 Go Plus 订阅状态。")
        default:
            return L("暂时无法查询 OpenCode Go 额度。")
        }
    }

    /// Devin 的两个来源互不相干，卡片上也分开呈现：上半是 CLI 会话库里的
    /// 本地 token，下半是桌面端启动时写下的套餐额度。任何一半有数据就画那一半。
    func devinBlock(_ r: TokenUsageRange, quota: ProviderQuotaStat) -> some View {
        let setupHint = L("请打开一次 Devin 桌面端并登录，它会把套餐额度写入本地；")
            + L("Token 统计来自 Devin CLI 的会话库。")
        let quotaHint: String?
        switch quota.status {
        case "cache_expired":
            quotaHint = L("Devin 额度缓存已过期。请打开 Devin 桌面端刷新额度。")
        case "desktop_cache_missing":
            quotaHint = setupHint
        default:
            quotaHint = nil
        }
        return tokenAndQuotaBlock(
            title: "Devin", toolID: "devin", tint: Theme.devin, r, quota: quota,
            modelsOpen: $devinModelsOpen, emptyHint: setupHint, quotaHint: quotaHint)
    }

    /// MiniMax Code：token 来自桌面端的本地库，额度要用户在设置里填 Token Plan Key
    /// 才会联网查询；没填就只画 token，不催。
    func miniMaxBlock(_ r: TokenUsageRange, quota: ProviderQuotaStat) -> some View {
        tokenAndQuotaBlock(
            title: "MiniMax Code", toolID: "minimax", tint: Theme.minimax, r, quota: quota,
            modelsOpen: $miniMaxModelsOpen,
            emptyHint: L("Token 统计来自 MiniMax Code 桌面端的本地数据库；")
                + L("在设置 → Provider 额度 填入 Token Plan Key 可显示 5 小时与周额度。"))
    }

    private func tokenAndQuotaBlock(
        title: String, toolID: String, tint: Color, _ r: TokenUsageRange,
        quota: ProviderQuotaStat, modelsOpen: Binding<Bool>, emptyHint: String, quotaHint: String? = nil
    ) -> some View {
        let hasUsage = r.sessions > 0
        return VStack(alignment: .leading, spacing: 11) {
            cardHead(title, tint: tint, sessions: r.sessions, toolID: toolID)
            if hasUsage {
                CostHeadline(value: Fmt.human(r.totalTokens),
                             caption: L("%@ 总量", sel.label), tint: tint)
                metricGrid([.init("dollarsign.circle", L("≈成本"), estimatedCostLabel(r))],
                           hit: r.hit, extra: tokenUsageMetrics(r) + perfMetrics(r.perf), tint: tint)
                unpricedModelsNote(r.models)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: modelsOpen, tint: tint, perf: r.perf)
                }
            }
            if quota.available {
                if hasUsage { thinDivider }
                providerQuotaContent(quota, tint: tint)
            } else if let hint = quotaHint ?? (hasUsage ? nil : emptyHint) {
                if hasUsage { thinDivider }
                Text(hint)
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - CodexBar-compatible quota providers
    private func kiroQuotaHint(_ status: String?) -> String {
        switch status {
        case "missing_cli": return L("请先安装 Kiro CLI 并登录。")
        case "check_login": return L("请在 Kiro CLI 中检查登录状态。")
        case "no_details": return L("Kiro 未返回月度明细，请在 CLI 中核对 /usage。")
        case nil: return L("正在查询 Kiro 额度…")
        default: return L("暂时无法获取 Kiro 额度，稍后会自动重试。")
        }
    }

    @ViewBuilder
    func providerQuotaBlock(
        _ title: String,
        quota: ProviderQuotaStat,
        usage: TokenUsageRange? = nil,
        modelsOpen: Binding<Bool>? = nil,
        tint: Color,
        toolID: String? = nil,
        range: RangeKey? = nil,
        setupHint: String
    ) -> some View {
        let rangeData = usage ?? TokenUsageRange()
        let hasUsage = rangeData.totalTokens > 0 || rangeData.requests > 0
        let isBuild = toolID == "cursor"
        VStack(alignment: .leading, spacing: 11) {
            cardHeadPlain(title, tint: tint, toolID: hasUsage ? toolID : nil, range: range)
            if hasUsage {
                providerTokenUsageContent(rangeData, modelsOpen: modelsOpen, tint: tint,
                    note: isBuild ? L("原 Cursor · 账号用量可能包含 CLI，单列统计") : nil)
            }
            if isBuild && quota.usage_fetch?.status == "unavailable" {
                Text(hasUsage ? L("官方用量暂未更新 · 显示已保存的记录") : L("额度已更新 · 该时段用量明细暂不可用"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            if quota.available {
                if hasUsage { thinDivider }
                providerQuotaContent(quota, tint: tint, expiresAtReset: isBuild)
            } else if !hasUsage {
                Text(setupHint)
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func providerTokenUsageContent(
        _ r: TokenUsageRange,
        modelsOpen: Binding<Bool>?,
        tint: Color,
        periodLabel: String? = nil,
        requestLabel: String = L("请求"),
        note: String? = nil
    ) -> some View {
        var top: [Metric] = []
        if r.cost > 0 {
            top.append(.init("dollarsign.circle", L("API 价"), String(format: "$%.2f", r.cost)))
        }
        if r.requests > 0 {
            top.append(.init("arrow.triangle.2.circlepath", requestLabel, Fmt.human(r.requests)))
        }
        var details: [Metric] = []
        if r.hasComponents {
            details = [
                .init("arrow.down", L("输入"), Fmt.human(r.in)),
                .init("arrow.up", L("输出"), Fmt.human(r.out)),
            ]
            if r.cr > 0 { details.append(.init("bolt.fill", L("缓存读"), Fmt.human(r.cr))) }
            if r.cw > 0 {
                details.append(.init("square.stack.3d.up.fill", L("缓存写"), Fmt.human(r.cw)))
            }
            if r.reason > 0 { details.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
        }
        return VStack(alignment: .leading, spacing: 9) {
            CostHeadline(
                value: Fmt.human(r.totalTokens),
                caption: L("%@ 账号总量", r.coverage.map { L10n.data($0) } ?? periodLabel ?? sel.label),
                tint: tint
            )
            Text(note ?? L("账号级用量 · 单列统计，避免与本地工具日志重复计算"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
            if !top.isEmpty || !details.isEmpty {
                metricGrid(top, hit: r.hit, extra: details, tint: tint)
            }
            if !r.models.isEmpty, let modelsOpen {
                tokenModelDisclosure(
                    r.models,
                    open: modelsOpen,
                    tint: tint,
                    periodLabel: periodLabel
                )
            }
        }
    }

    @ViewBuilder
    func providerQuotaContent(
        _ quota: ProviderQuotaStat, tint: Color, expiresAtReset: Bool = false
    ) -> some View {
        providerQuotaContent(quota, tint: tint, expiresAtReset: expiresAtReset, showCurrentBadge: false) {
            EmptyView()
        }
    }

    @ViewBuilder
    func providerQuotaContent<Extra: View>(
        _ quota: ProviderQuotaStat,
        tint: Color,
        expiresAtReset: Bool = false,
        showCurrentBadge: Bool = false,
        @ViewBuilder extraContent: () -> Extra
    ) -> some View {
        if quota.plan != nil || quota.account != nil || showCurrentBadge {
            HStack(spacing: 6) {
                if let plan = quota.plan, !plan.isEmpty {
                    providerQuotaPill(plan, tint: tint)
                }
                if let account = quota.account, !account.isEmpty {
                    ProviderAccountLabel(account: account)
                        .id(account)
                }
                Spacer(minLength: 0)
                if showCurrentBadge {
                    Text(L("当前"))
                        .font(.system(size: Theme.fontSize(8.5), weight: .semibold))
                        .foregroundStyle(Color(red: 0.43, green: 0.91, blue: 0.72))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.16))
                        )
                }
            }
        }

        ForEach(quota.windows) { window in
            if window.usage_known, let used = window.used_pct {
                let stale = expiresAtReset && (quota.stale ||
                    SubscriptionQuotaPresentation.hasResetSinceReading(stale: true, reset: window.reset))
                // 采集器给的窗口名、说明是中文原文，显示时才翻译。
                quotaRow(
                    title: L10n.data(window.title),
                    pct: max(0, min(100, 100 - used)),
                    detail: window.detail.map { L10n.data($0) },
                    reset: window.reset,
                    tint: tint,
                    stale: stale,
                    dimWhenStale: !expiresAtReset,
                    remainingLabel: window.id == "kiro-month" ? window.remaining_label : nil
                )
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.data(window.title))
                        .font(.system(size: Theme.fontSize(11)))
                        .foregroundStyle(Theme.tSecondary)
                    Spacer(minLength: 6)
                    Text(window.detail.map { L10n.data($0) } ?? L("额度比例未知"))
                        .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }

        if !quota.details.isEmpty {
            thinDivider
            VStack(spacing: 6) {
                ForEach(Array(quota.details.prefix(12).enumerated()), id: \.offset) { item in
                    let detail = item.element
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(L10n.data(detail.label))
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(providerQuotaDetailValue(detail))
                                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tPrimary)
                            if let secondary = detail.secondary, !secondary.isEmpty {
                                Text(L10n.data(secondary))
                                    .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                                    .foregroundStyle(Theme.tTertiary)
                                    .multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
            }
        }

        extraContent()

        if quota.stale {
            staleQuotaFootnote(
                updated: quota.updated,
                help: L("当前展示最近一次成功结果；登录态或网络恢复后会自动刷新。"))
        } else if let updated = quota.updated {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(8.5)))
                Text(L("额度更新于 %@", Fmt.reset(updated)))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                Spacer(minLength: 4)
            }
            .foregroundStyle(Theme.tTertiary)
        }
    }

    @ViewBuilder
    func antigravityOtherAccountsSection(_ accounts: [AntigravityAccountSnapshot]) -> some View {
        let now = store.antigravityClockNow
        let sorted = AntigravityAccountMonitor.sorted(accounts, now: now)
        let readyCount = sorted.filter { $0.status.tone == .ready }.count
        let visibleItems = showAllAntigravityAccounts ? sorted : Array(sorted.prefix(2))

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(L("其他账号（本机快照）"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
                if sorted.count > 1 {
                    Text("(\(sorted.count))")
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                }
                Spacer(minLength: 4)
                if readyCount > 0 {
                    Text(L("%@ 个预计可用", readyCount))
                        .font(.system(size: Theme.fontSize(9), weight: .medium))
                        .foregroundStyle(Color(red: 0.43, green: 0.91, blue: 0.72))
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: antigravityRecoveryNotifOn ? "bell.fill" : "bell.slash")
                            .font(.system(size: Theme.fontSize(8)))
                        Text(antigravityRecoveryNotifOn ? L("到点通知已开") : L("到点通知已关"))
                            .font(.system(size: Theme.fontSize(9)))
                    }
                    .foregroundStyle(antigravityRecoveryNotifOn ? Theme.gemini : Theme.tTertiary)
                }
            }

            ForEach(visibleItems) { evaluation in
                antigravityAccountRow(evaluation)
            }

            if sorted.count > 2 {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showAllAntigravityAccounts.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showAllAntigravityAccounts
                             ? L("收起多余账号")
                             : L("还有 %@ 个账号 · 展开全部", sorted.count - 2))
                        Image(systemName: showAllAntigravityAccounts ? "chevron.up" : "chevron.down")
                            .font(.system(size: Theme.fontSize(7.5), weight: .semibold))
                    }
                    .font(.system(size: Theme.fontSize(9.5), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            revealedAntigravityAccounts.removeAll()
        }
    }

    private func antigravityToneColors(_ tone: AntigravityAccountStatusTone) -> (dot: Color, bg: Color, fg: Color) {
        switch tone {
        case .ready:
            return (
                Color(red: 0.20, green: 0.83, blue: 0.60),
                Color(red: 0.20, green: 0.83, blue: 0.60).opacity(0.18),
                Color(red: 0.43, green: 0.91, blue: 0.72)
            )
        case .cooling:
            return (
                Color(red: 0.96, green: 0.62, blue: 0.04),
                Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.18),
                Color(red: 0.99, green: 0.83, blue: 0.30)
            )
        case .exhausted:
            return (
                Color(red: 0.94, green: 0.27, blue: 0.27),
                Color(red: 0.94, green: 0.27, blue: 0.27).opacity(0.18),
                Color(red: 0.99, green: 0.65, blue: 0.65)
            )
        }
    }

    @ViewBuilder
    private func antigravityAccountRow(_ evaluation: AntigravityAccountEvaluation) -> some View {
        let tone = evaluation.status.tone
        let colors = antigravityToneColors(tone)
        let isExpanded = expandedAntigravityAccounts.contains(evaluation.id)
        let isRevealed = revealedAntigravityAccounts.contains(evaluation.id)
        let displayedEmail = isRevealed
            ? evaluation.snapshot.account
            : ProviderAccountLabel.masked(evaluation.snapshot.account)
        let shortPlan = AntigravityAccountMonitor.shortPlanName(evaluation.snapshot.plan)
        let fullPlan = evaluation.snapshot.plan?.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedAntigravityAccounts.remove(evaluation.id)
                    } else {
                        expandedAntigravityAccounts.insert(evaluation.id)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(colors.dot)
                        .frame(width: 6, height: 6)
                    if let shortPlan {
                        Text(verbatim: shortPlan)
                            .font(.system(size: Theme.fontSize(8.5), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Theme.gemini.opacity(0.18)))
                            .fixedSize(horizontal: true, vertical: false)
                            .help(fullPlan ?? shortPlan)
                    }
                    Text(verbatim: displayedEmail)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .foregroundStyle(Theme.tPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(evaluation.badgeText)
                        .font(.system(size: Theme.fontSize(9), weight: .medium, design: .monospaced))
                        .foregroundStyle(colors.fg)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(colors.bg)
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: Theme.fontSize(7.5), weight: .semibold))
                        .foregroundStyle(Theme.tTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                thinDivider
                VStack(alignment: .leading, spacing: 4) {
                    if let fullPlan, !fullPlan.isEmpty, fullPlan != shortPlan {
                        HStack(spacing: 6) {
                            providerQuotaPill(fullPlan, tint: Theme.gemini)
                            Spacer(minLength: 0)
                        }
                        .padding(.bottom, 1)
                    }
                    ForEach(evaluation.detailRows) { row in
                        HStack(spacing: 6) {
                            Text(L10n.data(row.title))
                                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                .foregroundStyle(Theme.tSecondary)
                            Spacer(minLength: 6)
                            Text(row.value)
                                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                .foregroundStyle(antigravityDetailColor(row.tone))
                        }
                    }

                    HStack(spacing: 8) {
                        antigravityDetailFootnote(evaluation)
                        Spacer(minLength: 4)
                        Button {
                            if isRevealed {
                                revealedAntigravityAccounts.remove(evaluation.id)
                            } else {
                                revealedAntigravityAccounts.insert(evaluation.id)
                            }
                        } label: {
                            Image(systemName: isRevealed ? "eye.slash" : "eye")
                                .font(.system(size: Theme.fontSize(9)))
                                .foregroundStyle(Theme.tTertiary)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(isRevealed ? L("隐藏账号") : L("显示账号"))

                        Button {
                            expandedAntigravityAccounts.remove(evaluation.id)
                            revealedAntigravityAccounts.remove(evaluation.id)
                            store.removeAntigravityAccount(evaluation.snapshot.account)
                        } label: {
                            Text(L("移除"))
                                .font(.system(size: Theme.fontSize(9), weight: .medium))
                                .foregroundStyle(Theme.tTertiary)
                                .underline()
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("从本机快照移除此账号"))
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )
        )
    }

    private func antigravityDetailColor(_ tone: AntigravityAccountDetailRow.Tone) -> Color {
        switch tone {
        case .ready:
            return Color(red: 0.43, green: 0.91, blue: 0.72)
        case .exhausted:
            return Color(red: 0.97, green: 0.44, blue: 0.44)
        case .normal:
            return Theme.tSecondary
        case .muted:
            return Theme.tTertiary
        }
    }

    @ViewBuilder
    private func antigravityDetailFootnote(_ evaluation: AntigravityAccountEvaluation) -> some View {
        if antigravityRecoveryNotifOn {
            switch evaluation.status {
            case .cooling(let nextReset):
                if let nextReset {
                    HStack(spacing: 3) {
                        Image(systemName: "bell.fill")
                            .font(.system(size: Theme.fontSize(8)))
                        Text(L("%@ 到点通知", AntigravityAccountMonitor.hourMinute(nextReset)))
                            .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    }
                    .foregroundStyle(Theme.tTertiary)
                } else if let updated = evaluation.snapshot.updated {
                    Text(L("上次记录 %@", AntigravityAccountMonitor.hourMinute(updated)))
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                }
            case .weeklyExhausted:
                HStack(spacing: 3) {
                    Image(systemName: "bell.fill")
                        .font(.system(size: Theme.fontSize(8)))
                    Text(L("周重置时通知"))
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                }
                .foregroundStyle(Theme.tTertiary)
            case .recovered, .available, .unknown:
                if let updated = evaluation.snapshot.updated {
                    Text(L("上次记录 %@", AntigravityAccountMonitor.hourMinute(updated)))
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                }
            }
        } else if let updated = evaluation.snapshot.updated {
            Text(L("上次记录 %@", AntigravityAccountMonitor.hourMinute(updated)))
                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
        }
    }

    func providerQuotaPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
            .foregroundStyle(Theme.tSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.16)))
    }

    func providerQuotaDetailValue(_ detail: ProviderQuotaDetail) -> String {
        // 采集器给的标签是中文原文（显示时才翻译），按原文认。
        if detail.label.contains("到期"), let epoch = Int(detail.value) { // l10n-ignore
            return Fmt.reset(epoch)
        }
        return L10n.data(detail.value)
    }

    private func museBlock(_ stat: MuseStat) -> some View {
        let r = stat.get(sel)
        return VStack(alignment: .leading, spacing: 11) {
            cardHead("Muse", tint: Theme.muse, sessions: r.count, toolID: "muse", canCopy: r.count > 0)
            if r.count > 0 {
                CostHeadline(value: Fmt.human(r.tokens), caption: L("%@ 总量", sel.label), tint: Theme.muse)
                    .help(L("本机已记录 %@ 条回复，共 %@ Token", r.count, Fmt.grouped(r.tokens)))
                metricGrid(museMetrics(r), tint: Theme.muse)
            } else if stat.get(.all).count > 0 {
                Text(L("该时段暂无用量明细")).foregroundStyle(Theme.tSecondary)
            }
            if stat.usage_off == true || (stat.usage_off == nil && stat.scope != nil) {
                MuseUsageHint()
            } else if stat.get(.all).count == 0 {
                Text(stat.usage_off == false ? L("等待 Muse 的下一条回复") : L("等待 Muse 主聊天记录"))
                    .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tSecondary)
            }
            if let total = stat.snapshot_total, let time = stat.snapshot_time {
                HStack {
                    Text(L("Muse 累计"))
                    Text(Fmt.reset(time)).monospacedDigit().foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(Fmt.human(total)).monospacedDigit().fontWeight(.semibold)
                }
                .font(.system(size: Theme.fontSize(10)))
                .foregroundStyle(Theme.tSecondary)
                .help(L("来自 /status 的累计快照，共 %@ Token，不计入分时用量。", Fmt.grouped(total)))
            }
        }
    }

    private func museMetrics(_ r: MuseRange) -> [Metric] {
        var metrics: [Metric] = [
            .init("arrow.down", L("输入"), Fmt.human(r.input), help: Fmt.grouped(r.input)),
            .init("arrow.up", L("输出"), Fmt.human(r.output), help: Fmt.grouped(r.output))
        ]
        if let speed = r.tps, r.speed_count > 0 {
            metrics.append(.init("speedometer", L("平均输出速度"), Fmt.tps(speed, estimated: true),
                                 help: L("按 %@ 条有效回复的首尾接收时间估算，已排除过短或异常样本。", r.speed_count)))
        }
        if let ttft = r.ttft {
            metrics.append(.init("timer", L("TTFT 中位数"), Fmt.seconds(ttft),
                                 help: L("从发送到收到首个 Token 的时间。")))
        }
        return metrics
    }

    private func skydiveBlock(_ stat: SkydiveStat, codex: CodexStat) -> some View {
        let r = stat.get(sel)
        let other: RangeKey = sel == .week ? .today : .week
        let basis = SkydiveBasis(plan: codex.subscription, speed: skydiveSpeed)
        return VStack(alignment: .leading, spacing: 11) {
            cardHead("Skydive", tint: Theme.skydive, sessions: r.sessions, toolID: "skydive")
            CostHeadline(value: r.duration, caption: L("%@ · 本机会话时长", sel.label), tint: Theme.skydive)
                .help(L("按每段会话的首末事件计算，重叠时间只计一次，可能包含停顿。"))
            metricGrid([
                .init("checklist", L("新建任务"), "\(r.tasks)"),
                .init("clock", other == .today ? L("今日时长") : L("本周累计"), stat.get(other).duration)
            ], tint: Theme.skydive)
            thinDivider
            if let week = stat.sharedWeek(codex) {
                quotaRow(title: L("共享周剩余"), pct: week.remaining, reset: week.reset, tint: Theme.skydive)
                if stat.cycle_reset == week.reset, let seconds = stat.cycle_seconds,
                   let estimate = basis.estimate(seconds: seconds) {
                    HStack {
                        Text(L("本周期预估消耗"))
                            .foregroundStyle(Theme.tSecondary)
                        Spacer()
                        Text(estimate)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .foregroundStyle(Theme.skydive)
                    }
                    .font(.system(size: Theme.fontSize(11)))
                    skydiveBasisRow(basis)
                    Text(L("与 ChatGPT、Codex 共享。按本机本周期 %@ 折算，实际扣减以账号为准。",
                           Fmt.duration(Int(seconds.rounded()) * 1000)))
                        .font(.system(size: Theme.fontSize(9)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if basis.plan != nil {
                    skydiveBasisRow(basis)
                }
            } else {
                Text(codex.excludesSkydive
                     ? L("当前 Codex 账号为 Plus，暂不包含 Skydive。这里只显示本机记录。")
                     : L("等待更新 ChatGPT 与 Codex 的共享周额度"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if stat.partial == true {
                Text(L("部分本机记录未能更新，已保留历史统计"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
            }
        }
    }

    private func skydiveBasisRow(_ basis: SkydiveBasis) -> some View {
        HStack(spacing: 5) {
            Text(basis.plan == nil ? L("套餐未识别") : L("估算基准"))
                .foregroundStyle(Theme.tSecondary)
            Spacer(minLength: 4)
            if basis.allowsSpeedSelection, let plan = basis.plan, !OffscreenRender.suppressTips {
                Text(plan.label).fontWeight(.semibold)
                Picker(L("估算速度"), selection: $skydiveSpeed) {
                    ForEach(SkydiveSpeed.allCases, id: \.self) { speed in
                        Text(speed.label).tag(speed)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            } else {
                // ImageRenderer also needs a static label for the Pro 500 picker.
                providerQuotaPill(basis.label, tint: Theme.skydive)
            }
        }
        .font(.system(size: Theme.fontSize(10)))
        .help(L("自动读取本机 Codex 套餐。时长按整周共享额度都用于 Skydive 估算。"))
    }

    @ViewBuilder
    func doubaoWorkBlock(_ r: DoubaoWorkRange) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Doubao Work", tint: Theme.doubaoWork, toolID: "doubaowork")
            if let quota = store.usage?.doubaoWork.quota, !quota.windows.isEmpty {
                ForEach(quota.windows.sorted { $0.window_type < $1.window_type }, id: \.window_type) { window in
                    if window.less_than_one_percent && !window.hasReset() {
                        HStack {
                            Text(window.label).foregroundStyle(Theme.tSecondary)
                            Spacer()
                            Text(L("已用 <1%"))
                            if let reset = window.reset {
                                Text("· \(Fmt.reset(reset))")
                                    .foregroundStyle(Theme.tTertiary)
                            }
                        }
                        .font(.system(size: Theme.fontSize(11)))
                        .opacity(quota.isFresh() ? 1 : 0.65)
                    } else {
                        quotaRow(title: L("%@剩余", window.label), pct: window.remaining,
                                 reset: window.reset, tint: Theme.doubaoWork,
                                 stale: !quota.isFresh() || window.hasReset())
                    }
                }
                HStack {
                    Text(DoubaoWorkStat.activityLabel(for: sel))
                    Spacer()
                    Text(Fmt.human(r.sessions)).monospacedDigit()
                }
                .font(.system(size: Theme.fontSize(10)))
                .foregroundStyle(Theme.tSecondary)
                if !quota.isFresh() {
                    Text(L("上次读取的额度，等待刷新"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
            } else {
                CostHeadline(value: Fmt.human(r.sessions),
                             caption: DoubaoWorkStat.activityLabel(for: sel), tint: Theme.doubaoWork)
            }
            Button { DoubaoWorkQuotaBridge.shared.connect() } label: {
                Label(L("连接豆包账号查看额度"), systemImage: "person.crop.circle")
                    .font(.system(size: Theme.fontSize(10)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.doubaoWork)
            Text(store.usage?.doubaoWork.displaySourceCaption ?? DoubaoWorkStat.sourceCaption)
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Grok Bot 卡片
    @ViewBuilder
    func grokBotBlock(
        _ stat: GrokBotStat,
        _ r: QoderRange,
        _ usage: TokenUsageRange,
        displayedRange: RangeKey
    ) -> some View {
        let hasActivity = r.sessions > 0 || r.calls > 0 || r.turns > 0
        let hasSelectedUsage = usage.totalTokens > 0 || usage.requests > 0
        let usageStatus = stat.quota.usage_fetch?.status
        let billingLabel = stat.quota.usage_fetch?.billingLabel
        let gapLabel = stat.quota.stale ? nil : stat.quota.usage_fetch?.gapLabel
        let quotaUpdated = stat.quota.available && !stat.quota.stale && stat.quota.source == "grok-bot-api"
        let recentUsage: TokenUsageRange? = {
            guard displayedRange == .today, !hasSelectedUsage, usageStatus != "complete",
                  let fetch = stat.quota.usage_fetch, fetch.latest_day != nil,
                  let latest = fetch.latest_usage, latest.totalTokens > 0 else { return nil }
            return latest
        }()
        let hasUsage = hasSelectedUsage || recentUsage != nil
        let periodLabel = recentUsage == nil ? displayedRange.label : stat.quota.usage_fetch?.latest_day
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Grok Bot", tint: Theme.grokBot,
                     sessions: r.sessions > 0 ? r.sessions : usage.sessions,
                     toolID: (hasActivity || hasSelectedUsage) ? "grok-bot" : nil,
                     range: displayedRange)
            if hasUsage {
                if displayedRange != sel {
                    Text(L("%@暂无活动，显示%@最近记录", sel.label, displayedRange.label))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
                providerTokenUsageContent(
                    recentUsage ?? usage,
                    modelsOpen: $grokBotModelsOpen,
                    tint: Theme.grokBot,
                    periodLabel: periodLabel,
                    requestLabel: L("计量记录")
                )
                if recentUsage != nil {
                    Text(L("今日 Token 明细待更新"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                } else if let billingLabel {
                    Text(billingLabel)
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                } else if usageStatus == "unavailable" {
                    Text(L("官方用量暂未更新 · 显示已保存的记录"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                } else if !stat.quota.stale && usageStatus == "partial" {
                    Text(gapLabel ?? L("本次官方用量明细可能不全"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
                if hasActivity {
                    Text(recentUsage == nil
                         ? L("本地记录 · %@ 条消息 · %@ 次响应", r.turns, r.calls)
                         : L("今日本地记录 · %@ 条消息 · %@ 次响应", r.turns, r.calls))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
            } else if hasActivity {
                if displayedRange != sel {
                    Text(L("%@暂无活动，显示%@最近记录", sel.label, displayedRange.label))
                        .font(.system(size: Theme.fontSize(9.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
                CostHeadline(
                    value: Fmt.human(r.calls > 0 ? r.calls : r.turns),
                    caption: L("%@ 响应", displayedRange.label),
                    tint: Theme.grokBot
                )
                metricGrid({
                    var items: [Metric] = [
                        .init("bubble.left", L("你的消息"), Fmt.human(r.turns)),
                        .init("sparkles", L("响应"), Fmt.human(r.calls)),
                    ]
                    if r.tools > 0 {
                        items.append(.init("wrench.and.screwdriver", L("工具调用"), Fmt.human(r.tools)))
                    }
                    if r.duration > 0 {
                        items.append(.init("clock", L("活跃"), Fmt.duration(r.duration * 1000)))
                    }
                    return items
                }(), tint: Theme.grokBot)
            } else if !stat.quota.available {
                emptyHint
            }
            if !hasUsage && (hasActivity || quotaUpdated) {
                Text(grokBotActivityCaption(stat.quota))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            if let detail = billingLabel ?? gapLabel, !hasUsage || recentUsage != nil {
                Text(detail)
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            if stat.quota.available {
                if hasActivity || hasUsage { thinDivider }
                providerQuotaContent(stat.quota, tint: Theme.grokBot, expiresAtReset: true)
            } else if grokBotQuotaEnabled {
                Text(GrokBotHelperManager.isBackgroundAccessBlocked
                     ? L("为避免系统授权弹窗，已暂停后台查询；历史统计保留")
                     : L("官方数据暂时不可用，Tokei 将自动重试"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
            }
            if grokBotQuotaEnabled && GrokBotHelperManager.needsReauthorization {
                grokBotReauthorizePrompt
            }
        }
    }

    private func grokBotActivityCaption(_ quota: ProviderQuotaStat) -> String {
        if !quota.available && !grokBotQuotaEnabled {
            return L("本地活动 · 授权后显示官方 Token、模型和成本")
        }
        if quota.available && !quota.stale && quota.source == "grok-bot-api" {
            return quota.usage_fetch?.status == "complete"
                ? L("额度已更新 · 该时段暂无官方用量记录")
                : quota.usage_fetch?.latest_day.map { L("最近一笔 Token 明细 · %@", $0) }
                    ?? L("额度已更新 · 该时段用量明细暂不可用")
        }
        return L("本地活动 · 该时段用量明细暂不可用")
    }

    /// 授权助手有新版时直接在卡片上提示：换新版要重新授权一次，不能指望用户自己去设置里找。
    /// 正常旧助手保留授权；已知会弹窗的旧助手暂停后台访问，等待用户主动授权更新。
    private var grokBotReauthorizePrompt: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "key.fill")
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.grokBot)
            Text(grokBotAuthorizationResult.isEmpty
                 ? L("授权助手需要更新：请主动重新授权，后台不会弹出授权窗口")
                 : grokBotAuthorizationResult)
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(grokBotAuthorizing ? L("等待授权…") : L("重新授权")) {
                authorizeGrokBotQuota()
            }
            .buttonStyle(.plain)
            .font(.system(size: Theme.fontSize(9), weight: .semibold))
            .foregroundStyle(Theme.grokBot)
            .disabled(grokBotAuthorizing)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.grokBot.opacity(0.08)))
    }

    // MARK: - Grok 卡片
    @ViewBuilder
    func grokBlock(_ g: GrokStat, _ r: GrokRange) -> some View {
        let hasUsage = r.sessions > 0 || r.usage_calls > 0
        let periodEnded = SubscriptionQuotaPresentation.hasResetSinceReading(
            stale: true, reset: g.reset)
        let stale = g.stale == true || periodEnded
        // Older collectors erased the reset and replaced expired usage with zero.
        let used = stale && g.reset == nil && g.pct == 0 ? nil : g.pct
        let quotaState = SubscriptionQuotaState.resolve([(value: used, stale: stale)])
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Grok Build CLI", tint: Theme.grok, sessions: r.sessions, toolID: "grok")
            if hasUsage {
                CostHeadline(value: Fmt.human(r.tokens),
                             caption: r.usage_available ? L("%@ 真实用量", sel.label) : L("%@ 上下文快照", sel.label),
                             tint: Theme.grok)
                let grokMetrics: [Metric] = {
                    var items: [Metric] = []
                    if r.usage_available {
                        if r.cost > 0 {
                            items.append(.init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost)))
                        }
                        items.append(.init("arrow.down", L("输入"), Fmt.human(r.in)))
                        items.append(.init("bolt.fill", L("缓存读"), Fmt.human(r.cr)))
                        if r.cw > 0 {
                            items.append(.init("square.stack", L("缓存写"), Fmt.human(r.cw)))
                        }
                        items.append(.init("arrow.up", L("输出"), Fmt.human(r.out)))
                        if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
                        if r.usage_calls > 0 {
                            items.append(.init("waveform", L("调用"), "\(r.usage_calls)"))
                        }
                    }
                    if let turns = r.turns, turns > 0 {
                        items.append(.init("arrow.triangle.2.circlepath", L("轮次"), "\(turns)"))
                    }
                    if let tools = r.tools, tools > 0 {
                        items.append(.init("wrench.and.screwdriver", L("工具"), "\(tools)"))
                    }
                    if let duration = r.duration, duration > 0 {
                        items.append(.init("clock", L("耗时"), Fmt.duration(duration * 1000)))
                    }
                    if let ctx = r.ctx, ctx > 0 {
                        items.append(.init("chart.bar.fill", L("窗口"), String(format: "%.0f%%", ctx)))
                    }
                    if let ttft = r.ttft, ttft > 0 {
                        items.append(.init("timer", L("平均 TTFT"), String(format: "%.1fs", Double(ttft) / 1000),
                                           help: L("首字延迟：从发出请求到收到第一个 token 的时间")))
                    }
                    if let response = r.response, response > 0 {
                        items.append(.init("speedometer", L("平均响应"), String(format: "%.1fs", Double(response) / 1000)))
                    }
                    let estimated = r.perf?.estimated ?? 0
                    let speedHelp = estimated > 0
                        ? L("%@ 次调用按客户端思考和输出阶段估算，计入推理 Token，扣除首字等待和工具执行时间。", estimated)
                        : nil
                    items += perfMetrics(r.perf, includeTTFT: false, speedHelp: speedHelp)
                    if (r.errors ?? 0) > 0 {
                        items.append(.init("exclamationmark.triangle", L("错误"), "\(r.errors ?? 0)"))
                    }
                    if (r.cancellations ?? 0) > 0 {
                        items.append(.init("xmark.circle", L("取消"), "\(r.cancellations ?? 0)"))
                    }
                    return items
                }()
                metricGrid([], hit: r.usage_available ? r.hit : 0,
                           extra: grokMetrics, tint: Theme.grok)
                if r.usage_available && !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: $grokModelsOpen, tint: Theme.grok, perf: r.perf)
                } else if let model = g.model, !model.isEmpty {
                    modelBadge(model, tint: Theme.grok)
                }
                Text(r.usage_available
                     ? (r.cost > 0
                        ? L("来自 Grok Build 本地推理日志；成本按 API 价估算，订阅实付不按此。")
                        : L("来自 Grok Build 本地推理日志；当前模型未匹配到公开价格。"))
                     : L("旧版日志未保存真实用量，当前仅展示上下文与执行指标。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if quotaState != .unavailable {
                usageEmptyHint(recent: recentUsageHint { key in
                    let range = g.ranges.get(key)
                    return range.in + range.out + range.cr + range.cw + range.reason
                })
            }

            if let pct = used {
                thinDivider
                let title = (g.window == "month") ? L("月剩余") : L("共享周剩余")
                // 总剩余：同一周额度池。分产品 usagePercent 是该产品在池内的占用占比，不是独立额度剩余。
                quotaRow(title: title, pct: 100 - pct, reset: g.reset,
                         tint: Theme.grok, stale: stale, dimWhenStale: false)
                if !periodEnded { CycleSpendRow(tool: "grok", reset: g.reset) }
                // 周期结束后，分产品占比说的是上一个周期，不再列出
                ForEach(periodEnded ? [] : g.products.filter { $0.pct != nil }) { product in
                    if let used = product.pct {
                        grokProductShareRow(
                            name: Self.grokProductLabel(product.name),
                            usedPct: used,
                            tint: Theme.grok,
                            help: Self.grokProductHelp(product.name)
                        )
                    }
                }
                if let plan = g.plan, !plan.isEmpty {
                    HStack {
                        Text(L("套餐")).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tTertiary)
                        Spacer()
                        Text(plan)
                            .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.grok.opacity(0.16)))
                    }
                }
                grokQuotaStatus(g)
                if g.auth_expired == true { grokAuthExpiredNotice(g) }
            } else if g.auth_expired == true {
                if hasUsage { thinDivider }
                grokAuthExpiredNotice(g)
            } else if hasUsage || g.pct != nil {
                thinDivider
                quotaStateNotice(
                    title: L("暂未获取到额度数据"),
                    detail: L("用量统计不受影响；检测到订阅周期后会自动展示。"),
                    source: grokQuotaSourceLabel(g.source),
                    updated: g.q_updated,
                    tint: Theme.grok
                )
            }
        }
    }

    /// 实时开关开着但登录过期时，明说现在看的是本地值，以及怎么恢复。
    private func grokAuthExpiredNotice(_ g: GrokStat) -> some View {
        quotaStateNotice(
            title: L("Grok 登录已过期"),
            detail: L("实时额度暂停查询，先显示本地日志里的额度。运行一次 grok 续期后自动恢复。"),
            source: grokQuotaSourceLabel(g.source),
            updated: g.q_updated,
            tint: Theme.grok,
            warning: true
        )
    }

    func grokQuotaStatus(_ stat: GrokStat) -> some View {
        let sourceLabel = grokQuotaSourceLabel(stat.source)
        let updated = stat.q_updated.map { Fmt.reset($0) } ?? L("更新时间未知")
        return HStack(spacing: 5) {
            Image(systemName: "clock")
                .font(.system(size: Theme.fontSize(9)))
            Text(L("额度来源 %@ · %@", sourceLabel, updated))
                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            Spacer()
        }
        .foregroundStyle(Theme.tTertiary)
        .help(stat.source == "live" || stat.source == "cli"
              ? L("额度来自当前登录账号。统一订阅的周额度由 Grok Build、Grok 和 Grok Bot 共享。")
              : L("默认只读 ~/.grok 本地日志，不访问网络"))
    }

    private func grokQuotaSourceLabel(_ source: String?) -> String {
        switch source {
        case "cli": return "Grok CLI"
        case "live": return L("Grok 实时接口")
        case "cache": return L("Grok 本地缓存")
        default: return L("Grok 本地日志")
        }
    }

    /// 账单 product 字段 → 更可读的名称。
    static func grokProductLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "cursor": return L("Grok Build（桌面端与 CLI）")
        case "grokbuild": return "Grok Build CLI"
        case "api": return L("开放 API（api.x.ai）")
        case "grokchat": return L("Grok 网页聊天")
        default: return raw
        }
    }

    /// 分产品占用说明（悬停 / 辅助读屏）。
    static func grokProductHelp(_ raw: String) -> String {
        switch raw.lowercased() {
        case "cursor":
            return L("统一版桌面端与 CLI 在共享额度中的占比，账单标记为 Cursor。")
        case "grokbuild":
            return L("旧版 Grok Build CLI 在共享额度中的占比。")
        case "api":
            return L("通过 xAI 开放 API（api.x.ai / Console 密钥）调用模型的消耗，与 CLI 共用同一周额度池。")
        case "grokchat":
            return L("grok.com 网页聊天消耗，与 CLI / 开放 API 共用同一周额度池。")
        default:
            return L("该产品在本周统一额度池中的占用比例（与周剩余共用同一重置时间）。")
        }
    }

    /// 分产品占用：显示该产品在统一周额度里占了多少，不展示独立重置时间。
    func grokProductShareRow(name: String, usedPct: Double, tint: Color, help: String) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(name)
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(Theme.tSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                Spacer(minLength: 6)
                Text(L("占用 %@%%", String(format: "%.0f", usedPct)))
                    .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.tPrimary)
            }
            MiniBar(value: max(0, min(100, usedPct)), tint: tint.opacity(0.75))
        }
        .help(help)
    }

    // MARK: - 千问办公额度卡片
    @ViewBuilder
    func qwenWorkBlock(_ quota: QwenWorkQuota) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHeadPlain(L("千问办公"), tint: Theme.qwenwork)

            if quota.available || quota.remaining != nil || !quota.segments.isEmpty || quota.shared != nil {
                if quota.exceeded {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(L("官方额度状态：已用尽"))
                    }
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                    .foregroundStyle(Color.red.opacity(0.92))
                }

                if let remaining = quota.remaining {
                    CostHeadline(
                        value: Fmt.credits(remaining),
                        caption: quota.is_team ? L("团队账号个人可用积分") : L("个人可用积分"),
                        tint: Theme.qwenwork
                    )
                }

                // 有明确比例时才画进度条。部分千问办公套餐只返回绝对积分余额。
                if let remainingPct = quota.remaining_pct {
                    quotaRow(
                        title: L("综合剩余比例"),
                        pct: max(0, min(100, remainingPct)),
                        reset: nil,
                        tint: Theme.qwenwork
                    )
                }

                if let expiresAt = quota.expires_at {
                    qwenWorkDateRow(L("额度有效期"), epoch: expiresAt)
                }
                if let planExpiration = quota.plan_expiration,
                   planExpiration != quota.expires_at {
                    qwenWorkDateRow(L("套餐有效期"), epoch: planExpiration)
                }

                if !quota.segments.isEmpty {
                    thinDivider
                    Text(L("个人积分明细"))
                        .font(.system(size: Theme.fontSize(10), weight: .semibold))
                        .foregroundStyle(Theme.tSecondary)
                    ForEach(Array(quota.segments.enumerated()), id: \.offset) { item in
                        qwenWorkSegmentRow(item.element)
                    }
                }

                if let shared = quota.shared {
                    thinDivider
                    qwenWorkSharedBlock(shared)
                }

                qwenWorkQuotaStatus(quota)
            } else if qwenWorkQuotaEnabled {
                Text(L("未读取到额度。请确认千问办公已登录并保持运行。"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L("在设置的「隐私与额度」中开启查询后显示。"))
                    .font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func qwenWorkSegmentRow(_ segment: QwenWorkQuotaSegment) -> some View {
        let remainingPct = ((segment.total ?? 0) > 0)
            ? segment.percentage_used.map { max(0, min(100, 100 - $0)) }
            : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Self.qwenWorkSegmentLabel(segment))
                    .font(.system(size: Theme.fontSize(11)))
                    .foregroundStyle(Theme.tSecondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let remaining = segment.remaining {
                    Text(L("剩余 %@ %@", Fmt.credits(remaining), Self.qwenWorkUnitLabel(segment.unit)))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tPrimary)
                }
            }

            if let total = segment.total, total > 0 {
                let used = segment.used.map(Fmt.credits) ?? "?"
                Text(L("已用 %@ / 总量 %@", used, Fmt.credits(total)))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
            }

            if let remainingPct {
                HStack(spacing: 6) {
                    MiniBar(value: remainingPct, tint: remainingPct <= 15 ? .red : Theme.qwenwork)
                    Text(String(format: "%.0f%%", remainingPct))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                        .foregroundStyle(remainingPct <= 15 ? Color.red : Theme.tSecondary)
                }
            }

            if let renewsAt = segment.renews_at {
                qwenWorkDateRow(L("续期"), epoch: renewsAt)
            } else if let expiresAt = segment.expires_at {
                qwenWorkDateRow(L("到期"), epoch: expiresAt)
            }
        }
        .padding(.vertical, 1)
    }

    func qwenWorkSharedBlock(_ shared: QwenWorkSharedQuota) -> some View {
        let remainingPct = ((shared.total ?? 0) > 0)
            ? shared.percentage_used.map { max(0, min(100, 100 - $0)) }
            : nil
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(L("团队共享资源包"))
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
                Spacer(minLength: 6)
                if let remaining = shared.remaining {
                    Text(L("剩余 %@ %@", Fmt.credits(remaining), Self.qwenWorkUnitLabel(shared.unit)))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.tPrimary)
                }
            }
            Text(L("共享包独立展示，不计入上方个人积分"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
            if let total = shared.total, total > 0 {
                let used = shared.used.map(Fmt.credits) ?? "?"
                Text(L("已用 %@ / 总量 %@", used, Fmt.credits(total)))
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                    .foregroundStyle(Theme.tTertiary)
            }
            if let remainingPct {
                HStack(spacing: 6) {
                    MiniBar(value: remainingPct, tint: remainingPct <= 15 ? .red : Theme.qwenwork)
                    Text(String(format: "%.0f%%", remainingPct))
                        .font(.system(size: Theme.fontSize(9.5), weight: .semibold, design: .monospaced))
                        .foregroundStyle(remainingPct <= 15 ? Color.red : Theme.tSecondary)
                }
            }
            if let expiresAt = shared.expires_at {
                qwenWorkDateRow(L("共享包到期"), epoch: expiresAt)
            }
        }
    }

    func qwenWorkDateRow(_ label: String, epoch: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "calendar")
                .font(.system(size: Theme.fontSize(8.5)))
            Text("\(label) · \(Fmt.reset(epoch))")
                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            Spacer()
        }
        .foregroundStyle(Theme.tTertiary)
    }

    func qwenWorkQuotaStatus(_ quota: QwenWorkQuota) -> some View {
        let sourceLabel: String
        switch quota.source {
        case "mcp", "local_mcp": sourceLabel = L("本机 QwenWork 接口")
        case "cache": sourceLabel = L("本地缓存")
        default: sourceLabel = L("额度数据")
        }
        let updated = quota.updated.map { Fmt.reset($0) } ?? L("更新时间未知")
        let lead = quota.stale ? L("缓存可能已过期") : sourceLabel
        return HStack(spacing: 5) {
            Image(systemName: quota.stale ? "exclamationmark.triangle.fill" : "clock")
                .font(.system(size: Theme.fontSize(9)))
            Text("\(lead) · \(updated)")
                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            Spacer()
        }
        .foregroundStyle(quota.stale ? Color.orange.opacity(0.88) : Theme.tTertiary)
        .help(L("Tokei 仅通过千问办公桌面端的本机 QwenWork 接口读取额度，不读取或保存登录凭据。"))
    }

    static func qwenWorkSegmentLabel(_ segment: QwenWorkQuotaSegment) -> String {
        let key = segment.id.isEmpty ? segment.kind : segment.id
        switch key.lowercased().replacingOccurrences(of: "-", with: "_") {
        case "plan", "plan_credits": return L("套餐积分")
        case "addon", "add_on", "add_on_credits": return L("加购积分")
        case "shared_addon", "shared_add_on", "shared_add_on_credits": return L("共享加购积分")
        default: return key.isEmpty ? L("积分") : key
        }
    }

    static func qwenWorkUnitLabel(_ unit: String?) -> String {
        guard let unit, !unit.isEmpty else { return L("积分") }
        return ["credit", "credits"].contains(unit.lowercased()) ? L("积分") : unit
    }

    // MARK: - Qoder IDE 卡片
    @ViewBuilder
    func qoderIdeBlock(_ q: QoderIdeStat, _ r: QoderIdeRange) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHeadPlain("Qoder Desktop", tint: Theme.qoder, toolID: "qoder")
            let total = r.in + r.cached + r.out
            let bill = q.billing?.ranges[sel.rawValue]
            if r.calls > 0 || total > 0 || bill != nil {
                if total > 0 {
                    CostHeadline(value: Fmt.human(total), caption: L("%@ 总量", sel.label), tint: Theme.qoder)
                }
                metricGrid({
                    var items: [Metric] = []
                    if let billing = q.billing {
                        let title = bill?.partial == true ? L("成员积分 · 部分") : L("成员积分")
                        let value = bill.map { $0.credits > 0 && $0.credits < 0.01
                            ? "<0.01" : Fmt.credits($0.credits) } ?? "—"
                        let updated = billing.as_of.map { L("上次更新 %@", Fmt.reset($0)) } ?? L("更新时间未知")
                        items.append(.init("circle.hexagongrid.fill", title, value,
                            help: L("该成员所有设备的 IDE 实扣 Credits，不含 CLI。未结算或缺少账单时显示 —。") + "\n" + updated))
                    }
                    if r.calls > 0 || total > 0 {
                        items.append(.init("terminal", L("模型调用"), "\(r.calls)"))
                        items.append(.init("person.2", L("会话"), "\(r.sessions)"))
                    }
                    if r.sub_agents > 0 {
                        items.append(.init("point.3.connected.trianglepath.dotted", L("子agent"), "\(r.sub_agents)"))
                    }
                    if r.messages > 0 {
                        items.append(.init("bubble.left.and.bubble.right", L("消息数"), Fmt.human(r.messages)))
                    }
                    if r.ctx > 0 {
                        items.append(.init("chart.bar.fill", L("缓存命中"), String(format: "%.0f%%", r.ctx)))
                    }
                    if r.duration > 0 {
                        items.append(.init("clock", L("耗时"), Fmt.duration(r.duration * 1000)))
                    }
                    if r.in > 0 {
                        items.append(.init("arrow.down", L("输入"), Fmt.human(r.in)))
                    }
                    if r.out > 0 {
                        items.append(.init("arrow.up", L("输出"), Fmt.human(r.out)))
                    }
                    if r.cached > 0 {
                        items.append(.init("bolt.fill", L("缓存读"), Fmt.human(r.cached)))
                    }
                    return items
                }(), tint: Theme.qoder)
                if let billing = q.billing, billing.stale, bill != nil {
                    staleQuotaFootnote(updated: billing.as_of, help: L("该成员所有设备的 IDE 实扣 Credits，不含 CLI。未结算或缺少账单时显示 —。"))
                }
                if let model = q.model, !model.isEmpty {
                    modelBadge(model, tint: Theme.qoder)
                }
            } else {
                emptyHint
            }
        }
    }

    // MARK: - QoderWork 卡片
    @ViewBuilder
    func qoderworkBlock(_ q: QoderStat, _ r: QoderRange) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHeadPlain("QoderWork", tint: Theme.qoderwork, toolID: "qoderwork")
            if r.calls > 0 || r.totalTokens > 0 {
                if r.totalTokens > 0 {
                    CostHeadline(value: Fmt.human(r.totalTokens), caption: L("%@ 总量", sel.label), tint: Theme.qoderwork)
                }
                metricGrid({
                    var items: [Metric] = [
                        .init("terminal", L("任务"), "\(r.calls)"),
                        .init("person.2", L("会话"), "\(r.sessions)"),
                        .init("clock", L("耗时"), Fmt.duration(r.duration)),
                    ]
                    if r.in > 0 { items.append(.init("arrow.down", L("输入"), Fmt.human(r.in))) }
                    if r.out > 0 { items.append(.init("arrow.up", L("输出"), Fmt.human(r.out))) }
                    if r.sub_agents > 0 {
                        items.append(.init("point.3.connected.trianglepath.dotted", L("子agent"), "\(r.sub_agents)"))
                    }
                    if r.turns > 0 {
                        items.append(.init("bubble.left.and.bubble.right", L("模型调用"), Fmt.human(r.turns)))
                    }
                    if r.ctx > 0 {
                        items.append(.init("chart.bar.fill", L("平均深度"), String(format: "%.0f%%", r.ctx)))
                    }
                    return items
                }(), tint: Theme.qoderwork)
                if let model = q.model, !model.isEmpty {
                    modelBadge(model, tint: Theme.qoderwork)
                }
            } else {
                emptyHint
            }
        }
    }

    // MARK: - Qoder CLI / Qoder CN 卡片
    /// 国际版与国内版（~/.qoder-cn）transcript 同格式，共用一张卡片的排法。
    @ViewBuilder
    func qodercliBlock(_ q: QoderStat, _ r: QoderRange, name: String, toolID: String,
                       tint: Color, modelsOpen: Binding<Bool>) -> some View {
        let exactTokens = r.usage_available && r.totalTokens > 0
        VStack(alignment: .leading, spacing: 11) {
            cardHeadPlain(name, tint: tint, toolID: toolID)
            if r.calls > 0 || r.totalTokens > 0 {
                if exactTokens {
                    CostHeadline(value: Fmt.human(r.totalTokens), caption: L("%@ 总量", sel.label), tint: tint)
                } else if r.credits > 0 {
                    // 内置路由不把 token 落盘（usage 全是 0），这时 Credits 是唯一的计量
                    CostHeadline(value: Fmt.credits(r.credits), caption: L("%@ Credits", sel.label), tint: tint)
                }
                metricGrid(exactTokens && r.credits > 0 ? [
                    .init("circle.hexagongrid.fill", "Credits", Fmt.credits(r.credits)),
                ] : [], hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("terminal", L("模型调用"), "\(r.calls)"),
                        .init("person.2", L("会话"), "\(r.sessions)"),
                        .init("bubble.left.and.bubble.right", L("消息数"), Fmt.human(r.turns)),
                        .init("clock", L("活跃"), Fmt.duration(r.duration)),
                    ]
                    if r.usage_available {
                        items.append(.init("arrow.down", L("输入"), Fmt.human(r.in)))
                        items.append(.init("arrow.up", L("输出"), Fmt.human(r.out)))
                        if r.cr > 0 { items.append(.init("bolt.fill", L("缓存读"), Fmt.human(r.cr))) }
                        if r.cw > 0 { items.append(.init("square.stack.3d.up.fill", L("缓存写"), Fmt.human(r.cw))) }
                    }
                    if r.tools > 0 {
                        items.append(.init("wrench.and.screwdriver", L("工具调用"), Fmt.human(r.tools)))
                    }
                    if r.sub_agents > 0 {
                        items.append(.init("point.3.connected.trianglepath.dotted", L("子agent"), "\(r.sub_agents)"))
                    }
                    return items + perfMetrics(r.perf)
                }(), tint: tint)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: modelsOpen, tint: tint, perf: r.perf)
                } else if let model = q.model, !model.isEmpty {
                    modelBadge(model, tint: tint)
                }
            } else {
                emptyHint
            }
        }
    }

    // MARK: - Hermes 卡片
    @ViewBuilder
    func hermesBlock(_ r: HermesRange, modelsOpen: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead("Hermes", tint: Theme.hermes, sessions: r.sessions, toolID: "hermes")
            if r.sessions > 0 {
                CostHeadline(value: Fmt.human(r.in + r.out + r.cr + r.cw + r.reason), caption: L("%@ 总量", sel.label), tint: Theme.hermes)
                metricGrid([.init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost))],
                    hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("arrow.down", L("输入"), Fmt.human(r.in)),
                        .init("arrow.up", L("输出"), Fmt.human(r.out)),
                        .init("bolt.fill", L("缓存读"), Fmt.human(r.cr)),
                    ]
                    if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
                    return items + perfMetrics(r.perf)
                }(), tint: Theme.hermes)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: modelsOpen, tint: Theme.hermes, perf: r.perf)
                }
            } else {
                emptyHint
            }
        }
    }

    // MARK: - OpenClaw 卡片
    @ViewBuilder
    func openclawBlock(_ r: OpenClawRange, modelsOpen: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead("OpenClaw", tint: Theme.openclaw, sessions: r.sessions, toolID: "openclaw")
            if r.in + r.out + r.cr + r.cw + r.reason > 0 {
                CostHeadline(value: Fmt.human(r.in + r.out + r.cr + r.cw), caption: L("%@ 总量", sel.label), tint: Theme.openclaw)
                metricGrid([.init("dollarsign.circle", L("≈成本"), String(format: "$%.2f", r.cost))],
                    hit: r.hit, extra: {
                    var items: [Metric] = [
                        .init("arrow.down", L("输入"), Fmt.human(r.in)),
                        .init("arrow.up", L("输出"), Fmt.human(r.out)),
                        .init("bolt.fill", L("缓存读"), Fmt.human(r.cr)),
                    ]
                    if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
                    if r.tasks > 0 { items.append(.init("checklist", L("任务"), "\(r.tasks)")) }
                    return items + perfMetrics(r.perf)
                }(), tint: Theme.openclaw)
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: modelsOpen, tint: Theme.openclaw,
                                         reasonIncludedInOutput: true, perf: r.perf)
                }
            } else if r.tasks > 0 {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("任务")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                        Text("\(r.tasks)")
                            .font(.system(size: Theme.fontSize(16), weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.tPrimary)
                    }
                    if r.completed > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("完成")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                            Text("\(r.completed)")
                                .font(.system(size: Theme.fontSize(16), weight: .bold, design: .rounded))
                                .foregroundStyle(.green)
                        }
                    }
                    if r.failed > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("失败")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                            Text("\(r.failed)")
                                .font(.system(size: Theme.fontSize(16), weight: .bold, design: .rounded))
                                .foregroundStyle(.red.opacity(0.8))
                        }
                    }
                    Spacer()
                }
            } else {
                emptyHint
            }
        }
    }

    // MARK: - Token usage cards
    @ViewBuilder
    func copilotOutputBlock(_ r: TokenUsageRange) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead("GitHub Copilot", tint: Theme.copilot, sessions: r.sessions, toolID: "copilot")
            if r.sessions > 0 || r.out + r.reason > 0 || r.credits > 0 {
                CostHeadline(value: Fmt.human(r.out + r.reason), caption: "\(sel.label) · \(L("仅输出"))", tint: Theme.copilot)
                let premium: [Metric] = r.credits > 0
                    ? [.init("circle.hexagongrid.fill", "Premium Requests", Fmt.credits(r.credits))] : []
                metricGrid([], hit: 0, extra: premium + [
                    .init("arrow.up", L("输出"), Fmt.human(r.out)),
                    .init("brain", L("推理"), Fmt.human(r.reason))
                ], tint: Theme.copilot)
                ForEach(r.models) { model in
                    Text("\(L10n.data(model.name)) · \(L("仅输出")): \(Fmt.human(model.out + model.reason)) (\(L("输出")) \(Fmt.human(model.out)) · \(L("推理")) \(Fmt.human(model.reason)))")
                        .font(.system(size: Theme.fontSize(10)))
                        .foregroundStyle(Theme.tSecondary)
                }
            } else { emptyHint }
        }
    }

    func tokenUsageBlock(title: String, _ r: TokenUsageRange, tint: Color,
                         modelsOpen: Binding<Bool>, inclusiveIO: Bool = false,
                         showsCost: Bool = true, showsCredits: Bool = false, showsRequests: Bool = false,
                         reasonIncludedInOutput: Bool = false,
                         toolID: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            cardHead(title, tint: tint, sessions: r.sessions, toolID: toolID)
            if r.sessions > 0 || (showsRequests && r.hasComponents) {
                let total = r.in + r.out + r.cr + r.cw + (reasonIncludedInOutput ? 0 : r.reason)
                CostHeadline(value: Fmt.human(total), caption: L("%@ 总量", sel.label), tint: tint)
                let creditMetrics: [Metric] = showsCredits && r.credits > 0
                    ? [.init("circle.hexagongrid.fill", "Credits", Fmt.credits(r.credits))]
                    : []
                let requestMetrics: [Metric] = showsRequests && r.requests > 0
                    ? [.init("waveform", L("调用"), Fmt.human(r.requests))] : []
                let recordedOnly = toolID == "deveco"
                let costMetrics: [Metric] = !showsCost ? [] : [recordedOnly
                    ? .init("dollarsign.circle", L("已记录费用"), r.hasRecordedCost ? nativeMoney(r.cost, r.cost_cny) : "—")
                    : .init("dollarsign.circle", L("≈成本"), estimatedCostLabel(r))]
                metricGrid(costMetrics,
                    hit: r.hit, extra: creditMetrics + requestMetrics + tokenUsageMetrics(r, inclusiveIO: inclusiveIO)
                        + perfMetrics(r.perf), tint: tint)
                if showsCost && !recordedOnly { unpricedModelsNote(r.models) }
                if !r.models.isEmpty {
                    tokenModelDisclosure(r.models, open: modelsOpen, tint: tint,
                                         reasonIncludedInOutput: reasonIncludedInOutput,
                                         inclusiveIO: inclusiveIO, perf: r.perf)
                }
            } else {
                emptyHint
            }
        }
    }

    /// 有 token、却既没有公开价也没有 Credits 的模型。这些不估美元（不按别的模型猜价）。
    func unpricedModels(_ models: [TokenModelStat]) -> [TokenModelStat] {
        models.filter {
            $0.in + $0.out + $0.cr + $0.cw + $0.reason > 0 && $0.cost == 0
                && ($0.cost_cny ?? 0) == 0 && $0.credits == 0
        }
    }

    /// 「≈成本」的值。用到的模型全都没有公开价时写「—」：$0.00 看着像算出来的结果。
    func estimatedCostLabel(_ r: TokenUsageRange) -> String {
        let used = r.models.filter { $0.in + $0.out + $0.cr + $0.cw + $0.reason > 0 }
        if r.cost == 0 && (r.cost_cny ?? 0) == 0 && !used.isEmpty
            && unpricedModels(used).count == used.count {
            return "—"
        }
        return nativeMoney(r.cost, r.cost_cny)
    }

    private var unresolvedRouteNote: some View {
        Text(L("已统计未识别路由的 Token，未估算其模型费用。"))
            .font(.system(size: Theme.fontSize(9)))
            .foregroundStyle(Theme.tTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 写明哪些模型没算进「≈成本」，免得把部分成本当成全部花费。
    @ViewBuilder
    func unpricedModelsNote(_ models: [TokenModelStat]) -> some View {
        let unpriced = unpricedModels(models)
        if !unpriced.isEmpty && unpriced.allSatisfy({ RoutedEstimate.unresolved($0.name) }) {
            unresolvedRouteNote
        } else if !unpriced.isEmpty {
            Text(L("≈成本未计入没有公开价的模型：%@",
                   unpriced.map { L10n.data($0.name) }.joined(separator: " · ")))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 平均输出速度、TTFT 中位数两格，只在有样本时出现。速度 = 输出 token 总数 ÷ 生成总时长，
    /// 拿不到首字时间的请求速度含等待（端到端）；TTFT 有长尾，取中位数。
    func perfMetrics(_ perf: PerfStat?, includeTTFT: Bool = true, speedHelp: String? = nil) -> [Metric] {
        guard let perf, perf.n > 0 else { return [] }
        let includesWait = (perf.en ?? 0) > 0
        let speedLabel = includesWait ? L("平均输出速度（含等待）") : L("平均输出速度")
        var items: [Metric] = [.init("gauge.medium", speedLabel,
                                     Fmt.tps(perf.tps, estimated: (perf.estimated ?? 0) > 0),
                                     help: includesWait
                                       ? L("输出 token 总数 ÷ 记录耗时；%@ 个请求中，%@ 个包含首字等待，无法还原纯生成速度", perf.n, perf.en ?? 0)
                                       : speedHelp ?? L("输出 token 总数 ÷ 生成总时长，来自 %@ 个请求；拿不到首字时间的请求按整个请求的耗时算", perf.n))]
        if includeTTFT, let ttft = perf.ttft {
            items.append(.init("timer", L("TTFT 中位数"), Fmt.seconds(ttft),
                               help: L("首字延迟：从发出请求到收到第一个 token 的时间，%@ 个请求的中位数", perf.tn ?? perf.n)))
        }
        return items
    }

    func tokenUsageMetrics(_ r: TokenUsageRange, inclusiveIO: Bool = false,
                           showEmptyCacheWrite: Bool = true) -> [Metric] {
        if inclusiveIO {
            var items: [Metric] = [
                .init("arrow.down", L("输入"), Fmt.human(r.in + r.cr + r.cw)),
                .init("arrow.up", L("输出"), Fmt.human(r.out + r.reason)),
            ]
            if r.cr > 0 { items.append(.init("bolt.fill", L("其中缓存读"), Fmt.human(r.cr))) }
            if r.reason > 0 { items.append(.init("brain", L("其中推理"), Fmt.human(r.reason))) }
            if r.cw > 0 { items.append(.init("square.stack.3d.up.fill", L("其中缓存写"), Fmt.human(r.cw))) }
            return items
        }
        var items: [Metric] = [
            .init("arrow.down", L("输入"), Fmt.human(r.in)),
            .init("arrow.up", L("输出"), Fmt.human(r.out)),
            .init("bolt.fill", L("缓存读"), Fmt.human(r.cr)),
        ]
        if r.cw > 0 || showEmptyCacheWrite {
            items.append(.init("square.stack.3d.up.fill", L("缓存写"), Fmt.human(r.cw)))
        }
        if r.reason > 0 { items.append(.init("brain", L("推理"), Fmt.human(r.reason))) }
        return items
    }

    @ViewBuilder
    private func inactiveToolsLine(_ cards: [ToolCardItem]) -> some View {
        let inactive = cards.filter { $0.visible && !$0.active }.map(\.name)
        if !inactive.isEmpty {
            Text(L("未检测到本地数据: %@", inactive.joined(separator: " · ")))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
                .frame(maxWidth: .infinity)
        }
    }

    var emptyHint: some View {
        Text(L("暂无数据"))
            .font(.system(size: Theme.fontSize(10)))
            .foregroundStyle(Theme.tTertiary)
    }

    /// 空态措辞见 `UsageEmptyState`：刷新中 / 真的没有，两者必须能分辨。
    func usageEmptyHint(recent: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if store.isRefreshing {
                Text(L("正在刷新%@用量…", sel.label))
            } else {
                Text(L("%@暂无用量，额度状态如下", sel.label))
                if let recent = recent {
                    Text(L("最近一次 · %@", recent))
                }
            }
        }
        .font(.system(size: Theme.fontSize(10)))
        .foregroundStyle(Theme.tTertiary)
    }

    func recentUsageHint(_ tokens: (RangeKey) -> Int) -> String? {
        guard case .empty(let recent) = UsageEmptyState.resolve(
            selected: sel, refreshing: false, tokens: tokens
        ) else { return nil }
        return recent
    }

    func quotaStateNotice(
        title: String,
        detail: String,
        source: String,
        updated: Int?,
        tint: Color,
        warning: Bool = false
    ) -> some View {
        let statusTint = warning ? Color.orange : tint
        let updatedLabel = updated.map { L("上次更新 %@", Fmt.reset($0)) } ?? L("尚无更新时间")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: Theme.fontSize(10), weight: .semibold))
                Text(title)
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                Spacer(minLength: 4)
            }
            .foregroundStyle(statusTint.opacity(0.95))

            Text(detail)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(8.5)))
                Text("\(source) · \(updatedLabel)")
                    .font(.system(size: Theme.fontSize(9), design: .monospaced))
                Spacer(minLength: 4)
            }
            .foregroundStyle(Theme.tTertiary)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(statusTint.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(statusTint.opacity(0.16), lineWidth: 0.5)
                )
        )
    }

    func modelBadge(_ model: String, tint: Color) -> some View {
        HStack {
            Text(L("模型")).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tTertiary)
            Spacer()
            Text(model)
                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(tint.opacity(0.16)))
        }
    }

    // MARK: - 复用片段
    struct Metric { var icon, label, value: String; var help: String?
        init(_ i: String, _ l: String, _ v: String, help: String? = nil) {
            icon = i; label = l; value = v; self.help = help
        } }

    private enum MetricGridCell: Identifiable {
        case metric(Metric)
        case cacheHit(Double)

        var id: String {
            switch self {
            case .metric(let metric): return "metric:\(metric.icon):\(metric.label)"
            case .cacheHit: return "cache-hit"
            }
        }
    }

    // 模型明细行(Claude / Gemini 共用)。
    struct ModelRow: Identifiable {
        var name: String
        var pin: Double
        var pout: Double
        var pcr: Double = 0
        var cost: Double
        var total: Int = 0
        var hit: Double = 0
        var tokIn: Int = 0
        var tokOut: Int = 0
        var tokCR: Int = 0
        var tokCW: Int = 0
        var tokReason: Int = 0
        var perf: PerfModelStat? = nil
        var webSearches: Int = 0
        var webFetches: Int = 0
        var id: String { name }
    }

    func tokenModelTotal(_ m: TokenModelStat, reasonIncludedInOutput: Bool = false) -> Int {
        if let tokens = m.tokens, tokens > 0 { return tokens }
        return m.in + m.out + m.cr + m.cw + (reasonIncludedInOutput ? 0 : m.reason)
    }

    func tokenModelHit(_ m: TokenModelStat) -> Double {
        let denom = m.cr + m.cw + m.in
        return denom > 0 ? Double(m.cr) / Double(denom) * 100 : 0
    }

    func cardHead(_ title: String, tint: Color, sessions: Int = 0, toolID: String? = nil,
                  range: RangeKey? = nil, canCopy: Bool = true) -> some View {
        HStack(spacing: 7) {
            ToolCardMarker(toolID: toolID, tint: tint)
            Text(title).font(.system(size: Theme.fontSize(14), weight: .bold))
            if sessions > 0 {
                Text("\(sessions)")
                    .font(.system(size: Theme.fontSize(10), weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(tint.opacity(0.12)))
            }
            Spacer()
            if canCopy, let toolID {
                cardCopyButton(toolID: toolID, tint: tint, range: range)
            }
        }
    }

    // 无命中环的卡头(Grok 无缓存命中数据)。
    func cardHeadPlain(_ title: String, tint: Color, toolID: String? = nil, range: RangeKey? = nil) -> some View {
        HStack(spacing: 7) {
            Circle().fill(tint.gradient).frame(width: 8, height: 8)
                .shadow(color: tint.opacity(0.6), radius: 3)
            Text(title).font(.system(size: Theme.fontSize(14), weight: .bold))
            Spacer()
            if let toolID {
                cardCopyButton(toolID: toolID, tint: tint, range: range)
            }
        }
    }

    @ViewBuilder
    private func cardCopyButton(toolID: String, tint: Color, range: RangeKey? = nil) -> some View {
        let done = copiedToolID == toolID
        Button {
            copySingleToolImage(id: toolID, range: range)
        } label: {
            Image(systemName: done ? "checkmark" : "photo.on.rectangle")
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(done ? tint : Theme.tTertiary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(done ? 0.10 : 0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .tip(done ? L("已复制图片") : L("复制此工具用量图"))
    }

    @ViewBuilder
    func metricGrid(_ top: [Metric], hit: Double = 0, extra: [Metric] = [], tint: Color) -> some View {
        // LazyVGrid 的所有单元格共用一个列表，标识不随插入、删除或数值更新变化。
        let cells = top.map(MetricGridCell.metric)
            + (hit > 0 ? [.cacheHit(hit)] : [])
            + extra.map(MetricGridCell.metric)
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)],
                  alignment: .leading, spacing: 9) {
            ForEach(cells) { cell in
                switch cell {
                case .metric(let metric):
                    MetricCell(icon: metric.icon, label: metric.label,
                               value: metric.value, tint: tint, help: metric.help)
                case .cacheHit(let value):
                    RingMetricCell(value: value, label: L("缓存命中"), tint: tint)
                }
            }
        }
    }

    var thinDivider: some View {
        Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
    }

    func sessionRow(_ name: String, _ total: Int) -> some View {
        HStack {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            Text(L("本会话 %@", name)).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            Spacer()
            Text(Fmt.human(total))
                .font(.system(size: Theme.fontSize(10), weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
        }
    }

    var disclaimer: some View {
        Text(mode == .settings ? "Made by lank" : L("成本按 API 价估算,非订阅实付"))
            .font(.system(size: Theme.fontSize(9)))
            .foregroundStyle(Theme.tTertiary)
    }

    @ViewBuilder
    func tokenModelDisclosure(_ models: [TokenModelStat], open: Binding<Bool>, tint: Color,
                              reasonIncludedInOutput: Bool = false,
                              inclusiveIO: Bool = false,
                              periodLabel: String? = nil,
                              perf: PerfStat? = nil) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(tint)
                Text(L("按模型 (%@)", models.count))
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open.wrappedValue || Self.expandModelsForShot {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("按模型 · %@", periodLabel ?? sel.label))
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
                ForEach(models) { m in
                    let total = tokenModelTotal(m, reasonIncludedInOutput: reasonIncludedInOutput)
                    let hit = tokenModelHit(m)
                    let hasBreakdown = m.in + m.out + m.cr + m.cw + m.reason > 0
                        || m.cost > 0 || m.credits > 0 || m.pin > 0 || m.pout > 0
                    let isExpanded = expandedModels.contains(m.id) || Self.expandModelsForShot
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            guard hasBreakdown else { return }
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isExpanded { expandedModels.remove(m.id) }
                                else { expandedModels.insert(m.id) }
                            }
                        } label: {
                            HStack(alignment: .top, spacing: 7) {
                                if hasBreakdown {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: Theme.fontSize(7), weight: .bold))
                                        .foregroundStyle(Theme.tTertiary)
                                        .frame(width: 8, height: 16)
                                } else {
                                    Color.clear.frame(width: 8, height: 16)
                                }
                                Circle().fill(tint.opacity(0.7)).frame(width: 5, height: 5)
                                    .padding(.top, 5)
                                Text(L10n.data(m.name)).font(.system(size: Theme.fontSize(11.5))).foregroundStyle(Theme.tPrimary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .layoutPriority(1)
                                Spacer(minLength: 6)
                                HStack(spacing: 6) {
                                    if total > 0 {
                                        Text(Fmt.human(total))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                    }
                                    if hit > 0 {
                                        Text(String(format: "%.0f%%", hit))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    }
                                    if m.cost > 0 || (m.cost_cny ?? 0) > 0 {
                                        Text(nativeMoney(m.cost, m.cost_cny))
                                            .font(.system(size: Theme.fontSize(11.5), weight: .semibold, design: .monospaced))
                                            .foregroundStyle(Theme.tPrimary)
                                    }
                                    if m.credits > 0 {
                                        Text("\(Fmt.credits(m.credits)) C")
                                            .font(.system(size: Theme.fontSize(11.5), weight: .semibold, design: .monospaced))
                                            .foregroundStyle(Theme.tPrimary)
                                    }
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isExpanded && hasBreakdown {
                            modelDetailRow(tokIn: inclusiveIO ? m.in + m.cr + m.cw : m.in,
                                           tokOut: inclusiveIO ? m.out + m.reason : m.out,
                                           tokCR: m.cr, tokCW: m.cw,
                                           tokReason: m.reason,
                                           pin: m.pin, pout: m.pout, pcr: m.pcr, hit: hit, tint: tint,
                                           componentsAreSubtotals: inclusiveIO, priceRef: m.pref,
                                           tierGroup: CodexTierGroup(m),
                                           requests: m.requests,
                                           perf: perf?.model(named: m.name))
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
        }
    }

    @ViewBuilder
    func modelDisclosure<Model: Identifiable>(
        _ models: [Model],
        open: Binding<Bool>,
        tint: Color,
        periodLabel: String? = nil,
        row: @escaping (Model) -> ModelRow
    ) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(tint)
                Text(L("按模型 (%@)", models.count))
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open.wrappedValue || Self.expandModelsForShot {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("按模型 · %@", periodLabel ?? sel.label))
                    .font(.system(size: Theme.fontSize(11), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
                ForEach(models) { model in
                    let m = row(model)
                    let isExpanded = expandedModels.contains(m.id) || Self.expandModelsForShot
                    let hasWebTools = m.webSearches > 0 || m.webFetches > 0
                    let name = L10n.data(m.name)
                    let compactWebTools = name.count > 18 || (m.webSearches > 0 && m.webFetches > 0)
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                if isExpanded { expandedModels.remove(m.id) }
                                else { expandedModels.insert(m.id) }
                            }
                        } label: {
                            HStack(alignment: hasWebTools ? .center : .top, spacing: 7) {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: Theme.fontSize(7), weight: .bold))
                                    .foregroundStyle(Theme.tTertiary)
                                    .frame(width: 8, height: 16)
                                Circle().fill(tint.opacity(0.7)).frame(width: 5, height: 5)
                                    .padding(.top, hasWebTools ? 0 : 5)
                                HStack(spacing: 4) {
                                    Text(name)
                                        .font(.system(size: Theme.fontSize(11.5)))
                                        .foregroundStyle(Theme.tPrimary)
                                        .lineLimit(hasWebTools ? 1 : 2)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .help(hasWebTools ? name : "")
                                    if m.webSearches > 0 {
                                        webToolBadge(L("搜索 ×%@", m.webSearches), count: m.webSearches,
                                                     icon: compactWebTools ? "magnifyingglass" : nil, tint: tint)
                                    }
                                    if m.webFetches > 0 {
                                        webToolBadge(L("网页读取 ×%@", m.webFetches), count: m.webFetches,
                                                     icon: compactWebTools ? "doc.text" : nil, tint: tint)
                                    }
                                }
                                .frame(maxWidth: hasWebTools ? .infinity : nil, alignment: .leading)
                                .layoutPriority(1)
                                if !hasWebTools {
                                    Spacer(minLength: 6)
                                }
                                HStack(spacing: 6) {
                                    if m.total > 0 {
                                        Text(Fmt.human(m.total))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                    }
                                    if m.hit > 0 {
                                        Text(String(format: "%.0f%%", m.hit))
                                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                                            .foregroundStyle(Theme.tSecondary)
                                            .padding(.horizontal, 4).padding(.vertical, 1)
                                            .background(Capsule().fill(Color.primary.opacity(0.06)))
                                    }
                                    Text(RoutedEstimate.label(m.cost, unresolved: RoutedEstimate.unresolved(m.name)))
                                        .font(.system(size: Theme.fontSize(11.5), weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Theme.tPrimary)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isExpanded {
                            modelDetailRow(tokIn: m.tokIn, tokOut: m.tokOut, tokCR: m.tokCR, tokCW: m.tokCW,
                                           tokReason: m.tokReason,
                                           pin: m.pin, pout: m.pout, pcr: m.pcr, hit: m.hit, tint: tint,
                                           perf: m.perf)
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05)))
        }
    }

    private func webToolBadge(_ label: String, count: Int, icon: String?, tint: Color) -> some View {
        HStack(spacing: 2) {
            if let icon {
                Image(systemName: icon)
                Text("×\(count)")
            } else {
                Text(label)
            }
        }
        .font(.system(size: Theme.fontSize(9), weight: .medium))
        .foregroundStyle(Theme.tSecondary)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(tint.opacity(0.14)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .help(label)
    }

    @ViewBuilder
    func modelDetailRow(tokIn: Int, tokOut: Int, tokCR: Int, tokCW: Int, tokReason: Int = 0,
                         pin: Double, pout: Double, pcr: Double = 0, hit: Double = 0, tint: Color,
                         componentsAreSubtotals: Bool = false, priceRef: String? = nil,
                         tierGroup: CodexTierGroup? = nil,
                         requests: Int? = nil,
                         perf: PerfModelStat? = nil) -> some View {
        // 跟卡片上的指标一个规格：字号随面板字号设置，数值用主色，标签用次级色。
        // 以前固定 8.5 / 9 号加三级灰，叠在半透明底色上看着发虚。
        let tagFont = Font.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced)
        let labelFont = Font.system(size: Theme.fontSize(9.5))
        let bg = tint.opacity(0.08)
        let border = tint.opacity(0.18)
        HStack(spacing: 0) {
            Spacer().frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                FlowLayout(spacing: 4) {
                    detailTag("↓ \(Fmt.human(tokIn))", label: L("输入"), tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                    detailTag("↑ \(Fmt.human(tokOut))", label: L("输出"), tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                    if let requests, requests > 0 {
                        detailTag(Fmt.human(requests), label: L("调用"), tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                    }
                    if tokCR > 0 {
                        detailTag("⚡ \(Fmt.human(tokCR))", label: componentsAreSubtotals ? L("其中缓存读") : L("缓存读"),
                                  tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                    }
                    if tokCW > 0 {
                        detailTag("✎ \(Fmt.human(tokCW))", label: componentsAreSubtotals ? L("其中缓存写") : L("缓存写"),
                                  tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                    }
                    if tokReason > 0 {
                        detailTag("◉ \(Fmt.human(tokReason))", label: componentsAreSubtotals ? L("其中推理") : L("推理"),
                                  tagFont: tagFont, labelFont: labelFont, bg: bg, border: border)
                    }
                    if let perf {
                        HStack(spacing: 2) {
                            Text((perf.en ?? 0) > 0 ? L("平均速度（含等待）") : L("平均速度")).font(labelFont).foregroundStyle(Theme.tSecondary)
                            Text(Fmt.tps(perf.tps, estimated: (perf.estimated ?? 0) > 0))
                                .font(tagFont).foregroundStyle(tint)
                            if let ttft = perf.ttft {
                                Text("·").font(tagFont).foregroundStyle(tint.opacity(0.6))
                                Text(L("TTFT 中位数")).font(labelFont).foregroundStyle(Theme.tSecondary)
                                Text(Fmt.seconds(ttft)).font(tagFont).foregroundStyle(tint)
                            }
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(Capsule().fill(bg))
                        .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
                        .help((perf.en ?? 0) > 0
                              ? L("输出 token 总数 ÷ 记录耗时；%@ 个请求中，%@ 个包含首字等待，无法还原纯生成速度", perf.n, perf.en ?? 0)
                              : perf.ttft == nil
                                ? L("平均输出速度来自 %@ 个请求", perf.n)
                                : L("平均输出速度来自 %@ 个请求，TTFT 中位数来自其中 %@ 个", perf.n, perf.tn ?? perf.n))
                    }
                    if hit > 0 {
                        HStack(spacing: 2) {
                            Text(L("命中")).font(labelFont).foregroundStyle(Theme.tSecondary)
                            Text(String(format: "%.0f%%", hit)).font(tagFont).foregroundStyle(tint)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(Capsule().fill(bg))
                        .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
                    }
                    if let tierGroup {
                        if tierGroup.rows.count == 1 {
                            CodexTierChip(group: tierGroup, tint: tint, presenter: tierPresenter)
                        }
                    } else if pin > 0 || pout > 0 {
                        HStack(spacing: 2) {
                            // 没有公开价、借别的模型估算的，加「≈」，悬停说明参照了谁
                            Text(priceRef == nil ? "$" : "≈$").font(tagFont).foregroundStyle(tint)
                            Text("\(String(format: "%.2g", pin))/\(String(format: "%.2g", pout))")
                                .font(tagFont).foregroundStyle(tint)
                            // 缓存读常占 Token 的绝大部分：不写出它的单价，按输入 / 输出价
                            // 比较两个模型会得出反直觉的结论（例如 Opus 5.5 与 Sonnet 5.5 同为 0.2）。
                            if pcr > 0 {
                                Text("·").font(tagFont).foregroundStyle(tint.opacity(0.6))
                                Text(L("读")).font(labelFont).foregroundStyle(Theme.tSecondary)
                                Text(String(format: "%.2g", pcr)).font(tagFont).foregroundStyle(tint)
                            }
                        }
                        .padding(.horizontal, 6).padding(.vertical, 2.5)
                        .background(Capsule().fill(tint.opacity(0.12)))
                        .overlay(Capsule().strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
                        .help(priceRef.map { L("没有公开价格，按 %@ 的单价估算", L10n.data($0)) }
                              ?? L("每百万 token 的输入 / 输出单价，读 = 缓存读"))
                    }
                }
                if let tierGroup, tierGroup.rows.count > 1 {
                    CodexTierLedger(group: tierGroup, tint: tint, presenter: tierPresenter)
                }
            }
        }
        .padding(.top, 5).padding(.bottom, 2)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    func detailTag(_ value: String, label: String, tagFont: Font, labelFont: Font,
                    bg: Color, border: Color) -> some View {
        HStack(spacing: 3) {
            Text(label).font(labelFont).foregroundStyle(Theme.tSecondary)
            Text(value).font(tagFont).foregroundStyle(Theme.tPrimary)
        }
        .padding(.horizontal, 6).padding(.vertical, 2.5)
        .background(Capsule().fill(bg))
        .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
    }

    struct FlowLayout: Layout {
        var spacing: CGFloat = 4
        func makeCache(subviews: Subviews) -> ChipFlowLayoutCache {
            ChipFlowLayoutCache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ChipFlowLayoutCache) -> CGSize {
            cache.arrange(width: proposal.width, spacing: spacing)
            return CGSize(width: proposal.width ?? 0, height: cache.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ChipFlowLayoutCache) {
            cache.arrange(width: proposal.width, spacing: spacing)
            for index in subviews.indices {
                let origin = cache.origins[index]
                subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                                      proposal: ProposedViewSize(cache.sizes[index]))
            }
        }
    }

    /// 一行额度。
    ///
    /// 缓存读数保留到窗口重置。Claude 卡片用下方的更新时间提示新鲜度，
    /// 同一窗口内沿用正常条色。
    func quotaRow(title: String, pct: Double, detail: String? = nil, reset: Int?,
                  tint: Color, stale: Bool = false, dimWhenStale: Bool = true,
                  belowOne: Bool = false, remainingLabel: String? = nil) -> some View {
        let low = pct <= 15 && !stale
        let dimmed = stale && dimWhenStale
        let resetSinceReading = SubscriptionQuotaPresentation.hasResetSinceReading(
            stale: stale, reset: reset)
        return VStack(spacing: 4) {
            HStack {
                Text(title).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tSecondary)
                if let d = detail {
                    Text(d)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                }
                Spacer()
                if resetSinceReading {
                    Text(L("已重置"))
                        .font(.system(size: Theme.fontSize(11), weight: .semibold))
                        .foregroundStyle(Theme.tTertiary)
                } else {
                    Text(remainingLabel ?? (belowOne ? "<1%" : SubscriptionQuotaPresentation.remainingLabel(pct)))
                        .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                        .foregroundStyle(low ? AnyShapeStyle(.red)
                                             : AnyShapeStyle(dimmed ? Theme.tTertiary : Theme.tPrimary))
                    // 无重置时间时不显示「· ?」，避免分产品行误导。
                    if let reset {
                        Text("· \(Fmt.reset(reset))")
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                    }
                }
            }
            // 已经翻篇的窗口不画旧进度条：空条像「剩 0%」，满条像「回满了」，都不对
            if !resetSinceReading {
                MiniBar(value: pct, tint: low ? .red : tint.opacity(dimmed ? 0.4 : 1))
            }
        }
        .opacity(dimmed ? 0.65 : 1)
        .help(resetSinceReading
              ? L("窗口已在 %@ 重置，还没读到新窗口的额度", Fmt.reset(reset))
              : stale ? L("上次读到的额度，尚未刷新")
                      : (reset != nil ? L("%@ 后重置", Fmt.countdown(reset)) : ""))
    }

    @ViewBuilder
    func claudeQuotaStatus(_ stat: ClaudeStat) -> some View {
        // 读数的来源是一起刷新的：只要还有一个窗口是新的，其余过期的只是窗口翻篇（行上写「已重置」）
        let hasFreshQuota = (stat.q5 != nil && stat.q5_stale != true) ||
            (stat.q7 != nil && stat.q7_stale != true) ||
            (stat.qf != nil && stat.qf_stale != true)
        if hasFreshQuota {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: Theme.fontSize(9)))
                Text(L("额度更新") + " · " + (stat.q_updated.map { Fmt.reset($0) } ?? L("更新时间未知")))
                    .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                Spacer()
            }
            .foregroundStyle(Theme.tTertiary)
            .help(L("来自 Claude Code CLI 或 Desktop"))
        } else {
            staleQuotaFootnote(
                updated: stat.q_updated,
                help: L("Claude Code 或 Claude 桌面端下次读到额度时自动刷新"))
        }
    }

    /// 读数过期时的落款。照常展示最后一次读数，这里只轻轻标一下是什么时候读到的——
    /// 应用退出一晚、工具久没用都会这样，不是故障，不用警告框。
    func staleQuotaFootnote(updated: Int?, help: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: Theme.fontSize(9)))
            Text(L("上次读到 · %@", updated.map { Fmt.reset($0) } ?? L("更新时间未知")))
                .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            Spacer()
        }
        .foregroundStyle(Theme.tTertiary)
        .help(help)
    }

    var footer: some View {
        let compact = compactControls
        return HStack(spacing: 4) {
            disclaimer
                .lineLimit(compact ? 3 : 2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            KeepAwakeMenu(ka: store.keepAwake, compact: compact)
            IconButton(
                icon: copyFeedback ? "checkmark" : "photo.on.rectangle",
                label: copyFeedback ? L("已复制") : L("复制"), compact: compact
            ) {
                copyUsageImage()
            }
            .disabled(customDates)
            IconButton(icon: "arrow.clockwise", label: L("刷新"), compact: compact) {
                store.refresh(forceAntigravityQuota: true)
            }
            IconButton(icon: "power", label: L("退出"), compact: compact) { NSApp.terminate(nil) }
        }
    }

    /// Generate a multi-tool share card image for the current range.
    private func copyUsageImage() {
        guard let usage = store.usage else { return }
        let ok = UsageShareImage.copyToPasteboard(
            usage: usage,
            range: sel,
            visibility: toolVisibility,
            updated: store.lastUpdated
        )
        guard ok else { return }
        copiedToolID = nil
        copyFeedback = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            copyFeedback = false
        }
    }

    /// Generate a single-tool share card (native-style) for one agent/card.
    private func copySingleToolImage(id: String, range: RangeKey? = nil) {
        let targetRange = range ?? sel
        guard let usage = store.usage,
              let line = UsageSummaryBuilder.line(
                forToolID: id, usage: usage, range: targetRange, visibility: toolVisibility
              ) else { return }
        let ok = UsageShareImage.copyToPasteboard(
            line: line, range: targetRange, updated: store.lastUpdated
        )
        guard ok else { return }
        copyFeedback = false
        copiedToolID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if copiedToolID == id { copiedToolID = nil }
        }
    }

    private var loginItem: LoginItemManager { Shot.isOffline ? Shot.offlineLoginItem : .shared }
    @State private var priceUpdating = false
    @State private var priceResult = ""
    @State private var debugRunning = false
    @State private var debugOutput = ""
    @State private var debugExpanded = false
    @State private var cachedRemoteUrl = ""
    @State private var sub2APIBaseURL = ""
    @State private var sub2APIKey = ""
    @State private var sub2APIKeyStored = false
    @State private var zaiRegion = "global"
    @State private var zaiKey = ""
    @State private var zaiKeyStored = false
    @State private var miniMaxKey = ""
    @State private var miniMaxKeyStored = false
    @State private var providerSettingsResult = ""
    @State private var providerReadID = UUID()
    @State private var providerReadPending = false
    @State private var providerConfigPending = false
    @State private var openCodeGoSettingsError = ""
    @State private var grokBotAuthorizing = false
    @State private var grokBotAuthorizationResult = ""
    @State private var zedAuthorizing = false
    @State private var zedAuthorizationResult = ""
    @AppStorage("syncDir") private var syncDir = ""
    @AppStorage("deviceName") private var deviceName = ""
    @State private var configuredDeviceID: String?
    @AppStorage("autoSync") private var autoSync = false
    @State private var syncAntigravityWeeks = false
    @AppStorage("syncInterval") private var syncInterval = SyncManager.defaultSyncInterval
    @AppStorage("sitReminderOn") private var sitReminderOn = false
    @AppStorage("sitReminderInterval") private var sitReminderInterval = 90
    @AppStorage(MenuBarStyle.defaultsKey) private var menuBarStyle = MenuBarStyle.system.rawValue
    @AppStorage(MenuBarDensity.defaultsKey) private var menuBarDensity = MenuBarDensity.full.rawValue
    @AppStorage(MenuBarContent.defaultsKey) private var menuBarContent = MenuBarContent.quota.rawValue
    @AppStorage(MenuBarTokenPeriod.defaultsKey) private var menuBarTokenPeriod = MenuBarTokenPeriod.today.rawValue
    @AppStorage("menuBarTokenClaude") private var menuBarTokenClaude = true
    @AppStorage("menuBarTokenCodex") private var menuBarTokenCodex = true
    @AppStorage("menuBarTokenAntigravity") private var menuBarTokenAntigravity = false
    @AppStorage("menuBarTokenGrok") private var menuBarTokenGrok = false
    @AppStorage(PanelFontSize.defaultsKey) private var panelFontSize = PanelFontSize.small.rawValue
    /// 空字符串表示没选过，见 AppLanguage.selected。
    @AppStorage(AppLanguage.defaultsKey) private var appLanguage = ""

    var settingsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            settingsHeader

            SettingsColumns(width: settingsColumnWidth, measuring: measuringSettingsColumn) {
                VStack(alignment: .leading, spacing: 11) {
                    settingsAgentsSection
                    settingsProviderQuotaSection
                    settingsDiagnosticsSection
                    settingsPricingSection
                }
            } trailing: {
                VStack(alignment: .leading, spacing: 11) {
                    settingsAppearanceSection
                    settingsMenuBarSection
                    settingsUpdateSection
                    settingsPrivacySection
                    settingsSystemSection
                    settingsAntigravityNotificationSection
                    settingsReminderSection
                    settingsSyncSection
                    if !store.syncEnabled { settingsRemoteHintSection }
                }
            }
        }
        .onAppear {
            guard !measuring, !Shot.isOffline else { return }
            Task { await loginItem.refreshInBackground() }
            loadProviderSettings(inBackground: true)
        }
        .task {
            guard !measuring, !Shot.isOffline else { return }
            await restoreSyncSettings()
        }
        .task(id: store.syncEnabled ? syncDir : "") {
            guard !measuring, !Shot.isOffline else { return }
            cachedRemoteUrl = ""
            let dir = syncDir
            guard store.syncEnabled, !dir.isEmpty else { return }
            let url = await Task.detached(priority: .utility) { Self.gitRemoteUrl(dir) }.value
            if !Task.isCancelled, syncDir == dir, store.syncEnabled { cachedRemoteUrl = url }
        }
    }

    @MainActor
    private func restoreSyncSettings() async {
        let original = (deviceName, syncDir, autoSync, syncInterval, store.syncEnabled)
        let originalConfig = store.syncManager.config
        let needsDirectory = syncDir.isEmpty || UserDefaults.standard.object(forKey: "syncEnabled") == nil
        let result = await Task.detached(priority: .utility) { () -> (SyncConfig, String?)? in
            guard let cfg = SyncManager.loadConfig() else { return nil }
            let dir = (cfg.sync_dir as NSString).expandingTildeInPath
            let exists = needsDirectory && !dir.isEmpty && FileManager.default.fileExists(atPath: dir)
            return (cfg, exists ? dir : nil)
        }.value
        guard let (cfg, directory) = result, !Task.isCancelled,
              original == (deviceName, syncDir, autoSync, syncInterval, store.syncEnabled),
              originalConfig == store.syncManager.config else { return }
        if let persistedID = Self.validSyncDeviceID(cfg.device_id) {
            if configuredDeviceID != persistedID { configuredDeviceID = persistedID }
            if deviceName != persistedID { deviceName = persistedID }
            if store.syncManager.config != cfg { store.syncManager.config = cfg }
        }
        if let directory {
            if syncDir.isEmpty { syncDir = directory }
            if UserDefaults.standard.object(forKey: "syncEnabled") == nil { store.syncEnabled = true }
        }
        if let auto = cfg.auto_sync, autoSync != auto { autoSync = auto }
        syncAntigravityWeeks = cfg.sync_antigravity_weekly == true
        let interval = SyncManager.normalizedSyncInterval(cfg.sync_interval)
        if syncInterval != interval { syncInterval = interval }
        if store.syncEnabled && autoSync { store.startAutoSync(minutes: syncInterval) }
    }

    /// 窗口 → 开关的唯一映射。@AppStorage 只能是独立属性，所有读写都从这里走。
    private func menuBarQuotaBinding(_ source: MenuBarQuotaSource) -> Binding<Bool> {
        switch source {
        case .claude5h: return $menuBarQuotaClaude5h
        case .claudeWeek: return $menuBarQuotaClaudeWeek
        case .claudeFable: return $menuBarQuotaClaudeFable
        case .codex5h: return $menuBarQuotaCodex5h
        case .codexWeek: return $menuBarQuotaCodexWeek
        case .kimi5h: return $menuBarQuotaKimi5h
        case .kimiSubscription: return $menuBarQuotaKimiSubscription
        case .grok: return $menuBarQuotaGrok
        case .antigravityGeminiWeek: return $menuBarQuotaAntigravityGeminiWeek
        case .antigravityGemini5h: return $menuBarQuotaAntigravityGemini5h
        case .antigravityClaudeGPTWeek: return $menuBarQuotaAntigravityClaudeGPTWeek
        case .antigravityClaudeGPT5h: return $menuBarQuotaAntigravityClaudeGPT5h
        case .antigravityArgonWeek: return $menuBarQuotaAntigravityArgonWeek
        }
    }

    /// 状态栏真会画出来的那几项。和 `metrics(in:)` 共用一个谓词，
    /// 提示语和预览才不会宣布一个状态栏根本没画的组合。
    private var menuBarQuotaSelectedSources: [MenuBarQuotaSource] {
        MenuBarQuotaSource.allCases.filter {
            guard menuBarQuotaBinding($0).wrappedValue else { return false }
            guard let usage = store.usage else { return true }
            return $0.isRenderable(in: usage)
        }
    }

    /// 额度开关合成一个值，菜单栏刷新只挂一个 onChange。
    private var menuBarQuotaDigest: String {
        MenuBarQuotaSource.allCases
            .map { menuBarQuotaBinding($0).wrappedValue ? "1" : "0" }
            .joined()
    }

    private var menuBarQuotaHint: String {
        let selected = menuBarQuotaSelectedSources
        if selected.isEmpty { return L("全部关闭，状态栏只留图标。") }
        let shown = selected.prefix(2).map(\.label).joined(separator: " · ")
        if selected.count > 2 {
            let hidden = selected.dropFirst(2).map(\.label).joined(separator: "、")
            return L("双额度显示：%@；%@ 放不下。", shown, hidden)
        }
        return L("双额度显示：%@。", shown)
    }

    private func menuBarTokenBinding(_ source: MenuBarTokenSource) -> Binding<Bool> {
        switch source {
        case .claude: return $menuBarTokenClaude
        case .codex: return $menuBarTokenCodex
        case .antigravity: return $menuBarTokenAntigravity
        case .grok: return $menuBarTokenGrok
        }
    }

    private var menuBarTokenSelectedSources: [MenuBarTokenSource] {
        MenuBarTokenSource.allCases.filter { menuBarTokenBinding($0).wrappedValue }
    }

    private var menuBarTokenDigest: String {
        MenuBarTokenSource.allCases.map { menuBarTokenBinding($0).wrappedValue ? "1" : "0" }.joined()
    }

    var settingsAppearanceSection: some View {
        settingsSection("textformat.size", L("界面")) {
            settingsStackedValue(L("语言")) {
                Picker(L("语言"), selection: Binding(
                    get: { AppLanguage.selected.rawValue },
                    set: { value in
                        appLanguage = value
                        NotificationCenter.default.post(name: L10n.languageDidChange, object: nil)
                    }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.optionName).tag(language.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.mini)
                .frame(width: settingsMenuPickerWidth)
            }
            settingsStackedValue(L("字体大小")) {
                Picker(L("字体大小"), selection: $panelFontSize) {
                    ForEach(PanelFontSize.allCases) { size in
                        Text(size.label).tag(size.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .frame(width: settingsMenuPickerWidth)
            }
        }
    }

    var settingsMenuBarSection: some View {
        settingsSection("menubar.rectangle", L("菜单栏")) {
            settingsStackedValue(L("显示内容")) {
                settingsFittingPicker(L("显示内容"), selection: $menuBarContent) {
                    ForEach(MenuBarContent.allCases) { content in
                        Text(content.label).tag(content.rawValue)
                    }
                }
            }
            if menuBarContent == MenuBarContent.tokens.rawValue {
                settingsStackedValue(L("用量范围")) {
                    settingsFittingPicker(L("用量范围"), selection: $menuBarTokenPeriod) {
                        ForEach(MenuBarTokenPeriod.allCases) { period in
                            Text(period.label).tag(period.rawValue)
                        }
                    }
                }
            }
            settingsStackedValue(L("样式")) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6),
                                    GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(MenuBarStyle.allCases) { style in
                        menuBarStyleTile(style)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L("菜单栏样式"))
            }

            settingsStackedValue(L("信息")) {
                settingsFittingPicker(L("菜单栏信息量"), selection: $menuBarDensity) {
                    ForEach(MenuBarDensity.allCases) { density in
                        Text(density.label(for: MenuBarContent(rawValue: menuBarContent) ?? .quota)).tag(density.rawValue)
                    }
                }
            }

            if menuBarContent == MenuBarContent.tokens.rawValue {
                settingsStackedValue(L("用量来源")) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 7),
                                        GridItem(.flexible(), spacing: 7)], spacing: 7) {
                        ForEach(MenuBarTokenSource.allCases) { source in
                            settingsRow(source.label, tint: source.themeColor,
                                        isOn: menuBarTokenBinding(source))
                        }
                    }
                }
                Text(L("双用量按顺序显示前两项，单用量显示用量最大的工具。鼠标悬停可看工具、范围和精确 Token 数；全部关闭时只留图标。"))
                    .font(.system(size: Theme.fontSize(9), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("今日沿用卡片的统计范围。本周期按实际额度重置时间统计：Claude、Codex 为周周期，Grok 为周/月周期。没有匹配的周期记录时显示「—」。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if menuBarTokenAntigravity {
                    Text(L("今日用量包含 Gemini CLI。本周期只统计 Antigravity 周额度池，按所选设备范围显示。"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                let sources = MenuBarQuotaSource.settingsSources(in: store.usage)
                settingsStackedValue(L("额度来源")) {
                    VStack(alignment: .leading, spacing: 10) {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 7),
                                            GridItem(.flexible(), spacing: 7)], spacing: 7) {
                            ForEach(sources.filter { $0.antigravityWindowID == nil }) { source in
                                settingsRow(source.label, tint: source.themeColor,
                                            isOn: menuBarQuotaBinding(source))
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Antigravity")
                                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                                .foregroundStyle(Theme.tSecondary)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(sources.filter { $0.antigravityWindowID != nil }) { source in
                                settingsRow(source.settingsLabel, tint: source.themeColor,
                                            isOn: menuBarQuotaBinding(source), accessibilityLabel: source.label)
                            }
                        }
                    }
                }

                Text(menuBarQuotaHint)
                    .font(.system(size: Theme.fontSize(9), weight: .medium))
                    .foregroundStyle(Theme.tSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(L("只影响状态栏剩余额度，与「显示卡片」无关。每项都是一个具体窗口：5h 是滚动的 5 小时窗口，周是本周配额。双额度按上面的顺序取前两项，单额度只显示剩得最少的那项。「符号」「圆点」两种样式会用沙漏标 5h、横块标周；其余样式只有数字，鼠标放到状态栏上能看到窗口全名。勾了但你的账号没有这个窗口，状态栏会跳过它；读数过期时照常显示上次的数字（变淡），窗口已重置、还没读到新数时显示「—」。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: menuBarStyle) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarDensity) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarQuotaDigest) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarContent) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarTokenPeriod) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
        .onChange(of: menuBarTokenDigest) { _ in
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    var settingsUpdateSection: some View {
        settingsSection("arrow.triangle.2.circlepath", L("版本与更新")) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("当前版本 %@", Updater.releaseTag))
                        .font(.system(size: Theme.fontSize(10), weight: .medium))
                        .foregroundStyle(Theme.tPrimary)
                    Text(Updater.isLocalBuild ? L("本地验证版不自动检查，可手动检查") : L("启动时自动检查，也可在这里手动检查"))
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(Theme.tTertiary)
                }
                Spacer()
                ObservedControls(model: Updater.shared) { updater in
                    switch updater.state {
                    case .idle:
                        settingsActionButton(icon: "arrow.triangle.2.circlepath", title: L("检查更新")) {
                            updater.checkForUpdate(userInitiated: true)
                        }
                    case .checking:
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text(L("正在检查"))
                        }
                        .font(.system(size: Theme.fontSize(9), weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                    case .upToDate:
                        Label(L("已是最新版本"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: Theme.fontSize(9), weight: .medium))
                            .foregroundStyle(.green)
                    case .available(let tag, _, _):
                        settingsActionButton(icon: "arrow.down.circle.fill", title: L("升级到 %@", tag)) {
                            updater.performUpdate()
                        }
                    case .downloading(let progress):
                        Text(L("下载中 %@%%", Int(progress * 100)))
                            .font(.system(size: Theme.fontSize(9), weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                    case .installing:
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.small)
                            Text(L("正在安装"))
                        }
                        .font(.system(size: Theme.fontSize(9), weight: .medium))
                        .foregroundStyle(Theme.tSecondary)
                    case .failed(let message):
                        VStack(alignment: .trailing, spacing: 3) {
                            settingsActionButton(icon: "arrow.clockwise", title: L("重试")) {
                                updater.checkForUpdate(userInitiated: true)
                            }
                            Text(message)
                                .font(.system(size: Theme.fontSize(8)))
                                .foregroundStyle(.red.opacity(0.85))
                                .lineLimit(2)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04)))
        }
    }

    var settingsSystemSection: some View {
        settingsSection("gearshape.2", L("系统")) {
            ObservedControls(model: loginItem) { loginItem in
                settingsToggleRow(
                    L("登录时启动"),
                    isOn: Binding(
                        get: { loginItem.enabled },
                        set: { value in Task { await loginItem.setEnabled(value) } }
                    )
                )
                .disabled(loginItem.isChanging)

                if loginItem.requiresApproval {
                    HStack(spacing: 7) {
                        Text(L("需要在系统设置中允许"))
                            .font(.system(size: Theme.fontSize(8.5)))
                            .foregroundStyle(Theme.tTertiary)
                        Spacer()
                        settingsActionButton(icon: "gear", title: L("打开设置")) {
                            loginItem.openSystemSettings()
                        }
                    }
                } else if let error = loginItem.errorMessage {
                    Text(error)
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(.red.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    var settingsAgentsSection: some View {
        settingsSection("square.grid.2x2", L("显示卡片")) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 7),
                                GridItem(.flexible(), spacing: 7)], spacing: 7) {
                settingsRow("Claude", tint: Theme.claude, isOn: $showClaude)
                settingsRow("Codex", tint: Theme.codex, isOn: $showCodex)
                settingsRow("Skydive", tint: Theme.skydive, isOn: $showSkydive)
                settingsRow("Gemini / Antigravity", tint: Theme.gemini, isOn: $showGemini)
                settingsRow(L("Grok Build 账号"), tint: Theme.cursor, isOn: $showCursor, lines: 2)
                settingsRow("Grok Build CLI", tint: Theme.grok, isOn: $showGrok, lines: 2)
                settingsRow("Zed", tint: Theme.zed, isOn: $showZed)
                settingsRow("Kiro", tint: Theme.kiro, isOn: Binding(
                    get: { showKiro },
                    set: { enabled in
                        kiroConfigError = !SyncManager.setProviderQuotaEnabled("kiro", enabled: enabled)
                        guard !kiroConfigError else { return }
                        showKiro = enabled
                        store.refresh()
                    }
                ))
                .help(L("通过已登录的 Kiro CLI 查询 /usage，每 10 分钟刷新一次。额度仅在本机显示。"))
                settingsRow("Sub2API", tint: Theme.sub2api, isOn: $showSub2API)
                settingsRow("z.ai / GLM", tint: Theme.zai, isOn: $showZai)
                settingsRow("Grok Bot", tint: Theme.grokBot, isOn: $showGrokBot)
                settingsRow("Doubao Work", tint: Theme.doubaoWork, isOn: $showDoubaoWork)
                settingsRow("Qoder Desktop", tint: Theme.qoder, isOn: $showQoder)
                settingsRow("QoderWork", tint: Theme.qoderwork, isOn: $showQoderWork)
                settingsRow("Qoder CLI", tint: Theme.qodercli, isOn: $showQoderCli)
                settingsRow("Qoder CN", tint: Theme.qodercliCN, isOn: $showQoderCliCN)
                settingsRow("Hermes", tint: Theme.hermes, isOn: $showHermes)
                settingsRow("ZCode", tint: Theme.zcode, isOn: $showZcode)
                settingsRow("MiMoCode", tint: Theme.mimocode, isOn: $showMimoCode)
                settingsRow("DevEco Code", tint: Theme.deveco, isOn: $showDevEcoCode)
                settingsRow("OpenClaw", tint: Theme.openclaw, isOn: $showOpenClaw)
                settingsRow("Pi", tint: Theme.pi, isOn: $showPi)
                settingsRow("Prime Agent", tint: Theme.primeAgent, isOn: $showPrimeAgent)
                settingsRow("WorkBuddy", tint: Theme.workbuddy, isOn: $showWorkBuddy)
                settingsRow("WorkBuddy Intl.", tint: Theme.workbuddyAI, isOn: $showWorkBuddyAI)
                settingsRow("CodeBuddy", tint: Theme.codebuddy, isOn: $showCodeBuddy)
                settingsRow("DeepSeek Harness", tint: Theme.deepseekHarness, isOn: $showDeepSeekHarness)
                settingsRow("OpenCode", tint: Theme.opencode, isOn: $showOpenCode)
                settingsRow("Qwen Code", tint: Theme.qwencode, isOn: $showQwenCode)
                settingsRow(L("千问办公"), tint: Theme.qwenwork, isOn: $showQwenWork)
                settingsRow("Kimi Code", tint: Theme.kimicode, isOn: $showKimiCode)
                settingsRow("Muse Code", tint: Theme.musecode, isOn: $showMuseCode)
                settingsRow("Command Code", tint: Theme.cmdcode, isOn: $showCmdCode)
                settingsRow("Reasonix", tint: Theme.reasonix, isOn: $showReasonix)
                settingsRow("TRAE Code CLI", tint: Theme.traeCLI, isOn: $showTraeCLI)
                settingsRow("GitHub Copilot", tint: Theme.copilot, isOn: $showCopilot)
                settingsRow("Devin", tint: Theme.devin, isOn: $showDevin)
                settingsRow("MiniMax Code", tint: Theme.minimax, isOn: $showMiniMax)
            }
            if kiroConfigError {
                Text(L("无法保存 Kiro 设置，请检查本机配置文件。")).foregroundStyle(.red)
            } else if showKiro {
                Text(L("通过已登录的 Kiro CLI 查询 /usage，每 10 分钟刷新一次。额度仅在本机显示。"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            settingsRow("Muse", tint: Theme.muse, isOn: Binding(
                get: { showMuse },
                set: { enabled in
                    museConfigError = !SyncManager.setMuseEnabled(enabled)
                    guard !museConfigError else { return }
                    showMuse = enabled
                    store.refresh()
                }
            ))
            if showMuse {
                MuseUsageHint(enabled: store.localUsage?.muse.usage_off == false)
            }
            if museConfigError {
                Text(L("无法保存 Muse 设置，请检查本机配置文件。")).foregroundStyle(.red)
            }
            SessionDirectorySettings { store.refresh() }
        }
        .onChange(of: showQoder) { enabled in
            Self.setQoderIdeEnabled(enabled)
        }
        .onChange(of: showGemini) { enabled in
            Self.setProviderQuotaEnabled("antigravity", enabled)
            store.refresh()
        }
        .onChange(of: showDevin) { enabled in
            Self.setProviderQuotaEnabled("devin", enabled)
            store.refresh()
        }
        .onChange(of: showMiniMax) { enabled in
            Self.setProviderQuotaEnabled("minimax", enabled && (providerReadPending
                ? ProviderCredentialStore.token(for: .minimax) != nil : miniMaxKeyStored))
            store.refresh()
        }
        .onChange(of: showCursor) { enabled in
            Self.setProviderQuotaEnabled("cursor", enabled)
            store.refresh()
        }
        .onChange(of: showZed) { enabled in
            Self.setProviderQuotaEnabled("zed", enabled)
            store.refresh()
        }
        .onChange(of: showSub2API) { enabled in
            Self.setProviderQuotaEnabled("sub2api", enabled)
            store.refresh()
        }
        .onChange(of: showZai) { enabled in
            Self.setProviderQuotaEnabled("zai", enabled)
            store.refresh()
        }
    }

    var settingsProviderQuotaSection: some View {
        settingsSection("key.horizontal.fill", L("Provider 额度")) {
            Text(L("Grok Build 账号沿用桌面端（原 Cursor）的登录状态。Zed 首次使用需授权读取钥匙串。Tokei 不保存登录密钥。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

            if showZed {
                HStack(spacing: 8) {
                    settingsActionButton(
                        icon: "key.fill",
                        title: zedAuthorizing ? L("等待授权…") : L("授权 Zed")
                    ) {
                        authorizeZedQuota()
                    }
                    .disabled(zedAuthorizing)
                    if zedAuthorizing { ProgressView().controlSize(.mini) }
                    if !zedAuthorizationResult.isEmpty {
                        Text(zedAuthorizationResult)
                            .font(.system(size: Theme.fontSize(8.5)))
                            .foregroundStyle(Theme.tTertiary)
                            .lineLimit(2)
                    }
                }
            }

            thinDivider

            Text("Sub2API")
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(Theme.sub2api)
            providerSettingsField(
                label: "Base URL",
                placeholder: "https://api.example.com",
                text: $sub2APIBaseURL
            )
            providerSettingsField(
                label: "API Key",
                placeholder: sub2APIKeyStored ? L("已保存，留空不修改") : "Group API Key",
                text: $sub2APIKey,
                secure: true
            )
            if sub2APIKeyStored {
                HStack {
                    Spacer()
                    settingsActionButton(icon: "trash", title: L("清除 Sub2API 密钥")) {
                        clearProviderToken(.sub2api)
                    }
                }
            }

            thinDivider

            Text("z.ai / GLM")
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(Theme.zai)
            HStack(spacing: 8) {
                Text(L("区域"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .frame(width: 52, alignment: .leading)
                Picker(L("z.ai 区域"), selection: $zaiRegion) {
                    Text(L("国际区")).tag("global")
                    Text("BigModel CN").tag("bigmodel-cn")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.mini)
            }
            providerSettingsField(
                label: "API Key",
                placeholder: zaiKeyStored ? L("已保存，留空不修改") : "Z_AI_API_KEY",
                text: $zaiKey,
                secure: true
            )
            if zaiKeyStored {
                HStack {
                    Spacer()
                    settingsActionButton(icon: "trash", title: L("清除 z.ai 密钥")) {
                        clearProviderToken(.zai)
                    }
                }
            }

            thinDivider

            Text("MiniMax Code")
                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                .foregroundStyle(Theme.minimax)
            Text(L("Token 统计读本机数据，无需配置。填入 Token Plan 的 Key（sk-cp-…）后才会联网查询 5 小时与周额度；中国区与国际区自动识别。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
            providerSettingsField(
                label: "API Key",
                placeholder: miniMaxKeyStored ? L("已保存，留空不修改") : "Token Plan Key",
                text: $miniMaxKey,
                secure: true
            )
            if miniMaxKeyStored {
                HStack {
                    Spacer()
                    settingsActionButton(icon: "trash", title: L("清除 MiniMax 密钥")) {
                        clearProviderToken(.minimax)
                    }
                }
            }

            HStack {
                settingsActionButton(icon: "checkmark.circle", title: L("保存 Provider 设置")) {
                    saveProviderSettings()
                }
                .disabled(providerConfigPending)
                Spacer()
                if !providerSettingsResult.isEmpty {
                    Text(providerSettingsResult)
                        .font(.system(size: Theme.fontSize(8.5)))
                        .foregroundStyle(providerSettingsResult == L("已保存") ? Color.green : Color.orange)
                }
            }
        }
    }

    @ViewBuilder
    private func providerSettingsField(
        label: String,
        placeholder: String,
        text: Binding<String>,
        secure: Bool = false
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: Theme.fontSize(9.5)))
                .foregroundStyle(Theme.tTertiary)
                .frame(width: 52, alignment: .leading)
            Group {
                if secure {
                    SecureField(placeholder, text: text)
                } else {
                    TextField(placeholder, text: text)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    private func loadProviderSettings(inBackground: Bool = false) {
        let id = UUID()
        providerReadID = id
        providerReadPending = inBackground
        providerConfigPending = inBackground
        let originalURL = sub2APIBaseURL
        let originalRegion = zaiRegion
        let applySettings: ([String: String]) -> Void = { settings in
            guard providerReadID == id else { return }
            if sub2APIBaseURL == originalURL { sub2APIBaseURL = settings["sub2api_base_url"] ?? "" }
            if zaiRegion == originalRegion { zaiRegion = settings["zai_region"] ?? "global" }
            providerConfigPending = false
        }
        let read = {
            (ProviderCredentialStore.token(for: .sub2api) != nil,
             ProviderCredentialStore.token(for: .zai) != nil,
             ProviderCredentialStore.token(for: .minimax) != nil)
        }
        let apply: ((Bool, Bool, Bool)) -> Void = { flags in
            guard providerReadID == id else { return }
            (sub2APIKeyStored, zaiKeyStored, miniMaxKeyStored) = flags
            providerReadPending = false
        }
        if inBackground {
            DispatchQueue.global(qos: .utility).async {
                let settings = SyncManager.providerSettings()
                DispatchQueue.main.async { applySettings(settings) }
                let flags = read()
                DispatchQueue.main.async { apply(flags) }
            }
        } else {
            applySettings(SyncManager.providerSettings())
            apply(read())
        }
    }

    private func saveProviderSettings() {
        let baseURL = sub2APIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard baseURL.isEmpty || Self.validSub2APIBaseURL(baseURL) else {
            providerSettingsResult = L("Sub2API URL 仅支持 HTTPS 或本机 HTTP")
            return
        }
        let savedURL = SyncManager.setProviderSetting(
            baseURL.isEmpty ? nil : baseURL,
            forKey: "sub2api_base_url"
        )
        let savedRegion = SyncManager.setProviderSetting(zaiRegion, forKey: "zai_region")
        let savedSub2APIKey = sub2APIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || ProviderCredentialStore.setToken(sub2APIKey, for: .sub2api)
        let savedZaiKey = zaiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || ProviderCredentialStore.setToken(zaiKey, for: .zai)
        let savedMiniMaxKey = miniMaxKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || ProviderCredentialStore.setToken(miniMaxKey, for: .minimax)
        guard savedURL, savedRegion, savedSub2APIKey, savedZaiKey, savedMiniMaxKey else {
            providerSettingsResult = L("保存失败")
            return
        }
        sub2APIKey = ""
        zaiKey = ""
        miniMaxKey = ""
        loadProviderSettings()
        Self.setProviderQuotaEnabled("minimax", showMiniMax && miniMaxKeyStored)
        providerSettingsResult = L("已保存")
        store.refresh()
    }

    private func clearProviderToken(_ provider: ProviderSecret) {
        guard ProviderCredentialStore.setToken("", for: provider) else {
            providerSettingsResult = L("清除失败")
            return
        }
        loadProviderSettings()
        if provider == .minimax {
            Self.setProviderQuotaEnabled("minimax", false)
        }
        providerSettingsResult = L("已清除")
        store.refresh()
    }

    private func authorizeZedQuota() {
        guard !zedAuthorizing, let executable = Bundle.main.executableURL else { return }
        zedAuthorizing = true
        zedAuthorizationResult = ""
        DispatchQueue.global(qos: .userInitiated).async {
            func run(_ argument: String) -> Bool {
                let process = Process()
                process.executableURL = executable
                process.arguments = [argument]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus == 0
                } catch {
                    return false
                }
            }
            let interactiveSucceeded = run("--zed-authorize")
            let persistentSucceeded = interactiveSucceeded && run("--zed-verify")
            DispatchQueue.main.async {
                zedAuthorizing = false
                if persistentSucceeded {
                    zedAuthorizationResult = L("授权成功，正在刷新 Zed 额度")
                    store.refresh()
                } else if interactiveSucceeded {
                    zedAuthorizationResult = L("仅允许了本次读取，请重新授权并选择“始终允许”")
                } else {
                    zedAuthorizationResult = L("未授权，或 Zed 尚未登录")
                }
            }
        }
    }

    private static func validSub2APIBaseURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return false }
        if scheme == "https" { return true }
        guard scheme == "http" else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    @ViewBuilder
    private var openCodeGoQuotaSettings: some View {
        settingsToggleRow(L("OpenCode Go / Go Plus 额度查询"), isOn: Binding(
            get: { openCodeGoQuotaEnabled }, set: setOpenCodeGoQuotaEnabled
        ))
        Text(L("开启后自动使用 OpenCode 的登录态或已配置的 Go 密钥查询额度。"))
            .font(.system(size: Theme.fontSize(8.5)))
            .foregroundStyle(Theme.tTertiary)
            .fixedSize(horizontal: false, vertical: true)
        if !openCodeGoSettingsError.isEmpty {
            Text(openCodeGoSettingsError)
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tSecondary)
        }
    }

    private func setOpenCodeGoQuotaEnabled(_ enabled: Bool) {
        guard SyncManager.setProviderQuotaEnabled("opencode_go", enabled: enabled) else {
            openCodeGoSettingsError = L("保存失败")
            return
        }
        openCodeGoQuotaEnabled = enabled
        openCodeGoSettingsError = ""
        store.refresh()
    }

    var settingsPrivacySection: some View {
        settingsSection("lock.shield", L("隐私与额度")) {
            settingsToggleRow(L("应用活跃统计"), isOn: $activityStatisticsEnabled)
            Text(L("用于了解应用的活跃安装数量，默认开启，可随时关闭。每次启动仅尝试上报一次随机安装 ID、Tokei 版本及系统名称和主次版本。服务端记录首次和最近活跃时间，并保存最近一次来源 IP。不会上传账号、项目、对话、Token、费用或额度。关闭后停止发送，重新开启于下次启动生效；安装 ID 不参与多设备同步。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

            thinDivider

            settingsToggleRow(L("Claude Code CLI 额度查询"), isOn: $claudeCLIQuotaEnabled)
            Text(L("默认关闭。开启后仅在 Claude Desktop 缓存不可用时，使用 Claude Code CLI 已有登录态向 Anthropic 查询 5h、周及模型额度，并缓存 5 分钟。登录 Token 只在内存中使用，不写入 Tokei 文件。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

            thinDivider

            settingsToggleRow(L("Grok 实时额度查询"), isOn: $grokLiveQuotaEnabled)
            Text(L("默认只读本机 Grok 日志中的额度快照，不访问网络。开启后才会用本地登录凭据请求 Grok 账单接口，以便拿到最新剩余额度。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

            thinDivider

            settingsToggleRow(L("Grok Bot 额度查询"), isOn: $grokBotQuotaEnabled)
            Text(L("开启后使用 Grok Bot 自身登录态查询官方额度和 Token，并按 5 分钟缓存。已有授权会保留；未授权或授权失效时后台静默停止。系统授权窗口仅在主动点击授权时显示，登录 Token 仅在助手进程内存中使用。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if grokBotQuotaEnabled {
                HStack(spacing: 8) {
                    settingsActionButton(
                        icon: "key.fill",
                        title: grokBotAuthorizing ? L("等待授权…")
                            : GrokBotHelperManager.needsReauthorization ? L("重新授权 Grok Bot")
                            : L("授权 Grok Bot")
                    ) {
                        authorizeGrokBotQuota()
                    }
                    .disabled(grokBotAuthorizing)
                    if grokBotAuthorizing { ProgressView().controlSize(.mini) }
                    if !grokBotAuthorizationResult.isEmpty {
                        Text(grokBotAuthorizationResult)
                            .font(.system(size: Theme.fontSize(8.5)))
                            .foregroundStyle(Theme.tTertiary)
                            .lineLimit(2)
                    }
                }
            }

            thinDivider
            openCodeGoQuotaSettings

            thinDivider

            settingsToggleRow(L("千问办公额度查询"), isOn: $qwenWorkQuotaEnabled)
            Text(L("默认关闭。开启后，Tokei 仅连接千问办公桌面端在本机 127.0.0.1 提供的受保护接口；千问办公可能随之向官方服务刷新额度。Tokei 不读取或保存登录凭据，需保持千问办公已登录并运行。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)

            thinDivider
            settingsToggleRow(L("豆包工作额度查询"), isOn: $doubaoWorkQuotaEnabled)
            Text(L("额度连接为试验功能，登录兼容性仍在验证。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
            Text(L("首次连接时登录豆包官网，登录状态在 Tokei 中保留。之后每 5 分钟静默刷新额度；登录失效时不会自动弹窗。关闭后停止查询，保留登录状态。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
            settingsActionButton(icon: "person.crop.circle", title: L("连接豆包账号查看额度")) {
                DoubaoWorkQuotaBridge.shared.connect()
            }
        }
        .onChange(of: activityStatisticsEnabled) { _ in
            ActivityReporter.shared.preferencesChanged()
        }
        .onChange(of: claudeCLIQuotaEnabled) { _ in
            store.refresh()
        }
        .onChange(of: grokLiveQuotaEnabled) { enabled in
            Self.setGrokLiveQuotaEnabled(enabled)
            store.refresh()
        }
        .onChange(of: grokBotQuotaEnabled) { enabled in
            Self.setProviderQuotaEnabled("grok_bot", enabled)
            store.refresh()
        }
        .onChange(of: qwenWorkQuotaEnabled) { enabled in
            Self.setQwenWorkQuotaEnabled(enabled)
            store.refresh()
        }
        .onChange(of: doubaoWorkQuotaEnabled) { enabled in
            if SyncManager.setDoubaoWorkQuotaEnabled(enabled) {
                DoubaoWorkQuotaBridge.shared.configure(enabled: enabled)
                store.refresh()
            }
        }
    }

    private static func setQoderIdeEnabled(_ enabled: Bool) {
        SyncManager.setQoderIdeEnabled(enabled)
    }

    private static func setGrokLiveQuotaEnabled(_ enabled: Bool) {
        SyncManager.setGrokLiveQuotaEnabled(enabled)
    }

    private static func setQwenWorkQuotaEnabled(_ enabled: Bool) {
        SyncManager.setQwenWorkQuotaEnabled(enabled)
    }

    private static func setProviderQuotaEnabled(_ provider: String, _ enabled: Bool) {
        SyncManager.setProviderQuotaEnabled(provider, enabled: enabled)
    }

    private func authorizeGrokBotQuota() {
        guard !grokBotAuthorizing else { return }
        guard let executable = GrokBotHelperManager.installIfNeeded() else {
            grokBotAuthorizationResult = L("授权助手不可用，请重新安装 Tokei")
            return
        }
        grokBotAuthorizing = true
        grokBotAuthorizationResult = ""
        DispatchQueue.global(qos: .userInitiated).async {
            func run(_ argument: String) -> Bool {
                let process = Process()
                process.executableURL = executable
                process.arguments = [argument]
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus == 0
                } catch {
                    return false
                }
            }
            let interactiveSucceeded = run("--grok-bot-authorize")
            let persistentSucceeded = interactiveSucceeded && run("--grok-bot-verify")
            DispatchQueue.main.async {
                grokBotAuthorizing = false
                if persistentSucceeded {
                    grokBotAuthorizationResult = L("授权成功，可在 Grok Bot 卡片查看")
                    store.refresh()
                } else if interactiveSucceeded {
                    grokBotAuthorizationResult = L("仅允许了本次读取，请重新授权并选择“始终允许”")
                } else {
                    grokBotAuthorizationResult = L("未授权，或 Grok Bot 尚未登录")
                }
            }
        }
    }

    /// 启动时把 UI 开关(showQoderIde)的当前值落盘到 config.json。
    /// 修复:showQoder 默认开启,但 .onChange 不会在启动时触发,
    /// 导致 qoder_ide_enabled 从未写入、Python 端一直不采集 Qoder IDE 数据。
    static func syncQoderIdeConfigOnLaunch() {
        let enabled = UserDefaults.standard.object(forKey: "showQoderIde") as? Bool ?? true
        setQoderIdeEnabled(enabled)
    }

    /// 启动时同步 Grok 实时额度开关（默认关）。
    static func syncGrokLiveQuotaConfigOnLaunch() {
        let enabled = UserDefaults.standard.object(forKey: "grokLiveQuotaEnabled") as? Bool ?? false
        setGrokLiveQuotaEnabled(enabled)
    }

    /// 启动时同步千问办公额度开关（默认关）。
    static func syncQwenWorkQuotaConfigOnLaunch() {
        let enabled = UserDefaults.standard.object(forKey: "qwenWorkQuotaEnabled") as? Bool ?? false
        setQwenWorkQuotaEnabled(enabled)
    }

    /// 新 Provider 默认关闭；Antigravity 跟随现有 Gemini / Antigravity 卡片开关。
    static func syncProviderQuotaConfigOnLaunch() {
        let defaults = UserDefaults.standard
        defaults.set(ProviderCredentialStore.openCodeGoQuotaEnabled,
                     forKey: "openCodeGoQuotaEnabled")
        let settings: [(String, String, Bool)] = [
            ("antigravity", "showGemini", true),
            ("devin", "showDevin", true),
            ("cursor", "showCursor", false),
            ("grok_bot", "grokBotQuotaEnabled", false),
            ("zed", "showZed", false),
            ("kiro", "showKiro", false),
            ("sub2api", "showSub2API", false),
            ("zai", "showZai", false),
        ]
        for (provider, key, fallback) in settings {
            let enabled = defaults.object(forKey: key) as? Bool ?? fallback
            setProviderQuotaEnabled(provider, enabled)
        }
        // MiniMax 额度要联网：卡片开着且用户填过 Key 才查。
        let miniMaxShown = defaults.object(forKey: "showMiniMax") as? Bool ?? true
        setProviderQuotaEnabled(
            "minimax", miniMaxShown && ProviderCredentialStore.token(for: .minimax) != nil)
    }

    var settingsPricingSection: some View {
        settingsSection("dollarsign.circle", L("价格表")) {
            HStack(spacing: 8) {
                settingsActionButton(icon: "arrow.down.circle", title: L("全量更新")) {
                    runPriceUpdate("--update-prices", L("全量更新中…"))
                }
                .disabled(priceUpdating)

                settingsActionButton(icon: "magnifyingglass.circle", title: L("查漏补缺")) {
                    runPriceUpdate("--update-unknown", L("查漏补缺中…"))
                }
                .disabled(priceUpdating)

                if priceUpdating { ProgressView().controlSize(.mini) }
            }

            if !priceResult.isEmpty && !priceUpdating {
                Text(priceResult)
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .lineLimit(2)
                    .onTapGesture { priceResult = "" }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                            priceResult = ""
                        }
                    }
            }
        }
    }

    var settingsDiagnosticsSection: some View {
        settingsSection("stethoscope", L("诊断")) {
            HStack(spacing: 8) {
                settingsActionButton(
                    icon: debugOutput.isEmpty || debugRunning ? "ladybug" : "chevron.up.circle",
                    title: debugButtonTitle
                ) {
                    toggleDiagnostics()
                }
                .disabled(debugRunning)

                if debugRunning { ProgressView().controlSize(.mini) }

                Spacer()

                if !debugOutput.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(debugOutput, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: Theme.fontSize(10)))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .tip(L("复制诊断"))
                }
            }

            if !debugOutput.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { debugExpanded.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: debugExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: Theme.fontSize(8), weight: .semibold))
                            Text(debugSummary)
                                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                        }
                        .foregroundStyle(Theme.tSecondary)
                    }
                    .buttonStyle(.plain)

                    if debugExpanded {
                        Text(debugOutput)
                            .font(.system(size: Theme.fontSize(8.5), design: .monospaced))
                            .foregroundStyle(Theme.tSecondary)
                            .lineLimit(16)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.05)))
            }
        }
    }

    var settingsAntigravityNotificationSection: some View {
        settingsSection("bell.badge", L("额度恢复通知")) {
            settingsToggleRow(L("保存 Antigravity 离线账号额度"), isOn: $antigravityHistoryOn)
                .onChange(of: antigravityHistoryOn) { enabled in
                    if enabled {
                        store.refresh()
                    } else {
                        antigravityRecoveryNotifOn = false
                        store.clearAntigravityHistory()
                    }
                }
            if antigravityHistoryOn {
                settingsToggleRow(L("Antigravity 额度恢复通知"), isOn: $antigravityRecoveryNotifOn)
            }

            if antigravityHistoryOn && antigravityRecoveryNotifOn {
                settingsActionButton(icon: "bell.badge", title: L("测试提醒")) {
                    store.antigravityNotifier.testNotification()
                }
            }

            Text(L("默认关闭。开启后仅在本机保留账号邮箱、套餐和额度快照，最多 30 天。关闭后清除离线记录。重置时间为估计值。"))
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var settingsReminderSection: some View {
        settingsSection("figure.walk.circle", L("久坐提醒")) {
            settingsToggleRow(L("启用"), isOn: $sitReminderOn)
                .onChange(of: sitReminderOn) { _ in store.sitReminder.updateRunning() }

            if sitReminderOn {
                HStack {
                    Text(L("间隔")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Picker("", selection: $sitReminderInterval) {
                        Text("45m").tag(45); Text("60m").tag(60); Text("90m").tag(90)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                    .controlSize(.mini)
                    .onChange(of: sitReminderInterval) { _ in store.sitReminder.updateRunning() }
                }

                settingsActionButton(icon: "bell.badge", title: L("测试提醒")) {
                    store.sitReminder.testPing()
                }

                Text(L("基于系统空闲判断连续用机时长,看视频或开会不操作会被当作离开。"))
                    .font(.system(size: Theme.fontSize(8.5)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var settingsSyncSection: some View {
        settingsSection("arrow.triangle.2.circlepath", L("多设备同步")) {
            settingsToggleRow(L("启用"), isOn: $store.syncEnabled)
                .onChange(of: store.syncEnabled) { on in
                    if on {
                        if setupSync() {
                            store.refresh()
                            if autoSync {
                                store.startAutoSync(minutes: syncInterval)
                            }
                        }
                    } else {
                        autoSync = false
                        if configuredDeviceID != nil, saveSync(shareWeeks: false) { syncAntigravityWeeks = false }
                        store.stopAutoSync()
                        store.applyDisplayMode()
                    }
                }

            if store.syncEnabled {
                settingsValueRow(L("设备名")) {
                    TextField("hostname", text: $deviceName)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .textFieldStyle(.plain)
                        .frame(width: 110)
                        .multilineTextAlignment(.trailing)
                        .disabled(store.syncing || configuredDeviceID != nil)
                        .onChange(of: deviceName) { value in
                            if let configuredDeviceID, value != configuredDeviceID {
                                deviceName = configuredDeviceID
                            }
                        }
                        .onSubmit {
                            if saveSync() {
                                store.refresh()
                                if autoSync {
                                    store.startAutoSync(minutes: syncInterval)
                                }
                            }
                        }
                }

                settingsValueRow(L("目录")) {
                    Text(syncDir.isEmpty ? L("未设置") : (syncDir as NSString).lastPathComponent)
                        .font(.system(size: Theme.fontSize(10), design: .monospaced))
                        .foregroundStyle(syncDir.isEmpty ? Theme.tTertiary : Theme.tSecondary)
                        .lineLimit(1)
                    Button(L("选择")) { pickSyncDir() }
                        .font(.system(size: Theme.fontSize(10)))
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.claude)
                        .disabled(store.syncing)
                }

                HStack(spacing: 6) {
                    settingsActionButton(
                        icon: "arrow.triangle.2.circlepath",
                        title: store.syncing ? L("同步中") : L("同步"),
                        width: 86
                    ) {
                        if saveSync() { store.doSync() }
                    }
                    .disabled(store.syncing || syncDir.isEmpty)

                    Spacer(minLength: 6)
                    Text(L("自动"))
                        .font(.system(size: Theme.fontSize(10)))
                        .foregroundStyle(Theme.tTertiary)
                        .fixedSize(horizontal: true, vertical: false)
                    Toggle("", isOn: $autoSync)
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                        .disabled(store.syncing)
                        .onChange(of: autoSync) { on in
                            saveSync()
                            if on { store.startAutoSync(minutes: syncInterval) }
                            else { store.stopAutoSync() }
                        }
                    if autoSync {
                        Picker("", selection: $syncInterval) {
                            ForEach(SyncManager.supportedSyncIntervals, id: \.self) { minutes in
                                Text("\(minutes)m").tag(minutes)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 104)
                        .controlSize(.mini)
                        .disabled(store.syncing)
                        .onChange(of: syncInterval) { v in
                            saveSync()
                            if autoSync { store.startAutoSync(minutes: v) }
                        }
                    }
                }

                settingsToggleRow(L("合并 Antigravity 周用量"), isOn: Binding(
                    get: { syncAntigravityWeeks },
                    set: { enabled in
                        if saveSync(shareWeeks: enabled) {
                            syncAntigravityWeeks = enabled
                            store.loadQuotaDetail()
                        }
                    }))
                    .disabled(store.syncing || syncDir.isEmpty)
                Text(L("请在同一账号的设备上分别开启。同步时将按周生成的去重标识、每笔 Token、估算费用和额度读数写入私有仓库。仅在「全部」合并。"))
                    .font(.system(size: Theme.fontSize(9)))
                    .foregroundStyle(Theme.tTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                if !store.syncStatus.isEmpty {
                    HStack(spacing: 4) {
                        Spacer()
                        Image(systemName: store.syncSucceeded == false
                              ? "exclamationmark.circle.fill"
                              : (store.syncSucceeded == true ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"))
                        Text(store.syncStatus)
                    }
                    .font(.system(size: Theme.fontSize(8.5), weight: .medium))
                    .foregroundStyle(store.syncSucceeded == false ? Theme.claude : Theme.hermes)
                    .help(store.syncDetail)
                }

                if !store.peerLoadIssues.isEmpty {
                    HStack(spacing: 4) {
                        Spacer()
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(L("有 %@ 个设备快照读取异常", store.peerLoadIssues.count))
                    }
                    .font(.system(size: Theme.fontSize(8.5), weight: .medium))
                    .foregroundStyle(Theme.claude)
                    .help(store.peerLoadIssues.map(\.summary).joined(separator: "\n"))
                }

                deviceStatusBlock

                if store.syncEnabled {
                    let dataRepo = cachedRemoteUrl
                    let hasRemote = !dataRepo.isEmpty && dataRepo != L("<未配置 git remote>")
                        && (dataRepo.hasPrefix("http") || dataRepo.hasPrefix("git@") || dataRepo.hasPrefix("ssh://"))
                    Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                                .foregroundStyle(Theme.hermes)
                            Text(L("添加设备"))
                                .font(.system(size: Theme.fontSize(10), weight: .semibold))
                                .foregroundStyle(Theme.tSecondary)
                        }

                        if syncDir.isEmpty {
                            Text(L("请先点击「选择」设置同步目录(需为 Git 仓库)"))
                                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            copyBlock(L("读取 %@ 并帮我创建 Tokei 私有数据仓库,配置多设备同步", Self.skillPath))
                        } else if hasRemote {
                            Text(L("另一台 Mac")).font(.system(size: Theme.fontSize(9), weight: .medium)).foregroundStyle(Theme.tSecondary)
                            Text(L("安装 Tokei.app 后选择同一个数据仓库"))
                                .font(.system(size: Theme.fontSize(8.5))).foregroundStyle(Theme.tTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                            Rectangle().fill(Color.primary.opacity(0.04)).frame(height: 1)
                            Text(L("远程 Linux")).font(.system(size: Theme.fontSize(9), weight: .medium)).foregroundStyle(Theme.tSecondary)
                            copyBlock(linuxSetupCommand(remote: dataRepo))
                        } else {
                            Text(L("数据目录未关联 Git 仓库"))
                                .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
                            copyBlock(L("读取 %@ 并帮我创建 Tokei 私有数据仓库,配置多设备同步", Self.skillPath))
                        }
                    }
                }
            }
        }
    }

    var settingsRemoteHintSection: some View {
        settingsSection("antenna.radiowaves.left.and.right", L("远程采集")) {
            Text(L("多台 Mac 或远程服务器的数据可通过私有 Git 仓库同步,每台设备独立采集、自动加和。"))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
            copyBlock(L("读取 %@ 帮我配置 Tokei 多设备同步", Self.skillPath))
        }
    }

    var deviceStatusBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: Theme.fontSize(8))).foregroundStyle(.green)
                Text(deviceName.isEmpty ? L("本机") : deviceName)
                    .font(.system(size: Theme.fontSize(10), weight: .medium)).foregroundStyle(Theme.tPrimary)
                Text(L("(本机)")).font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            }
            if store.peers.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "clock")
                        .font(.system(size: Theme.fontSize(8))).foregroundStyle(Theme.tTertiary)
                    Text(L("等待其他设备…"))
                        .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                }
            } else {
                ForEach(store.peers) { p in
                    HStack(spacing: 5) {
                        Image(systemName: "laptopcomputer")
                            .font(.system(size: Theme.fontSize(8))).foregroundStyle(Theme.codex)
                        Text(p.deviceId)
                            .font(.system(size: Theme.fontSize(10), weight: .medium)).foregroundStyle(Theme.tPrimary)
                        Spacer()
                        Text(Fmt.reset(Int(p.lastSync.timeIntervalSince1970)))
                            .font(.system(size: Theme.fontSize(9), design: .monospaced)).foregroundStyle(Theme.tTertiary)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
    }

    var settingsHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Theme.claude.opacity(0.16))
                Image(systemName: "gearshape.fill")
                    .font(.system(size: Theme.fontSize(13), weight: .semibold))
                    .foregroundStyle(Theme.claude)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L("设置"))
                        .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.tPrimary)
                    Text("\(Updater.releaseTag) · \(Self.buildVersion)")
                        .font(.system(size: Theme.fontSize(9), design: .monospaced))
                        .foregroundStyle(Theme.tTertiary)
                    headerUpdateControl
                }
                Text(L("显示、同步和诊断"))
                    .font(.system(size: Theme.fontSize(9.5)))
                    .foregroundStyle(Theme.tTertiary)
            }
            Spacer()
            Button {
                NSWorkspace.shared.open(URL(string: "https://github.com/cclank/tokei")!)
            } label: {
                GitHubIcon(size: 13)
                    .foregroundStyle(Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .tip("GitHub")
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { mode = .cards }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: Theme.fontSize(10), weight: .bold))
                    .foregroundStyle(Theme.tTertiary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .tip(L("关闭设置"))
        }
        .padding(.bottom, 2)
    }

    /// 版本号旁边的「检查更新」：检查、升级、下载进度都在这一个按钮上，不用翻到页面底部。
    /// 本地验证版不会自动检查，但用户手动点了照样查、照样能升级。
    @ViewBuilder
    private var headerUpdateControl: some View {
        ObservedControls(model: Updater.shared) { updater in
            let font = Font.system(size: Theme.fontSize(9), weight: .semibold)
            switch updater.state {
            case .idle:
                headerUpdateButton(L("检查更新"), icon: "arrow.triangle.2.circlepath", tint: Theme.tSecondary) {
                    updater.checkForUpdate(userInitiated: true)
                }
                .tip(Updater.isLocalBuild ? L("本地验证版不自动检查，可手动检查") : L("启动时自动检查，也可在这里手动检查"))
            case .checking:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(L("正在检查"))
                }
                .font(font)
                .foregroundStyle(Theme.tTertiary)
            case .upToDate:
                Label(L("已是最新版本"), systemImage: "checkmark.circle.fill")
                    .font(font)
                    .foregroundStyle(.green)
            case .available(let tag, _, _):
                headerUpdateButton(L("升级到 %@", tag), icon: "arrow.down.circle.fill", tint: .cyan) {
                    updater.performUpdate()
                }
            case .downloading(let progress):
                Text(L("下载中 %@%%", Int(progress * 100)))
                    .font(.system(size: Theme.fontSize(9), weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.tSecondary)
            case .installing:
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(L("正在安装"))
                }
                .font(font)
                .foregroundStyle(Theme.tSecondary)
            case .failed(let message):
                headerUpdateButton(L("重试"), icon: "exclamationmark.triangle.fill", tint: .orange) {
                    updater.checkForUpdate(userInitiated: true)
                }
                .tip(message)
            }
        }
    }

    private func headerUpdateButton(_ title: String, icon: String, tint: Color,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: Theme.fontSize(8), weight: .bold))
                Text(title)
                    .font(.system(size: Theme.fontSize(9), weight: .semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func settingsSection<C: View>(_ icon: String, _ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: Theme.fontSize(10), weight: .bold))
                    .foregroundStyle(Theme.claude.opacity(0.95))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Theme.claude.opacity(0.10)))
                Text(title)
                    .font(.system(size: Theme.fontSize(12), weight: .semibold))
                    .foregroundStyle(Theme.tSecondary)
            }
            VStack(spacing: 6) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.black.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.7)
                )
        )
    }

    func settingsActionButton(
        icon: String,
        title: String,
        width: CGFloat? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: Theme.fontSize(9)))
                Text(title).font(.system(size: Theme.fontSize(10), weight: .medium))
            }
            .foregroundStyle(Theme.tPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    func settingsToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: Theme.fontSize(11))).foregroundStyle(Theme.tPrimary)
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
    }

    func settingsValueRow<C: View>(_ title: String, @ViewBuilder value: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            Spacer()
            value()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    func menuBarStyleTile(_ style: MenuBarStyle) -> some View {
        let selected = style.rawValue == menuBarStyle
        return Button {
            menuBarStyle = style.rawValue
        } label: {
            VStack(spacing: 4) {
                MenuBarStylePreview(
                    style: style,
                    density: MenuBarDensity(rawValue: menuBarDensity) ?? .full,
                    sources: Array(menuBarQuotaSelectedSources.prefix(2)),
                    content: MenuBarContent(rawValue: menuBarContent) ?? .quota,
                    tokenPeriod: MenuBarTokenPeriod(rawValue: menuBarTokenPeriod) ?? .today,
                    tokenSources: Array(menuBarTokenSelectedSources.prefix(2))
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.black.opacity(0.28))
                )
                Text(style.label)
                    .font(.system(size: Theme.fontSize(9), weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.tPrimary : Theme.tSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func settingsFittingPicker<C: View>(_ title: String, selection: Binding<String>,
                                        @ViewBuilder options: () -> C) -> some View {
        let options = options()
        return ViewThatFits(in: .horizontal) {
            MeasuredAtWidth(width: settingsMenuPickerWidth) {
                Picker(title, selection: selection) { options }
                    .pickerStyle(.segmented)
            }
            Picker(title, selection: selection) { options }
                .pickerStyle(.menu)
                .fixedSize()
        }
        .labelsHidden()
        .controlSize(.mini)
        .frame(width: settingsMenuPickerWidth)
    }

    func settingsStackedValue<C: View>(_ title: String, @ViewBuilder value: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: Theme.fontSize(10)))
                .foregroundStyle(Theme.tTertiary)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    static func validSyncDeviceID(_ value: String) -> String? {
        let normalized = SyncManager.normalizedDeviceID(value)
        guard !normalized.isEmpty,
              normalized != ".",
              normalized != "..",
              normalized.count <= 128,
              !normalized.unicodeScalars.contains(where: {
                  $0.value < 32 || $0.value == 47 || $0.value == 92 || $0.value == 0
              }) else {
            return nil
        }
        return normalized
    }

    @discardableResult
    func setupSync() -> Bool {
        if let cfg = SyncManager.loadConfig(),
           let persistedID = Self.validSyncDeviceID(cfg.device_id) {
            configuredDeviceID = persistedID
            deviceName = persistedID
            store.syncManager.config = cfg
            return saveSync()
        }
        if deviceName.isEmpty {
            var buf = [CChar](repeating: 0, count: 256)
            gethostname(&buf, buf.count)
            let raw = String(cString: buf)
            deviceName = raw.components(separatedBy: ".").first ?? "mac"
        }
        return false
    }

    @discardableResult
    func saveSync(shareWeeks: Bool? = nil) -> Bool {
        let priorLockedID = configuredDeviceID
        let persistedID = SyncManager.loadConfig().flatMap {
            Self.validSyncDeviceID($0.device_id)
        }
        if let persistedID {
            configuredDeviceID = persistedID
            deviceName = persistedID
        }
        guard let effectiveDeviceID = persistedID
                ?? priorLockedID
                ?? Self.validSyncDeviceID(deviceName) else {
            if let priorLockedID { deviceName = priorLockedID }
            store.syncSucceeded = false
            store.syncStatus = L("设备名不合法")
            store.syncDetail = L("设备名不能为空，且不能包含斜杠或控制字符")
            return false
        }
        let interval = SyncManager.normalizedSyncInterval(syncInterval)
        syncInterval = interval
        let cfg = SyncConfig(device_id: effectiveDeviceID, sync_dir: syncDir,
                             auto_sync: autoSync, sync_interval: interval,
                             sync_antigravity_weekly: shareWeeks)
        if store.syncManager.saveConfig(cfg) {
            configuredDeviceID = effectiveDeviceID
            deviceName = effectiveDeviceID
            return true
        } else {
            let fallbackID = SyncManager.loadConfig().flatMap {
                Self.validSyncDeviceID($0.device_id)
            } ?? persistedID ?? priorLockedID
            if let fallbackID {
                configuredDeviceID = fallbackID
                deviceName = fallbackID
            }
            store.syncSucceeded = false
            store.syncStatus = L("同步配置保存失败")
            store.syncDetail = SyncManager.configPath.path
            return false
        }
    }

    func runPriceUpdate(_ flag: String, _ msg: String) {
        priceUpdating = true
        priceResult = msg
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", DataLoader.scriptPath, flag]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            try? proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let output = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                priceUpdating = false
                if flag == "--update-unknown",
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let count = json["count"] as? Int {
                    priceResult = count > 0 ? L("补全 %@ 个模型", count) : L("所有模型已匹配 ✓")
                } else {
                    // The collector reports in Chinese, one sentence per line.
                    priceResult = L10n.dataLines(output)
                }
                store.refresh()
            }
        }
    }

    private var debugButtonTitle: String {
        if debugRunning { return L("检查中…") }
        return debugOutput.isEmpty ? L("运行诊断") : L("收起诊断")
    }

    func toggleDiagnostics() {
        if !debugRunning && !debugOutput.isEmpty {
            withAnimation(.easeInOut(duration: 0.18)) {
                debugOutput = ""
                debugExpanded = false
            }
            return
        }
        runDiagnostics()
    }

    func runDiagnostics() {
        debugRunning = true
        debugOutput = "running..."
        debugExpanded = false
        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(args: ["--json"], timeout: 8)
            let report = Self.formatDiagnostics(result)
            DispatchQueue.main.async {
                debugRunning = false
                debugOutput = report
            }
        }
    }

    static func formatDiagnostics(_ result: DataLoader.ScriptResult) -> String {
        let fm = FileManager.default
        let script = DataLoader.scriptPath
        let exists = fm.fileExists(atPath: script)
        let size = ((try? fm.attributesOfItem(atPath: script)[.size] as? NSNumber)?.intValue) ?? 0
        var lines = [
            "script: \(script)",
            "exists: \(exists) size: \(size)B",
            String(format: "exit: %d timeout: %@ elapsed: %.2fs",
                   result.exitCode, result.timedOut ? "yes" : "no", result.elapsed),
            "stdout: \(result.stdoutData.count)B stderr: \(result.stderr.utf8.count)B",
        ]

        if let json = try? JSONSerialization.jsonObject(with: result.stdoutData) as? [String: Any] {
            let tools = ["claude", "codex", "gemini", "antigravity", "cursor", "zed", "kiro",
                         "sub2api", "zai", "grok", "grok_bot", "doubaowork", "qoder", "qoderwork", "qodercli",
                         "qodercli_cn", "hermes",
                         "zcode", "mimocode", "deveco", "openclaw", "pi", "workbuddy", "workbuddy_ai",
                         "codebuddy",
                         "deepseek_harness",
                         "opencode", "qwencode", "qwenwork", "kimicode", "muse", "musecode", "cmdcode", "reasonix", "trae_cli", "copilot", "prime_agent",
                         "devin", "minimax"]
                .filter { json[$0] != nil }
                .joined(separator: ",")
            lines.append("json: ok tools: \(tools)")
            if let pricing = json["_pricing"] as? [String: Any] {
                lines.append("pricing: \(pricing["count"] ?? "?") \(pricing["updated_at"] ?? "")")
            }
            if let errors = json["_errors"] as? [String: Any], !errors.isEmpty {
                lines.append("errors:")
                for key in errors.keys.sorted() {
                    lines.append("- \(key): \(errors[key] ?? "")")
                }
            } else {
                lines.append("errors: none")
            }
        } else if let output = String(data: result.stdoutData, encoding: .utf8),
                  !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("json: invalid")
            lines.append(String(output.prefix(600)))
        }

        if !result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("stderr:")
            lines.append(result.stderr.prefix(600).description)
        }
        return lines.joined(separator: "\n")
    }

    static var buildVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "TokeiBuildDate") as? String ?? L("未打包")
    }

    static var skillPath: String {
        return "https://raw.githubusercontent.com/cclank/tokei/main/skills/tokei-setup.md"
    }

    nonisolated static func gitRemoteUrl(_ dir: String) -> String {
        let expanded = (dir as NSString).expandingTildeInPath
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", expanded, "remote", "get-url", "origin"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return L("<未配置 git remote>") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let url = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return url.isEmpty ? L("<未配置 git remote>") : url
    }

    func linuxSetupCommand(remote: String) -> String {
        let quotedRemote = ShellEscaping.singleQuoted(remote)
        return """
        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
          GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE \
          GIT_PREFIX GIT_EXEC_PATH GIT_SHALLOW_FILE GIT_GRAFT_FILE \
          GIT_QUARANTINE_PATH GIT_CEILING_DIRECTORIES \
          GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_CONFIG GIT_CONFIG_COUNT \
          GIT_CONFIG_PARAMETERS GIT_CONFIG_SYSTEM GIT_CONFIG_GLOBAL \
          GIT_CONFIG_NOSYSTEM GIT_ASKPASS SSH_ASKPASS
        export GIT_NO_REPLACE_OBJECTS=1
        mkdir -p ~/.tokei
        if [ ! -d ~/.tokei/sync/.git ]; then
          /usr/bin/git -c core.hooksPath=/dev/null -c commit.gpgSign=false \
            -c core.fsmonitor=false \
            clone \(quotedRemote) ~/.tokei/sync
        fi
        curl -fsSL https://dl.lanshuagent.com/tokei/usage.30s.py -o ~/.tokei/usage.30s.py
        cat > ~/.tokei/config.json <<JSON
        {"sync_dir":"~/.tokei/sync","device_id":"$(hostname -s)","auto_sync":true,"sync_interval":30}
        JSON
        cat > ~/.tokei/tokei-sync.sh <<'SH'
        #!/bin/sh
        set -u

        unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
          GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE \
          GIT_PREFIX GIT_EXEC_PATH GIT_SHALLOW_FILE GIT_GRAFT_FILE \
          GIT_QUARANTINE_PATH GIT_CEILING_DIRECTORIES \
          GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_CONFIG GIT_CONFIG_COUNT \
          GIT_CONFIG_PARAMETERS GIT_CONFIG_SYSTEM GIT_CONFIG_GLOBAL \
          GIT_CONFIG_NOSYSTEM GIT_ASKPASS SSH_ASKPASS
        export GIT_NO_REPLACE_OBJECTS=1

        fail() {
          code="$1"
          shift
          printf 'Tokei sync error: %s\n' "$*" >&2
          exit "$code"
        }

        sync_git() {
          /usr/bin/git -c core.hooksPath=/dev/null -c commit.gpgSign=false \
            -c core.fsmonitor=false -c rebase.updateRefs=false \
            -c rebase.autoStash=false -c push.gpgSign=false \
            -c push.followTags=false -c remote.origin.mirror=false "$@"
        }

        # fcntl 锁由父 Python 进程持有，覆盖预检、快照、提交、rebase 和 push。
        if [ "${1:-}" != "__tokei_locked__" ]; then
          exec python3 - "$0" <<'PY'
        import errno
        import fcntl
        import json
        import os
        import signal
        import subprocess
        import sys
        import time

        script = os.path.realpath(sys.argv[1])
        config_path = os.path.expanduser("~/.tokei/config.json")
        try:
            blocked_environment = {
                "GIT_DIR",
                "GIT_WORK_TREE",
                "GIT_COMMON_DIR",
                "GIT_INDEX_FILE",
                "GIT_OBJECT_DIRECTORY",
                "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                "GIT_NAMESPACE",
                "GIT_PREFIX",
                "GIT_EXEC_PATH",
                "GIT_SHALLOW_FILE",
                "GIT_GRAFT_FILE",
                "GIT_QUARANTINE_PATH",
                "GIT_CEILING_DIRECTORIES",
                "GIT_DISCOVERY_ACROSS_FILESYSTEM",
                "GIT_ASKPASS",
                "SSH_ASKPASS",
                "ENV",
                "BASH_ENV",
            }
            child_env = {
                key: value
                for key, value in os.environ.items()
                if key not in blocked_environment and not key.startswith("GIT_CONFIG")
            }
            child_env["GIT_NO_REPLACE_OBJECTS"] = "1"
            child_env["GIT_SSH_VARIANT"] = "ssh"
            child_env["GIT_ASKPASS"] = "/usr/bin/false"
            child_env["SSH_ASKPASS"] = "/usr/bin/false"
            child_env["GCM_INTERACTIVE"] = "Never"
            child_env["GIT_TERMINAL_PROMPT"] = "0"
            child_env["SSH_ASKPASS_REQUIRE"] = "never"
            with open(config_path, encoding="utf-8") as handle:
                config = json.load(handle)
            device_id = config.get("device_id", "")
            if not isinstance(device_id, str):
                raise ValueError("device_id must be a string")
            device_id = device_id.strip()
            if (not device_id or device_id in (".", "..") or len(device_id) > 128
                    or any(ord(ch) < 32 or ord(ch) in (47, 92) for ch in device_id)):
                raise ValueError("invalid device_id")
            sync_dir = config.get("sync_dir", "") or "~/.tokei/sync"
            if not isinstance(sync_dir, str):
                raise ValueError("sync_dir must be a string")
            repo = os.path.realpath(os.path.expanduser(sync_dir))
            git_dir = subprocess.check_output(
                ["/usr/bin/git", "-c", "core.hooksPath=/dev/null",
                 "-c", "commit.gpgSign=false", "-c", "core.fsmonitor=false",
                 "-C", repo, "rev-parse", "--absolute-git-dir"],
                universal_newlines=True,
                stderr=subprocess.DEVNULL,
                env=child_env,
            ).strip()
            lock_path = os.path.join(git_dir, "tokei-sync.lock")
            lock_flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
            lock_fd = os.open(lock_path, lock_flags, 0o600)
            try:
                fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                if error.errno in (errno.EACCES, errno.EAGAIN):
                    print("Tokei sync error: 另一同步任务正在运行", file=sys.stderr)
                    sys.exit(75)
                raise
            os.set_inheritable(lock_fd, True)
            process = None

            def process_group_exists():
                if process is None:
                    return False
                try:
                    os.killpg(process.pid, 0)
                except ProcessLookupError:
                    return False
                except PermissionError:
                    return True
                return True

            def stop_process_group():
                if process is None:
                    return
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    process.poll()
                    if not process_group_exists():
                        break
                    time.sleep(0.05)
                if process_group_exists():
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    process.poll()
                    if not process_group_exists():
                        break
                    time.sleep(0.05)
                if process.poll() is None:
                    try:
                        process.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        pass

            def handle_signal(signum, _frame):
                print("Tokei sync error: supervisor received signal {}".format(signum),
                      file=sys.stderr)
                stop_process_group()
                sys.exit(124)

            signal.signal(signal.SIGTERM, handle_signal)
            signal.signal(signal.SIGINT, handle_signal)
            process = subprocess.Popen(
                ["/bin/sh", script, "__tokei_locked__", str(lock_fd),
                 repo, lock_path, device_id],
                pass_fds=(lock_fd,),
                start_new_session=True,
                env=child_env,
            )
            try:
                return_code = process.wait(timeout=240)
            except subprocess.TimeoutExpired:
                print("Tokei sync error: 同步事务超过 240 秒，已终止进程组",
                      file=sys.stderr)
                stop_process_group()
                sys.exit(124)
            sys.exit(return_code)
        except (OSError, ValueError, json.JSONDecodeError,
                subprocess.CalledProcessError) as error:
            print("Tokei sync error: 同步配置或仓库不可用: {}".format(error),
                  file=sys.stderr)
            sys.exit(20)
        PY
        fi

        [ "$#" -eq 5 ] || fail 75 "同步锁参数不完整"
        lock_fd="$2"
        repo="$3"
        lock_path="$4"
        device_id="$5"

        # 拒绝绕过锁直接进入事务，并确认继承的描述符指向当前仓库锁文件。
        python3 - "$lock_fd" "$lock_path" <<'PY' \
          || fail 75 "无法确认同步锁"
        import fcntl
        import os
        import sys

        try:
            descriptor = int(sys.argv[1])
            expected = os.stat(sys.argv[2])
            actual = os.fstat(descriptor)
            if (expected.st_dev, expected.st_ino) != (actual.st_dev, actual.st_ino):
                raise OSError("lock descriptor mismatch")
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except (OSError, ValueError):
            sys.exit(1)
        PY

        export GIT_TERMINAL_PROMPT=0
        export GIT_EDITOR=true
        export GIT_SEQUENCE_EDITOR=true
        export GIT_SSH_COMMAND='/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=15 -o ConnectionAttempts=2 -o ServerAliveInterval=15 -o ServerAliveCountMax=2'
        export GIT_SSH_VARIANT=ssh
        export GIT_ASKPASS=/usr/bin/false
        export SSH_ASKPASS=/usr/bin/false
        export GCM_INTERACTIVE=Never
        export SSH_ASKPASS_REQUIRE=never
        cd "$repo" || fail 20 "无法进入同步目录"

        git_dir=$(sync_git rev-parse --absolute-git-dir 2>/dev/null) \
          || fail 20 "同步目录不是有效的 Git 仓库"
        declared_root=$(sync_git rev-parse --show-toplevel 2>/dev/null) \
          || fail 20 "无法读取同步仓库工作树"
        declared_root=$(cd -- "$declared_root" 2>/dev/null && /bin/pwd -P) \
          || fail 20 "无法解析同步仓库工作树"
        current_root=$(/bin/pwd -P)
        [ "$declared_root" = "$current_root" ] \
          || fail 20 "同步仓库 core.worktree 指向其他目录，已停止"
        [ "$git_dir/tokei-sync.lock" = "$lock_path" ] \
          || fail 75 "同步仓库与锁文件不匹配"
        marker="$git_dir/tokei-sync-rebase"
        rebase_merge="$git_dir/rebase-merge"
        rebase_apply="$git_dir/rebase-apply"
        device_pathspec=":(icase,literal)$device_id.json"
        exclude_pathspec=":(exclude,icase,literal)$device_id.json"
        peer_json_pathspec=":(top,glob)*.json"

        validate_marker() {
          [ -f "$marker" ] || return 1
          [ "$(sed -n '1p' "$marker" 2>/dev/null)" = "tokei-sync-rebase-v2" ] \
            || return 1
          [ "$(sed -n '2p' "$marker" 2>/dev/null)" = "refs/heads/main" ] \
            || return 1
          [ "$(sed -n '4p' "$marker" 2>/dev/null)" = "origin/main" ] \
            || return 1
          marker_onto=$(sed -n '5p' "$marker" 2>/dev/null)
          [ -n "$marker_onto" ] || return 1
          resolved_onto=$(sync_git rev-parse --verify "$marker_onto^{commit}" 2>/dev/null) \
            || return 1
          [ "$resolved_onto" = "$marker_onto" ] || return 1
        }

        if [ -d "$rebase_merge" ] || [ -d "$rebase_apply" ]; then
          if [ -d "$rebase_merge" ] && [ ! -d "$rebase_apply" ] \
            && validate_marker; then
            expected_head=$(sed -n '3p' "$marker")
            expected_onto=$(sed -n '5p' "$marker")
            actual_head=$(cat "$rebase_merge/orig-head" 2>/dev/null || true)
            actual_branch=$(cat "$rebase_merge/head-name" 2>/dev/null || true)
            actual_onto=$(cat "$rebase_merge/onto" 2>/dev/null || true)
            if [ "$actual_head" = "$expected_head" ] \
              && [ "$actual_branch" = "refs/heads/main" ] \
              && [ "$actual_onto" = "$expected_onto" ]; then
              fail 21 "检测到 Tokei 上次遗留的 rebase，现场已保留，请人工确认"
            fi
          fi
          fail 21 "检测到未完成或无法确认归属的 rebase，现场已保留"
        elif [ -f "$marker" ]; then
          validate_marker || fail 21 "发现格式异常的 Tokei rebase 标记，现场已保留"
          fail 21 "发现 Tokei 遗留的 rebase 标记，现场已保留，请人工确认"
        fi

        for operation in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_START; do
          operation_path=$(sync_git rev-parse --git-path "$operation")
          [ ! -e "$operation_path" ] \
            || fail 21 "检测到未完成的 $operation，已停止且未改动仓库"
        done
        sequencer_path=$(sync_git rev-parse --git-path sequencer)
        [ ! -d "$sequencer_path" ] \
          || fail 21 "检测到未完成的 Git sequencer 操作，已停止且未改动仓库"
        unmerged_state=$(sync_git ls-files -u) || fail 21 "无法检查索引冲突状态"
        [ -z "$unmerged_state" ] \
          || fail 21 "索引包含未解决冲突，已停止且未改动仓库"

        branch=$(sync_git symbolic-ref --quiet --short HEAD 2>/dev/null) \
          || fail 22 "同步仓库处于 detached HEAD，已停止"
        [ "$branch" = "main" ] \
          || fail 22 "同步仓库必须位于 main 分支，当前为 $branch"

        sync_git remote get-url origin >/dev/null 2>&1 \
          || fail 20 "同步仓库缺少 origin 远端"
        sync_git fetch origin main || fail 25 "拉取 origin/main 失败"
        sync_git show-ref --verify --quiet refs/remotes/origin/main \
          || fail 25 "origin/main 不存在"
        tracked_peer_files=$(sync_git ls-files --cached -- \
          "$peer_json_pathspec" "$exclude_pathspec") \
          || fail 23 "无法枚举其他设备快照"
        if [ -n "$tracked_peer_files" ]; then
          sync_git restore --source=HEAD --staged --worktree -- \
            "$peer_json_pathspec" "$exclude_pathspec" \
            || fail 23 "无法恢复其他设备快照"
        fi
        other_changes=$(sync_git status --porcelain=v1 --untracked-files=all \
          -- . "$exclude_pathspec") \
          || fail 23 "无法检查同步仓库工作区状态"
        [ -z "$other_changes" ] \
          || fail 23 "同步仓库包含本机快照以外的未提交改动"

        ensure_local_commits_only_device() {
          audit_base=$(sync_git rev-parse --verify "$1^{commit}") \
            || fail 23 "无法固定待审计基线"
          audit_target=$(sync_git rev-parse --verify "$2^{commit}") \
            || fail 23 "无法固定待审计提交"
          audit_commits=$(sync_git rev-list --reverse "$audit_base..$audit_target") \
            || fail 23 "无法列出本地待推送提交"
          for audit_commit in $audit_commits; do
            audit_parent_line=$(sync_git rev-list --parents -n 1 "$audit_commit") \
              || fail 23 "无法读取待推送提交的父提交"
            set -- $audit_parent_line
            [ "$#" -eq 2 ] \
              || fail 23 "本地待推送历史包含 merge 或 root 提交"
            audit_parent="$2"

            if sync_git diff-tree --quiet --no-renames "$audit_parent" "$audit_commit" --; then
              fail 23 "本地待推送历史包含空提交"
            else
              audit_status="$?"
              [ "$audit_status" -eq 1 ] \
                || fail 23 "无法审计待推送提交内容"
            fi

            if sync_git diff-tree --quiet --no-renames "$audit_parent" "$audit_commit" \
              -- "$device_pathspec"; then
              fail 23 "待推送提交没有修改本机设备快照"
            else
              audit_status="$?"
              [ "$audit_status" -eq 1 ] \
                || fail 23 "无法审计本机设备快照提交"
            fi

            if sync_git diff-tree --quiet --no-renames "$audit_parent" "$audit_commit" \
              -- . "$exclude_pathspec"; then
              :
            else
              audit_status="$?"
              [ "$audit_status" -ne 1 ] \
                || fail 23 "待推送提交触碰了其他设备或非快照文件"
              fail 23 "无法审计待推送提交的其他路径"
            fi
          done
        }

        pre_snapshot_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法固定快照前本地提交"
        pre_snapshot_base=$(sync_git rev-parse --verify "origin/main^{commit}") \
          || fail 23 "无法固定快照前远端提交"
        ensure_local_commits_only_device "$pre_snapshot_base" "$pre_snapshot_head"
        verified_pre_snapshot_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法复核快照前本地提交"
        [ "$verified_pre_snapshot_head" = "$pre_snapshot_head" ] \
          || fail 23 "快照前历史审计期间 HEAD 已被其他进程修改"
        python3 - "$HOME/.tokei/usage.30s.py" "$repo" "$device_id" <<'PY' \
          || fail 24 "生成本机数据快照失败"
        import importlib.util
        import sys

        script_path, sync_dir, device_id = sys.argv[1:]
        spec = importlib.util.spec_from_file_location("tokei_usage_sync", script_path)
        if spec is None or spec.loader is None:
            raise RuntimeError("无法加载 usage 脚本")
        module = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = module
        spec.loader.exec_module(module)
        module._load_tokei_config = lambda: {
            "sync_dir": sync_dir,
            "device_id": device_id,
        }
        writer = getattr(module, "write_sync_snapshot", None)
        if not callable(writer):
            raise RuntimeError("usage 脚本缺少 write_sync_snapshot")
        raise SystemExit(writer())
        PY

        matches=$(sync_git ls-files --cached --others --exclude-standard \
          -- "$device_pathspec") \
          || fail 24 "无法检查本机设备快照"
        match_count=$(printf '%s\n' "$matches" \
          | awk 'NF { count++ } END { print count + 0 }')
        [ "$match_count" -eq 1 ] \
          || fail 24 "本机设备快照缺失或存在大小写重名文件"

        other_changes=$(sync_git status --porcelain=v1 --untracked-files=all \
          -- . "$exclude_pathspec") \
          || fail 23 "无法检查生成快照后的工作区状态"
        [ -z "$other_changes" ] \
          || fail 23 "生成快照时检测到其他文件被修改"

        sync_git add -- "$device_pathspec" || fail 26 "暂存本机快照失败"
        if ! sync_git diff --cached --quiet -- "$device_pathspec"; then
          sync_git commit --only -m "tokei sync $device_id" -- "$device_pathspec" \
            || fail 26 "提交本机快照失败"
        fi
        post_commit_changes=$(sync_git status --porcelain=v1 --untracked-files=all) \
          || fail 26 "无法检查提交后的工作区状态"
        [ -z "$post_commit_changes" ] \
          || fail 26 "提交后同步仓库仍有未提交改动"
        post_commit_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法固定提交后的本地提交"
        post_commit_base=$(sync_git rev-parse --verify "origin/main^{commit}") \
          || fail 23 "无法固定提交后的审计基线"
        ensure_local_commits_only_device "$post_commit_base" "$post_commit_head"
        verified_post_commit_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
          || fail 23 "无法复核提交后的本地提交"
        [ "$verified_post_commit_head" = "$post_commit_head" ] \
          || fail 23 "提交后历史审计期间 HEAD 已被其他进程修改"

        write_marker() {
          marker_head="$1"
          marker_onto="$2"
          marker_tmp="$marker.tmp.$$"
          umask 077
          {
            printf 'tokei-sync-rebase-v2\n'
            printf 'refs/heads/main\n'
            printf '%s\n' "$marker_head"
            printf 'origin/main\n'
            printf '%s\n' "$marker_onto"
            printf 'pid=%s\n' "$$"
            date -u '+started_at=%Y-%m-%dT%H:%M:%SZ'
          } > "$marker_tmp" || fail 28 "无法写入 rebase 恢复标记"
          mv -f "$marker_tmp" "$marker" || fail 28 "无法保存 rebase 恢复标记"
        }

        rebase_onto_origin() {
          pre_rebase_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 27 "无法读取 rebase 前提交"
          pre_rebase_onto=$(sync_git rev-parse --verify "origin/main^{commit}") \
            || fail 27 "无法读取 rebase 上游提交"
          ensure_local_commits_only_device "$pre_rebase_onto" "$pre_rebase_head"
          checked_rebase_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 27 "无法复核 rebase 前提交"
          [ "$checked_rebase_head" = "$pre_rebase_head" ] \
            || fail 23 "rebase 前 HEAD 已被其他进程修改"
          if sync_git merge-base --is-ancestor "$pre_rebase_onto" "$pre_rebase_head"; then
            return 0
          fi
          write_marker "$pre_rebase_head" "$pre_rebase_onto"
          if sync_git rebase --merge "$pre_rebase_onto"; then
            rm -f "$marker"
            return 0
          fi
          if [ -d "$rebase_merge" ] || [ -d "$rebase_apply" ]; then
            fail 27 "rebase 未完成，现场与恢复标记已保留，请人工检查同步仓库"
          fi
          rm -f "$marker"
          fail 27 "本机快照无法安全 rebase 到 origin/main"
        }

        attempt=1
        while [ "$attempt" -le 3 ]; do
          rebase_onto_origin
          candidate_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 23 "无法固定 push 候选提交"
          audit_base=$(sync_git rev-parse --verify "origin/main^{commit}") \
            || fail 23 "无法固定 push 审计基线"
          ensure_local_commits_only_device "$audit_base" "$candidate_head"
          push_changes=$(sync_git status --porcelain=v1 --untracked-files=all) \
            || fail 23 "无法检查 push 前的工作区状态"
          [ -z "$push_changes" ] \
            || fail 23 "push 前同步仓库出现未提交改动"
          push_head=$(sync_git rev-parse --verify "HEAD^{commit}") \
            || fail 23 "无法复核 push 前 HEAD"
          [ "$push_head" = "$candidate_head" ] \
            || fail 23 "审计后 HEAD 已被其他进程修改"
          if sync_git push origin "$candidate_head:refs/heads/main"; then
            pushed_head=$(sync_git rev-parse --verify "HEAD^{commit}" 2>/dev/null || true)
            [ "$pushed_head" = "$candidate_head" ] \
              || fail 23 "push 期间 HEAD 已被其他进程修改"
            printf '多设备同步完成\n'
            exit 0
          fi

          sync_git fetch origin main || fail 25 "push 失败后重新拉取 origin/main 失败"
          retry_head=$(sync_git rev-parse --verify "HEAD^{commit}" 2>/dev/null || true)
          [ "$retry_head" = "$candidate_head" ] \
            || fail 23 "push 重试前 HEAD 已被其他进程修改"
          if sync_git merge-base --is-ancestor "$candidate_head" origin/main; then
            printf '远端已包含本机同步提交\n'
            exit 0
          fi
          if sync_git merge-base --is-ancestor origin/main "$candidate_head"; then
            fail 29 "远端没有竞争更新，push 仍失败，请检查认证或分支权限"
          fi
          [ "$attempt" -lt 3 ] || fail 29 "远端持续更新，三次同步重试均失败"
          /bin/sleep "$attempt"
          attempt=$((attempt + 1))
          printf '检测到其他设备同时更新，正在重试 %s/3\n' "$attempt"
        done

        fail 29 "push 失败"
        SH
        chmod +x ~/.tokei/tokei-sync.sh
        (crontab -l 2>/dev/null | grep -v 'tokei-sync.sh'; echo '*/30 * * * * ~/.tokei/tokei-sync.sh') | crontab -
        """
    }

    func copyBlock(_ text: String) -> some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.system(size: Theme.fontSize(8), design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.primary.opacity(0.04)))
    }

    func pickSyncDir() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择同步目录")
        if panel.runModal() == .OK, let url = panel.url {
            syncDir = url.path
            saveSync()
        }
    }

    func settingsRow(_ name: String, tint: Color, isOn: Binding<Bool>,
                     accessibilityLabel: String? = nil, lines: Int = 1) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint.gradient).frame(width: 6, height: 6)
                .shadow(color: tint.opacity(0.4), radius: 2)
            Text(name)
                .font(.system(size: Theme.fontSize(11), weight: .medium))
                .foregroundStyle(Theme.tPrimary)
                .lineLimit(lines)
                .minimumScaleFactor(0.72)
                .allowsTightening(true)
                .layoutPriority(1)
                .accessibilityHidden(true)
            Spacer(minLength: 4)
            Toggle(accessibilityLabel ?? name, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }
}

struct GitHubIcon: View {
    var size: CGFloat = 16
    private static let icon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "github-mark", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        return img
    }()
    var body: some View {
        if let img = Self.icon {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "link")
                .font(.system(size: size * 0.7, weight: .bold))
        }
    }
}
