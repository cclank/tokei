import Charts
import SwiftUI

private struct DateRangeUsage: Decodable, Sendable {
    struct Row: Decodable, Sendable {
        let tokens: Int
        let cost, cost_cny: Double
        let input, cache, reason: Int?
    }
    let tools, models: [String: Row]
    let daily: [String: Int]
}

// Serialize reads across refreshes and suppress duplicate reads while the ledger is unchanged.
private actor DateRangeLedgerReader {
    static let shared = DateRangeLedgerReader()
    private var cached: (from: String, to: String, modified: Date, report: DateRangeUsage)?

    func read(from: String, to: String) -> DateRangeUsage? {
        guard !Task.isCancelled else { return nil }
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tokei/ledger.json")
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let cached, cached.from == from, cached.to == to, cached.modified == modified {
            return cached.report
        }
        let result = DataLoader.runScriptRaw(args: ["--date-range", from, to, "--local-only"])
        guard result.exitCode == 0, !result.timedOut,
              let report = try? JSONDecoder().decode(DateRangeUsage.self, from: Data(result.stdout.utf8))
        else { return nil }
        if let modified { cached = (from, to, modified, report) }
        return report
    }
}

struct DateRangeUsageView: View {
    let labels: [String: (String, Color)]
    let updated: String
    let close: () -> Void
    @State private var start = Calendar.current.date(byAdding: .day, value: -6, to: Date())!
    @State private var end = Date()
    @State private var report: DateRangeUsage?
    @State private var failed = false

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var body: some View {
        let from = Self.day.string(from: start)
        let to = Self.day.string(from: end)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                DatePicker(L("开始日期"), selection: $start, in: ...end, displayedComponents: .date)
                Text("–").foregroundStyle(Theme.tTertiary)
                DatePicker(L("结束日期"), selection: $end, in: start...Date(), displayedComponents: .date)
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("取消"))
            }
            .labelsHidden()
            .datePickerStyle(.compact)
            .controlSize(.small)
            Text(L("本机账本 · 含起止两天，今日数据最多延迟 10 分钟"))
                .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            if let report {
                if report.tools.isEmpty {
                    Text(L("暂无数据"))
                } else {
                    summary(report)
                    ranking(L("工具"), rows: report.tools)
                    if !report.models.isEmpty { ranking(L("模型用量"), rows: report.models, models: true) }
                }
            } else if failed {
                Text(L("加载失败"))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .onChange(of: [from, to]) { _ in report = nil }
        .task(id: [from, to, Calendar.current.isDateInToday(end) ? updated : ""]) {
            failed = false
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            let result = await DateRangeLedgerReader.shared.read(from: from, to: to)
            guard !Task.isCancelled else { return }
            report = result
            failed = report == nil
        }
    }

    private func summary(_ data: DateRangeUsage) -> some View {
        let usd = data.tools.values.reduce(0) { $0 + $1.cost }
        let cny = data.tools.values.reduce(0) { $0 + $1.cost_cny }
        return Card(tint: Theme.gemini, liftsOnHover: false) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Fmt.grouped(data.daily.values.reduce(0, +)))
                        .font(.system(size: Theme.fontSize(21), weight: .bold, design: .rounded))
                    Text("tokens").foregroundStyle(Theme.tTertiary)
                    Spacer()
                    Text(nativeMoney(usd, cny)).foregroundStyle(Theme.tSecondary)
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                if !Calendar.current.isDate(start, inSameDayAs: end),
                   let lastDay = Calendar.current.dateInterval(of: .day, for: end) {
                    Chart(data.daily.sorted { $0.key < $1.key }, id: \.key) { item in
                        if let day = Self.day.date(from: item.key) {
                            BarMark(x: .value(L("日期"), day, unit: .day), y: .value("Token", item.value))
                                .foregroundStyle(Theme.gemini.gradient)
                        }
                    }
                    .chartXScale(domain: Calendar.current.startOfDay(for: start)...lastDay.end)
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisValueLabel(format: .dateTime.month(.twoDigits).day(.twoDigits))
                        }
                    }
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 3)) { tick in
                            AxisGridLine()
                            if let n = tick.as(Int.self) { AxisValueLabel(Fmt.human(n)) }
                        }
                    }
                    .frame(height: 105)
                }
            }
        }
    }

    private func ranking(_ title: String, rows: [String: DateRangeUsage.Row], models: Bool = false) -> some View {
        let sorted = rows.sorted { $0.value.tokens > $1.value.tokens }
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: Theme.fontSize(13), weight: .bold))
            ForEach(sorted.prefix(models ? 8 : sorted.count), id: \.key) { key, row in
                let (name, tint) = models ? (L10n.data(key), Theme.codex) : labels[key] ?? (key, Theme.codex)
                VStack(alignment: .leading, spacing: 4) {
                    StatBar(name: name, tokens: row.tokens, cost_cny: row.cost_cny,
                            cost: row.cost, maxTokens: Double(sorted.first?.value.tokens ?? 0), tint: tint)
                        .help(Fmt.grouped(row.tokens) + " tokens")
                    if let input = row.input, let cache = row.cache, let reason = row.reason {
                        HStack {
                            Text(L("输入") + " " + Fmt.human(input))
                            Text(L("缓存") + " " + Fmt.human(cache))
                            Text(L("输出") + " " + Fmt.human(row.tokens - input - cache - reason))
                            Text(L("推理") + " " + Fmt.human(reason))
                        }
                        .font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
                    }
                }
            }
        }
    }
}
