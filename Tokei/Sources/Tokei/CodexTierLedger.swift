import SwiftUI

/// Counts and cost change while the panel is open. The model and its rate identify the pin.
struct CodexTierID: Hashable {
    let model: String
    let rate: CodexServiceTier.Rate
}

struct CodexTierRow: Identifiable, Equatable {
    let id: CodexTierID
    let tier: CodexServiceTier
    let reference: String?

    var speed: String {
        switch tier.tier {
        case "standard": return "Standard"
        case "fast": return "Fast"
        case "ultrafast": return "Ultrafast"
        default: return L("速度未知")
        }
    }
    var context: String { tier.long_context ? "· " + L("长上下文") : "" }
    var label: String { speed + (context.isEmpty ? "" : " " + context) }
    var estimated: Bool { tier.fallback || tier.tier == "unknown" || reference != nil }
    var count: String { Fmt.grouped(tier.requests) }
    var requests: String { tier.requests > 0 ? L("请求数 %@", count) : "—" }
    var cost: String { (estimated ? "≈" : "") + nativeMoney(tier.cost) }

    func unit(_ amount: Double) -> String {
        guard amount.isFinite, amount > 0 else { return "—" }
        return (estimated ? "≈$" : "$") + String(format: amount == amount.rounded() ? "%.0f" : "%.2f", amount)
    }

    var notes: [String] {
        var result = [String]()
        if tier.long_context, let limit = tier.threshold, limit > 0 {
            let tokens = limit % 1_000 == 0 ? "\(limit / 1_000)K" : Fmt.grouped(limit)
            result.append(L("长上下文适用于输入超过 %@ 个 token 的请求。", tokens))
        }
        if let reference {
            result.append(L("没有公开价格，按 %@ 的单价估算", L10n.data(reference)))
        } else if tier.requests == 0 {
            result.append(L("旧记录未保存速度"))
        } else {
            result.append(estimated ? L("按基础单价估算") : L("根据记录的速度设置估算"))
        }
        return result
    }

    var hint: String {
        ([L("每百万 token 的美元单价"), L("输入") + " " + unit(tier.pin),
          L("输出") + " " + unit(tier.pout), L("缓存输入") + " " + unit(tier.pcr)] + notes)
            .joined(separator: " · ")
    }
}

struct CodexTierGroup: Equatable {
    let name: String
    let rows: [CodexTierRow]

    init?(_ model: TokenModelStat) {
        guard let tiers = model.serviceTiers, !tiers.isEmpty else { return nil }
        name = model.name
        let order = ["standard": 0, "fast": 1, "ultrafast": 2]
        rows = tiers.sorted {
            let a = order[$0.tier] ?? 3, b = order[$1.tier] ?? 3
            return a == b ? !$0.long_context && $1.long_context : a < b
        }.map {
            CodexTierRow(id: CodexTierID(model: model.id, rate: $0.rate), tier: $0, reference: model.pref)
        }
    }

    func share(_ row: CodexTierRow) -> String {
        if rows.count == 1 {
            return row.tier.requests > 0 ? L("%@ 个请求 · %@", row.count, row.cost) : row.cost
        }
        let cost = rows.reduce(0.0) { $0 + $1.tier.cost }
        let costPct = cost > 0 ? Int((100 * row.tier.cost / cost).rounded()) : 0
        guard row.tier.requests > 0 else { return L("占成本的 %@%%", costPct) }
        let total = rows.reduce(0) { $0 + $1.tier.requests }
        let pct = Int((Double(row.tier.requests) * 100 / Double(total)).rounded())
        return L("%@ / %@ 个请求（%@%%）· 占成本的 %@%%", row.count, Fmt.grouped(total), pct, costPct)
    }

    // Freeze tiny segments at the minimum, then redistribute only the remaining width.
    static func widths(counts: [Int], width: CGFloat, gap: CGFloat = 2) -> [CGFloat] {
        guard !counts.isEmpty else { return [] }
        var space = max(0, width - gap * CGFloat(counts.count - 1))
        var total = counts.reduce(0.0) { $0 + CGFloat($1) }
        var widths = Array(repeating: CGFloat.zero, count: counts.count)
        let minimum = min(3, space / CGFloat(counts.count))
        for index in counts.indices.sorted(by: { counts[$0] < counts[$1] }) {
            let weight = CGFloat(counts[index])
            let part = total > 0 ? space * weight / total : 0
            widths[index] = max(minimum, part)
            space -= widths[index]
            total -= weight
        }
        return widths
    }
}

private struct TierPaint: View {
    let row: CodexTierRow
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let intensity = ["standard": 0.42, "fast": 0.72, "ultrafast": 1.0][row.tier.tier]
            let color = intensity.map { tint.opacity($0) } ?? .white.opacity(0.3)
            let rect = CGRect(origin: .zero, size: size)
            guard row.tier.long_context, intensity != nil else {
                context.fill(Path(rect), with: .color(color))
                return
            }
            // A 45° stripe crosses the horizontal axis every 3.2 * sqrt(2) pt.
            let step = 1.6 * CGFloat(2).squareRoot()
            var stripes = Path()
            for x in stride(from: -size.height, to: size.width + step, by: step * 2) {
                stripes.move(to: CGPoint(x: x, y: size.height))
                stripes.addLine(to: CGPoint(x: x + step, y: size.height))
                stripes.addLine(to: CGPoint(x: x + size.height + step, y: 0))
                stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                stripes.closeSubpath()
            }
            context.fill(Path(rect), with: .color(color.opacity(0.28)))
            context.fill(stripes, with: .color(color.opacity(0.9)))
        }
        .accessibilityHidden(true)
    }
}

private struct TierName: View {
    let row: CodexTierRow
    let tint: Color
    var body: some View {
        HStack(spacing: 0) {
            TierPaint(row: row, tint: tint)
                .frame(width: 7, height: 7).clipShape(RoundedRectangle(cornerRadius: 2))
                .padding(.trailing, 6)
            Text(row.speed)
                .font(.system(size: Theme.fontSize(10), weight: .medium))
                .foregroundStyle(Theme.tPrimary).layoutPriority(1)
            if row.tier.long_context {
                Text(row.context).font(.system(size: Theme.fontSize(10)))
                    .foregroundStyle(.white.opacity(0.72)).padding(.leading, 4)
            }
        }
        .lineLimit(1)
    }
}

private struct CodexTierButton<Label: View>: View {
    let group: CodexTierGroup
    let row: CodexTierRow
    let presenter: CodexRatePresenter
    @ViewBuilder let label: () -> Label
    @FocusState private var focused: Bool

    var body: some View {
        Button { presenter.toggle(row.id) } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .focused($focused)
            .onChange(of: focused) { presenter.focus(row.id, $0) }
            .onHover { presenter.hover(row.id, $0) }
            .onDisappear { presenter.disappear(row.id) }
            .anchorPreference(key: CodexTierAnchors.self, value: .bounds) {
                [row.id: .init(bounds: $0, group: group)]
            }
            .accessibilityLabel(Text([row.label, row.requests, row.cost].joined(separator: ", ")))
            .accessibilityHint(Text(row.hint))
    }
}

struct CodexTierChip: View {
    let group: CodexTierGroup
    let tint: Color
    @ObservedObject var presenter: CodexRatePresenter

    var body: some View {
        let row = group.rows[0]
        let active = presenter.active == row.id
        CodexTierButton(group: group, row: row, presenter: presenter) {
            HStack(spacing: 4) {
                Text(row.label).font(.system(size: Theme.fontSize(9.5), weight: .medium))
                    .foregroundStyle(Theme.tPrimary).lineLimit(1)
                if row.tier.requests > 0 { Text(row.requests).fixedSize() }
                if row.estimated { Text("≈").opacity(0.75).fixedSize() }
            }
            .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
            .foregroundStyle(tint)
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(Capsule().fill(tint.opacity(active ? 0.24 : 0.12)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
            .animation(.easeOut(duration: 0.1), value: active)
        }
    }
}

struct CodexTierLedger: View {
    let group: CodexTierGroup
    let tint: Color
    @ObservedObject var presenter: CodexRatePresenter

    private var bar: some View {
        let segments = group.rows.filter { $0.tier.requests > 0 }
        let highlight = group.rows.contains { $0.id == presenter.active }
        return GeometryReader { proxy in
            let widths = CodexTierGroup.widths(counts: segments.map { $0.tier.requests }, width: proxy.size.width)
            HStack(spacing: 2) {
                ForEach(Array(segments.enumerated()), id: \.element.id) { ordinal, row in
                    TierPaint(row: row, tint: tint)
                        .frame(width: widths[ordinal], height: 5)
                        .clipShape(Capsule())
                        .opacity(highlight && row.id != presenter.active ? 0.35 : 1)
                        .animation(.easeOut(duration: 0.12), value: presenter.active)
                        .padding(.vertical, 3).contentShape(Rectangle())
                        .onHover { presenter.hover(row.id, $0) }
                }
            }
        }
        .frame(height: 11).padding(.bottom, 1)
        .accessibilityHidden(true)
    }

    var body: some View {
        let costFont = Font.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced)
        let widest = group.rows.map(\.cost).max { $0.count < $1.count } ?? ""
        VStack(alignment: .leading, spacing: 0) {
            bar
            ForEach(group.rows) { row in
                let active = presenter.active == row.id
                CodexTierButton(group: group, row: row, presenter: presenter) {
                    HStack(spacing: 0) {
                        TierName(row: row, tint: tint)
                        Spacer(minLength: 4)
                        Text(row.requests)
                            .font(.system(size: Theme.fontSize(9.5), design: .monospaced))
                            .foregroundStyle(.white.opacity(0.72)).fixedSize()
                        Text(widest).hidden().overlay(alignment: .trailing) { Text(row.cost).fixedSize() }
                            .font(costFont).foregroundStyle(Theme.tPrimary).fixedSize()
                            .padding(.leading, 8)
                    }
                    .frame(minHeight: Theme.fontSize(15))
                    .background {
                        RoundedRectangle(cornerRadius: 5).fill(.white.opacity(active ? 0.075 : 0))
                            .padding(.horizontal, -5)
                            .animation(.easeOut(duration: 0.1), value: active)
                    }
                }
            }
        }
    }
}

/// Read-only content. The panel that hosts it never participates in hit testing.
struct CodexRateCard: View {
    static let width: CGFloat = 288
    static let surface = Color(red: 39/255, green: 42/255, blue: 51/255)
    let group: CodexTierGroup
    let current: CodexTierRow
    var tint: Color = Theme.codex

    private var rateWidths: [CGFloat] {
        let font = NSFont.monospacedSystemFont(ofSize: Theme.fontSize(10), weight: .semibold)
        let titleFont = NSFont.systemFont(ofSize: Theme.fontSize(9.5))
        let columns: [(String, CGFloat, KeyPath<CodexServiceTier, Double>)] = [
            (L("输入"), 32, \.pin), (L("输出"), 34, \.pout), (L("缓存输入"), 38, \.pcr)
        ]
        return columns.map { title, minimum, key in
            let values = group.rows.map { row in
                (row.unit(row.tier[keyPath: key]) as NSString).size(withAttributes: [.font: font]).width
            }
            let label = (title as NSString).size(withAttributes: [.font: titleFont]).width
            return max(minimum, ceil(label), ceil(values.max() ?? 0))
        }
    }

    var body: some View {
        let widths = rateWidths
        let caption = Font.system(size: Theme.fontSize(9.5))
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.data(group.name)).foregroundStyle(Theme.tPrimary)
                    .font(.system(size: Theme.fontSize(11), weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Text(L("每百万 token 的美元单价")).font(caption).foregroundStyle(Theme.tTertiary)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Text(L("输入")).frame(width: widths[0], alignment: .trailing)
                Text(L("输出")).frame(width: widths[1], alignment: .trailing)
                Text(L("缓存输入")).frame(width: widths[2], alignment: .trailing)
            }
            .font(caption).lineLimit(1).foregroundStyle(Theme.tTertiary)
            .padding(.horizontal, 5).frame(minHeight: Theme.fontSize(14)).padding(.top, 5)
            ForEach(group.rows) { row in
                let selected = row.id == current.id
                HStack(spacing: 6) {
                    TierName(row: row, tint: tint).frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.unit(row.tier.pin)).frame(width: widths[0], alignment: .trailing)
                    Text(row.unit(row.tier.pout)).frame(width: widths[1], alignment: .trailing)
                    Text(row.unit(row.tier.pcr)).frame(width: widths[2], alignment: .trailing)
                }
                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                .foregroundStyle(tint).lineLimit(1)
                .padding(.horizontal, 5).frame(minHeight: Theme.fontSize(17))
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(.white.opacity(selected && group.rows.count > 1 ? 0.075 : 0)))
                .opacity(selected ? 1 : 0.68)
            }
            Rectangle().fill(.white.opacity(0.068)).frame(height: 1)
                .padding(.top, 7).padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.share(current)).foregroundStyle(Theme.tSecondary)
                ForEach(current.notes, id: \.self) { Text($0).foregroundStyle(Theme.tTertiary) }
            }
            .font(caption).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 10).padding(.horizontal, 11).padding(.bottom, 9)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 10).fill(Self.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .overlay(RoundedRectangle(cornerRadius: 10.5).stroke(.black.opacity(0.55), lineWidth: 0.5).padding(-0.25))
        .environment(\.colorScheme, .dark)
    }
}
