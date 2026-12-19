import SwiftUI

struct DailyCost: Codable, Identifiable {
    var date: String
    var claude: Double
    var codex: Double
    var codex_reserve: Double? = nil
    var grok: Double?
    var pi: Double = 0
    var prime_agent: Double?
    var workbuddy: Double?
    var workbuddy_ai: Double?
    var codebuddy: Double?
    var deepseek_harness: Double?
    var qwencode: Double?
    var cny_by_tool: [String: Double]? = nil
    var cost_cny: Double? = nil
    var total: Double
    var c_in: Int = 0
    var c_out: Int = 0
    var c_cr: Int = 0
    var c_cw: Int = 0
    var x_in: Int = 0
    var x_out: Int = 0
    var x_cached: Int = 0
    var x_reason: Int = 0
    var xr_in: Int? = nil
    var xr_out: Int? = nil
    var xr_cached: Int? = nil
    var xr_reason: Int? = nil
    var p_in: Int = 0
    var p_out: Int = 0
    var p_cr: Int = 0
    var p_cw: Int = 0
    var p_reason: Int = 0
    var pa_in: Int = 0
    var pa_out: Int = 0
    var pa_cr: Int = 0
    var pa_cw: Int = 0
    var pa_reason: Int = 0
    var w_in: Int?
    var w_out: Int?
    var w_cr: Int?
    var w_cw: Int?
    var wa_in: Int?
    var wa_out: Int?
    var wa_cr: Int?
    var wa_cw: Int?
    var cb_in: Int?
    var cb_out: Int?
    var cb_cr: Int?
    var cb_cw: Int?
    var cb_credits: Double?
    var d_in: Int?
    var d_out: Int?
    var d_cr: Int?
    var d_cw: Int?
    var d_reason: Int?
    var q_in: Int?
    var q_out: Int?
    var q_cr: Int?
    var q_reason: Int?
    var g_in: Int?
    var g_out: Int?
    var g_cr: Int?
    var g_cw: Int?
    var g_reason: Int?
    var tokens: Int = 0
    var id: String { date }
}

private struct HeatToolCell: View {
    let name: String
    let tint: Color
    let tokens: Int
    let cost: Double
    var cny: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle().fill(tint).frame(width: 6, height: 6)
                Text(name)
                    .font(.system(size: Theme.fontSize(11), weight: .medium))
                    .foregroundStyle(tint)
            }
            Text("\(Fmt.human(tokens)) tok")
                .font(.system(size: Theme.fontSize(11), design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
            Text(nativeMoney(cost, cny))
                .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.tSecondary)
        }
    }
}

struct HeatDetailCard: View {
    let day: DailyCost
    var onClose: () -> Void

    private var waTokens: Int {
        (day.wa_in ?? 0) + (day.wa_out ?? 0) + (day.wa_cr ?? 0) + (day.wa_cw ?? 0)
    }
    private var dTokens: Int {
        (day.d_in ?? 0) + (day.d_out ?? 0) + (day.d_cr ?? 0) + (day.d_cw ?? 0) + (day.d_reason ?? 0)
    }
    private var gTokens: Int {
        (day.g_in ?? 0) + (day.g_out ?? 0) + (day.g_cr ?? 0) + (day.g_cw ?? 0) + (day.g_reason ?? 0)
    }
    private var wTokens: Int {
        (day.w_in ?? 0) + (day.w_out ?? 0) + (day.w_cr ?? 0) + (day.w_cw ?? 0)
    }
    private var qTokens: Int {
        (day.q_in ?? 0) + (day.q_out ?? 0) + (day.q_cr ?? 0) + (day.q_reason ?? 0)
    }
    private var cbTokens: Int {
        (day.cb_in ?? 0) + (day.cb_out ?? 0) + (day.cb_cr ?? 0) + (day.cb_cw ?? 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(day.date).font(.system(size: Theme.fontSize(13), weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.tPrimary)
                Spacer()
                Text(nativeMoney(day.total, day.cost_cny))
                    .font(.system(size: Theme.fontSize(15), weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: Theme.fontSize(12)))
                        .foregroundStyle(Theme.tTertiary)
                }
                .buttonStyle(.plain)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 12)],
                      alignment: .leading, spacing: 8) {
                HeatToolCell(name: "Claude", tint: Theme.claude,
                             tokens: day.c_in + day.c_out + day.c_cr + day.c_cw, cost: day.claude)
                HeatToolCell(name: "Codex", tint: Theme.codex,
                             tokens: day.x_in + day.x_out, cost: day.codex)
                let reserveTokens = (day.xr_in ?? 0) + (day.xr_out ?? 0)
                if reserveTokens > 0 || (day.codex_reserve ?? 0) > 0 {
                    HeatToolCell(name: "Luna Reserve", tint: Theme.codex,
                                 tokens: reserveTokens, cost: day.codex_reserve ?? 0)
                }
                HeatToolCell(name: "Pi", tint: Theme.pi,
                             tokens: day.p_in + day.p_out + day.p_cr + day.p_cw + day.p_reason,
                             cost: day.pi)
                HeatToolCell(name: "Prime Agent", tint: Theme.primeAgent,
                             tokens: day.pa_in + day.pa_out + day.pa_cr + day.pa_cw + day.pa_reason,
                             cost: day.prime_agent ?? 0)
                HeatToolCell(name: "WorkBuddy", tint: Theme.workbuddy,
                             tokens: wTokens, cost: day.workbuddy ?? 0)
                if waTokens > 0 {
                    HeatToolCell(name: "WorkBuddy Intl.", tint: Theme.workbuddyAI,
                                 tokens: waTokens, cost: day.workbuddy_ai ?? 0)
                }
                if dTokens > 0 {
                    HeatToolCell(name: "DeepSeek Harness", tint: Theme.deepseekHarness,
                                 tokens: dTokens, cost: day.deepseek_harness ?? 0,
                                 cny: day.cny_by_tool?["deepseek_harness"])
                }
                if cbTokens > 0 || (day.cb_credits ?? 0) > 0 {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Circle().fill(Theme.codebuddy).frame(width: 6, height: 6)
                            Text("CodeBuddy")
                                .font(.system(size: Theme.fontSize(11), weight: .medium))
                                .foregroundStyle(Theme.codebuddy)
                        }
                        Text("\(Fmt.human(cbTokens)) tok")
                            .font(.system(size: Theme.fontSize(11), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                        if (day.cb_credits ?? 0) > 0 {
                            Text("\(Fmt.credits(day.cb_credits ?? 0)) Credits")
                                .font(.system(size: Theme.fontSize(12), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tSecondary)
                        }
                    }
                }
                HeatToolCell(name: "Qwen Code", tint: Theme.qwencode,
                             tokens: qTokens, cost: day.qwencode ?? 0)
                if gTokens > 0 {
                    HeatToolCell(name: "Grok Build", tint: Theme.grok,
                                 tokens: gTokens, cost: day.grok ?? 0)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.black.opacity(0.3))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.claude.opacity(0.2), lineWidth: 0.5)))
    }
}

struct ModelCost: Codable, Identifiable {
    var name: String
    var cost_cny: Double? = nil
    var cost: Double
    var tool: String
    var `in`: Int?
    var out: Int?
    var cr: Int?
    var cw: Int?
    var reason: Int?
    var tokens: Int?
    var cost_per_k: Double = 0
    var out_ratio: Double = 0
    var id: String { name }

    init(name: String, cost: Double, tool: String, input: Int? = nil, out: Int? = nil,
         cr: Int? = nil, cw: Int? = nil, reason: Int? = nil, tokens: Int? = nil,
         cost_per_k: Double = 0, out_ratio: Double = 0, cost_cny: Double? = nil) {
        self.name = name
        self.cost = cost
        self.cost_cny = cost_cny
        self.tool = tool
        self.in = input
        self.out = out
        self.cr = cr
        self.cw = cw
        self.reason = reason
        self.tokens = tokens
        self.cost_per_k = cost_per_k
        self.out_ratio = out_ratio
    }
}

struct DashboardData: Codable {
    var daily: [DailyCost]
    var models: [ModelCost]
    var provider_models: [ModelCost]? = nil
}

struct DashboardPayload: Codable {
    var daily: [DailyCost]
    var models: [ModelCost]
    var provider_models: [ModelCost]? = nil
    var wrapped: WrappedData
}

final class DashboardRepository: ObservableObject {
    static let shared = DashboardRepository()

    @Published private(set) var payloads: [String: DashboardPayload] = [:]
    private var loadedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private var forcedReloadPending: Set<String> = []
    private let freshness: TimeInterval = 30

    func payload(for period: WrappedPeriod) -> DashboardPayload? {
        payloads[period.rawValue]
    }

    func load(_ period: WrappedPeriod, force: Bool = false) {
        let key = period.rawValue
        if !force, let loaded = loadedAt[key], Date().timeIntervalSince(loaded) < freshness {
            return
        }
        guard inFlight.insert(key).inserted else {
            if force { forcedReloadPending.insert(key) }
            return
        }

        DispatchQueue.global(qos: .utility).async {
            let result = DataLoader.runScriptRaw(
                args: ["--dashboard", "--period", key],
                timeout: 30
            )
            let payload = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(DashboardPayload.self, from: Data(result.stdout.utf8))
                : nil
            DispatchQueue.main.async {
                self.inFlight.remove(key)
                let shouldReload = self.forcedReloadPending.remove(key) != nil
                if let payload {
                    self.loadedAt[key] = Date()
                    self.payloads[key] = payload
                } else {
                    fputs("Tokei dashboard failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
                }
                if shouldReload { self.load(period, force: true) }
            }
        }
    }
}

struct DashboardView: View {
    @ObservedObject var store: Store
    @ObservedObject private var dashboardRepository = DashboardRepository.shared
    @State private var daily: [DailyCost] = []
    @State private var models: [ModelCost] = []
    @State private var providerModels: [ModelCost] = []
    @State private var wrapped: WrappedData? = nil
    @State private var baseDaily: [DailyCost] = []
    @State private var baseModels: [ModelCost] = []
    @State private var baseProviderModels: [ModelCost] = []
    @State private var baseWrapped: WrappedData? = nil
    @State private var loading = true
    @State private var wrappedPeriod: WrappedPeriod = .all
    @AppStorage("hideProjects") private var hideProjects = false

    private var providerRangeKey: RangeKey {
        switch wrappedPeriod {
        case .day: return .today
        case .week: return .week
        case .month: return .month
        case .year: return .year
        case .all: return .all
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if loading {
                HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                    .frame(height: 200)
            } else {
                if let w = wrapped, w.total_tokens > 0 {
                    WrappedView(data: w, period: $wrappedPeriod) { p in loadWrapped(p) }
                }
                if !models.isEmpty {
                    Divider().opacity(0.15)
                    modelSection
                }
                if !providerModels.isEmpty {
                    Divider().opacity(0.15)
                    providerModelSection
                }
                if !daily.isEmpty {
                    if let w = wrapped, !w.projects.isEmpty {
                        Divider().opacity(0.15)
                        projectsSection(w.projects)
                    }
                    Divider().opacity(0.15)
                    heatmapSection
                }
            }
        }
        .onAppear { loadData(showLoading: true) }
        .onChange(of: store.showAllDevices) { _ in applyCachedScope(animated: true) }
        .onChange(of: store.syncEnabled) { _ in applyCachedScope(animated: true) }
        .onReceive(store.$usage) { _ in
            applyCachedScope(animated: false)
            // Provider model days are written by the main refresh. Reload the
            // lightweight dashboard aggregation after that refresh completes so
            // z.ai/Cursor model rows stay in sync with the quota cards.
            dashboardRepository.load(wrappedPeriod, force: true)
        }
        .onReceive(dashboardRepository.$payloads) { payloads in
            guard let payload = payloads[wrappedPeriod.rawValue] else { return }
            apply(payload, animated: false)
        }
    }

    // MARK: - Summary

    // MARK: - Model Chart

    var modelSection: some View {
        let sorted = models.sorted { ($0.tokens ?? 0) > ($1.tokens ?? 0) }
        let top = Array(sorted.prefix(8))
        let maxTokens = Double(top.first?.tokens ?? 1)
        return VStack(alignment: .leading, spacing: 9) {
            Text(L("模型用量")).font(.system(size: Theme.fontSize(13), weight: .bold))
            ForEach(top) { m in
                StatBar(name: L10n.data(m.name),
                        tokens: m.tokens ?? ((m.in ?? 0) + (m.out ?? 0)),
                        cost_cny: m.cost_cny, cost: m.cost, maxTokens: maxTokens,
                        tint: modelTint(m.tool))
            }
        }
    }

    var providerModelSection: some View {
        let sorted = providerModels.sorted { ($0.tokens ?? 0) > ($1.tokens ?? 0) }
        let top = Array(sorted.prefix(8))
        let maxTokens = Double(top.first?.tokens ?? 1)
        return VStack(alignment: .leading, spacing: 9) {
            Text(L("账号 Provider 模型")).font(.system(size: Theme.fontSize(13), weight: .bold))
            Text(L("账号级统计单独展示，不并入本地工具总计"))
                .font(.system(size: Theme.fontSize(9)))
                .foregroundStyle(Theme.tTertiary)
            ForEach(top) { model in
                StatBar(
                    name: L10n.data(model.name),
                    tokens: model.tokens ?? ((model.in ?? 0) + (model.out ?? 0)),
                    cost: model.cost,
                    maxTokens: maxTokens,
                    tint: modelTint(model.tool)
                )
            }
        }
    }

    func modelTint(_ tool: String) -> Color {
        switch tool {
        case "codex": return Theme.codex
        case "codex_reserve": return Theme.codex
        case "gemini": return Theme.gemini
        case "cursor": return Theme.cursor
        case "zai": return Theme.zai
        case "grok_bot": return Theme.grokBot
        case "doubaowork": return Theme.doubaoWork
        case "grok": return Theme.grok
        case "qoder": return Theme.qoder
        case "qoderwork": return Theme.qoderwork
        case "qodercli": return Theme.qodercli
        case "qodercli_cn": return Theme.qodercliCN
        case "hermes": return Theme.hermes
        case "zcode": return Theme.zcode
        case "mimocode": return Theme.mimocode
        case "deveco": return Theme.deveco
        case "openclaw": return Theme.openclaw
        case "pi": return Theme.pi
        case "prime_agent": return Theme.primeAgent
        case "workbuddy": return Theme.workbuddy
        case "workbuddy_ai": return Theme.workbuddyAI
        case "codebuddy": return Theme.codebuddy
        case "deepseek_harness": return Theme.deepseekHarness
        case "opencode": return Theme.opencode
        case "qwencode": return Theme.qwencode
        case "kimicode": return Theme.kimicode
        case "musecode": return Theme.musecode
        case "cmdcode": return Theme.cmdcode
        case "copilot": return Theme.copilot
        case "devin": return Theme.devin
        case "minimax": return Theme.minimax
        default: return Theme.claude
        }
    }

    // MARK: - Projects
    func projectsSection(_ projects: [WrappedProject]) -> some View {
        let maxTok = Double(projects.first?.tokens ?? 1)
        return VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { hideProjects.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text(L("项目排行")).font(.system(size: Theme.fontSize(13), weight: .bold))
                        .foregroundStyle(Theme.tPrimary)
                    Image(systemName: hideProjects ? "eye.slash.fill" : "eye")
                        .font(.system(size: Theme.fontSize(9))).foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Image(systemName: hideProjects ? "chevron.down" : "chevron.up")
                        .font(.system(size: Theme.fontSize(9), weight: .bold)).foregroundStyle(Theme.tTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if hideProjects {
                Text(L("已隐藏 %@ 个项目", projects.count))
                    .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            } else {
                ForEach(projects) { p in
                    StatBar(name: p.name, tokens: p.tokens, cost_cny: p.cost_cny, cost: p.cost,
                            maxTokens: maxTok, tint: Theme.claude)
                }
            }
        }
    }

    // MARK: - Heatmap

    @State private var heatRange = 2  // 0=日(7天) 1=月 2=年
    @State private var selectedCell: String? = nil

    var heatmapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("活跃热力"))
                    .font(.system(size: Theme.fontSize(13), weight: .bold))
                Spacer()
                Picker("", selection: $heatRange) {
                    Text(L("周")).tag(0); Text(L("月")).tag(1); Text(L("年")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
                .controlSize(.mini)
                .onChange(of: heatRange) { _ in selectedCell = nil }
            }
            if heatRange == 0 { weekStrip } else { heatmapGrid }
            if let sel = selectedCell, let day = daily.first(where: { $0.date == sel }) {
                heatDetail(day)
            }
            heatmapLegend
        }
    }

    func heatDetail(_ d: DailyCost) -> HeatDetailCard {
        HeatDetailCard(day: d) { selectedCell = nil }
    }

    var weekStrip: some View {
        let cal = Calendar.current
        let today = Date()
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let dayLabels = Fmt.weekdayLabels
        let activityMap = Dictionary(uniqueKeysWithValues: daily.map { ($0.date, Double($0.tokens)) })
        let maxActivity = daily.map { Double($0.tokens) }.max() ?? 1

        return HStack(alignment: .top, spacing: 4) {
            VStack(spacing: 2) {
                ForEach(0..<7, id: \.self) { r in
                    Text(dayLabels[r])
                        .font(.system(size: Theme.fontSize(8), weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 14, height: 20)
                }
            }
            ForEach(0..<1, id: \.self) { _ in
                VStack(spacing: 2) {
                    ForEach(0..<7, id: \.self) { i in
                        let realD = cal.date(byAdding: .day, value: -(6 - i), to: today)!
                        let ds = fmt.string(from: realD)
                        let activity = activityMap[ds] ?? 0
                        let cost = daily.first { $0.date == ds }?.total ?? 0
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(heatColor(activity: activity, max: maxActivity))
                                .frame(width: 20, height: 20)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .strokeBorder(selectedCell == ds ? Theme.claude : .clear, lineWidth: 1.5)
                                )
                                .onTapGesture {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        selectedCell = selectedCell == ds ? nil : ds
                                    }
                                }
                            Text(String(ds.suffix(5)))
                                .font(.system(size: Theme.fontSize(9), design: .monospaced))
                                .foregroundStyle(Theme.tTertiary)
                                .frame(width: 38, alignment: .leading)
                            if cost > 0 || (daily.first { $0.date == ds }?.cost_cny ?? 0) > 0 {
                                Text(nativeMoney(cost, daily.first { $0.date == ds }?.cost_cny))
                                    .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Theme.tSecondary)
                            }
                        }
                    }
                }
            }
        }
    }

    var heatmapGrid: some View {
        let cal = Calendar.current
        let today = Date()
        let totalDays: Int = heatRange == 1 ? 35 : 371
        let startDate = cal.date(byAdding: .day, value: -(totalDays - 1), to: today)!
        let activityMap = Dictionary(uniqueKeysWithValues: daily.map { ($0.date, Double($0.tokens)) })
        let maxActivity = daily.map { Double($0.tokens) }.max() ?? 1

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let dayLabels = Fmt.weekdayLabels

        struct Cell: Identifiable {
            var id: Int; var row: Int; var col: Int; var activity: Double; var dateStr: String
        }

        var cells: [Cell] = []
        let startWeekday = (cal.component(.weekday, from: startDate) + 5) % 7
        for i in 0..<totalDays {
            guard let d = cal.date(byAdding: .day, value: i, to: startDate) else { continue }
            let ds = fmt.string(from: d)
            let offset = startWeekday + i
            let row = offset % 7
            let col = offset / 7
            cells.append(Cell(id: i, row: row, col: col, activity: activityMap[ds] ?? 0, dateStr: ds))
        }
        let cols = (cells.last?.col ?? 0) + 1
        let cellSize: CGFloat = heatRange == 1 ? 20 : 12
        let gap: CGFloat = heatRange == 1 ? 3 : 2
        let radius: CGFloat = heatRange == 1 ? 4 : 2.5

        return HStack(alignment: .top, spacing: 4) {
            VStack(spacing: gap) {
                ForEach(0..<7, id: \.self) { r in
                    Text(dayLabels[r])
                        .font(.system(size: heatRange == 2 ? 8 : 10, weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 16, height: cellSize)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: gap) {
                        ForEach(0..<cols, id: \.self) { c in
                            VStack(spacing: gap) {
                                ForEach(0..<7, id: \.self) { r in
                                    let cell = cells.first { $0.row == r && $0.col == c }
                                    let ds = cell?.dateStr ?? ""
                                    let activity = cell?.activity ?? 0
                                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                                        .fill(heatColor(activity: activity, max: maxActivity))
                                        .frame(width: cellSize, height: cellSize)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                                            .strokeBorder(selectedCell == ds ? Theme.claude : .clear, lineWidth: 2)
                                    )
                                    .onTapGesture {
                                        withAnimation(.easeOut(duration: 0.2)) {
                                            selectedCell = selectedCell == ds ? nil : ds
                                        }
                                    }
                                }
                            }
                            .id(c)
                        }
                        Color.clear.frame(width: 1, height: 1).id("heatEnd")
                    }
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        proxy.scrollTo("heatEnd", anchor: .trailing)
                    }
                }
                .onChange(of: heatRange) { _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        proxy.scrollTo("heatEnd", anchor: .trailing)
                    }
                }
            }
        }
    }

    static let heatColors: [Color] = [
        Color(red: 0.18, green: 0.20, blue: 0.24),       // L0: 深灰(无活动)
        Color(red: 0.45, green: 0.32, blue: 0.22),       // L1: 暗棕
        Color(red: 0.72, green: 0.42, blue: 0.25),       // L2: 暖铜
        Color(red: 0.90, green: 0.55, blue: 0.30),       // L3: 亮橙
        Color(red: 0.98, green: 0.72, blue: 0.35),       // L4: 金黄
    ]

    func heatColor(activity: Double, max: Double) -> Color {
        if activity <= 0 || max <= 0 { return Color.primary.opacity(0.04) }
        let ratio = min(activity / max, 1.0)
        if ratio < 0.15 { return Self.heatColors[1] }
        if ratio < 0.35 { return Self.heatColors[2] }
        if ratio < 0.60 { return Self.heatColors[3] }
        return Self.heatColors[4]
    }

    var heatmapLegend: some View {
        HStack(spacing: 5) {
            Spacer()
            Text(L("少")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            ForEach(0..<5, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(i == 0 ? Color.primary.opacity(0.04) : Self.heatColors[i])
                    .frame(width: 12, height: 12)
            }
            Text(L("多")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
        }
    }

    func loadData(showLoading: Bool = false) {
        if let cached = dashboardRepository.payload(for: wrappedPeriod) {
            apply(cached, animated: false)
        } else if showLoading || (daily.isEmpty && models.isEmpty && providerModels.isEmpty && wrapped == nil) {
            loading = true
        }
        dashboardRepository.load(wrappedPeriod)
    }

    func loadWrapped(_ period: WrappedPeriod) {
        if let cached = dashboardRepository.payload(for: period) {
            apply(cached, animated: true)
        }
        dashboardRepository.load(period)
    }

    func apply(_ payload: DashboardPayload, animated: Bool) {
        baseDaily = payload.daily
        baseModels = payload.models
        baseProviderModels = payload.provider_models ?? []
        baseWrapped = payload.wrapped
        applyCachedScope(animated: animated)
        loading = false
    }

    func applyCachedScope(animated: Bool) {
        let update = {
            let fallback = DashboardData(daily: baseDaily, models: baseModels)
            let scoped = scopedUsage()
            let providerUsage = scoped ?? store.localUsage ?? store.usage
            let grokBotModels = grokBotModelsForCurrentScope(usage: providerUsage)
            providerModels = baseProviderModels.filter { $0.tool != "grok_bot" }
            if let scoped {
                let scopedDaily = allDeviceDaily(period: wrappedPeriod)
                daily = scopedDaily
                models = Self.dashboardData(from: scoped, period: wrappedPeriod, fallback: fallback)
                    .models.filter { $0.tool != "grok_bot" } + grokBotModels
                wrapped = allDeviceWrapped(from: scoped, period: wrappedPeriod, daily: scopedDaily)
            } else {
                daily = baseDaily
                models = baseModels.filter { $0.tool != "grok_bot" } + grokBotModels
                wrapped = baseWrapped
            }
            if !daily.isEmpty || !models.isEmpty || !providerModels.isEmpty
                || wrapped != nil {
                loading = false
            }
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.22), update)
        } else {
            update()
        }
    }

    private func grokBotModelsForCurrentScope(usage: Usage?) -> [ModelCost] {
        guard let range = usage?.grokBot.quota.usage?.ranges.get(providerRangeKey) else {
            return baseModels.filter { $0.tool == "grok_bot" }
        }
        return range.models.map { model in
            let tokens = model.tokens ?? (model.in + model.out + model.cr + model.cw + model.reason)
            let outputThousands = Double(model.out) / 1_000
            return ModelCost(
                name: model.name,
                cost: model.cost,
                tool: "grok_bot",
                input: model.in,
                out: model.out,
                cr: model.cr,
                cw: model.cw,
                reason: model.reason,
                tokens: tokens,
                cost_per_k: outputThousands > 0 ? model.cost / outputThousands : 0,
                out_ratio: tokens > 0 ? Double(model.out) / Double(tokens) * 100 : 0
            )
        }
    }

    private func scopedUsage() -> Usage? {
        guard store.syncEnabled, store.showAllDevices, !store.peers.isEmpty else { return nil }
        return store.allDevicesUsage ?? store.usage
    }

    private func peerDashboards() -> [PeerDashboardSnapshot] {
        store.peers.compactMap(\.dashboard)
    }

    private func allDeviceDaily(period: WrappedPeriod) -> [DailyCost] {
        var byDate: [String: DailyCost] = [:]
        for item in baseDaily {
            if let existing = byDate[item.date] {
                byDate[item.date] = Self.mergeDaily(existing, item)
            } else {
                byDate[item.date] = item
            }
        }
        for snapshot in peerDashboards() {
            for item in snapshot.daily where Self.includes(dateString: item.date, in: period) {
                if let existing = byDate[item.date] {
                    byDate[item.date] = Self.mergeDaily(existing, item)
                } else {
                    byDate[item.date] = item
                }
            }
        }
        return byDate.values.sorted { $0.date < $1.date }
    }

    private func allDeviceWrapped(from usage: Usage, period: WrappedPeriod, daily scopedDaily: [DailyCost]) -> WrappedData {
        let peerWrapped = store.peers.compactMap { peer -> WrappedData? in
            guard let dashboard = peer.dashboard,
                  Self.rangeBoundsMatch(peer.rangeBounds, period: period) else { return nil }
            return dashboard.wrapped[period.rawValue]
        }
        var data = Self.wrappedData(from: usage, period: period, fallback: baseWrapped)

        data.hours = Self.sumArrays(([baseWrapped?.hours ?? []] + peerWrapped.map(\.hours)), count: 24)
        data.weekday = Self.sumArrays(([baseWrapped?.weekday ?? []] + peerWrapped.map(\.weekday)), count: 7)
        data.projects = Self.mergeProjects(([baseWrapped?.projects ?? []] + peerWrapped.map(\.projects)).flatMap { $0 })
        data.max_projs_day = ([baseWrapped?.max_projs_day ?? 0] + peerWrapped.map(\.max_projs_day)).max() ?? 0
        data.night_share = Self.nightShare(from: data.hours)

        let activeDays = scopedDaily.filter { $0.tokens > 0 || $0.total > 0 }.map(\.date).sorted()
        data.active_days = activeDays.count
        let streak = Self.streakInfo(activeDays)
        data.streak_max = streak.max
        data.streak_cur = streak.current
        if let busiest = scopedDaily.max(by: { $0.tokens < $1.tokens }) {
            data.busiest = WrappedBusiest(date: busiest.date, tokens: busiest.tokens)
        }
        // 巅峰日 Top 3 按设备维度从 scopedDaily 重算;项目名按日期从本机/peer 原始数据回填
        var peakProjects: [String: [String]] = [:]
        for payload in [baseWrapped] + peerWrapped.map { Optional($0) } {
            for (date, projs) in payload?.day_projects ?? [:] where !projs.isEmpty {
                peakProjects[date, default: []].append(contentsOf: projs)
            }
            for peak in payload?.peak_days ?? [] {
                guard let projs = peak.projects, !projs.isEmpty else { continue }
                peakProjects[peak.date, default: []].append(contentsOf: projs)
            }
        }
        data.peak_days = scopedDaily
            .filter { $0.tokens > 0 }
            .sorted { $0.tokens == $1.tokens ? $0.date < $1.date : $0.tokens > $1.tokens }
            .prefix(3)
            .map { day in
                let projs = peakProjects[day.date].map { Array(Set($0)).sorted().prefix(3).map { $0 } }
                return WrappedPeakDay(date: day.date, tokens: day.tokens, projects: projs)
            }

        let firstCandidates = ([baseWrapped?.first_day ?? ""] + peerWrapped.map(\.first_day) + activeDays)
            .filter { !$0.isEmpty }
        data.first_day = firstCandidates.min() ?? data.first_day
        data.period = period.rawValue
        data.rebuildAchievements(sources: [baseWrapped].compactMap { $0 } + peerWrapped, projectsByDay: peakProjects)
        return data
    }

    static func rangeBoundsMatch(_ peerBounds: [String: RangeBoundary], period: WrappedPeriod) -> Bool {
        if period == .all { return true }
        let key = rangeKey(for: period)
        guard let peer = peerBounds[key.rawValue],
              let local = SyncManager.currentRangeBounds()[key] else { return false }
        return peer == local
    }

    static func dashboardData(from usage: Usage, period: WrappedPeriod, fallback: DashboardData?) -> DashboardData {
        DashboardData(daily: fallback?.daily ?? [], models: usageModels(from: usage, period: period))
    }

    static func wrappedData(from usage: Usage, period: WrappedPeriod, fallback: WrappedData?) -> WrappedData {
        let key = rangeKey(for: period)
        let totalTokens = usageTotalTokens(usage, key)
        let totalCost = usageTotalCost(usage, key)
        let modelList = usageModels(from: usage, period: period)
        let top = modelList.max { ($0.tokens ?? 0) < ($1.tokens ?? 0) }
        var data = fallback ?? WrappedData()
        data.total_tokens = totalTokens
        data.total_cost = totalCost
        data.cost_cny = (usage.deepseekHarness.ranges.get(key).cost_cny ?? 0) + (usage.opencode.ranges.get(key).cost_cny ?? 0)
        data.top_model = WrappedModel(name: top?.name ?? "-", tokens: top?.tokens ?? 0)
        data.period = period.rawValue
        if data.first_day.isEmpty {
            data.first_day = firstDay(for: period)
        }
        return data
    }

    static func rangeKey(for period: WrappedPeriod) -> RangeKey {
        switch period {
        case .day: return .today
        case .week: return .week
        case .month: return .month
        case .year: return .year
        case .all: return .all
        }
    }

    static func firstDay(for period: WrappedPeriod) -> String {
        let today = Date()
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        switch period {
        case .day:
            return fmt.string(from: today)
        case .week:
            let weekday = cal.component(.weekday, from: today)
            let daysFromMonday = (weekday + 5) % 7
            return fmt.string(from: cal.date(byAdding: .day, value: -daysFromMonday, to: today) ?? today)
        case .month:
            let start = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
            return fmt.string(from: start)
        case .year:
            let start = cal.date(from: cal.dateComponents([.year], from: today)) ?? today
            return fmt.string(from: start)
        case .all:
            return ""
        }
    }

    static func includes(dateString: String, in period: WrappedPeriod) -> Bool {
        guard let start = firstDayString(for: period) else { return true }
        if period == .day { return dateString == start }
        return dateString >= start
    }

    static func firstDayString(for period: WrappedPeriod) -> String? {
        let today = Date()
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        switch period {
        case .all:
            return nil
        case .day:
            return fmt.string(from: today)
        case .week:
            let weekday = cal.component(.weekday, from: today)
            let daysFromMonday = (weekday + 5) % 7
            return fmt.string(from: cal.date(byAdding: .day, value: -daysFromMonday, to: today) ?? today)
        case .month:
            let start = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
            return fmt.string(from: start)
        case .year:
            let start = cal.date(from: cal.dateComponents([.year], from: today)) ?? today
            return fmt.string(from: start)
        }
    }

    static func mergeDaily(_ lhs: DailyCost, _ rhs: DailyCost) -> DailyCost {
        DailyCost(date: lhs.date,
                  claude: lhs.claude + rhs.claude,
                  codex: lhs.codex + rhs.codex,
                  codex_reserve: (lhs.codex_reserve ?? 0) + (rhs.codex_reserve ?? 0),
                  grok: (lhs.grok ?? 0) + (rhs.grok ?? 0),
                  pi: lhs.pi + rhs.pi,
                  workbuddy: (lhs.workbuddy ?? 0) + (rhs.workbuddy ?? 0),
                  workbuddy_ai: (lhs.workbuddy_ai ?? 0) + (rhs.workbuddy_ai ?? 0),
                  codebuddy: (lhs.codebuddy ?? 0) + (rhs.codebuddy ?? 0),
                  deepseek_harness: (lhs.deepseek_harness ?? 0) + (rhs.deepseek_harness ?? 0),
                  qwencode: (lhs.qwencode ?? 0) + (rhs.qwencode ?? 0),
                  cny_by_tool: (lhs.cny_by_tool ?? [:]).merging(rhs.cny_by_tool ?? [:], uniquingKeysWith: +),
                  cost_cny: (lhs.cost_cny ?? 0) + (rhs.cost_cny ?? 0),
                  total: lhs.total + rhs.total,
                  c_in: lhs.c_in + rhs.c_in,
                  c_out: lhs.c_out + rhs.c_out,
                  c_cr: lhs.c_cr + rhs.c_cr,
                  c_cw: lhs.c_cw + rhs.c_cw,
                  x_in: lhs.x_in + rhs.x_in,
                  x_out: lhs.x_out + rhs.x_out,
                  x_cached: lhs.x_cached + rhs.x_cached,
                  x_reason: lhs.x_reason + rhs.x_reason,
                  xr_in: (lhs.xr_in ?? 0) + (rhs.xr_in ?? 0),
                  xr_out: (lhs.xr_out ?? 0) + (rhs.xr_out ?? 0),
                  xr_cached: (lhs.xr_cached ?? 0) + (rhs.xr_cached ?? 0),
                  xr_reason: (lhs.xr_reason ?? 0) + (rhs.xr_reason ?? 0),
                  p_in: lhs.p_in + rhs.p_in,
                  p_out: lhs.p_out + rhs.p_out,
                  p_cr: lhs.p_cr + rhs.p_cr,
                  p_cw: lhs.p_cw + rhs.p_cw,
                  p_reason: lhs.p_reason + rhs.p_reason,
                  pa_in: lhs.pa_in + rhs.pa_in,
                  pa_out: lhs.pa_out + rhs.pa_out,
                  pa_cr: lhs.pa_cr + rhs.pa_cr,
                  pa_cw: lhs.pa_cw + rhs.pa_cw,
                  pa_reason: lhs.pa_reason + rhs.pa_reason,
                  w_in: (lhs.w_in ?? 0) + (rhs.w_in ?? 0),
                  w_out: (lhs.w_out ?? 0) + (rhs.w_out ?? 0),
                  w_cr: (lhs.w_cr ?? 0) + (rhs.w_cr ?? 0),
                  w_cw: (lhs.w_cw ?? 0) + (rhs.w_cw ?? 0),
                  wa_in: (lhs.wa_in ?? 0) + (rhs.wa_in ?? 0),
                  wa_out: (lhs.wa_out ?? 0) + (rhs.wa_out ?? 0),
                  wa_cr: (lhs.wa_cr ?? 0) + (rhs.wa_cr ?? 0),
                  wa_cw: (lhs.wa_cw ?? 0) + (rhs.wa_cw ?? 0),
                  cb_in: (lhs.cb_in ?? 0) + (rhs.cb_in ?? 0),
                  cb_out: (lhs.cb_out ?? 0) + (rhs.cb_out ?? 0),
                  cb_cr: (lhs.cb_cr ?? 0) + (rhs.cb_cr ?? 0),
                  cb_cw: (lhs.cb_cw ?? 0) + (rhs.cb_cw ?? 0),
                  cb_credits: (lhs.cb_credits ?? 0) + (rhs.cb_credits ?? 0),
                  d_in: (lhs.d_in ?? 0) + (rhs.d_in ?? 0),
                  d_out: (lhs.d_out ?? 0) + (rhs.d_out ?? 0),
                  d_cr: (lhs.d_cr ?? 0) + (rhs.d_cr ?? 0),
                  d_cw: (lhs.d_cw ?? 0) + (rhs.d_cw ?? 0),
                  d_reason: (lhs.d_reason ?? 0) + (rhs.d_reason ?? 0),
                  q_in: (lhs.q_in ?? 0) + (rhs.q_in ?? 0),
                  q_out: (lhs.q_out ?? 0) + (rhs.q_out ?? 0),
                  q_cr: (lhs.q_cr ?? 0) + (rhs.q_cr ?? 0),
                  q_reason: (lhs.q_reason ?? 0) + (rhs.q_reason ?? 0),
                  g_in: (lhs.g_in ?? 0) + (rhs.g_in ?? 0),
                  g_out: (lhs.g_out ?? 0) + (rhs.g_out ?? 0),
                  g_cr: (lhs.g_cr ?? 0) + (rhs.g_cr ?? 0),
                  g_cw: (lhs.g_cw ?? 0) + (rhs.g_cw ?? 0),
                  g_reason: (lhs.g_reason ?? 0) + (rhs.g_reason ?? 0),
                  tokens: lhs.tokens + rhs.tokens)
    }

    static func sumArrays(_ arrays: [[Int]], count: Int) -> [Int] {
        var out = Array(repeating: 0, count: count)
        for array in arrays {
            for i in 0..<min(count, array.count) {
                out[i] += array[i]
            }
        }
        return out
    }

    static func mergeProjects(_ projects: [WrappedProject]) -> [WrappedProject] {
        var byName: [String: WrappedProject] = [:]
        for project in projects {
            if var existing = byName[project.name] {
                existing.tokens += project.tokens
                existing.cost += project.cost
                existing.cost_cny = (existing.cost_cny ?? 0) + (project.cost_cny ?? 0)
                byName[project.name] = existing
            } else {
                byName[project.name] = project
            }
        }
        return byName.values.sorted { $0.tokens > $1.tokens }.prefix(8).map { $0 }
    }

    static func nightShare(from hours: [Int]) -> Double {
        let total = hours.reduce(0, +)
        guard total > 0 else { return 0 }
        let night = hours.prefix(6).reduce(0, +)
        return Double(night) / Double(total) * 100
    }

    static func streakInfo(_ dates: [String]) -> (max: Int, current: Int) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let days = dates.compactMap { fmt.date(from: $0) }.sorted()
        guard !days.isEmpty else { return (0, 0) }
        let cal = Calendar.current
        var maxRun = 1
        var run = 1
        for i in 1..<days.count {
            let gap = cal.dateComponents([.day], from: days[i - 1], to: days[i]).day ?? 0
            run = gap == 1 ? run + 1 : 1
            maxRun = max(maxRun, run)
        }
        let today = cal.startOfDay(for: Date())
        let last = cal.startOfDay(for: days.last ?? today)
        guard let gapToToday = cal.dateComponents([.day], from: last, to: today).day, gapToToday <= 1 else {
            return (maxRun, 0)
        }
        var current = 1
        if days.count > 1 {
            for i in stride(from: days.count - 1, through: 1, by: -1) {
                let gap = cal.dateComponents([.day], from: days[i - 1], to: days[i]).day ?? 0
                guard gap == 1 else { break }
                current += 1
            }
        }
        return (maxRun, current)
    }

    static func usageModels(from usage: Usage, period: WrappedPeriod) -> [ModelCost] {
        let key = rangeKey(for: period)
        var out: [ModelCost] = []

        let claude = usage.claude.ranges.get(key)
        for model in claude.models where model.total > 0 || model.cost > 0 {
            out.append(modelCost(name: model.name, cost: model.cost, tool: "claude",
                                 input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                 tokens: model.total))
        }

        let codex = usage.codex.ranges.get(key)
        let codexTokens = codex.in + codex.cached + codex.out
        if !codex.models.isEmpty {
            for model in codex.models {
                let tokens = model.in + model.cr + model.cw + model.out
                if tokens > 0 || model.cost > 0 {
                    out.append(modelCost(name: "\(model.name) (Codex)", cost: model.cost, tool: "codex",
                                         input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                         reason: model.reason, tokens: tokens))
                }
            }
        } else if codexTokens > 0 || codex.cost > 0 {
            out.append(modelCost(name: "GPT-5.5 (Codex)", cost: codex.cost, tool: "codex",
                                 input: codex.in + codex.cached, out: codex.out,
                                 reason: codex.reason, tokens: codexTokens))
        }

        if let reserve = usage.codex.reserveRanges?.get(key) {
            let reserveTokens = reserve.in + reserve.cached + reserve.out
            if !reserve.models.isEmpty {
                for model in reserve.models {
                    let tokens = model.in + model.cr + model.cw + model.out
                    if tokens > 0 || model.cost > 0 {
                        out.append(modelCost(name: "\(model.name) (Codex Reserve)", cost: model.cost, tool: "codex_reserve",
                                             input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                             reason: model.reason, tokens: tokens))
                    }
                }
            } else if reserveTokens > 0 || reserve.cost > 0 {
                out.append(modelCost(name: "Luna Reserve (Codex Reserve)", cost: reserve.cost, tool: "codex_reserve",
                                     input: reserve.in + reserve.cached, out: reserve.out,
                                     reason: reserve.reason, tokens: reserveTokens))
            }
        }

        let gemini = usage.gemini.ranges.get(key)
        for model in gemini.models {
            let tokens = model.in + model.out + model.cached + model.thoughts
            if tokens > 0 || model.cost > 0 {
                out.append(modelCost(name: model.name, cost: model.cost, tool: "gemini",
                                     input: model.in + model.cached, out: model.out,
                                     reason: model.thoughts, tokens: tokens))
            }
        }

        let grok = usage.grok.ranges.get(key)
        if !grok.models.isEmpty {
            appendTokenModels(grok.models, tool: "grok", suffix: "Grok Build", to: &out)
        } else if grok.usage_available && grok.tokens > 0 {
            out.append(modelCost(name: usage.grok.model ?? "Grok Build", cost: 0,
                                 tool: "grok", tokens: grok.tokens))
        }

        let qoderwork = usage.qoderwork.ranges.get(key)
        let qoderworkTokens = qoderwork.in + qoderwork.out
        if qoderworkTokens > 0 {
            let model = usage.qoderwork.model ?? "QoderWork"
            out.append(modelCost(name: "\(model) (QoderWork)", cost: 0, tool: "qoderwork",
                                 input: qoderwork.in, out: qoderwork.out, tokens: qoderworkTokens))
        }

        let qoder = usage.qoder.ranges.get(key)
        let qoderTokens = qoder.in + qoder.cached + qoder.out
        if qoderTokens > 0 {
            out.append(modelCost(name: usage.qoder.model ?? "Qoder Desktop", cost: 0, tool: "qoder",
                                 input: qoder.in + qoder.cached, out: qoder.out, tokens: qoderTokens))
        }

        for (tool, name, stat) in [("qodercli", "Qoder CLI", usage.qodercli),
                                   ("qodercli_cn", "Qoder CN", usage.qodercliCN)] {
            let r = stat.ranges.get(key)
            if !r.models.isEmpty {
                appendTokenModels(r.models, tool: tool, suffix: name, to: &out)
            } else if r.totalTokens > 0 {
                out.append(modelCost(name: stat.model ?? name, cost: 0,
                                     tool: tool, input: r.in, out: r.out,
                                     cr: r.cr, cw: r.cw,
                                     tokens: r.totalTokens))
            }
        }

        appendTokenModels(usage.hermes.ranges.get(key).models, tool: "hermes", suffix: "Hermes", to: &out)
        appendTokenModels(usage.zcode.ranges.get(key).models, tool: "zcode", suffix: "ZCode", to: &out)
        appendTokenModels(usage.mimocode.ranges.get(key).models, tool: "mimocode", suffix: "MiMoCode", to: &out)
        appendTokenModels(usage.deveco.ranges.get(key).models, tool: "deveco", suffix: "DevEco Code", to: &out)
        appendTokenModels(usage.openclaw.ranges.get(key).models, tool: "openclaw", suffix: "OpenClaw", to: &out)
        appendTokenModels(usage.pi.ranges.get(key).models, tool: "pi", suffix: "Pi", to: &out)
        appendTokenModels(usage.prime_agent.ranges.get(key).models, tool: "prime_agent", suffix: "Prime Agent", to: &out)
        appendTokenModels(usage.workbuddy.ranges.get(key).models, tool: "workbuddy", suffix: "WorkBuddy", to: &out)
        appendTokenModels(usage.workbuddyAI.ranges.get(key).models, tool: "workbuddy_ai",
                          suffix: "WorkBuddy Intl.", to: &out)
        appendTokenModels(usage.codebuddy.ranges.get(key).models, tool: "codebuddy",
                          suffix: "CodeBuddy", to: &out)
        appendTokenModels(usage.deepseekHarness.ranges.get(key).models, tool: "deepseek_harness",
                          suffix: "DeepSeek Harness", to: &out)
        appendTokenModels(usage.opencode.ranges.get(key).models, tool: "opencode", suffix: "OpenCode", to: &out)
        appendTokenModels(usage.qwencode.ranges.get(key).models, tool: "qwencode", suffix: "Qwen Code", to: &out)
        appendTokenModels(usage.kimicode.ranges.get(key).models, tool: "kimicode", suffix: "Kimi Code", to: &out)
        appendTokenModels(usage.musecode.ranges.get(key).models, tool: "musecode", suffix: "Muse Code",
                          reasonIncludedInOutput: true, to: &out)
        appendTokenModels(usage.cmdcode.ranges.get(key).models, tool: "cmdcode", suffix: "Command Code", to: &out)
        appendTokenModels(usage.copilot.ranges.get(key).models, tool: "copilot", suffix: "GitHub Copilot", to: &out)
        appendTokenModels(usage.devin.ranges.get(key).models, tool: "devin", suffix: "Devin", to: &out)
        appendTokenModels(usage.minimax.ranges.get(key).models, tool: "minimax",
                          suffix: "MiniMax Code", to: &out)

        return out.sorted {
            if ($0.tokens ?? 0) != ($1.tokens ?? 0) { return ($0.tokens ?? 0) > ($1.tokens ?? 0) }
            return $0.cost > $1.cost
        }
    }

    static func appendTokenModels(_ models: [TokenModelStat], tool: String, suffix: String,
                                  reasonIncludedInOutput: Bool = false,
                                  to out: inout [ModelCost]) {
        for model in models {
            let tokens = tokenModelTotal(model, reasonIncludedInOutput: reasonIncludedInOutput)
            if tokens > 0 || model.cost > 0 {
                out.append(modelCost(name: "\(model.name) (\(suffix))", cost: model.cost, tool: tool,
                                     input: model.in, out: model.out, cr: model.cr, cw: model.cw,
                                     reason: model.reason, tokens: tokens, cost_cny: model.cost_cny))
            }
        }
    }

    static func modelCost(name: String, cost: Double, tool: String, input: Int? = nil, out: Int? = nil,
                          cr: Int? = nil, cw: Int? = nil, reason: Int? = nil, tokens: Int? = nil, cost_cny: Double? = nil) -> ModelCost {
        let inputTokens = input ?? 0
        let outputTokens = out ?? 0
        let cacheReadTokens = cr ?? 0
        let cacheWriteTokens = cw ?? 0
        let reasonTokens = reason ?? 0
        let total = tokens ?? (inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens + reasonTokens)
        let outK = Double(outputTokens) / 1000
        let costPerK = outK > 0 ? cost / outK : 0
        let outRatio = total > 0 ? Double(outputTokens) / Double(total) * 100 : 0
        return ModelCost(name: name, cost: cost, tool: tool, input: input, out: out,
                         cr: cr, cw: cw, reason: reason, tokens: total,
                         cost_per_k: costPerK, out_ratio: outRatio, cost_cny: cost_cny)
    }

    static func usageTotalTokens(_ usage: Usage, _ key: RangeKey) -> Int {
        let claude = usage.claude.ranges.get(key)
        let codex = usage.codex.ranges.get(key)
        let reserve = usage.codex.reserveRanges?.get(key) ?? CodexRange()
        let gemini = usage.gemini.ranges.get(key)
        let grok = usage.grok.ranges.get(key)
        let qoderwork = usage.qoderwork.ranges.get(key)
        let qoder = usage.qoder.ranges.get(key)
        let qodercli = usage.qodercli.ranges.get(key)
        let qodercliCN = usage.qodercliCN.ranges.get(key)
        return claude.in + claude.out + claude.cr + claude.cw
            + codex.tokens
            + reserve.tokens
            + gemini.in + gemini.cached + gemini.out + gemini.thoughts
            + (grok.usage_available ? grok.tokens : 0)
            + qoderwork.in + qoderwork.out
            + qoder.in + qoder.cached + qoder.out
            + qodercli.totalTokens
            + qodercliCN.totalTokens
            + hermesTotal(usage.hermes.ranges.get(key))
            + tokenUsageTotal(usage.zcode.ranges.get(key))
            + tokenUsageTotal(usage.mimocode.ranges.get(key))
            + tokenUsageTotal(usage.deveco.ranges.get(key))
            + openClawTotal(usage.openclaw.ranges.get(key))
            + tokenUsageTotal(usage.pi.ranges.get(key))
            + tokenUsageTotal(usage.workbuddy.ranges.get(key))
            + tokenUsageTotal(usage.workbuddyAI.ranges.get(key))
            + tokenUsageTotal(usage.codebuddy.ranges.get(key))
            + tokenUsageTotal(usage.deepseekHarness.ranges.get(key))
            + tokenUsageTotal(usage.opencode.ranges.get(key))
            + tokenUsageTotal(usage.qwencode.ranges.get(key))
            + tokenUsageTotal(usage.kimicode.ranges.get(key))
            + tokenUsageTotal(usage.musecode.ranges.get(key), reasonIncludedInOutput: true)
            + tokenUsageTotal(usage.cmdcode.ranges.get(key))
            + tokenUsageTotal(usage.copilot.ranges.get(key))
            + tokenUsageTotal(usage.devin.ranges.get(key))
            + tokenUsageTotal(usage.minimax.ranges.get(key))
    }

    static func usageTotalCost(_ usage: Usage, _ key: RangeKey) -> Double {
        usage.claude.ranges.get(key).cost
            + usage.codex.ranges.get(key).cost
            + (usage.codex.reserveRanges?.get(key).cost ?? 0)
            + usage.gemini.ranges.get(key).cost
            + usage.hermes.ranges.get(key).cost
            + usage.zcode.ranges.get(key).cost
            + usage.mimocode.ranges.get(key).cost
            + usage.deveco.ranges.get(key).cost
            + usage.openclaw.ranges.get(key).cost
            + usage.pi.ranges.get(key).cost
             + usage.prime_agent.ranges.get(key).cost
            + usage.workbuddy.ranges.get(key).cost
            + usage.workbuddyAI.ranges.get(key).cost
            + usage.codebuddy.ranges.get(key).cost
            + usage.deepseekHarness.ranges.get(key).cost
            + usage.opencode.ranges.get(key).cost
            + usage.qwencode.ranges.get(key).cost
            + usage.kimicode.ranges.get(key).cost
            + usage.musecode.ranges.get(key).cost
            + usage.cmdcode.ranges.get(key).cost
            + usage.copilot.ranges.get(key).cost
            + usage.devin.ranges.get(key).cost
            + usage.minimax.ranges.get(key).cost
    }

    static func tokenUsageTotal(
        _ r: TokenUsageRange,
        reasonIncludedInOutput: Bool = false
    ) -> Int {
        r.in + r.out + r.cr + r.cw + (reasonIncludedInOutput ? 0 : r.reason)
    }

    static func hermesTotal(_ r: HermesRange) -> Int {
        r.in + r.out + r.cr + r.cw + r.reason
    }

    static func openClawTotal(_ r: OpenClawRange) -> Int {
        r.in + r.out + r.cr + r.cw + r.reason
    }

    static func tokenModelTotal(
        _ m: TokenModelStat,
        reasonIncludedInOutput: Bool = false
    ) -> Int {
        m.in + m.out + m.cr + m.cw + (reasonIncludedInOutput ? 0 : m.reason)
    }

    static func runScript(_ args: [String]) -> Data {
        let result = DataLoader.runScriptRaw(args: args, timeout: 90)
        return Data(result.stdout.utf8)
    }

}
