import SwiftUI

/// Look of the year-end receipt. The slip is always light paper with dark ink, whatever the
/// app's appearance, so that the picture a user saves is the picture they saw.
enum ReceiptStyle {
    /// The 9:16 slip, which is also the size shown in the panel.
    static let size = CGSize(width: 360, height: 640)

    static func size(_ format: WrappedReceiptFormat) -> CGSize {
        CGSize(width: format.width, height: format.height)
    }
    static let paper = Color(red: 1, green: 0.973, blue: 0.908)
    static let paperEdge = Color(red: 0.963, green: 0.922, blue: 0.843)
    static let ink = Color(red: 0.063, green: 0.106, blue: 0.224)
    static let pen = Color(red: 0.048, green: 0.22, blue: 0.658)
    static let stamp = Color(red: 0.831, green: 0.232, blue: 0.078)
    static let sun = Color(red: 1, green: 0.405, blue: 0.16)
    static let ring = Color(red: 0.47, green: 0.28, blue: 0.12)
    static let desk = Color(red: 0.094, green: 0.094, blue: 0.106)

    /// The name printed on the receipt. The Chinese name is added only in Chinese.
    static var brand: String {
        L10n.isChinese ? "TOKEI 知度" : "TOKEI" // l10n-ignore
    }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    /// Looking up an optional typeface by name can block on the system's
    /// font download dialog during both preview and offscreen export.
    static func pen(_ size: CGFloat) -> Font {
        .system(size: size * 0.73, weight: .semibold, design: .rounded)
    }

    /// Every amount in Wrapped is in US dollars with an explicit prefix, whatever the app's
    /// language or the Mac's region.
    static func money(_ value: Double) -> String { WrappedStoryData.usd(value) }

    /// The app language's own locale for dates. It follows the language chosen in Tokei, not
    /// the system region, and never affects currency.
    static var locale: Locale {
        switch AppLanguage.current {
        case .zh: return Locale(identifier: "zh_CN")
        case .zhHant: return Locale(identifier: "zh_Hant")
        case .zhHK: return Locale(identifier: "zh_HK")
        case .fr: return Locale(identifier: "fr_FR")
        case .ja: return Locale(identifier: "ja_JP")
        case .ko: return Locale(identifier: "ko_KR")
        default: return Locale(identifier: "en_US")
        }
    }

    /// "2026-07-21" as a short month and day in the app's language, e.g. "Jul 21".
    static func day(_ iso: String) -> String {
        let parser = DateFormatter()
        parser.calendar = Calendar(identifier: .gregorian)
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: iso) else { return iso }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }

    /// 1...12 as the month's name in the app's language, e.g. "November".
    static func month(_ number: Int) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = locale
        let names = formatter.standaloneMonthSymbols ?? []
        return (1...names.count).contains(number) ? names[number - 1] : String(number)
    }

    /// How the app spells the story's numbers, dates and names.
    static var text: WrappedStoryText {
        WrappedStoryText(tokens: Fmt.human, day: day, month: month, model: L10n.data,
                         badgeTitle: WrappedAchievement.displayTitle, badgeDetail: { $0.displayDesc })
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
                                     with: .color(.black.opacity(0.014)))
                        y += 3
                    }
                }
            )
    }
}

/// Sunrise over the same blue water as the opening poster, printed in two inks.
private struct ReceiptSun: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 44, y: size.height / 32)
            var sun = Path()
            sun.addArc(center: .init(x: 22, y: 16), radius: 15, startAngle: .degrees(180),
                       endAngle: .degrees(360), clockwise: false)
            ctx.fill(sun, with: .color(ReceiptStyle.sun))
            for y in stride(from: 18.0, through: 29, by: 5) {
                var wave = Path()
                wave.move(to: .init(x: 1, y: y))
                wave.addCurve(to: .init(x: 43, y: y), control1: .init(x: 15, y: y + 5),
                              control2: .init(x: 29, y: y - 5))
                ctx.stroke(wave, with: .color(ReceiptStyle.pen), lineWidth: 2.6)
            }
        }
        .accessibilityHidden(true)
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
        .accessibilityHidden(true)
    }
}

/// Sizes that change between the 9:16 and the 4:5 picture. The 4:5 one is shorter, so it sets
/// smaller type, shows fewer supporting rows and drops the second block before anything is
/// squeezed or cut.
private struct ReceiptMetrics {
    let format: WrappedReceiptFormat
    var continuous = false
    var compact: Bool { !continuous && format == .feed }
    var topPadding: CGFloat { compact ? 20 : 30 }
    var bottomPadding: CGFloat { compact ? 14 : 24 }
    var rulePadding: CGFloat { continuous ? 6 : (compact ? 7 : 10) }
    var heroScale: CGFloat { continuous ? 0.76 : (compact ? 0.62 : 1) }
    var rowHeight: CGFloat { compact ? 18 : 21 }
    var penSize: CGFloat { compact ? 18 : 20 }
    var barcodeHeight: CGFloat { compact ? 12 : 22 }
    var footerSpacing: CGFloat { compact ? 4 : 7 }

    func chartHeight(_ page: WrappedReceiptPage, level: Int, priced: Bool) -> CGFloat {
        if continuous { return 57 }
        let normal: CGFloat = compact ? 36 : 78
        guard page.slide == .cover else { return normal }
        let target: CGFloat = priced ? (compact ? 27 : 50) : normal
        return max(20, target - CGFloat(max(0, level - 1)) * 12)
    }

    /// How many primary rows fit. Only the list of badges says how many were left out; on the
    /// other slips the rows are separate facts, least important last, and the tail is dropped.
    func rows(_ page: WrappedReceiptPage) -> Int {
        if continuous {
            return page.slide == .achievements ? min(page.rows.count, WrappedStoryData.achievementCategories) : page.rows.count
        }
        if page.slide == .achievements { return compact ? 7 : 13 }
        if page.slide == .models || page.slide == .tools { return 6 }
        if page.slide == .cover { return 5 }
        if compact { return page.chart == nil ? 5 : 3 }
        return 7
    }

    /// How many secondary rows are kept.
    func extra(_ page: WrappedReceiptPage) -> Int {
        if continuous { return page.extra.count }
        guard compact else { return 3 }
        guard page.chart == nil, page.stamp == nil, page.slide != .achievements else { return 0 }
        return page.rows.contains { $0.bar != nil } ? 1 : 2
    }

    func caveats(_ page: WrappedReceiptPage) -> Int { continuous ? page.caveats.count : (compact ? 2 : 4) }

    /// Levels of detail, fullest first: everything; one disclosure line; then one and two
    /// fewer supporting rows; then no second block; then the bare receipt.
    static let levels = 6

    func rows(_ page: WrappedReceiptPage, level: Int) -> Int {
        // Keep the exact total and all accounting boundaries on the cover.
        if page.slide == .cover { return page.rows.count }
        return max(1, min(page.rows.count, rows(page)) - [0, 0, 1, 2, 0, 2][level])
    }

    func extra(_ page: WrappedReceiptPage, level: Int) -> Int { level >= 4 ? 0 : extra(page) }

    func caveats(_ page: WrappedReceiptPage, level: Int) -> Int {
        if page.slide == .cover { return page.caveats.count }
        return level == 0 ? caveats(page) : (level == 5 ? 0 : 1)
    }

    func stamp(_ page: WrappedReceiptPage, level: Int) -> Bool {
        // Drop the decorative stamp before losing any totals on the short format.
        if page.slide == .cover { return level == 0 && (!compact || page.rows.count <= 4) }
        return compact ? level == 0 && page.rows.count <= 4 : level < 5
    }
}

/// One slip of the year-end receipt, drawn at a fixed size so it can be saved as an image:
/// 360 x 640 points for the 9:16 picture, 360 x 450 for the 4:5 one.
struct WrappedReceiptSlideView: View {
    let slide: WrappedStorySlide
    let data: WrappedStoryData
    /// 1-based position of this slip and how many there are, printed in the corner.
    let number: Int
    let count: Int
    /// What is left out of the picture, and its shape.
    var options = WrappedStoryOptions()
    /// The person's choices for the final receipt.
    var selection: WrappedSummarySelection? = nil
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
    /// One intrinsic-height receipt, independent of the selected single-card crop.
    var continuous = false
    /// Supplied only by the live viewer. Image, thumbnail and long receipt
    /// renderers only ever receive the privacy-filtered page.
    var localEstimate: AnnualEstimate? = nil

    private var metrics: ReceiptMetrics { ReceiptMetrics(format: options.format, continuous: continuous) }
    private var page: WrappedReceiptPage {
        data.page(for: slide, options: options, selection: selection, text: ReceiptStyle.text)
    }

    @ViewBuilder
    var body: some View {
        if continuous { longReceipt } else if stripOnly { strip } else { slip }
    }

    private var longReceipt: some View {
        let pages = data.slides(options).map {
            data.page(for: $0, options: options, selection: selection, text: ReceiptStyle.text)
        }
        return VStack(alignment: .leading, spacing: 0) {
            header
            ForEach(Array(pages.enumerated()), id: \.offset) { i, item in
                if i > 0 {
                    ReceiptLine().stroke(ReceiptStyle.ink.opacity(0.53),
                        style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
                        .frame(height: 1).padding(.vertical, 19)
                }
                content(item, level: 0, index: i + 1)
            }
            if let last = pages.last {
                rule.padding(.vertical, 12)
                footer(last)
            }
        }
        .font(ReceiptStyle.mono(12.5))
        .foregroundColor(ReceiptStyle.ink)
        .padding(24)
        .frame(width: ReceiptStyle.size.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(ReceiptPaper())
        .clipShape(ReceiptEdge())
        .background(desk)
        .environment(\.colorScheme, .light)
    }

    /// Everything below the header: the figures, the remarks and the footer.
    private var strip: some View {
        let page = self.page
        return VStack(alignment: .leading, spacing: 0) {
            // Text runs longer in some languages than in others. Try successively shorter
            // levels of detail and the fullest one that fits above the footer is printed, so
            // supporting lines are left out before anything is squeezed, cut or overlapped.
            ViewThatFits(in: .vertical) {
                ForEach(0..<ReceiptMetrics.levels, id: \.self) { level in content(page, level: level) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer(page)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, metrics.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .bottomTrailing) {
            if page.coffeeRing, !metrics.compact {
                Circle().stroke(ReceiptStyle.ring.opacity(0.15), lineWidth: 5)
                    .frame(width: 78, height: 78)
                    .padding(.trailing, 18).padding(.bottom, 132)
                    .accessibilityHidden(true)
            }
        }
    }

    private var slip: some View {
        let size = ReceiptStyle.size(options.format)
        return VStack(alignment: .leading, spacing: 0) {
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
                                                options: options, selection: selection, stripOnly: true,
                                                localEstimate: item == .cover ? localEstimate : nil)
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
        .padding(.top, metrics.topPadding)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(ReceiptPaper())
        .clipShape(ReceiptEdge())
        .background(desk)
        .environment(\.colorScheme, .light)
    }

    // MARK: - Shared pieces

    /// The year and the Tokei name are on every slip, so one shared alone still says what it is.
    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                ReceiptSun().frame(width: 43, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ReceiptStyle.brand).font(.system(size: 17, weight: .black, design: .rounded)).tracking(1)
                    Text(L("AI 编程用量计 · 年度小票")).font(ReceiptStyle.mono(10, .medium))
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                Spacer(minLength: 2)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(continuous ? String(data.year) : "\(data.year) · " + String(format: "%02d/%02d", number, count))
                        .font(ReceiptStyle.mono(12, .heavy))
                    Text(data.scopeLabel)
                        .font(ReceiptStyle.mono(10, .medium))
                }
                .fixedSize()
            }
            Rectangle().fill(ReceiptStyle.ink).frame(height: 1.5)
                .padding(.top, metrics.compact ? 7 : 13).padding(.bottom, metrics.compact ? 10 : 16)
        }
    }

    private func footer(_ page: WrappedReceiptPage) -> some View {
        VStack(spacing: metrics.footerSpacing) {
            if data.includesCopilot {
                Text("GitHub Copilot · " + L("仅输出"))
                    .font(ReceiptStyle.mono(10, .bold))
            }
            Text(page.footer.uppercased())
                .font(ReceiptStyle.mono(10.5)).lineLimit(1).minimumScaleFactor(0.7)
            ReceiptBarcode().frame(width: 216, height: metrics.barcodeHeight)
            Text("tokei.lanshuagent.com").font(ReceiptStyle.mono(10, .medium)).tracking(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var rule: some View {
        ReceiptLine().stroke(ReceiptStyle.ink.opacity(0.46), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            .frame(height: 1).padding(.vertical, metrics.rulePadding)
    }

    /// A printed line item: label, dotted leader, value. When the two do not fit side by side,
    /// the longer one gives way: a long value shrinks so the label stays whole, and a long name
    /// is cut so the figures stay readable.
    private func row(_ item: WrappedReceiptPage.Row) -> some View {
        let name = item.keepNameCase ? item.name : item.name.uppercased()
        let value = item.keepValueCase ? item.value : item.value.uppercased()
        let squeezeValue = value.count > name.count
        return VStack(alignment: .leading, spacing: 3) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name).lineLimit(1).fixedSize()
                    ReceiptLine().stroke(ReceiptStyle.ink.opacity(0.36), style: StrokeStyle(lineWidth: 1, dash: [1, 2]))
                        .frame(height: 1).frame(minWidth: 12)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                    circled(Text(value).lineLimit(1).fixedSize(), item.circled)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(name).lineLimit(1).truncationMode(.tail)
                        .minimumScaleFactor(squeezeValue ? 1 : 0.75)
                        .fixedSize(horizontal: squeezeValue, vertical: false)
                    Spacer(minLength: 0)
                    circled(Text(value).lineLimit(1).minimumScaleFactor(squeezeValue ? 0.5 : 1)
                        .fixedSize(horizontal: !squeezeValue, vertical: false), item.circled)
                        .layoutPriority(squeezeValue ? 0 : 1)
                }
            }
            .font(ReceiptStyle.mono(metrics.compact ? 12 : 13, item.bold ? .bold : .medium))
            .frame(height: metrics.rowHeight)
            if let bar = item.bar {
                GeometryReader { proxy in
                    // Bars are drawn relative to the largest share so the leader spans the slip.
                    Capsule().fill(bar >= 1 ? ReceiptStyle.pen : ReceiptStyle.pen.opacity(0.62))
                        .frame(width: max(3, proxy.size.width * CGFloat(min(max(bar, 0), 1))))
                }
                .frame(height: metrics.compact ? 4 : 5)
                .background(Capsule().fill(ReceiptStyle.pen.opacity(0.09)))
            }
        }
    }

    private func circled<V: View>(_ view: V, _ on: Bool) -> some View {
        view.fontWeight(.bold).padding(.horizontal, on ? 6 : 0)
            .overlay {
                if on {
                    Ellipse().stroke(ReceiptStyle.pen, lineWidth: 2)
                        .padding(.vertical, -2).rotationEffect(.degrees(-3))
                }
            }
    }

    private func chart(_ chart: WrappedReceiptPage.Chart, height: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: chart.bars.count > 30 ? 1.6 : 3) {
            ForEach(Array(chart.bars.enumerated()), id: \.offset) { index, value in
                RoundedRectangle(cornerRadius: 1.5).fill(index == chart.marked ? ReceiptStyle.sun :
                    ReceiptStyle.pen.opacity(0.37 + 0.63 * min(max(value, 0), 1)))
                    .frame(maxWidth: .infinity)
                    .frame(height: max(2, height * CGFloat(min(max(value, 0), 1))))
                    .overlay(alignment: .bottom) {
                        if let tick = chart.ticks[index] {
                            Text(tick).font(ReceiptStyle.mono(10)).fixedSize().offset(y: 16)
                        }
                    }
            }
        }
        .frame(height: height, alignment: .bottom)
        .padding(.bottom, 16)
        .accessibilityHidden(true)
    }

    private func estimateLine(_ estimate: AnnualEstimate, privateOnly: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(estimate.label).font(ReceiptStyle.mono(11.5, .semibold))
                Spacer(minLength: 0)
                Text(estimate.amount).font(ReceiptStyle.mono(metrics.compact ? 13 : 14, .bold))
                    .foregroundColor(ReceiptStyle.pen)
            }
            if estimate.comparison != nil || privateOnly {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let comparison = estimate.comparison { Text(comparison) }
                    Spacer(minLength: 0)
                    if privateOnly {
                        Text(L("仅自己可见")).foregroundColor(ReceiptStyle.pen)
                    }
                }
                .font(ReceiptStyle.mono(10.5, .medium))
            }
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .padding(.horizontal, 9).padding(.vertical, metrics.compact ? 4 : 6)
        .background(ReceiptStyle.pen.opacity(0.065), in: RoundedRectangle(cornerRadius: 5))
        .padding(.top, metrics.compact ? 2 : 5).padding(.bottom, 3)
    }

    // MARK: - One receipt

    /// Label, one prominent figure, the sentence that explains it, then the supporting numbers.
    @ViewBuilder
    private func content(_ page: WrappedReceiptPage, level: Int, index: Int? = nil) -> some View {
        let m = metrics
        let flexibleCover = !continuous && page.slide == .cover
        let price = localEstimate ?? page.estimate
        let listed = Array(page.rows.prefix(m.rows(page, level: level)))
        let folded = page.rows.count - listed.count
        let extra = Array(page.extra.prefix(m.extra(page, level: level)))
        // A long list of badges leaves less room for the figure above it.
        let crowded = page.slide == .achievements && page.rows.count > (m.compact ? 4 : 10)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if let index {
                    Text(String(format: "%02d", index)).font(ReceiptStyle.mono(11, .bold))
                        .foregroundColor(ReceiptStyle.paper).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(ReceiptStyle.ink))
                } else {
                    Circle().fill(ReceiptStyle.sun).frame(width: 7, height: 7)
                }
                Text(page.label.uppercased()).font(ReceiptStyle.mono(13, .bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(page.heroKeepCase ? page.hero : page.hero.uppercased())
                    .font(.system(size: page.heroSize * m.heroScale * (crowded ? 0.6 : 1), weight: .black, design: .rounded))
                    .foregroundColor(ReceiptStyle.pen)
                    .tracking(page.hero.count > 12 ? 0 : -1)
                    .lineLimit(1).minimumScaleFactor(page.heroKeepCase ? 0.5 : 0.3)
                    .truncationMode(.middle)
                if let suffix = page.heroSuffix {
                    Text(suffix).font(ReceiptStyle.mono(page.slide == .cover ? 13 : 17, .bold)).fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, m.compact ? 2 : 6)
            if let estimate = price {
                estimateLine(estimate, privateOnly: localEstimate != nil)
            }
            if let caption = page.caption, !flexibleCover || level < 5 {
                Text(caption).font(ReceiptStyle.mono(m.compact ? 11 : 11.5, .bold))
                    .lineLimit(2).minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, m.compact ? 2 : 4)
            }
            if let chart = page.chart, !flexibleCover || level < 4 {
                self.chart(chart, height: m.chartHeight(page, level: level, priced: price != nil))
                    .padding(.top, m.compact ? 8 : (flexibleCover && price != nil ? 9 : 14))
            }
            rule.padding(.top, m.compact ? 0 : 4)
            VStack(alignment: .leading, spacing: listed.contains { $0.bar != nil } ? (m.compact ? 3 : 7) : 0) {
                ForEach(Array(listed.enumerated()), id: \.offset) { _, item in row(item) }
            }
            if folded > 0, page.slide == .achievements {
                Text(L("另外 %@ 个", folded).uppercased()).font(ReceiptStyle.mono(11, .bold))
                    .frame(height: m.rowHeight)
            }
            if let note = page.note, !flexibleCover || level < 3 {
                Text(note).font(ReceiptStyle.pen(m.penSize)).foregroundColor(ReceiptStyle.pen)
                    .lineLimit(continuous ? nil : 2).minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(ReceiptStyle.sun).frame(width: 3) }
                    .padding(.top, m.compact ? 9 : 11).padding(.bottom, m.compact ? 6 : 8)
            }
            if !extra.isEmpty {
                rule
                ForEach(Array(extra.enumerated()), id: \.offset) { _, item in row(item) }
            }
            ForEach(Array(page.caveats.prefix(m.caveats(page, level: level)).enumerated()), id: \.offset) { _, line in
                Text(line.uppercased()).font(ReceiptStyle.mono(10)).lineLimit(continuous ? nil : 1).minimumScaleFactor(0.65)
                    .padding(.top, 2)
            }
            if let stamp = page.stamp, m.stamp(page, level: level) {
                Text(stamp.uppercased()).font(ReceiptStyle.mono(m.compact ? 11.5 : 13, .heavy)).tracking(2)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundColor(ReceiptStyle.stamp)
                    .padding(.horizontal, 11).padding(.vertical, m.compact ? 3 : 5)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(ReceiptStyle.stamp, lineWidth: 1.5))
                    .rotationEffect(.degrees(-5))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    // Rotation does not affect SwiftUI layout. A 312pt line
                    // rotated by 5° extends up to 14pt past its measured box.
                    .padding(.vertical, 15).padding(.trailing, 4)
            }
        }
    }
}
