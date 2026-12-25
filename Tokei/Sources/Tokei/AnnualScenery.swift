import SwiftUI

/// Margin notes have a much narrower vocabulary than the receipts. Never
/// interpolate names, prices, badge descriptions or a user's editable text.
struct AnnualNarrative: Equatable {
    enum Light: Int { case sunrise, ocean, dusk, night, ember }
    let index: Int
    let count: Int
    let light: Light
    let number: String
    let line: String

    private init(year: Int) {
        index = 0
        count = 0
        light = .sunrise
        number = String(year)
        line = L("年度回顾")
    }

    static func empty(year: Int) -> Self { Self(year: year) }

    init(data: WrappedStoryData, slide: WrappedStorySlide, options: WrappedStoryOptions,
         order: AnnualReadingOrder, poster: AnnualPoster?, selected: Int?) {
        index = order.index
        count = order.count
        if let page = order.page, let poster {
            light = page == .tide ? .ocean : page == .vinyl ? .night : .ember
            let i = selected ?? poster.best(page)
            let values = poster.values(page)
            guard values.indices.contains(i), values.contains(where: { $0 > 0 }) else {
                number = String(data.year)
                line = page.label
                return
            }
            switch page {
            case .tide: number = ReceiptStyle.month(i + 1)
            case .vinyl: number = WrappedStoryData.hourText(i)
            case .peak: number = Self.monthDay(poster.days[i].date)
            }
            line = values[i] > 0 ? ReceiptStyle.text.tokens(values[i]) + " Tokens" : L("暂无数据")
            return
        }
        let w = data.wrapped
        func known(_ value: Int, _ complete: Bool) -> String {
            (complete ? "" : "≥") + String(value)
        }
        switch slide {
        case .cover where w.active_days > 0:
            light = .sunrise
            number = WrappedStoryData.dayCount(w.active_days)
            line = L("有 AI 相伴的日子")
        case .tokens where data.split != nil && data.splitTokens == w.total_tokens:
            light = .ocean
            number = WrappedStoryData.percentText(data.split?.cacheRead ?? 0)
            line = L("缓存读取占总量")
        case .tools where data.toolCount > 0:
            light = .ocean
            number = known(data.toolCount, data.toolTokens == w.total_tokens)
            line = L("一路用过的工具")
        case .models where !data.models.isEmpty:
            light = .dusk
            number = known(data.models.count, data.modelTokens == w.total_tokens)
            line = L("与你对话过的模型")
        case .rhythm where data.peakHour != nil:
            light = .night
            number = WrappedStoryData.hourText(data.peakHour ?? 0)
            line = L("用量最高的一小时")
        case .days:
            light = .ember
            let date = poster.flatMap { p in p.days.isEmpty ? nil : p.days[p.best(.peak)].date }
            number = Self.monthDay(date ?? w.peak_days?.first?.date ?? String(data.year))
            line = L("全年单日用量最高")
        case .months:
            light = .dusk
            number = data.busiestMonth.map { ReceiptStyle.month($0.month) } ?? String(data.year)
            line = L("最忙的月份")
        case .projects:
            light = .ocean
            number = known(data.projectCount, data.hasProjectTotal)
            line = L("灵感落脚的项目")
        case .achievements:
            light = .ember
            number = String(data.achievements(options).count)
            line = L("这一年收集的成就")
        case .summary where w.streak_max > 0:
            light = .sunrise
            number = WrappedStoryData.dayCount(w.streak_max)
            line = L("最长的一段连续记录")
        default:
            light = .sunrise
            number = String(data.year)
            line = L("年度回顾")
        }
    }

    private static func monthDay(_ iso: String) -> String {
        iso.count == 10 ? String(iso.suffix(5)).replacingOccurrences(of: "-", with: ".") : iso
    }

    var counter: String { String(format: "%02d   /   %02d", index + 1, count) }
}

// The paper, arrows, and control surfaces are separate. Nothing fills the
// window rectangle, even during playback, errors or the initial transition.
extension View {
    func annualGlass(corner: CGFloat) -> some View {
        modifier(AnnualGlass(corner: corner))
    }

    func annualTools(width: CGFloat) -> some View {
        frame(width: width - 20)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .annualGlass(corner: 20)
            .frame(height: 124)
    }
}

private struct AnnualGlass: ViewModifier {
    let corner: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        let glass = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content.background {
            glass.fill(LinearGradient(colors: [Color(red: 0.098, green: 0.15, blue: 0.225),
                                                AlbumInk.night], startPoint: .top, endPoint: .bottom))
                .opacity(solid ? 1 : 0.90)
                .shadow(color: .black.opacity(0.32), radius: 6, y: 1)
                .overlay(glass.strokeBorder(.white.opacity(0.17), lineWidth: 0.7))
                .allowsHitTesting(false)
        }
    }
}

private struct AnnualTurn: ViewModifier {
    var angle: Double
    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.65)
            .offset(x: angle * 1.4)
            .opacity(angle == 0 ? 1 : 0)
    }
}

extension AnyTransition {
    static func annualTurn(reverse: Bool) -> AnyTransition {
        let angle: Double = reverse ? -18 : 18
        let rest = AnnualTurn(angle: 0)
        return .asymmetric(insertion: .modifier(active: AnnualTurn(angle: angle), identity: rest),
                           removal: .modifier(active: AnnualTurn(angle: -angle * 0.55), identity: rest))
    }
}

/// One brief sweep of reflected light per page. The clipping mask belongs
/// only to the preview. Exported images contain no presentation effects.
struct PaperGlint: View {
    let active: Bool
    let reverse: Bool
    @State private var through = false

    var body: some View {
        GeometryReader { geo in
            if active {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.18),
                    .init(color: .white.opacity(0.14), location: 0.49),
                    .init(color: .white.opacity(0.26), location: 0.53),
                    .init(color: .clear, location: 0.67)
                ], startPoint: .leading, endPoint: .trailing)
                .scaleEffect(x: 1, y: 1.6)
                .rotationEffect(.degrees(22))
                .offset(x: (through != reverse ? 1 : -1) * geo.size.width)
                .opacity(through ? 0 : 1)
                .onAppear {
                    withAnimation(.timingCurve(0.32, 0.02, 0.29, 1, duration: 0.86).delay(0.13)) {
                        through = true
                    }
                }
            }
        }
        .clipped().accessibilityHidden(true)
    }
}

/// The sky fades into the desktop on all sides. A short animated passage
/// responds to a change of chapter, then the canvas is entirely static.
struct AnnualScenery: View {
    let scene: AnnualNarrative
    let visible: Bool
    let quiet: Bool
    let rail: CGFloat
    let compact: Bool
    let hasTimeline: Bool

    var body: some View {
        GeometryReader { geo in
            let margin = max(0, (geo.size.width - rail) / 2)
            let animate = !quiet && visible
            ZStack {
                ZStack {
                    AnnualHorizon(chapter: scene.index, light: scene.light, compact: compact, moving: animate,
                                  hasTimeline: hasTimeline)
                        .equatable()
                        .id(scene.index)
                        .transition(animate ? .opacity : .identity)
                }
                .animation(animate ? .easeInOut(duration: 0.52) : nil, value: scene.index)
                .accessibilityHidden(true)
                if !compact && scene.count > 0 {
                    let width = margin * 0.78
                    ZStack {
                        VStack(spacing: 10) {
                            HStack(spacing: 9) {
                                Image(systemName: "sparkle").font(.system(size: 10))
                                Rectangle().frame(width: 27, height: 0.6)
                                Text(verbatim: scene.counter)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced)).tracking(1.1)
                            }.foregroundStyle(AlbumInk.gold)
                            Text(verbatim: scene.number)
                                .font(.system(size: min(72, margin * 0.26), weight: .regular, design: .serif))
                                .tracking(-1.2).lineLimit(1).minimumScaleFactor(0.45)
                                .foregroundStyle(LinearGradient(colors: [.white, AlbumInk.ivory,
                                                                         AlbumInk.gold.opacity(0.87)],
                                                                 startPoint: .top, endPoint: .bottom))
                                .frame(height: min(86, margin * 0.32))
                            Text(verbatim: scene.line)
                                .font(.system(size: min(17, margin * 0.074), weight: .medium, design: .serif))
                                .tracking(0.9).foregroundStyle(AlbumInk.ivory)
                                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.72)
                        }
                        .frame(width: width)
                        .shadow(color: .black.opacity(0.7), radius: 6, y: 2)
                        .accessibilityElement(children: .combine)
                        .id(scene.index)
                        .transition(animate ? .opacity.combined(with: .offset(y: 17)) : .identity)
                    }
                    .animation(animate ? .easeOut(duration: 0.46) : nil, value: scene.index)
                    .position(x: margin * 0.55, y: geo.size.height * 0.425)
                }
            }
        }
    }
}

private struct AnnualHorizon: View, Equatable {
    let chapter: Int
    let light: AnnualNarrative.Light
    let compact: Bool
    let moving: Bool
    let hasTimeline: Bool

    private var colors: (Color, Color, Color) {
        switch light {
        case .sunrise: return (Color(red: 0.19, green: 0.46, blue: 0.68), .orange, AlbumInk.gold)
        case .ocean: return (Color(red: 0.11, green: 0.58, blue: 0.62), .cyan, AlbumInk.ivory)
        case .dusk: return (Color(red: 0.44, green: 0.33, blue: 0.76), .pink, AlbumInk.gold)
        case .night: return (Color(red: 0.28, green: 0.36, blue: 0.74), .indigo, .white)
        case .ember: return (Color(red: 0.60, green: 0.24, blue: 0.33), .red, AlbumInk.ivory)
        }
    }

    var body: some View {
        HorizonPassage(chapter: chapter, compact: compact, colors: colors, moving: moving,
                       hasTimeline: hasTimeline)
    }
}

private struct HorizonPassage: View {
    let chapter: Int
    let compact: Bool
    let colors: (Color, Color, Color)
    let moving: Bool
    let hasTimeline: Bool
    @State private var start = Date()
    @State private var finished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving || finished)) { tick in
            let elapsed = tick.date.timeIntervalSince(start)
            let progress = moving && !finished ? min(1, max(0, elapsed / 2.35)) : 1
            Canvas { context, size in
                draw(&context, size, 1 - pow(1 - progress, 3))
            }
        }
        .mask {
            GeometryReader { geo in
                // The silhouettes dissolve separately so no edge of the panel
                // is visible on white windows, busy wallpapers or dark screens.
                let w = geo.size.width, h = geo.size.height
                let fade = Gradient(stops: [
                    .init(color: .white, location: 0.47),
                    .init(color: .white.opacity(0.82), location: 0.61),
                    .init(color: .white.opacity(0.24), location: 0.84),
                    .init(color: .clear, location: 1.0)
                ])
                ZStack {
                    EllipticalGradient(gradient: fade, center: .center, endRadiusFraction: 0.5)
                        .frame(width: w * 0.84, height: h * 0.98)
                        .position(x: w / 2, y: h * 0.5)
                    if !compact {
                        ForEach([0.20, 0.80], id: \.self) { x in
                            EllipticalGradient(gradient: fade, center: .center, endRadiusFraction: 0.5)
                                .frame(width: w * 0.394, height: h * 0.68)
                                .position(x: w * x, y: h * (x < 0.5 ? 0.465 : 0.488))
                        }
                    }
                }
            }
        }
        .task(id: moving) {
            guard moving else { finished = true; return }
            do { try await Task.sleep(for: .milliseconds(2350)) } catch { return }
            finished = true
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, _ fraction: Double) {
        let w = size.width, h = size.height
        let (blue, glow, pearl) = colors
        let full = Path(CGRect(origin: .zero, size: size))
        let sky = CGPoint(x: w * 0.857, y: h * (0.444 - 0.065 * sin(Double(chapter) * 0.47) + 0.12 * (1 - fraction)))
        let radius = min(w * 0.046, h * 0.062)
        context.fill(full, with: .radialGradient(Gradient(colors: [AlbumInk.night.opacity(0.87), .clear]),
                     center: .init(x: w / 2, y: h * 0.53), startRadius: w * 0.09, endRadius: w * 0.5))
        if !compact {
            context.fill(full, with: .radialGradient(Gradient(colors: [AlbumInk.night.opacity(0.96), .clear]),
                         center: .init(x: w * 0.155, y: h * 0.435), startRadius: w * 0.081, endRadius: w * 0.36))
            context.fill(full, with: .radialGradient(Gradient(colors: [AlbumInk.night.opacity(0.94), .clear]),
                         center: .init(x: w * 0.84, y: h * 0.46), startRadius: w * 0.066, endRadius: w * 0.34))
        }
        context.fill(full, with: .radialGradient(Gradient(colors: [blue.opacity(0.62), .clear]),
                     center: .init(x: w * 0.12, y: h * 0.73), startRadius: 0, endRadius: w * 0.39))
        context.fill(full, with: .radialGradient(Gradient(colors: [glow.opacity(0.45), blue.opacity(0.15), .clear]),
                     center: sky, startRadius: 0, endRadius: w * 0.33))
        drawStars(&context, size, fraction)
        if !compact && !hasTimeline { drawSun(&context, sky, radius, glow, pearl, fraction) }
        drawSea(&context, size, blue, pearl, fraction)
        if !compact { drawBoat(&context, size, fraction, pearl) }
    }

    // A folded paper hull follows the middle swell during a turn. Shared
    // geometry keeps the hull anchored even on short or secondary displays.
    private func drawBoat(_ context: inout GraphicsContext, _ size: CGSize, _ fraction: Double, _ pearl: Color) {
        let phase = Double(chapter) * 0.37 - (1 - fraction) * 0.97
        let x = (hasTimeline ? 0.092 : 0.788) + 0.074 * fraction
        let p = x * 11 + phase - (hasTimeline ? 2.3 : 0)
        let y = (hasTimeline ? 0.725 : 0.59) + sin(p) * 0.051 + cos(1.73 * p) * 0.018
        let slope = (cos(p) * 0.561 - sin(1.73 * p) * 0.34254) * size.height / size.width
        var pen = context
        pen.translateBy(x: size.width * x, y: size.height * y)
        pen.rotate(by: .radians(atan(slope) * 0.72))
        let s = min(size.width / 1160, size.height / 884)
        pen.scaleBy(x: s, y: s)
        func face(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double,
                  _ x3: Double, _ y3: Double, _ fill: Color) {
            var paper = Path()
            paper.move(to: .init(x: x1, y: y1))
            paper.addLine(to: .init(x: x2, y: y2))
            paper.addLine(to: .init(x: x3, y: y3))
            paper.closeSubpath()
            pen.fill(paper, with: .color(fill))
            pen.stroke(paper, with: .color(pearl.opacity(0.43)), lineWidth: 0.52)
        }
        let orange = Color(red: 1, green: 0.42, blue: 0.17)
        let scarlet = Color(red: 0.85, green: 0.20, blue: 0.09)
        face(-19, -10, 1, -39, 1, -4, orange)
        face(1, -39, 25, -14, 1, -4, scarlet)
        face(-34, -18, -15, 0, 12, 0, orange)
        face(34, -17, 15, 0, -12, 0, AlbumInk.gold)
        face(-12, 0, 11, -9, 15, 0, scarlet)
    }

    private func drawStars(_ context: inout GraphicsContext, _ size: CGSize, _ fraction: Double) {
        for i in 1...134 {
            let d = Double(i)
            let x = (d * 0.618034).truncatingRemainder(dividingBy: 1) * size.width
            let y = (0.095 + 0.455 * abs(sin(d * 4.279))) * size.height
            let r: CGFloat = i % 17 == 0 ? 2.8 : (i % 3 == 0 ? 0.85 : 0.55)
            let alpha = 0.15 + 0.43 * abs(sin(d * 1.391 + fraction * 4))
            var mark = Path()
            if r > 1 {
                mark.move(to: .init(x: x - r, y: y))
                for end in [CGPoint(x: x, y: y - r * 1.35), CGPoint(x: x + r, y: y),
                            CGPoint(x: x, y: y + r * 1.35), CGPoint(x: x - r, y: y)] {
                    mark.addQuadCurve(to: end, control: .init(x: x, y: y))
                }
            } else {
                mark.addEllipse(in: .init(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            context.fill(mark, with: .color(AlbumInk.ivory.opacity(alpha)))
        }
    }

    private func drawSun(_ context: inout GraphicsContext, _ sky: CGPoint, _ r: CGFloat,
                         _ glow: Color, _ pearl: Color, _ fraction: Double) {
        func disc(_ k: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: sky.x - r * k, y: sky.y - r * k, width: r * k * 2, height: r * k * 2))
        }
        context.fill(disc(3.1), with: .radialGradient(Gradient(colors: [glow.opacity(0.48), .clear]),
                     center: sky, startRadius: r * 0.65, endRadius: r * 3.1))
        for n in 1...3 {
            context.stroke(disc([1.26, 1.36, 1.88][n - 1]), with: .color(pearl.opacity(n == 2 ? 0.37 : 0.21)),
                           style: StrokeStyle(lineWidth: 0.7, dash: n == 2 ? [1, 6] : []))
        }
        let angle = Double(chapter) * 0.49 - 1.96 - (1 - fraction) * 1.56
        let x = sky.x + r * 1.88 * cos(angle)
        let y = sky.y + r * 1.88 * sin(angle)
        context.fill(Path(ellipseIn: .init(x: x - 2.5, y: y - 2.5, width: 5, height: 5)), with: .color(pearl))
        context.fill(disc(1), with: .linearGradient(Gradient(colors: [pearl, glow.opacity(0.95), glow.opacity(0.1)]),
                     startPoint: .init(x: sky.x, y: sky.y - r), endPoint: .init(x: sky.x, y: sky.y + r)))
        for i in 1...11 {
            let a = CGFloat(i) / 12
            let s = sqrt(1 - a * a) * r
            let line = CGRect(x: sky.x - s, y: sky.y + a * r, width: 2 * s, height: a * 2.2)
            context.fill(Path(line), with: .color(AlbumInk.night.opacity(a * 0.46)))
        }
    }

    private func drawSea(_ context: inout GraphicsContext, _ size: CGSize, _ blue: Color, _ pearl: Color, _ fraction: Double) {
        let w = size.width, h = size.height
        let phase = Double(chapter) * 0.37 - (1 - fraction) * 0.97
        for band in 0..<3 {
            let d = Double(band)
            let depth = 0.59 + d * 0.135
            for line in 0..<12 {
                let t = Double(line) / 11
                var wave = Path()
                for j in 0...112 {
                    let x = Double(j) / 112
                    let p = x * 11 - d * 2.3 + phase + t * 1.65
                    let swell = sin(p) * 0.051 + cos(1.73 * p + t * 0.38) * 0.018
                    let y = depth + swell + t * (0.10 + d * 0.027)
                    let point = CGPoint(x: w * x, y: h * y)
                    if j == 0 { wave.move(to: point) } else { wave.addLine(to: point) }
                }
                if line == 0 {
                    var tint = wave
                    tint.addLine(to: .init(x: w, y: h))
                    tint.addLine(to: .init(x: 0, y: h))
                    tint.closeSubpath()
                    context.fill(tint, with: .linearGradient(Gradient(colors: [blue.opacity(0.23), AlbumInk.night.opacity(0.78)]),
                                 startPoint: .init(x: 0, y: h * (depth - 0.04)), endPoint: .init(x: 0, y: h)))
                }
                let opacity = (line == 0 ? 0.52 : 0.18) * (1 - t * 0.88)
                context.stroke(wave, with: .linearGradient(Gradient(colors: [pearl.opacity(opacity), .clear, pearl.opacity(opacity)]),
                               startPoint: .zero, endPoint: .init(x: w, y: 0)), lineWidth: line == 0 ? 0.95 : 0.57)
            }
        }
    }
}
