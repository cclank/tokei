import SwiftUI
import AppKit

enum AlbumInk {
    static let ivory = Color(red: 1, green: 0.942, blue: 0.808)
    static let gold = Color(red: 1, green: 0.778, blue: 0.493)
    static let night = Color(red: 0.02, green: 0.068, blue: 0.15)
}

/// The illustrated plate contains no date, language or personal information.
/// It is small, local, and is never decoded on the ordinary cards page.
struct AnnualCover: View {
    let year: Int
    let still: Bool
    let visible: Bool
    let loading: Bool
    let skip: () -> Void
    let close: () -> Void
    @State private var arrived = false

    private static let artwork: NSImage? = {
        var bundle = Bundle.main
        #if SWIFT_PACKAGE
        if bundle.bundleURL.pathExtension != "app" { bundle = .module }
        #endif
        return bundle.url(forResource: "voyage", withExtension: "jpg", subdirectory: "AnnualPosters")
            .flatMap(NSImage.init(contentsOf:))
    }()

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let unit = min(w, h * 2 / 3)
            ZStack {
                ZStack {
                    AlbumInk.night
                    if let image = Self.artwork {
                        Image(nsImage: image).resizable().interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: w, height: h).clipped()
                    }
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0.76),
                        .init(color: AlbumInk.night.opacity(0.91), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .mask {
                    Rectangle().fill(RadialGradient(stops: [
                        .init(color: .white, location: 0.53),
                        .init(color: .white.opacity(0.84), location: 0.70),
                        .init(color: .clear, location: 1)
                    ], center: .center, startRadius: 0, endRadius: w * 0.50))
                    .scaleEffect(x: 1, y: h / w)
                }
                CelestialDial(moving: visible && !still)
                    .allowsHitTesting(false).accessibilityHidden(true)

                VStack(spacing: unit * 0.013) {
                    Text(verbatim: "TOKEI").font(.system(size: unit * 0.024, weight: .bold))
                        .tracking(unit * 0.014).padding(.leading, unit * 0.014)
                    SunMark().frame(width: unit * 0.060, height: unit * 0.033)
                }
                .foregroundStyle(AlbumInk.gold)
                .position(x: w / 2, y: h * 0.132)

                HStack(spacing: -unit * 0.009) {
                    ForEach(Array(String(year).enumerated()), id: \.offset) { i, digit in
                        Text(verbatim: String(digit))
                            .font(.system(size: unit * 0.258, weight: .regular, design: .serif))
                            .foregroundStyle(LinearGradient(colors: [.white, AlbumInk.ivory, AlbumInk.gold],
                                                             startPoint: .top, endPoint: .bottom))
                            .offset(y: arrived || still ? 0 : unit * 0.23)
                            .opacity(arrived || still ? 1 : 0)
                            .animation(still ? nil : .timingCurve(0.2, 0.77, 0.21, 1, duration: 0.63)
                                .delay(0.06 * Double(i)), value: arrived)
                    }
                }
                .frame(height: unit * 0.31)
                .clipped()
                .position(x: w / 2, y: h * 0.253)
                .accessibilityHidden(true)

                Text(L("年度回顾"))
                    .font(.system(size: unit * 0.043, weight: .medium, design: .serif))
                    .tracking(unit * 0.012).padding(.leading, unit * 0.012)
                    .lineLimit(1).minimumScaleFactor(0.65).frame(width: unit * 0.78)
                    .foregroundStyle(AlbumInk.ivory)
                    .opacity(arrived || still ? 1 : 0)
                    .animation(still ? nil : .easeOut(duration: 0.42).delay(0.30), value: arrived)
                    .position(x: w / 2, y: h * 0.353)
                    .accessibilityLabel(L("我的 %@ 年度回顾", String(year)))

                HStack(spacing: 14) {
                    rule
                    Text(loading ? L("正在打印…") : L("跳过动画"))
                        .font(.system(size: 13, weight: .medium)).tracking(1)
                    rule
                }
                .foregroundStyle(AlbumInk.ivory)
                .shadow(color: .black, radius: 4)
                .position(x: w / 2, y: h * 0.83)

                if !still {
                    Button(action: skip) {
                        Color.clear.frame(width: w, height: h).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(L("跳过动画")).keyboardShortcut(.return, modifiers: [])
                }
                control("xmark", L("关闭"), close)
                    .position(x: w * 0.5, y: h * 0.91)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .onAppear { arrived = true }
    }

    private var rule: some View {
        Rectangle().fill(AlbumInk.gold.opacity(0.58)).frame(width: 35, height: 0.7)
    }

    private func control(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(AlbumInk.ivory).frame(width: 30, height: 30)
                .background(AlbumInk.night.opacity(0.78), in: Circle())
                .overlay(Circle().stroke(AlbumInk.gold.opacity(0.25), lineWidth: 0.7))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
}

private struct SunMark: View {
    var body: some View {
        Canvas { context, size in
            let mid = size.width / 2
            let y = size.height * 0.65
            var top = Path()
            top.addArc(center: CGPoint(x: mid, y: y), radius: y, startAngle: .degrees(180),
                       endAngle: .degrees(360), clockwise: false)
            context.fill(top, with: .color(AlbumInk.gold))
            for i in 0..<2 {
                let left = CGFloat(i) * size.width * 0.17
                let row = size.height * (0.78 + CGFloat(i) * 0.19)
                var path = Path()
                path.move(to: CGPoint(x: left, y: row))
                path.addLine(to: CGPoint(x: size.width - left, y: row))
                context.stroke(path, with: .color(AlbumInk.gold), lineWidth: size.height * 0.075)
            }
        }.accessibilityHidden(true)
    }
}

/// A single drawing layer for the ticking brass dial. The sky and print stay
/// static. Stop driving frames as soon as the cover opens or loses focus.
private struct CelestialDial: View {
    let moving: Bool
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { tick in
            let elapsed = max(0, tick.date.timeIntervalSince(start))
            Canvas { context, size in
                let u = min(size.width, size.height * 2 / 3)
                let center = CGPoint(x: size.width / 2, y: size.height * 0.527)
                let radius = u * 0.17
                let reveal = moving ? 1 - pow(1 - min(1, elapsed / 0.93), 3) : 1
                let head = moving ? elapsed * 1.6 : -.pi / 2
                let gold = AlbumInk.gold
                for index in 0...2 {
                    var arc = Path()
                    arc.addArc(center: center, radius: radius * [0.89, 1.0, 1.33][index],
                               startAngle: .degrees(-90 - 100 * reveal),
                               endAngle: .degrees(-90 + 100 * reveal), clockwise: false)
                    context.stroke(arc, with: .color(gold.opacity([0.45, 0.43, 0.22][index])),
                                   style: StrokeStyle(lineWidth: 0.78, dash: index == 2 ? [1, 5] : []))
                }
                for i in -24...24 where Double(abs(i)) <= 24 * reveal {
                    var mark = Path()
                    let angle = Double(i) * .pi / 48
                    let height: CGFloat = i % 4 == 0 ? 0.10 : 0.038
                    mark.move(to: CGPoint(x: 0, y: -radius))
                    mark.addLine(to: CGPoint(x: 0, y: -radius * (1 + height)))
                    var pen = context
                    pen.translateBy(x: center.x, y: center.y)
                    pen.rotate(by: .radians(angle))
                    pen.stroke(mark, with: .color(gold.opacity(i % 4 == 0 ? 0.92 : 0.54)), lineWidth: 0.9)
                }
                func spark(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ life: Double) {
                    var p = Path()
                    let c = CGPoint(x: x, y: y)
                    p.move(to: CGPoint(x: x - r, y: y))
                    p.addQuadCurve(to: CGPoint(x: x, y: y - r * 1.33), control: c)
                    p.addQuadCurve(to: CGPoint(x: x + r, y: y), control: c)
                    p.addQuadCurve(to: CGPoint(x: x, y: y + r * 1.33), control: c)
                    p.addQuadCurve(to: CGPoint(x: x - r, y: y), control: c)
                    context.fill(p, with: .color(gold.opacity(life)))
                }
                for (x, y, phase) in [(0.16, 0.142, 0.0), (0.85, 0.31, 2.3), (0.22, 0.432, 4.0),
                                      (0.72, 0.115, 2.0), (0.87, 0.465, 0.6), (0.11, 0.373, 1.2)] {
                    let bright = moving ? 0.65 + 0.35 * sin(head * 2.4 + phase) : 0.75
                    spark(x * size.width, y * size.height, u * (0.012 + 0.003 * sin(phase)) * bright, bright)
                }
                let angle = moving ? -.pi / 2 + sin(head - 1.30) * 1.38 : -.pi / 2
                spark(center.x + radius * 1.21 * cos(angle), center.y + radius * 1.21 * sin(angle), u * 0.018, 1)
            }
        }
    }
}
