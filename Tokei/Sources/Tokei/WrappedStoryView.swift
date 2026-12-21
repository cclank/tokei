import SwiftUI
import AppKit
import Combine

/// Loads one calendar year of Wrapped data for the story.
final class WrappedStoryModel: ObservableObject {
    enum Phase { case loading, ready, empty, failed }

    @Published private(set) var year: Int
    @Published private(set) var data: WrappedStoryData?
    @Published private(set) var phase: Phase = .loading
    private var loadingYear: Int?

    init(year: Int) { self.year = year }

    /// Starts with numbers already in hand, for offline rendering.
    init(year: Int, data: WrappedStoryData) {
        self.year = year
        self.data = data
        phase = data.slides.isEmpty ? .empty : .ready
    }

    /// Reads the year again. Numbers already on screen stay there until the new ones arrive.
    func load(year: Int = WrappedStory.year()) {
        guard loadingYear != year else { return }
        if self.year != year {
            phase = .loading
            data = nil
            self.year = year
        }
        loadingYear = year
        if data == nil { phase = .loading }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DataLoader.runScriptRaw(args: ["--dashboard", "--period", String(year)], timeout: 60)
            let payload = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(WrappedStoryPayload.self, from: result.stdoutData)
                : nil
            DispatchQueue.main.async {
                guard self.loadingYear == year else { return }
                self.loadingYear = nil
                guard let payload, payload.wrapped.period == String(year) else {
                    fputs("Tokei wrapped story failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
                    if self.data == nil { self.phase = .failed }
                    return
                }
                let data = WrappedStoryData(payload: payload, year: year,
                                            isClosed: WrappedStory.isClosed(year: year),
                                            othersName: L("其他"))
                self.data = data
                self.phase = data.slides.isEmpty ? .empty : .ready
            }
        }
    }
}

/// Turns slips into PNG files. Images are rendered at 3x, i.e. 1080 x 1920.
@MainActor
enum WrappedStoryExport {
    static let scale: CGFloat = 3

    static func image(_ slide: WrappedStorySlide, data: WrappedStoryData, hideProjects: Bool) -> NSImage? {
        let slides = data.slides
        guard let index = slides.firstIndex(of: slide) else { return nil }
        let renderer = ImageRenderer(content: WrappedReceiptSlideView(
            slide: slide, data: data, number: index + 1, count: slides.count, hideProjects: hideProjects))
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        return NSImage(cgImage: cg, size: ReceiptStyle.size)
    }

    static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    static func fileName(_ slide: WrappedStorySlide, data: WrappedStoryData) -> String {
        let number = (data.slides.firstIndex(of: slide) ?? 0) + 1
        return "Tokei-Wrapped-\(data.year)-\(number)-\(slide.rawValue).png"
    }

    static func copy(_ slide: WrappedStorySlide, data: WrappedStoryData, hideProjects: Bool,
                     to pasteboard: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard let image = image(slide, data: data, hideProjects: hideProjects),
              let bytes = png(image), item.setData(bytes, forType: .png) else { return false }
        // Declare both representations before writing. Setting PNG after an
        // NSImage write can leave web clients with only the TIFF representation.
        if let tiff = image.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// The story lives in the menu bar panel, which closes as soon as another window takes
    /// focus. So pictures go straight to Downloads instead of through a save dialog.
    nonisolated static var downloads: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    /// Writes one slip into Downloads and returns the file, or nil when it could not be written.
    static func save(_ slide: WrappedStorySlide, data: WrappedStoryData, hideProjects: Bool,
                     into folder: URL? = downloads) -> URL? {
        guard let folder, let image = image(slide, data: data, hideProjects: hideProjects),
              let bytes = png(image) else { return nil }
        let url = folder.appendingPathComponent(fileName(slide, data: data))
        return try? WrappedStoryFiles.save(bytes, to: url)
    }

    /// Writes every slip into a folder of its own inside Downloads and returns that folder.
    static func saveAll(data: WrappedStoryData, hideProjects: Bool, into parent: URL? = downloads) -> URL? {
        guard let parent, !data.slides.isEmpty else { return nil }
        return try? WrappedStoryFiles.saveSet(into: parent, year: data.year) { folder in
            for slide in data.slides {
                let url = autoreleasepool {
                    save(slide, data: data, hideProjects: hideProjects, into: folder)
                }
                guard url != nil else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}

/// Offline rendering: `Tokei --wrapped-story-shot <payload.json> <folder> [--year 2026] [--hide-projects]`
/// writes every slip of a saved `--dashboard` payload as a PNG without running the collector.
/// Combine with `--lang` to check each language's layout.
enum WrappedStoryShot {
    static func run(payloadPath: String, folder: String) {
        _ = NSApplication.shared
        let arguments = CommandLine.arguments
        let year = arguments.firstIndex(of: "--year").flatMap { index in
            arguments.count > index + 1 ? Int(arguments[index + 1]) : nil
        } ?? WrappedStory.year()
        let hideProjects = arguments.contains("--hide-projects")
        do {
            let payload = try JSONDecoder().decode(WrappedStoryPayload.self,
                                                   from: Data(contentsOf: URL(fileURLWithPath: payloadPath)))
            let data = WrappedStoryData(payload: payload, year: year,
                                        isClosed: arguments.contains("--closed"), othersName: L("其他"))
            let out = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try MainActor.assumeIsolated {
                for slide in data.slides {
                    guard let image = WrappedStoryExport.image(slide, data: data, hideProjects: hideProjects),
                          let png = WrappedStoryExport.png(image) else {
                        fputs("Tokei --wrapped-story-shot: render failed for \(slide.rawValue)\n", stderr)
                        exit(1)
                    }
                    try png.write(to: out.appendingPathComponent(WrappedStoryExport.fileName(slide, data: data)))
                }
                // The story page and the banners that open it, to check their layout too.
                let panel = Color(red: 0.2, green: 0.21, blue: 0.25)
                let chrome: [(String, AnyView)] = [
                    ("viewer", AnyView(WrappedStoryView(model: WrappedStoryModel(year: year, data: data), onClose: {})
                        .padding(Theme.outerPad).frame(width: WrappedStoryView.pageWidth).background(panel))),
                    ("banner", AnyView(WrappedStoryBanner(year: year, onDismiss: {}) {}
                        .padding(Theme.outerPad).frame(width: Theme.panelWidth).background(panel))),
                    ("banner-wide", AnyView(WrappedStoryBanner(year: year) {}
                        .padding(Theme.outerPad).frame(width: 420).background(panel))),
                ]
                for (name, view) in chrome {
                    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
                    renderer.scale = 2
                    guard let cg = renderer.cgImage,
                          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                        fputs("Tokei --wrapped-story-shot: render failed for \(name)\n", stderr)
                        exit(1)
                    }
                    try png.write(to: out.appendingPathComponent("Tokei-Wrapped-\(year)-\(name).png"))
                }
            }
        } catch {
            fputs("Tokei --wrapped-story-shot: \(error)\n", stderr)
            exit(1)
        }
        exit(0)
    }
}

/// The story page of the menu bar panel: one slip at a time, with paging and the save and copy
/// actions. It replaces the panel's content the way the settings page does.
struct WrappedStoryView: View {
    static let slipScale: CGFloat = 0.85
    /// Narrowest panel that fits a slip with a paging button on each side.
    static let pageWidth: CGFloat = 440
    /// A slip of this size takes roughly 1.3 s to come out of a shop's receipt printer. The feed
    /// here runs a little faster than that, at a constant speed like the real thing.
    static let feedDuration: Double = 1.1
    /// How long each slip stays up before the story moves on by itself.
    static let slideDuration: Double = 7

    @ObservedObject var model: WrappedStoryModel
    /// True while the panel is only being measured: nothing is loaded then.
    var measuring = false
    /// False while the panel is closed, which holds the story where it is.
    var visible = true
    var onClose: () -> Void

    /// Revealing private names only applies to this visit to the story.
    @State private var hideProjects = true
    private var scale = Self.slipScale
    /// The story plays by itself from the moment it opens, like a social app's stories.
    @State private var playback = WrappedStoryPlayback()
    /// True while the pointer is held down on the slip, which pauses it for that long.
    @GestureState private var holding = false
    @State private var status: String?
    @State private var saved: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var slip: CGSize {
        CGSize(width: ReceiptStyle.size.width * scale, height: ReceiptStyle.size.height * scale)
    }

    /// Keep controls in reach on a laptop. Below 70% the receipt gets too small,
    /// so the parent panel scrolls instead. Export resolution is independent.
    func fittingPanel(height: CGFloat?) -> Self {
        guard let height else { return self }
        var view = self
        let controls: CGFloat = 24 + 3 + 6 + 24 + 38 + 16 + 5 * 11
        let available = height - 2 * Theme.outerPad - controls
        view.scale = min(Self.slipScale, max(0.7, available / ReceiptStyle.size.height))
        return view
    }

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 6) {
                Button(action: onClose) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                        Text(L("返回")).font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(Theme.tSecondary)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if model.phase == .ready {
                    Button(action: togglePlaying) {
                        Image(systemName: playback.playing ? "pause.fill" : (playback.finished ? "arrow.counterclockwise" : "play.fill"))
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.tSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.space, modifiers: [])
                    .accessibilityLabel(playback.playing ? L("暂停") : L("播放"))
                    .help(playback.playing ? L("暂停") : L("播放"))
                }
                Text(L("%@ 年度回顾", String(model.year)) + " · " + L("本机"))
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tPrimary)
            }
            switch model.phase {
            case .loading:
                placeholder { ProgressView().controlSize(.small); Text(L("正在打印…")) }
            case .failed:
                placeholder {
                    Text(L("年度小票没能打印出来"))
                    Button(L("重试")) { model.load() }
                }
            case .empty:
                placeholder { Text(L("%@ 年还没有可打印的用量", String(model.year))) }
            case .ready:
                if let data = model.data, !data.slides.isEmpty { story(data) }
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            guard !measuring else { return }
            // With Reduce Motion on, nothing moves until the user asks for it.
            if reduceMotion { playback.playing = false }
            model.load()
        }
        .onChange(of: reduceMotion) { if $0 { playback.playing = false } }
        .onChange(of: visible) { isOpen in
            guard isOpen, !measuring else { return }
            let year = WrappedStory.year()
            if model.year != year || model.data?.isClosed != WrappedStory.isClosed(year: year) {
                model.load(year: year)
            }
        }
        .onChange(of: model.data?.slides) { slides in
            playback.move(0, count: slides?.count ?? 0)
        }
    }

    /// Stands in for the story at the same height, so the panel does not jump when it arrives.
    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10, content: content)
            .font(.system(size: 13)).foregroundStyle(Theme.tSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: slip.height + 128)
    }

    @ViewBuilder
    private func story(_ data: WrappedStoryData) -> some View {
        let slides = data.slides
        let current = min(playback.index, slides.count - 1)
        let slide = slides[current]

        WrappedStoryProgress(count: slides.count, current: current,
                             running: playback.playing && visible && !holding && !measuring,
                             duration: Self.slideDuration,
                             // The timer starts once the slip has finished printing.
                             delay: reduceMotion ? 0.15 : Self.feedDuration,
                             restart: slide) {
            playback.advance(count: slides.count)
        }

        HStack(spacing: 8) {
            navButton("chevron.left", L("上一张"), disabled: current == 0) { move(-1, count: slides.count) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            VStack(spacing: 0) {
                // One slip view stays on screen: its header holds still while the roll of paper
                // below it feeds, the way paper leaves a receipt printer.
                WrappedReceiptSlideView(slide: slide, data: data, number: current + 1, count: slides.count,
                                        hideProjects: hideProjects, desk: .clear, roll: slides,
                                        // With Reduce Motion on the slip changes in place.
                                        feed: reduceMotion ? nil : .linear(duration: Self.feedDuration))
                    .scaleEffect(scale, anchor: .top)
                    .frame(width: slip.width, height: slip.height, alignment: .top)
                    // Press and hold the slip to keep it up a little longer.
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .updating($holding) { _, state, _ in state = true })
                // The printer's slot, at the bottom: the paper comes up out of it.
                Capsule().fill(Color.black.opacity(0.8))
                    .frame(width: slip.width + 14, height: 12)
                    .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
                    .padding(.top, -6)
                    .zIndex(1)
            }
            navButton("chevron.right", L("下一张"), disabled: current == slides.count - 1) { move(1, count: slides.count) }
                .keyboardShortcut(.rightArrow, modifiers: [])
        }

        if slides.contains(.projects) { privacyToggle }

        HStack(spacing: 8) {
            // Saving or copying stops the story, so the slip does not change under the pointer.
            actionButton(L("保存图片"), primary: true) {
                playback.playing = false
                report(WrappedStoryExport.save(slide, data: data, hideProjects: hideProjects))
            }
            actionButton(L("复制")) {
                playback.playing = false
                saved = nil
                status = WrappedStoryExport.copy(slide, data: data, hideProjects: hideProjects)
                    ? L("已复制") : L("图片没能复制")
            }
            .keyboardShortcut("c", modifiers: .command)
            actionButton(L("保存全部 %@ 张", slides.count)) {
                playback.playing = false
                report(WrappedStoryExport.saveAll(data: data, hideProjects: hideProjects))
            }
        }

        HStack(spacing: 8) {
            Text(status ?? L("方向键翻页 · 空格键暂停"))
            if let saved {
                Button(L("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    .buttonStyle(.plain).foregroundStyle(Theme.claude)
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62))
        .frame(maxWidth: .infinity, minHeight: 16)
    }

    /// Drawn by hand, since the system checkbox does not survive offscreen rendering.
    private var privacyToggle: some View {
        Button {
            playback.playing = false
            saved = nil
            status = nil
            hideProjects.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: hideProjects ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(hideProjects ? Theme.claude : Color.white.opacity(0.62))
                Text(L("预览和导出时隐藏项目名")).font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(hideProjects ? .isSelected : [])
    }

    /// Going forward the roll feeds upward: the printed slip leaves under the header and the
    /// next one rises from the slot. Going back it rewinds. Paging again before the feed has
    /// finished simply sends the roll on to the new slip from wherever it is.
    private func move(_ step: Int, count: Int) {
        status = nil
        saved = nil
        // No animation here: only the roll animates, by its own rule. Animating this change
        // would also slide every progress segment it touches, several at once when paging fast.
        playback.move(step, count: count)
    }

    /// Play and pause. Playing again from the end of the last slip starts the story over.
    private func togglePlaying() {
        status = nil
        saved = nil
        playback.toggle()
    }

    private func report(_ url: URL?) {
        saved = url
        status = url == nil ? L("图片没能保存") : L("已保存到“下载”文件夹")
    }

    private func navButton(_ symbol: String, _ name: String, disabled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .opacity(disabled ? 0.3 : 1)
        .disabled(disabled)
        .accessibilityLabel(name)
        .help(name)
    }

    private func actionButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .frame(maxWidth: primary ? .infinity : nil, minHeight: 38)
                .foregroundStyle(primary ? ReceiptStyle.ink : Color.white)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(primary ? ReceiptStyle.paper : Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.white.opacity(primary ? 0 : 0.16), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The bar of segments above the slip, one per slip. The current one fills while its timer runs
/// and calls `onFinish` when full. It keeps the ticking to itself so the slip is not redrawn
/// twenty times a second.
private struct WrappedStoryProgress: View {
    private static let tick = 0.05

    let count: Int
    let current: Int
    let running: Bool
    let duration: Double
    let delay: Double
    /// Changes whenever the timer should start over.
    let restart: WrappedStorySlide
    var onFinish: () -> Void

    /// Seconds into the current slip. Negative while the slip is still printing.
    @State private var elapsed = 0.0
    @State private var timedSlide: WrappedStorySlide?

    private struct Playback: Equatable {
        let slide: WrappedStorySlide
        let running: Bool
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                GeometryReader { proxy in
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule().fill(Color.white.opacity(0.95))
                        .frame(width: proxy.size.width * fill(i))
                }
                .frame(height: 3)
            }
        }
        .accessibilityHidden(true)
        // Segments only ever move with their own timer, never with an animation from outside.
        .transaction { $0.animation = nil }
        // SwiftUI cancels the task on navigation, pause and close, so a hidden
        // menu bar panel doesn't leave a 20 Hz timer on the main run loop.
        .task(id: Playback(slide: restart, running: running)) {
            if timedSlide != restart {
                elapsed = timedSlide == nil ? 0 : -delay
                timedSlide = restart
            }
            guard running else { return }
            while elapsed < duration {
                do { try await Task.sleep(for: .seconds(Self.tick)) }
                catch { return }
                guard !Task.isCancelled else { return }
                elapsed += Self.tick
            }
            if !Task.isCancelled { onFinish() }
        }
    }

    private func fill(_ segment: Int) -> CGFloat {
        if segment < current { return 1 }
        if segment > current { return 0 }
        return CGFloat(min(1, max(0, elapsed / duration)))
    }
}

/// The paper strip that opens the story. On the main page it can be dismissed for the season;
/// the copy in the stats section has no close button, so the story always stays reachable.
struct WrappedStoryBanner: View {
    /// Remembers the year whose banner was dismissed from the main page.
    static let dismissedYearKey = "wrappedStoryBannerDismissedYear"

    let year: Int
    var onDismiss: (() -> Void)? = nil
    var action: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                // One text, so both halves shrink together on the narrow main page.
                Text(ReceiptStyle.brand + " · " + L("年度小票").uppercased())
                    .font(ReceiptStyle.mono(9.5)).lineLimit(1).minimumScaleFactor(0.7)
                Text(L("你的 %@ 年度小票已出", String(year)).uppercased())
                    .font(ReceiptStyle.mono(13.5, .heavy)).lineLimit(L10n.isChinese ? 1 : 2).minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("打出来看看，有些数字还挺好看。"))
                    .font(ReceiptStyle.pen(18)).foregroundColor(ReceiptStyle.pen)
                    .lineLimit(2).minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: true)
                    .rotationEffect(.degrees(-1.5), anchor: .leading)
            }
            Spacer(minLength: 0)
            Button(action: action) {
                Text(L("打印").uppercased()).font(ReceiptStyle.mono(12.5, .heavy))
                    .foregroundColor(ReceiptStyle.paper)
                    .padding(.horizontal, 12).frame(minHeight: 36)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ReceiptStyle.ink))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .foregroundColor(ReceiptStyle.ink)
        .padding(.leading, 14).padding(.trailing, onDismiss == nil ? 14 : 26)
        .padding(.top, 12).padding(.bottom, 18)
        .background(ReceiptStyle.paper)
        .overlay(alignment: .topTrailing) {
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        .foregroundColor(ReceiptStyle.ink.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭"))
                .help(L("关闭"))
            }
        }
        .clipShape(BannerEdge())
        .environment(\.colorScheme, .light)
    }

    /// Straight on top, torn along the bottom.
    private struct BannerEdge: Shape {
        func path(in rect: CGRect) -> Path {
            let tooth: CGFloat = 12, depth: CGFloat = 6
            let count = max(1, Int((rect.width / tooth).rounded()))
            let width = rect.width / CGFloat(count)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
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
}
