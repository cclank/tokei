import SwiftUI
import ImageIO

/// Editorial artwork is local to the reader. No account, project or usage
/// records go into the timeline, or from the timeline into shared pictures.
struct AnnualMoment: Decodable, Identifiable, Equatable, Sendable {
    let date: String
    let asset: String
    let crop: [Int]
    let copy: [String: [String]]
    var id: String { date }
    var month: String { String(date.dropFirst(5).prefix(2)) }

    func captions(_ language: String) -> [String] {
        let key = language == "zh-Hant-HK" ? "zh-Hant" : language
        if let lines = copy[key], lines.count == 2 { return lines }
        return copy["en"] ?? []
    }

    static func resource(_ name: String, _ ext: String) -> URL? {
        var bundle = Bundle.main
        #if SWIFT_PACKAGE
        if bundle.bundleURL.pathExtension != "app" { bundle = .module }
        #endif
        return bundle.url(forResource: name, withExtension: ext, subdirectory: "AnnualPosters")
    }

    private static let catalog: [Self] = {
        guard let url = resource("moments", "json"),
              let bytes = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([Self].self, from: bytes) else { return [] }
        return items.filter { $0.copy["en"]?.count == 2 && $0.crop.count == 4 }
    }()

    static func available(year: Int, through: String?) -> [Self] {
        guard year == 2026 else { return [] }
        let end = through ?? Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        return catalog.filter { $0.date.hasPrefix("\(year)-") && $0.date <= end }
    }

    // The number of receipts depends on the user's data and privacy choices.
    // Always start in January and land on the last available moment at the summary.
    static func index(page: Int, receipts: Int, moments: Int) -> Int {
        guard moments > 1, page > 0 else { return 0 }
        if page >= receipts - 1 { return moments - 1 }
        return Int((Double(page) * Double(moments - 1) / Double(receipts - 1)).rounded())
    }
}

/// Each open album owns its three small sheets. Decode only on first use,
/// off the UI thread. Dismissing the reader releases them together.
actor MomentArtwork {
    private var sheets: [String: CGImage] = [:]

    func image(_ moment: AnnualMoment) -> CGImage? {
        let name = moment.asset
        guard ["2026", "sakura", "golden"].contains(name), moment.crop.count == 4 else { return nil }
        if sheets[name] == nil {
            guard let url = AnnualMoment.resource("moments-" + name, "jpg"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            sheets[name] = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        guard let sheet = sheets[name] else { return nil }
        let crop = moment.crop
        let rect = CGRect(x: crop[0], y: crop[1], width: crop[2], height: crop[3])
        guard !rect.isEmpty, CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height).contains(rect)
        else { return nil }
        return sheet.cropping(to: rect)
    }
}

struct AnnualTimeline: View {
    let moments: [AnnualMoment]
    let page: Int
    let receipts: Int
    let rail: CGFloat
    let compact: Bool
    let moving: Bool
    let pause: () -> Void
    @State private var artwork = MomentArtwork()
    @State private var choice: Int?
    @State private var showDetail = false
    @State private var image: CGImage?
    @State private var imageDate: String?
    @Namespace private var playhead

    private var focus: Int {
        if let choice, moments.indices.contains(choice) { return choice }
        return AnnualMoment.index(page: page, receipts: receipts, moments: moments.count)
    }
    private var moment: AnnualMoment { moments[focus] }
    private var words: [String] { moment.captions(AppLanguage.current.rawValue) }
    private var title: String { words.first ?? moment.month }
    private var dateLabel: String { String(moment.date.prefix(7)).replacingOccurrences(of: "-", with: "  /  ") }

    var body: some View {
        GeometryReader { geo in
            let space = (geo.size.width - rail) / 2
            if compact {
                Button {
                    pause()
                    showDetail.toggle()
                } label: {
                    ZStack {
                        Circle().fill(AlbumInk.night.opacity(0.94))
                        picture.scaledToFill().frame(width: 34, height: 34).clipShape(Circle())
                        Circle().stroke(AlbumInk.gold.opacity(0.68), lineWidth: 1)
                    }.frame(width: 34, height: 34).frame(width: 44, height: 44).contentShape(Circle())
                }
                .buttonStyle(.plain).accessibilityLabel(dateLabel + " · " + title)
                .help(dateLabel + " · " + title)
                .popover(isPresented: $showDetail, arrowEdge: .leading) {
                    feature(width: 272, edge: 262)
                        .padding(18)
                        .background(AlbumInk.night)
                        .environment(\.colorScheme, .dark)
                }
                .position(x: geo.size.width / 2 + rail / 2 - 22, y: geo.size.height * 0.45 - 56)
            } else {
                feature(width: min(space * 0.88, 244), edge: min(space * 1.02, geo.size.height * 0.42))
                    .background {
                        EllipticalGradient(stops: [
                            .init(color: AlbumInk.night.opacity(0.50), location: 0.25),
                            .init(color: AlbumInk.night.opacity(0.75), location: 0.70),
                            .init(color: .clear, location: 1)
                        ], center: .center, endRadiusFraction: 0.5)
                        .frame(width: space * 1.17, height: geo.size.height * 0.69)
                        .allowsHitTesting(false)
                    }
                    .position(x: geo.size.width - space * 0.595, y: geo.size.height * 0.438)
            }
        }
        .onChange(of: page) { _ in choice = nil; showDetail = false }
        .onChange(of: compact) { _ in showDetail = false }
        .task(id: moment.id) {
            let target = moment
            let decoded = await artwork.image(target)
            guard !Task.isCancelled else { return }
            image = decoded
            imageDate = target.id
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let image, imageDate == moment.id {
            Image(decorative: image, scale: 1).resizable().interpolation(.high)
        } else {
            Image(systemName: "sparkles").foregroundStyle(AlbumInk.gold)
        }
    }

    private func feature(width: CGFloat, edge: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack {
                MomentLight(edge: edge, moving: moving)
                picture.scaledToFit()
                    .frame(width: edge, height: edge)
                    .mask {
                        MomentFeather(portrait: moment.asset == "sakura")
                            .aspectRatio(CGFloat(moment.crop[2]) / CGFloat(moment.crop[3]), contentMode: .fit)
                    }
            }
            .frame(width: edge, height: edge)
            .id(moment.date)
            .transition(moving ? .opacity.combined(with: .offset(y: 10)) : .identity)
            .allowsHitTesting(false).accessibilityHidden(true)

            VStack(spacing: 6) {
                Text(verbatim: dateLabel)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .tracking(1.45).foregroundStyle(AlbumInk.gold)
                Text(verbatim: title)
                    .font(.system(size: min(30, width * 0.125), weight: .medium, design: .serif))
                    .tracking(0.7).lineLimit(1).minimumScaleFactor(0.55)
                Text(verbatim: words.last ?? "")
                    .font(.system(size: min(14, width * 0.077), weight: .regular, design: .serif))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.82)
                    .frame(height: 35, alignment: .top)
            }
            .foregroundStyle(AlbumInk.ivory)
            .frame(width: width)
            .shadow(color: .black.opacity(0.85), radius: 5, y: 2)
            .id(moment.date)
            .transition(moving ? .opacity.combined(with: .offset(y: 6)) : .identity)
            .accessibilityElement(children: .combine)
            .padding(.top, -12)
            ruler(width: width)
        }
        .frame(width: edge)
        .animation(moving ? .easeInOut(duration: 0.46) : nil, value: moment.id)
    }

    private func ruler(width: CGFloat) -> some View {
        let length = min(width, CGFloat(moments.count) * 27)
        let step = length / CGFloat(moments.count)
        return HStack(spacing: 0) {
            ForEach(moments.indices, id: \.self) { i in
                let item = moments[i]
                let active = i == focus
                let name = item.captions(AppLanguage.current.rawValue).first ?? item.month
                Button {
                    pause()
                    choice = i
                } label: {
                    VStack(spacing: 5) {
                        ZStack {
                            Circle().fill(AlbumInk.ivory.opacity(0.55)).frame(width: 3, height: 3)
                            if active {
                                Image(systemName: "sparkle").font(.system(size: 13))
                                    .foregroundStyle(AlbumInk.gold).shadow(color: .orange, radius: 5)
                                    .matchedGeometryEffect(id: "month", in: playhead)
                            }
                        }.frame(height: 14)
                        Text(verbatim: item.month)
                            .font(.system(size: min(11, step * 0.58), weight: active ? .bold : .regular,
                                          design: .monospaced))
                            .foregroundStyle(active ? AlbumInk.gold : AlbumInk.ivory.opacity(0.8))
                    }
                    .frame(width: step, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(name)
                .accessibilityLabel(item.month + " · " + name)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .shadow(color: .black.opacity(0.84), radius: 3, y: 1)
        .background(alignment: .top) {
            Rectangle().fill(AlbumInk.ivory.opacity(0.30))
                .frame(width: max(0, length - step), height: 0.6).padding(.top, 8)
        }
    }
}

/// A second soft lobe keeps the eyes visible near the top of the portrait.
/// Both masks reach zero alpha before the source art's original edge.
private struct MomentFeather: View {
    let portrait: Bool
    private var fade: some View {
        EllipticalGradient(stops: [
            .init(color: .white, location: 0.48),
            .init(color: .white.opacity(0.85), location: 0.68),
            .init(color: .white.opacity(0.23), location: 0.88),
            .init(color: .clear, location: 1)
        ], center: .center, endRadiusFraction: 0.5)
    }

    var body: some View {
        GeometryReader { geometry in
            fade
            if portrait {
                let size = geometry.size
                fade.frame(width: size.width * 0.72, height: size.height * 0.58)
                    .position(x: size.width * 0.64, y: size.height * 0.29)
            }
        }
    }
}

private struct MomentLight: View {
    let edge: CGFloat
    let moving: Bool
    @State private var opened = false

    var body: some View {
        ZStack {
            Circle().stroke(AlbumInk.gold.opacity(0.20), style: StrokeStyle(lineWidth: 0.6, dash: [1, 5]))
            Circle().trim(from: 0, to: opened || !moving ? 0.33 : 0)
                .stroke(AngularGradient(colors: [.clear, AlbumInk.gold, .clear, .clear], center: .center),
                        lineWidth: 1)
            Image(systemName: "sparkle").font(.system(size: 12)).foregroundStyle(AlbumInk.gold)
                .offset(y: -edge * 0.46).shadow(color: .orange, radius: 5)
        }
        .frame(width: edge * 0.92, height: edge * 0.92)
        .rotationEffect(.degrees(opened || !moving ? 48 : -65))
        .onAppear {
            guard moving else { return }
            withAnimation(.timingCurve(0.19, 0.68, 0.2, 1, duration: 1.7)) { opened = true }
        }
    }
}
