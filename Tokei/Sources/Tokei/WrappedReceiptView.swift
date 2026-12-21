import SwiftUI
import AppKit

/// Look of the year-end receipt. The slip is always light paper with black ink, whatever the
/// app's appearance, so that the picture a user saves is the picture they saw.
enum ReceiptStyle {
    static let size = CGSize(width: 360, height: 640)
    static let paper = Color(red: 0.965, green: 0.961, blue: 0.941)
    static let paperEdge = Color(red: 0.910, green: 0.902, blue: 0.875)
    static let ink = Color(red: 0.106, green: 0.106, blue: 0.106)
    static let pen = Color(red: 0.114, green: 0.247, blue: 0.733)
    static let stamp = Color(red: 0.784, green: 0.196, blue: 0.118)
    static let ring = Color(red: 0.47, green: 0.28, blue: 0.12)
    static let desk = Color(red: 0.094, green: 0.094, blue: 0.106)

    /// The name printed on the receipt. The Chinese name is added only in Chinese.
    static var brand: String {
        L10n.isChinese ? "TOKEI 知度" : "TOKEI" // l10n-ignore
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// A handwriting face that ships with macOS for the current language. Some are optional
    /// downloads, so the first one installed wins and a rounded italic stands in when none is.
    static func pen(_ size: CGFloat) -> Font {
        let candidates: [(name: String, scale: CGFloat)]
        switch AppLanguage.current {
        case .zh: candidates = [("HannotateSC-W7", 0.82), ("HannotateSC-W5", 0.82), ("HanziPenSC-W5", 0.82), ("STKaitiSC-Bold", 0.86)]
        case .zhHant, .zhHK: candidates = [("HannotateTC-W7", 0.82), ("HannotateTC-W5", 0.82),
                                           ("HanziPenTC-W5", 0.82), ("STKaitiTC-Bold", 0.86)]
        case .ja: candidates = [("Klee-Demibold", 0.8), ("Klee-Medium", 0.8), ("HannotateSC-W5", 0.82)]
        case .ko: candidates = [("NanumPen", 1.15)]
        default: candidates = []
        }
        let latin: [(name: String, scale: CGFloat)] = [("BradleyHandITCTT-Bold", 0.9), ("Noteworthy-Bold", 0.8), ("MarkerFelt-Thin", 0.85)]
        for candidate in candidates + latin where NSFont(name: candidate.name, size: size) != nil {
            return .custom(candidate.name, fixedSize: size * candidate.scale)
        }
        return .system(size: size * 0.8, weight: .semibold, design: .rounded).italic()
    }

    static func money(_ value: Double, cny: Bool = false) -> String {
        let symbol = cny ? "CN¥" : "US$"
        if value > 0, value < 0.005 { return "<" + symbol + "0.01" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return symbol + (formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value))
    }

    /// "2026-07-21" as a short month and day in the app's language, e.g. "Jul 21".
    static func day(_ iso: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: iso) else { return iso }
        let formatter = DateFormatter()
        switch AppLanguage.current {
        case .zh: formatter.locale = Locale(identifier: "zh_CN")
        case .zhHant: formatter.locale = Locale(identifier: "zh_Hant")
        case .zhHK: formatter.locale = Locale(identifier: "zh_HK")
        case .fr: formatter.locale = Locale(identifier: "fr_FR")
        case .ja: formatter.locale = Locale(identifier: "ja_JP")
        case .ko: formatter.locale = Locale(identifier: "ko_KR")
        default: formatter.locale = Locale(identifier: "en_US")
        }
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }
}

/// The torn edge: a row of teeth cut into the top and bottom of the slip.
struct ReceiptEdge: Shape {
    var tooth: CGFloat = 12
    var depth: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = max(1, Int((rect.width / tooth).rounded()))
        let width = rect.width / CGFloat(count)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + depth))
        for i in 0..<count {
            let x = rect.minX + CGFloat(i) * width
            path.addLine(to: CGPoint(x: x + width / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: x + width, y: rect.minY + depth))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - depth))
        for i in (0..<count).reversed() {
            let x = rect.minX + CGFloat(i) * width
            path.addLine(to: CGPoint(x: x + width / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY - depth))
        }
        path.closeSubpath()
        return path
    }
}

private struct ReceiptLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// Paper with the faint horizontal banding of a thermal printer and slightly darker sides.
private struct ReceiptPaper: View {
    var body: some View {
        LinearGradient(stops: [.init(color: ReceiptStyle.paperEdge, location: 0),
                               .init(color: ReceiptStyle.paper, location: 0.1),
                               .init(color: ReceiptStyle.paper, location: 0.9),
                               .init(color: ReceiptStyle.paperEdge, location: 1)],
                       startPoint: .leading, endPoint: .trailing)
            .overlay(
                Canvas { context, size in
                    var y: CGFloat = 0
                    while y < size.height {
                        context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                     with: .color(.black.opacity(0.022)))
                        y += 3
                    }
                }
            )
    }
}

private struct ReceiptBarcode: View {
    var body: some View {
        Canvas { context, size in
            // Bar and gap widths, repeated. Decorative: it encodes nothing.
            let pattern: [(bar: CGFloat, gap: CGFloat)] = [(2, 3), (1, 4), (3, 2), (1, 2), (2, 4), (3, 3)]
            var x: CGFloat = 0
            var i = 0
            while x < size.width {
                let step = pattern[i % pattern.count]
                context.fill(Path(CGRect(x: x, y: 0, width: min(step.bar, size.width - x), height: size.height)),
                             with: .color(ReceiptStyle.ink))
                x += step.bar + step.gap
                i += 1
            }
        }
        .frame(height: 28)
        .accessibilityHidden(true)
    }
}

/// One slip of the year-end receipt, drawn at a fixed 360 x 640 so it can be saved as an image.
struct WrappedReceiptSlideView: View {
    let slide: WrappedStorySlide
    let data: WrappedStoryData
    /// 1-based position of this slip and how many there are, printed in the corner.
    let number: Int
    let count: Int
    /// Replace project names with "Project A", "Project B"...
    var hideProjects = false
    /// What shows through the torn edge.
    var desk: Color = ReceiptStyle.desk
    /// The slips that share this paper, in order. When set, the part under the header is drawn
    /// as one continuous roll holding all of them, positioned at `slide`; changing `slide`
    /// inside an animation then feeds the roll, however many slips it has to pass. Because the
    /// slips sit one after another on the roll, they can never be drawn on top of each other,
    /// even when the page changes again mid-feed. Nil for a still image of one slip.
    var roll: [WrappedStorySlide]? = nil
    /// How the roll moves when `slide` changes. It is applied to the roll alone, so nothing else
    /// on screen (the progress bar, the paging buttons) is animated along with the paper.
    var feed: Animation? = nil
    /// Draws only the printed strip under the header. Used for the slips on the roll.
    var stripOnly = false

    private var w: WrappedData { data.wrapped }

    @ViewBuilder
    var body: some View {
        if stripOnly { strip } else { slip }
    }

    /// Everything below the header: the figures, the remarks and the footer.
    private var strip: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
            Spacer(minLength: 0)
            footer
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            if slide == .tokens, data.coffeeNote != nil {
                Circle().stroke(ReceiptStyle.ring.opacity(0.15), lineWidth: 5)
                    .frame(width: 78, height: 78)
                    .padding(.trailing, 18).padding(.bottom, 132)
                    .accessibilityHidden(true)
            }
        }
    }

    private var slip: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The header stays where it is; only the page number in it changes.
            header.padding(.horizontal, 24)
            // The roll is clipped here, so while it feeds it passes under the header's rule
            // and reaches the bottom edge of the slip.
            GeometryReader { proxy in
                let slides = roll ?? [slide]
                let position = slides.firstIndex(of: slide) ?? 0
                VStack(spacing: 0) {
                    ForEach(slides) { item in
                        WrappedReceiptSlideView(slide: item, data: data, number: number, count: count,
                                                hideProjects: hideProjects, stripOnly: true)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            // Each slip keeps to its own stretch of the roll.
                            .clipped()
                            .accessibilityHidden(item != slide)
                    }
                }
                .offset(y: -CGFloat(position) * proxy.size.height)
                .animation(feed, value: position)
            }
            .clipped()
        }
        .font(ReceiptStyle.mono(12.5))
        .foregroundColor(ReceiptStyle.ink)
        .padding(.top, 30)
        .frame(width: ReceiptStyle.size.width, height: ReceiptStyle.size.height, alignment: .topLeading)
        .background(ReceiptPaper())
        .clipShape(ReceiptEdge())
        .background(desk)
        .environment(\.colorScheme, .light)
    }

    // MARK: - Shared pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(ReceiptStyle.brand).font(ReceiptStyle.mono(17, .heavy))
                Spacer()
                Text("\(String(data.year)) · \(number)/\(count)")
            }
            Text(L("AI 编程用量计 · 年度小票").uppercased()).font(ReceiptStyle.mono(10.5))
            rule
        }
    }

    private var footer: some View {
        VStack(spacing: 7) {
            if data.includesCopilot {
                Text("GitHub Copilot · " + L("仅输出"))
                    .font(ReceiptStyle.mono(10, .bold))
            }
            Text(data.footer(for: slide).uppercased())
                .font(ReceiptStyle.mono(10.5)).lineLimit(1).minimumScaleFactor(0.7)
            ReceiptBarcode()
            Text("tokei.lanshuagent.com").font(ReceiptStyle.mono(10.5))
        }
        .frame(maxWidth: .infinity)
    }

    private var rule: some View {
        ReceiptLine().stroke(ReceiptStyle.ink, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            .frame(height: 1).padding(.vertical, 11)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased()).font(ReceiptStyle.mono(12.5, .bold))
    }

    private func big(_ text: String, size: CGFloat = 92) -> some View {
        Text(text).font(ReceiptStyle.mono(size, .heavy)).tracking(-2)
            .lineLimit(1).minimumScaleFactor(0.3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }

    /// A printed line item: label, dotted leader, value.
    /// `upper` and `upperValue` are off for names that must keep their case (projects, models).
    /// `squeezeValue` lets a long value shrink so the label stays whole; `rigidLabel` keeps the
    /// label at full size so `ViewThatFits` can tell when the row is too wide.
    private func row(_ name: String, _ value: String, bold: Bool = false, circled: Bool = false,
                     upper: Bool = true, upperValue: Bool = true, squeezeValue: Bool = false,
                     rigidLabel: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(upper ? name.uppercased() : name).lineLimit(1).truncationMode(.tail)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: squeezeValue || rigidLabel, vertical: false)
            ReceiptLine().stroke(ReceiptStyle.ink, style: StrokeStyle(lineWidth: 1, dash: [1, 2]))
                .frame(height: 1).frame(minWidth: 12)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
            Text(upperValue ? value.uppercased() : value).lineLimit(1)
                .minimumScaleFactor(squeezeValue ? 0.55 : 1)
                .fixedSize(horizontal: !squeezeValue, vertical: false)
                .layoutPriority(squeezeValue ? 1 : 0)
                .padding(.horizontal, circled ? 6 : 0)
                .overlay {
                    if circled {
                        Ellipse().stroke(ReceiptStyle.pen, lineWidth: 2)
                            .padding(.vertical, -2).rotationEffect(.degrees(-3))
                    }
                }
        }
        .font(ReceiptStyle.mono(12.5, bold ? .bold : .regular))
        .frame(height: 19)
    }

    private func total(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name.uppercased())
            Spacer()
            Text(value)
        }
        .font(ReceiptStyle.mono(20, .heavy))
        .lineLimit(1).minimumScaleFactor(0.6)
    }

    @ViewBuilder
    private var estimate: some View {
        if w.total_cost > 0 || (w.cost_cny ?? 0) > 0 {
            let amounts = [w.total_cost > 0 ? ReceiptStyle.money(w.total_cost) : nil,
                           w.cost_cny.flatMap { $0 > 0 ? ReceiptStyle.money($0, cny: true) : nil }]
            total(L("合计"), amounts.compactMap { $0 }.joined(separator: " + "))
            Text(L("按 API 价格估算").uppercased()).font(ReceiptStyle.mono(11))
        }
    }

    @ViewBuilder
    private func coverage(_ tokens: Int) -> some View {
        if tokens < w.total_tokens {
            Text(L("明细覆盖 %@ 的 token", WrappedStoryData.percentText(WrappedStoryData.percent(tokens, of: w.total_tokens))))
                .font(ReceiptStyle.mono(11, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func pen(_ text: String?, trailing: Bool = false) -> some View {
        if let text {
            Text(text).font(ReceiptStyle.pen(23)).foregroundColor(ReceiptStyle.pen)
                .lineLimit(2).minimumScaleFactor(0.75).lineSpacing(-2)
                .multilineTextAlignment(trailing ? .trailing : .leading)
                .fixedSize(horizontal: false, vertical: true)
                .rotationEffect(.degrees(-2.5), anchor: trailing ? .trailing : .leading)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
                .padding(.top, 9).padding(.bottom, 5)
        }
    }

    private func stamp(_ text: String) -> some View {
        Text(text.uppercased()).font(ReceiptStyle.mono(13, .heavy)).tracking(2)
            .foregroundColor(ReceiptStyle.stamp)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .overlay(Rectangle().stroke(ReceiptStyle.stamp, lineWidth: 2))
            .rotationEffect(.degrees(-8))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 8).padding(.trailing, 4)
    }

    /// A share row with a bar under it, as on the tools slip.
    private func shareRow(_ item: WrappedStoryShare, largest: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            row(item.name, "\(Fmt.human(item.tokens)) \(WrappedStoryData.percentText(item.share))")
            GeometryReader { proxy in
                // Bars are drawn relative to the largest share so the leader spans the slip.
                Rectangle().fill(ReceiptStyle.ink)
                    .frame(width: max(3, proxy.size.width * CGFloat(item.share / max(largest, 1))))
            }
            .frame(height: 6)
        }
    }

    // MARK: - Slips

    @ViewBuilder
    private var content: some View {
        switch slide {
        case .cover: cover
        case .tokens: tokens
        case .tools: tools
        case .models: models
        case .rhythm: rhythm
        case .days: days
        case .projects: projects
        case .achievements: achievements
        case .summary: summary
        }
    }

    private var cover: some View {
        VStack(alignment: .leading, spacing: 0) {
            big(String(data.year), size: 112).padding(.top, 8)
            Text(L("年度回顾").uppercased()).font(ReceiptStyle.mono(22, .heavy)).tracking(8).padding(.top, 10)
            Text(L("你这一年的 AI 编程账单"))
            rule.padding(.top, 8)
            row(L("期间"), "01/01 – 12/31")
            row(L("活跃天数"), "\(w.active_days) / \(data.daysInYear)")
            if data.toolCount > 0 { row(L("工具"), "\(data.toolCount)") }
            if let top = data.tools.first { row(L("收银员"), top.name.uppercased()) }
            pen(data.note(for: .cover))
            stamp(data.isClosed ? L("年度结清") : L("仍在计数"))
        }
    }

    private var tokens: some View {
        VStack(alignment: .leading, spacing: 0) {
            label(L("今年烧掉的 token"))
            big(Fmt.human(w.total_tokens))
            rule.padding(.top, 4)
            if let split = data.split, !(data.includesCopilot && data.toolCount == 1) {
                row(L("输入"), WrappedStoryData.percentText(split.input))
                row(L("输出"), WrappedStoryData.percentText(split.output))
                row(L("缓存读取"), WrappedStoryData.percentText(split.cacheRead), circled: split.cacheRead >= 50)
                row(L("缓存写入"), WrappedStoryData.percentText(split.cacheWrite))
                if data.splitTokens < w.total_tokens { coverage(data.splitTokens) }
                else { pen(data.note(for: .tokens), trailing: true) }
                rule
            }
            estimate
            if data.copiesOfWarAndPeace >= 1 {
                Text(L("≈ %@ 字，约 %@ 部《战争与和平》", Fmt.human(Int(data.words)),
                       WrappedStoryData.grouped(data.copiesOfWarAndPeace)).uppercased())
                    .font(ReceiptStyle.mono(11)).lineLimit(1).minimumScaleFactor(0.7)
            }
            if w.total_cost > 0 { pen(data.coffeeNote) }
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 0) {
            label(L("年度最常用工具"))
            big(data.tools.first?.name.uppercased() ?? "-", size: 42).padding(.top, 2)
            rule.padding(.top, 4)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(data.tools) { item in shareRow(item, largest: data.tools.map(\.share).max() ?? 100) }
            }
            pen(data.note(for: .tools))
            coverage(data.toolTokens)
            rule
            row(L("工具"), "\(data.toolCount)")
        }
    }

    /// Which models did the work. Model names keep their own spelling and case.
    private var models: some View {
        let rows = data.modelRows { L("另外 %@ 个", $0) }
        let listed = data.modelsListed
        let largest = rows.map(\.share).max() ?? 100
        return VStack(alignment: .leading, spacing: 0) {
            label(L("本命模型"))
            big(L10n.data(data.models.first?.name ?? "-"), size: 56).padding(.top, 2)
            rule.padding(.top, 4)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 3) {
                        row(L10n.data(item.name),
                            "\(Fmt.human(item.tokens)) \(WrappedStoryData.percentText(item.share))",
                            bold: index == 0, upper: index >= listed)
                        GeometryReader { proxy in
                            Rectangle().fill(ReceiptStyle.ink)
                                .frame(width: max(3, proxy.size.width * CGFloat(item.share / max(largest, 1))))
                        }
                        .frame(height: 6)
                    }
                }
            }
            if data.modelTokens < w.total_tokens { coverage(data.modelTokens) }
            else { pen(data.note(for: .models, displayModel: L10n.data)) }
            rule
            row(L("模型数"), "\(data.models.count)")
            if let usd = data.costliestModel, let cny = data.costliestCNYModel {
                label(L("账单最高")).padding(.top, 3)
                row(L10n.data(usd.name), ReceiptStyle.money(usd.cost), circled: true, upper: false)
                row(L10n.data(cny.name), ReceiptStyle.money(cny.cost, cny: true), circled: true, upper: false)
            } else if let costliest = data.costliestModel ?? data.costliestCNYModel {
                row(L("账单最高"), L10n.data(costliest.name), bold: true, upperValue: false, squeezeValue: true)
                row(L("金额"), ReceiptStyle.money(costliest.cost, cny: data.costliestModel == nil), circled: true)
            }
            if data.costliestModel != nil || data.costliestCNYModel != nil {
                Text(L("按 API 价格估算").uppercased()).font(ReceiptStyle.mono(10))
            }
        }
    }

    private var rhythm: some View {
        let peak = data.peakHour ?? 0
        let most = CGFloat(max(w.hours.max() ?? 1, 1))
        return VStack(alignment: .leading, spacing: 0) {
            label(L("高峰时段"))
            big(WrappedStoryData.hourText(peak))
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<24, id: \.self) { hour in
                    let value = hour < w.hours.count ? CGFloat(w.hours[hour]) : 0
                    Rectangle().fill(hour == peak ? ReceiptStyle.stamp : ReceiptStyle.ink)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(2, 84 * value / most))
                }
            }
            .frame(height: 84, alignment: .bottom).padding(.top, 14)
            HStack {
                ForEach(["00", "06", "12", "18", "23"], id: \.self) { tick in
                    Text(tick)
                    if tick != "23" { Spacer() }
                }
            }
            .font(ReceiptStyle.mono(10.5)).padding(.top, 4)
            pen(data.note(for: .rhythm))
            rule
            if let weekday = data.busiestWeekday { row(L("最忙的星期"), data.weekdayName(weekday)) }
            if let weekend = data.weekendShare { row(L("周末占比"), WrappedStoryData.percentText(weekend)) }
            row(L("凌晨占比"), WrappedStoryData.percentText(w.night_share))
        }
    }

    private var days: some View {
        let peaks = Array((w.peak_days ?? []).prefix(3))
        return VStack(alignment: .leading, spacing: 0) {
            label(L("最猛的一天"))
            big(ReceiptStyle.day(peaks.first?.date ?? "").uppercased(), size: 80)
            rule.padding(.top, 4)
            ForEach(Array(peaks.enumerated()), id: \.element.date) { index, peak in
                row("\(index + 1). \(ReceiptStyle.day(peak.date))", Fmt.human(peak.tokens), bold: index == 0)
            }
            if let first = peaks.first { pen(data.biggestDayNote(date: ReceiptStyle.day(first.date))) }
            rule
            row(L("最长连续"), WrappedStoryData.dayCount(w.streak_max), circled: w.streak_max >= 7)
            if !data.isClosed, w.streak_cur > 0 { row(L("当前连续"), WrappedStoryData.dayCount(w.streak_cur)) }
            pen(data.streakNote, trailing: true)
        }
    }

    private var projects: some View {
        let rows = data.projectRows { L("另外 %@ 个", $0) }
        let listed = data.projectsListed
        func name(_ index: Int) -> String {
            guard index < listed else { return rows[index].name }
            return hideProjects ? L("匿名项目 %@", String(UnicodeScalar(UInt8(65 + index)))) : rows[index].name
        }
        return VStack(alignment: .leading, spacing: 0) {
            label(L("头号项目"))
            big(rows.isEmpty ? "-" : name(0), size: 80)
            rule.padding(.top, 4)
            ForEach(Array(rows.enumerated()), id: \.offset) { index, item in
                row(name(index), "\(Fmt.human(item.tokens)) \(WrappedStoryData.percentText(item.share))",
                    bold: index == 0, upper: index >= listed || hideProjects)
            }
            pen(data.note(for: .projects, hideProjects: hideProjects))
            if let tokens = w.project_tokens { coverage(tokens) }
            rule
            row(L("项目数"), "\(data.projectCount)")
            if w.max_projs_day > 0 { row(L("单日最多项目"), "\(w.max_projs_day)") }
        }
    }

    private var achievements: some View {
        let unlocked = w.achievements
        let compact = unlocked.count > 10
        return VStack(alignment: .leading, spacing: 0) {
            label(L("积分卡"))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(w.achievements.count)").font(ReceiptStyle.mono(compact ? 54 : 92, .heavy)).tracking(-2)
                Text("/ \(WrappedStoryData.achievementCategories)").font(ReceiptStyle.mono(20, .heavy))
                Text(L("已解锁成就").uppercased()).font(ReceiptStyle.mono(12.5, .bold))
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
            .padding(.top, 6)
            rule.padding(.top, 4)
            ForEach(unlocked) { item in
                // Descriptions run long in some languages: drop the leader and shrink them
                // before letting the badge name be cut.
                ViewThatFits(in: .horizontal) {
                    row("[X] " + L10n.data(item.title), item.displayDesc, bold: true, rigidLabel: true)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(("[X] " + L10n.data(item.title)).uppercased()).fixedSize()
                        Spacer(minLength: 0)
                        Text(item.displayDesc.uppercased()).lineLimit(1).minimumScaleFactor(0.5)
                    }
                    .font(ReceiptStyle.mono(12.5, .bold))
                    .frame(height: 19)
                }
            }
            pen(data.note(for: .achievements))
            if w.achievements.count >= 5 && !compact { stamp(L("VIP 会员")) }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("我的 %@ 年度回顾", String(data.year)).uppercased())
                .font(ReceiptStyle.mono(32, .heavy)).tracking(-1)
                .lineLimit(1).minimumScaleFactor(0.5)
            rule
            row(L("token 总量"), Fmt.human(w.total_tokens), bold: true)
            row(L("活跃天数"), "\(w.active_days)", bold: true)
            row(L("最长连续"), WrappedStoryData.dayCount(w.streak_max), bold: true)
            if let peak = data.peakHour { row(L("高峰时段"), WrappedStoryData.hourText(peak), bold: true) }
            if let top = data.tools.first { row(L("年度最常用工具"), top.name.uppercased(), bold: true) }
            if data.modelTokens >= w.total_tokens, let model = data.models.first?.name {
                row(L("本命模型"), L10n.data(model), bold: true, upperValue: false, squeezeValue: true)
            }
            if !w.achievements.isEmpty {
                row(L("成就"), "\(w.achievements.count) / \(WrappedStoryData.achievementCategories)", bold: true)
            }
            if w.total_cost > 0 || (w.cost_cny ?? 0) > 0 {
                rule
                estimate
            }
            rule
            pen(data.note(for: .summary))
            stamp(L("以 token 付讫"))
        }
    }
}
