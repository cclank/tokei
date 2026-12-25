import SwiftUI
import AppKit
import Combine

/// Loads one calendar year of Wrapped data for the story.
final class WrappedStoryModel: ObservableObject {
    enum Phase { case loading, ready, empty, failed }

    @Published private(set) var year: Int
    @Published private(set) var data: WrappedStoryData?
    @Published private(set) var phase: Phase = .loading
    /// Years the selector offers, newest first.
    @Published private(set) var years: [Int]
    private(set) var revision = 0
    private(set) var poster: AnnualPoster?
    let turns = PassthroughSubject<Int, Never>()
    private var requests = WrappedStoryRequests()
    /// Installed by the dashboard container, shared by both formats and year pickers.
    var project: ((WrappedStoryPayload, Int) -> WrappedStoryData)?

    init(year: Int) {
        self.year = year
        years = [year]
    }

    /// Starts with numbers already in hand, for offline rendering.
    init(year: Int, data: WrappedStoryData) {
        self.year = year
        self.data = data
        self.poster = AnnualPoster.snapshot(data)
        years = WrappedStory.selectableYears(data.knownYears + [year], defaultYear: year)
        phase = data.slides.isEmpty ? .empty : .ready
    }

    /// Reads a year. Numbers already on screen for the same year stay there until the new ones
    /// arrive; a different year clears them at once. The collector runs off the main thread, and
    /// an answer for a year the person has since moved away from is dropped.
    func load(year: Int, clearPrevious: Bool = false) {
        let request = requests.begin()
        if self.year != year || clearPrevious {
            poster = nil
            data = nil
            self.year = year
        }
        if data == nil { phase = .loading }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard self != nil else { return }
            let args = ["--dashboard", "--period", String(year)]
            let result = DataLoader.runScriptRaw(args: args + ["--separate-cursor"], timeout: 60)
            let payload = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(WrappedStoryPayload.self, from: result.stdoutData)
                : nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.requests.isCurrent(request) else { return }
                guard let payload, payload.wrapped.period == String(year) else {
                    fputs("Tokei wrapped story failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
                    if self.data == nil { self.phase = .failed }
                    return
                }
                let data = self.project?(payload, year) ?? WrappedStoryData(
                    payload: payload, year: year, isClosed: WrappedStory.isClosed(year: year), othersName: L("其他"),
                    scope: .init(cursorAccount: payload.cursor_account_tokens ?? 0))
                self.revision = request
                self.poster = AnnualPoster.snapshot(data)
                self.data = data
                self.years = WrappedStory.selectableYears(data.knownYears + [year],
                                                          defaultYear: WrappedStory.year())
                self.phase = data.slides.isEmpty ? .empty : .ready
            }
        }
    }
}

/// The person's choices for the final receipt, kept per year on this Mac.
enum WrappedSummaryStore {
    static func key(_ year: Int) -> String { "wrappedSummarySelection.\(year)" }

    static func load(year: Int, defaults: UserDefaults = .standard) -> WrappedSummarySelection? {
        defaults.data(forKey: key(year)).flatMap { try? JSONDecoder().decode(WrappedSummarySelection.self, from: $0) }
    }

    static func save(_ selection: WrappedSummarySelection?, year: Int, defaults: UserDefaults = .standard) {
        if let selection, let bytes = try? JSONEncoder().encode(selection) {
            defaults.set(bytes, forKey: key(year))
        } else {
            defaults.removeObject(forKey: key(year))
        }
    }
}

/// Turns slips into PNG files at 3x: 1080 x 1920 for 9:16 and 1080 x 1350 for 4:5.
/// Every picture is drawn from the same options and selection the person sees on screen.
@MainActor
enum WrappedStoryExport {
    nonisolated static let scale: CGFloat = 3

    static func image(_ slide: WrappedStorySlide, data: WrappedStoryData, options: WrappedStoryOptions,
                      selection: WrappedSummarySelection? = nil, scale: CGFloat = scale) -> NSImage? {
        let slides = data.slides(options)
        guard let index = slides.firstIndex(of: slide) else { return nil }
        let renderer = ImageRenderer(content: WrappedReceiptSlideView(
            slide: slide, data: data, number: index + 1, count: slides.count, options: options, selection: selection))
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        return NSImage(cgImage: cg, size: ReceiptStyle.size(options.format))
    }

    static func longImage(data: WrappedStoryData, options: WrappedStoryOptions,
                          selection: WrappedSummarySelection? = nil) -> CGImage? {
        let slides = data.slides(options)
        guard let first = slides.first else { return nil }
        let renderer = ImageRenderer(content: WrappedReceiptSlideView(
            slide: first, data: data, number: 1, count: slides.count,
            options: options, selection: selection, continuous: true))
        renderer.scale = scale
        return renderer.cgImage
    }

    static func png(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// The format is part of the name, so the two shapes of one slip never collide.
    static func fileName(_ slide: WrappedStorySlide, data: WrappedStoryData, options: WrappedStoryOptions) -> String {
        let number = (data.slides(options).firstIndex(of: slide) ?? 0) + 1
        let shape = options.format == .story ? "9x16" : "4x5"
        let position = String(format: "%02d", number)
        return "Tokei-Wrapped-\(data.year)-\(position)-\(slide.rawValue)-\(shape).png"
    }

    static func copy(_ slide: WrappedStorySlide, data: WrappedStoryData, options: WrappedStoryOptions,
                     selection: WrappedSummarySelection? = nil, to pasteboard: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        guard let image = image(slide, data: data, options: options, selection: selection),
              let bytes = png(image), item.setData(bytes, forType: .png) else { return false }
        // Declare both representations before writing. Setting PNG after an
        // NSImage write can leave web clients with only the TIFF representation.
        if let tiff = image.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// Puts the caption on the clipboard as plain text. Nothing is sent anywhere.
    static func copy(caption: String, to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(caption, forType: .string)
    }

    /// The story lives in the menu bar panel, which closes as soon as another window takes
    /// focus. So pictures go straight to Downloads instead of through a save dialog.
    nonisolated static var downloads: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    /// Writes one slip into Downloads and returns the file, or nil when it could not be written.
    static func save(_ slide: WrappedStorySlide, data: WrappedStoryData, options: WrappedStoryOptions,
                     selection: WrappedSummarySelection? = nil, into folder: URL? = downloads) -> URL? {
        guard let folder, let image = image(slide, data: data, options: options, selection: selection),
              let bytes = png(image) else { return nil }
        let url = folder.appendingPathComponent(fileName(slide, data: data, options: options))
        return try? WrappedStoryFiles.save(bytes, to: url)
    }

    /// Writes every slip into a fresh folder of its own inside Downloads and returns that folder.
    static func saveAll(data: WrappedStoryData, options: WrappedStoryOptions,
                        selection: WrappedSummarySelection? = nil, into parent: URL? = downloads) -> URL? {
        let slides = data.slides(options)
        guard let parent, !slides.isEmpty else { return nil }
        return try? WrappedStoryFiles.saveSet(into: parent, year: data.year) { folder in
            for slide in slides {
                let url = autoreleasepool {
                    save(slide, data: data, options: options, selection: selection, into: folder)
                }
                guard url != nil else { throw CocoaError(.fileWriteUnknown) }
            }
        }
    }
}

/// Offline rendering:
/// `Tokei --wrapped-story-shot <payload.json> <folder> [--year 2026] [--format story|feed]
///        [--hide-projects] [--hide-costs] [--closed]`
/// writes every slip of a saved `--dashboard` payload as a PNG without running the collector,
/// plus the story page, the banners and the generated caption. Combine with `--lang` to check
/// each language's layout.
enum WrappedStoryShot {
    static func run(payloadPath: String, folder: String) {
        _ = NSApplication.shared
        let arguments = CommandLine.arguments
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { arguments.count > $0 + 1 ? arguments[$0 + 1] : nil }
        }
        let year = value("--year").flatMap(Int.init) ?? WrappedStory.year()
        let options = WrappedStoryOptions(hideProjects: arguments.contains("--hide-projects"),
                                          hideCosts: arguments.contains("--hide-costs"),
                                          format: value("--format").flatMap(WrappedReceiptFormat.init) ?? .story)
        do {
            let payload = try JSONDecoder().decode(WrappedStoryPayload.self,
                                                   from: Data(contentsOf: URL(fileURLWithPath: payloadPath)))
            let data = WrappedStoryData(payload: payload, year: year,
                                        isClosed: arguments.contains("--closed"), othersName: L("其他"))
            let out = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try MainActor.assumeIsolated {
                for slide in data.slides(options) {
                    guard let image = WrappedStoryExport.image(slide, data: data, options: options),
                          let png = WrappedStoryExport.png(image) else {
                        fputs("Tokei --wrapped-story-shot: render failed for \(slide.rawValue)\n", stderr)
                        exit(1)
                    }
                    try png.write(to: out.appendingPathComponent(
                        WrappedStoryExport.fileName(slide, data: data, options: options)))
                }
                if !data.slides(options).isEmpty {
                    guard let long = WrappedStoryExport.longImage(data: data, options: options),
                          let png = AnnualImageTransfer.png(long) else { exit(1) }
                    try png.write(to: out.appendingPathComponent("Tokei-Wrapped-\(year)-long.png"))
                }
                try data.caption(selection: nil, options: options, text: ReceiptStyle.text)
                    .write(to: out.appendingPathComponent("Tokei-Wrapped-\(year)-caption.txt"),
                           atomically: true, encoding: .utf8)
                // The story page and the entries that open it, to check their layout too. The
                // page is drawn in the smallest panel it has to fit: 440 x 660.
                let panel = Color(red: 0.2, green: 0.21, blue: 0.25)
                let model = WrappedStoryModel(year: year, data: data)
                let page = WrappedStoryView(model: model, initialYear: year, offscreen: true,
                                            initialOptions: options, onClose: {})
                    .fittingPanel(height: 660)
                let chrome: [(String, AnyView)] = [
                    ("viewer", AnyView(page.padding(Theme.outerPad)
                        .frame(width: WrappedStoryView.pageWidth, height: 660, alignment: .top).background(panel))),
                    ("banner", AnyView(WrappedStoryBanner(year: year, estimate: options.hideCosts ? nil : data.personalEstimate, onDismiss: {}) {}
                        .padding(Theme.outerPad).frame(width: Theme.panelWidth).background(panel))),
                    ("banner-wide", AnyView(WrappedStoryBanner(year: year, estimate: options.hideCosts ? nil : data.personalEstimate, onDismiss: {}) {}
                        .padding(Theme.outerPad).frame(width: 640).background(panel))),
                    ("entry", AnyView(WrappedStoryEntry(years: model.years, offscreen: true) { _ in }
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

/// Keep the year and the two destinations in one place as the story changes.
struct AnnualReviewHeader: View {
    @ObservedObject var model: WrappedStoryModel
    let posters: Bool
    var canSwitch = true
    var offscreen = false
    let onClose: () -> Void
    let replay: () -> Void
    let dismiss: () -> Void
    let compact: Bool
    let selectYear: (Int) -> Void
    let switchSection: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if !compact { circle("xmark", L("关闭"), dismiss) }
            circle("chevron.left", L("返回"), onClose)
            yearSelector
            Text(model.data?.scopeLabel ?? "")
                .font(.system(size: 11)).foregroundStyle(Theme.tSecondary).lineLimit(1)
                .minimumScaleFactor(0.8).help(model.data?.scopeLabel ?? "")
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                tab(false, L("年度小票"), "printer")
                tab(true, L("年度海报"), "photo.stack")
            }
            .padding(3)
            .background(.black.opacity(0.24), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.12), lineWidth: 0.7).allowsHitTesting(false))
            .layoutPriority(1)
            circle("arrow.counterclockwise", L("重播年度回顾"), replay)
                .disabled(model.phase != .ready || !canSwitch)
        }
        .foregroundStyle(Theme.tPrimary)
        .frame(height: 30)
    }

    private func circle(_ image: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26).background(.white.opacity(0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private func tab(_ isPoster: Bool, _ title: String, _ symbol: String) -> some View {
        let selected = posters == isPoster
        return Button {
            if !selected { switchSection() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(selected ? ReceiptStyle.ink : Color.white.opacity(0.76))
            .padding(.horizontal, 10).frame(height: 24)
            .background(selected ? ReceiptStyle.paper : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!selected && (!canSwitch || model.phase != .ready))
    }

    @ViewBuilder
    private var yearSelector: some View {
        let label = HStack(spacing: 3) {
            Text(String(model.year)).font(.system(size: 14, weight: .bold)).monospacedDigit()
            if model.years.count > 1 { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
        }.fixedSize()
        if model.years.count > 1, !offscreen {
            Menu {
                ForEach(model.years, id: \.self) { year in
                    Button(String(year)) { selectYear(year) }
                }
            } label: { label }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("选择年份")).help(L("选择年份"))
        } else {
            label
        }
    }
}

/// One stage, one keyboard handler and one pair of fixed hit targets for the entire review.
struct WrappedStoryView: View {
    static let slipScale: CGFloat = 0.85
    /// A smaller desktop scales the entire control surface together.
    static let minimumSlipScale: CGFloat = 0.68
    /// Narrowest panel that fits a slip with a paging button on each side.
    static let pageWidth: CGFloat = 440
    /// A slip of this size takes roughly 1.3 s to come out of a shop's receipt printer. The feed
    /// here runs a little faster than that, at a constant speed like the real thing.
    static let feedDuration: Double = 0.84
    /// How long each slip stays up before the story moves on by itself.
    static let slideDuration: Double = 7

    private static let spacing: CGFloat = 8
    private static let barHeight: CGFloat = 30
    private static let progressHeight: CGFloat = 3
    private static let slotHeight: CGFloat = 6
    private static let thumbnailHeight: CGFloat = 28
    private static let switchHeight: CGFloat = 24
    private static let actionHeight: CGFloat = 32
    private static let statusHeight: CGFloat = 16
    /// Everything on the page except the slip itself, with the gaps between the seven rows.
    static let controlsHeight: CGFloat = barHeight + progressHeight + slotHeight + thumbnailHeight
        + switchHeight + actionHeight + statusHeight + 6 * spacing

    private enum Editor { case caption, summary }

    @ObservedObject var model: WrappedStoryModel
    /// The year this visit opens on. Each visit starts here, whatever was shown last time.
    var initialYear: Int
    /// True while the panel is only being measured: nothing is loaded then.
    var measuring = false
    /// False while the panel is closed, which holds the story where it is.
    var visible = true
    /// True when drawn into an image for checking: controls that only AppKit can draw are
    /// replaced by plain stand-ins.
    var offscreen = false
    var instantOpen: Bool
    var onClose: () -> Void
    let replay: () -> Void
    let dismiss: () -> Void
    @State private var posterPage: AnnualPage?
    @State private var selections: [AnnualPage: Int] = [:]
    @StateObject private var posterImages = AnnualPosterImages()
    private var availableWidth = Self.pageWidth - 2 * Theme.outerPad
    private var stageHeight: CGFloat = 550
    private var controlsWidth: CGFloat { min(availableWidth, 488) }
    private var artHeight: CGFloat { min(stageHeight, floor((availableWidth - 102) / 0.7)) }
    private var trackWidth: CGFloat { min(availableWidth, floor(stageHeight * 0.7) + 118) }
    private var compact: Bool { availableWidth - trackWidth < 322 }

    @State private var printed: Bool

    /// What goes into pictures and captions. Both switches start on for every visit.
    @State private var sharing: WrappedSharingState
    private var options: WrappedStoryOptions { sharing.options }
    private var revealed: Bool { sharing.revealed }
    /// The person's own choices for the final receipt. Nil follows the automatic selection.
    @State private var selection: WrappedSummarySelection?
    /// The caption as edited. Nil follows the generated one.
    private var captionDraft: String? {
        get { sharing.captionDraft }
        nonmutating set { sharing.captionDraft = newValue }
    }
    @State private var editing: Editor?
    @State private var thumbnails: [WrappedStorySlide: NSImage] = [:]
    @State private var renderedKey: ThumbnailKey?
    private var scale = Self.slipScale
    /// The story plays by itself from the moment it opens, like a social app's stories.
    @State private var playback: WrappedStoryPlayback
    /// True while the pointer is held down on the slip, which pauses it for that long.
    @GestureState private var holding = false
    @State private var status: String?
    @State private var saved: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: WrappedStoryModel, initialYear: Int, measuring: Bool = false, visible: Bool = true,
         offscreen: Bool = false, initialOptions: WrappedStoryOptions = WrappedStoryOptions(),
         instantOpen: Bool = false, replay: @escaping () -> Void = {}, dismiss: @escaping () -> Void = {},
         onClose: @escaping () -> Void) {
        self.model = model
        self.initialYear = initialYear
        self.measuring = measuring
        self.visible = visible
        self.offscreen = offscreen
        self.instantOpen = instantOpen
        self.onClose = onClose
        self.replay = replay
        self.dismiss = dismiss
        _printed = State(initialValue: offscreen || measuring || instantOpen)
        _playback = State(initialValue: WrappedStoryPlayback())
        _sharing = State(initialValue: WrappedSharingState(options: initialOptions))
    }

    /// Room for a slip in either format: the 4:5 picture is centred in the 9:16 space, so the
    /// controls do not move when the format changes.
    private var slipArea: CGSize {
        CGSize(width: ReceiptStyle.size.width * scale, height: ReceiptStyle.size.height * scale)
    }

    /// What is drawn on screen: the outgoing picture, or the private look.
    private var shown: WrappedStoryOptions { sharing.shown }

    /// Keep every control in reach on a laptop: the slip shrinks until the page fits the panel.
    /// Export resolution is independent of this.
    func fittingPanel(height: CGFloat?, width: CGFloat = Self.pageWidth) -> Self {
        guard let height else { return self }
        var view = self
        let available = height - 2 * Theme.outerPad - Self.controlsHeight
        view.availableWidth = width - 2 * Theme.outerPad
        view.stageHeight = available + Self.slotHeight
        let horizontal = (view.availableWidth - 110) / ReceiptStyle.size.width
        view.scale = max(Self.minimumSlipScale, min(1.25, horizontal, available / ReceiptStyle.size.height))
        return view
    }

    private var moments: [AnnualMoment] {
        guard !offscreen, !measuring, model.phase == .ready, let data = model.data else { return [] }
        return AnnualMoment.available(year: data.year, through: data.today)
    }

    var body: some View {
        let events = moments
        VStack(spacing: Self.spacing) {
            topBar
            switch model.phase {
            case .loading:
                placeholder { AnnualPrintWait(title: L("正在打印…"), active: visible) }
            case .failed:
                placeholder {
                    Text(L("年度小票没能打印出来"))
                    Button(L("重试")) { model.load(year: model.year) }
                }
            case .empty:
                placeholder { Text(model.data?.cursorOnlyLabel ?? L("%@ 年还没有可打印的用量", String(model.year))) }
            case .ready:
                if let data = model.data, !data.slides.isEmpty { story(data) }
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            if !offscreen {
                AnnualScenery(scene: scene, visible: visible, quiet: reduceMotion,
                              rail: trackWidth, compact: compact, hasTimeline: !events.isEmpty)
                    .padding(-Theme.outerPad)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if !events.isEmpty, editing == nil, let data = model.data {
                let count = data.slides(shown).count
                let page = posterPage.map { count + $0.number - 1 } ?? playback.index
                AnnualTimeline(moments: events, page: page, receipts: count, rail: trackWidth,
                               compact: compact, moving: visible && !reduceMotion, pause: stopForAction)
                    .padding(-Theme.outerPad)
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            guard !measuring, !offscreen else { return }
            // With Reduce Motion on, nothing moves until the user asks for it.
            if reduceMotion { printed = true; playback.playing = false }
            selection = WrappedSummaryStore.load(year: initialYear)
            // The parent AnnualReviewSession owns reads for both sections.
            // A child may appear first, before the projection has been set.
        }
        .onChange(of: reduceMotion) { if $0 { printed = true; playback.playing = false } }
        .onReceive(model.turns) { direction in
            guard !measuring, !offscreen, editing == nil, model.phase == .ready,
                  let slides = model.data?.slides(shown), !slides.isEmpty else { return }
            let order = AnnualReadingOrder(receipts: slides.count,
                                           current: min(playback.index, slides.count - 1), page: posterPage)
            turn(direction, order: order)
        }
        .onExitCommand {
            if editing != nil { editing = nil }
            else if revealed { sharing.revealed = false }
            else { onClose() }
        }
        .onChange(of: visible) { isOpen in
            guard !measuring, !offscreen else { return }
            if !isOpen {
                // A private look never survives switching away from the album.
                playback.playing = false
                resetPrivacy()
            }
        }
        .onChange(of: model.year) { year in
            selection = WrappedSummaryStore.load(year: year)
            resetPrivacy()
            posterPage = nil
            selections = [:]
            status = nil
            saved = nil
        }
        .onChange(of: model.data?.slides(shown) ?? []) { [previous = model.data?.slides(shown) ?? []] slides in
            playback.reconcile(from: previous, to: slides)
        }
    }

    private var scene: AnnualNarrative {
        guard let data = model.data, model.phase == .ready else { return .empty(year: model.year) }
        let slides = data.slides(shown)
        guard !slides.isEmpty else { return .empty(year: model.year) }
        let current = min(playback.index, slides.count - 1)
        let order = AnnualReadingOrder(receipts: slides.count, current: current, page: posterPage)
        return AnnualNarrative(data: data, slide: slides[current], options: shown, order: order,
                               poster: model.poster, selected: posterPage.flatMap { selections[$0] })
    }

    private var topBar: some View {
        AnnualReviewHeader(model: model, posters: posterPage != nil, canSwitch: editing == nil && !revealed,
                           offscreen: offscreen, onClose: onClose, replay: replay, dismiss: dismiss,
                           compact: availableWidth < 460, selectYear: choose) {
            changeSection(posterPage == nil ? .tide : nil)
        }
        .frame(width: min(availableWidth - 12, 514))
        .padding(.horizontal, 12).padding(.vertical, 5)
        .annualGlass(corner: 22)
        .frame(height: Self.barHeight)
    }

    private func changeSection(_ page: AnnualPage?) {
        guard !revealed, editing == nil else { return }
        stopForAction()
        if playback.finished, let count = model.data?.slides(shown).count {
            playback.jump(to: count - 1, count: count)
        }
        if page == nil, posterPage != nil { printed = true }
        withAnimation(reduceMotion ? nil : .timingCurve(0.2, 0.78, 0.22, 1, duration: 0.31)) {
            posterPage = page
        }
    }

    private func turn(_ offset: Int, order: AnnualReadingOrder) {
        guard editing == nil, let destination = order.turn(offset) else { return }
        stopForAction()
        switch destination {
        case .poster(let page):
            changeSection(page)
        case .receipt(let target):
            if posterPage != nil { changeSection(nil) }
            playback.jump(to: target, count: order.receipts)
        }
    }

    private func iconButton(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.tSecondary)
                .frame(width: 24, height: Self.barHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .help(name)
    }

    /// Stands in for the story at the same height, so the panel does not jump when it arrives.
    private func placeholder<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 10, content: content)
            .font(.system(size: 13)).foregroundStyle(Theme.tSecondary)
            .frame(maxWidth: .infinity)
            .padding(20).annualGlass(corner: 22)
        .frame(height: stageHeight - Self.slotHeight + Self.controlsHeight - Self.barHeight - Self.spacing)
    }

    // MARK: - Story

    @ViewBuilder
    private func story(_ data: WrappedStoryData) -> some View {
        let slides = data.slides(shown)
        let current = min(playback.index, slides.count - 1)
        let slide = slides[current]

        let order = AnnualReadingOrder(receipts: slides.count, current: current, page: posterPage)
        WrappedStoryProgress(count: order.count, current: order.index,
                             running: posterPage == nil && playback.playing && visible && !holding && !measuring && editing == nil && !revealed,
                             duration: Self.slideDuration,
                             // The timer starts once the slip has finished printing.
                             delay: reduceMotion || (instantOpen && current == 0) ? 0.15 : Self.feedDuration,
                             restart: slide, poster: posterPage) {
            guard posterPage == nil, visible, playback.playing, !holding, editing == nil, !revealed else { return }
            playback.advance(count: slides.count)
            if playback.finished { changeSection(.tide) }
        }
        .frame(width: controlsWidth)
        .background(Capsule().fill(AlbumInk.night.opacity(0.52)))

        if let editing {
            Group {
                switch editing {
                case .caption: captionEditor(data)
                case .summary: summaryEditor(data)
                }
            }
            .frame(width: controlsWidth - 22, height: stageHeight + Self.thumbnailHeight + Self.switchHeight
                   + Self.actionHeight + Self.statusHeight + 4 * Self.spacing, alignment: .top)
            .padding(12).annualGlass(corner: 18)
        } else {
            ZStack(alignment: .top) {
                if let posterPage, let poster = model.poster {
                    AnnualPosterDeck(poster: poster, page: posterPage, height: artHeight, stageHeight: stageHeight,
                                     controlsWidth: controlsWidth, visible: visible, images: posterImages,
                                     selections: $selections, selectPage: { changeSection($0) })
                        .id(poster.id)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 12)))
                } else {
                    receipt(data, slide: slide, slides: slides, current: current)
                        .transition(reduceMotion || revealed ? .identity : .opacity.combined(with: .offset(y: -9)))
                }
                // These buttons live outside the changing page. A second click
                // at the same coordinates can never hit the slider or Share.
                HStack(spacing: 0) {
                    navButton("chevron.left", L("上一张"), disabled: !order.canGoBack) { turn(-1, order: order) }
                    Spacer(minLength: 0)
                    navButton("chevron.right", L("下一张"),
                              disabled: !order.canGoForward || (revealed && current == slides.count - 1)) {
                        turn(1, order: order)
                    }
                }
                .frame(width: trackWidth, height: stageHeight)
            }
        }
    }

    private func receipt(_ data: WrappedStoryData, slide: WrappedStorySlide,
                         slides: [WrappedStorySlide], current: Int) -> some View {
        VStack(spacing: Self.spacing) {
            let paperHeight = ReceiptStyle.size(options.format).height * scale
            VStack(spacing: 0) {
                // One slip view stays on screen: its header holds still while the roll of paper
                // below it feeds, the way paper leaves a receipt printer. The private
                // estimate stays in this roll and never enters an export renderer.
                WrappedReceiptSlideView(slide: slide, data: data, number: current + 1, count: slides.count,
                                        options: shown, selection: selection, desk: .clear, roll: slides,
                                        // With Reduce Motion on the slip changes in place.
                                        feed: reduceMotion ? nil : .linear(duration: Self.feedDuration),
                                        localEstimate: !offscreen && !measuring && sharing.showsPrivatePrice
                                            ? data.personalEstimate : nil)
                    .scaleEffect(scale, anchor: .top)
                    .frame(width: slipArea.width, height: paperHeight, alignment: .top)
                    .offset(y: printed || reduceMotion ? 0 : paperHeight)
                    .clipped()
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                    .task {
                        guard !printed, !reduceMotion else { return }
                        // Commit the clipped first frame before advancing the paper.
                        do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                        withAnimation(.timingCurve(0.30, 0.06, 0.16, 1, duration: Self.feedDuration)) {
                            printed = true
                        }
                    }
                    // Press and hold the slip to keep it up a little longer.
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .updating($holding) { _, state, _ in state = true })
                // The printer's slot, at the bottom: the paper comes up out of it.
                Capsule()
                    .fill(LinearGradient(colors: [.black, Color(white: 0.10)], startPoint: .top, endPoint: .bottom))
                    .frame(width: slipArea.width + 14, height: 12)
                    .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.75))
                    .overlay(Capsule().fill(Color(red: 1, green: 0.74, blue: 0.51))
                        .frame(width: 24, height: 2).shadow(color: .orange, radius: 4))
                    .padding(.top, -6)
                    .zIndex(1)
            }
            .frame(height: stageHeight)
            .overlay {
                if !offscreen && !revealed {
                    PaperGlint(active: visible && !reduceMotion && printed, reverse: false)
                        .id(slide)
                        .frame(width: slipArea.width, height: paperHeight)
                        .offset(y: -Self.slotHeight / 2).allowsHitTesting(false)
                }
            }
            .task(id: slide) {
                guard slide == .summary, let poster = model.poster, visible, !offscreen else { return }
                _ = await posterImages.render(poster, .tide, selections[.tide] ?? poster.best(.tide))
            }

            VStack(spacing: Self.spacing) {
                HStack(spacing: 8) {
                    let play = iconButton(playback.playing ? "pause.fill" : "play.fill",
                                          playback.playing ? L("暂停") : L("播放"), action: togglePlaying)
                    play.keyboardShortcut(.space, modifiers: []).disabled(revealed)
                    thumbnailStrip(data, slides: slides, current: current)
                    iconButton("forward.end.fill", L("跳到总结")) { jumpToSummary() }
                }.frame(height: Self.thumbnailHeight)
                switches(data)
                actions(data, slide: slide, count: data.slides(options).count)

                HStack(spacing: 8) {
                    if !revealed && editing == nil && status == nil && current == slides.count - 1 {
                        Button { changeSection(.tide) } label: {
                            HStack(spacing: 5) {
                                Text(L("揭晓三张海报"))
                                Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold))
                            }.foregroundStyle(Color(red: 1, green: 0.83, blue: 0.65))
                        }.buttonStyle(.plain)
                    } else {
                        Text(revealed ? L("私下查看中，导出的图片仍按隐藏设置") : (status ?? L("方向键翻页 · 空格键暂停")))
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    if let saved, !revealed {
                        Button(L("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                            .buttonStyle(.plain).foregroundStyle(Theme.claude)
                    }
                }
                .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
                .frame(maxWidth: .infinity).frame(height: Self.statusHeight)
            }
            .annualTools(width: controlsWidth)
        }
    }

    // MARK: - Thumbnails

    private struct ThumbnailKey: Hashable {
        var year: Int
        var language: String
        var options: WrappedStoryOptions
        var selection: WrappedSummarySelection?
        var revision: Int
        var slides: [WrappedStorySlide]
    }

    /// A small picture of every slip. Clicking one goes straight to it.
    private func thumbnailStrip(_ data: WrappedStoryData, slides: [WrappedStorySlide], current: Int) -> some View {
        let size = ReceiptStyle.size(options.format)
        let height = Self.thumbnailHeight
        let width = height * size.width / size.height
        let key = ThumbnailKey(year: data.year, language: AppLanguage.current.rawValue, options: shown,
                               selection: selection, revision: model.revision, slides: slides)
        return HStack(spacing: 4) {
            ForEach(Array(slides.enumerated()), id: \.element) { index, slide in
                Button {
                    stopForAction()
                    playback.jump(to: index, count: slides.count)
                } label: {
                    Group {
                        if offscreen {
                            // An offscreen render cannot wait for the cached pictures.
                            WrappedReceiptSlideView(slide: slide, data: data, number: index + 1, count: slides.count,
                                                    options: shown, selection: selection)
                                .scaleEffect(height / size.height, anchor: .topLeading)
                                .frame(width: width, height: height, alignment: .topLeading)
                        } else if key == renderedKey, let image = thumbnails[slide] {
                            Image(nsImage: image).resizable().interpolation(.high)
                        } else {
                            ReceiptStyle.paper
                        }
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(RoundedRectangle(cornerRadius: 2)
                        .stroke(index == current ? Theme.claude : Color.white.opacity(0.18),
                                lineWidth: index == current ? 1.5 : 1))
                    .opacity(index == current ? 1 : 0.75)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(index + 1) / \(slides.count)")
            }
        }
        .frame(height: height)
        .task(id: key) {
            guard !measuring, !offscreen, key != renderedKey else { return }
            await renderThumbnails(data, key: key)
        }
    }

    /// Draws the small pictures from the same options as the slip on show, one at a time so the
    /// page stays responsive, and gives up as soon as those options change.
    @MainActor
    private func renderThumbnails(_ data: WrappedStoryData, key: ThumbnailKey) async {
        var pictures: [WrappedStorySlide: NSImage] = [:]
        for slide in key.slides {
            if Task.isCancelled { return }
            pictures[slide] = WrappedStoryExport.image(slide, data: data, options: key.options,
                                                       selection: key.selection, scale: 0.3)
            await Task.yield()
        }
        guard !Task.isCancelled else { return }
        thumbnails = pictures
        renderedKey = key
    }

    // MARK: - Privacy and format

    private func switches(_ data: WrappedStoryData) -> some View {
        HStack(spacing: 10) {
            check(L("隐藏项目名"), key: \.hideProjects)
            check(L("分享时隐藏费用"), key: \.hideCosts)
            Button {
                stopForAction()
                sharing.revealed.toggle()
                sharing.showLocalEstimate = false
            } label: {
                Image(systemName: revealed ? "eye.fill" : "eye").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(revealed ? Theme.claude : Color.white.opacity(0.62))
                    .frame(width: 24, height: Self.switchHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("私下查看隐藏的内容"))
            .help(L("私下查看隐藏的内容"))
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach(WrappedReceiptFormat.allCases) { format in
                    Button {
                        stopForAction()
                        sharing.options.format = format
                    } label: {
                        Text(format == .story ? "9:16" : "4:5")
                            .font(.system(size: 11, weight: options.format == format ? .bold : .medium)).monospacedDigit()
                            .foregroundStyle(options.format == format ? ReceiptStyle.ink : Color.white.opacity(0.72))
                            .padding(.horizontal, 7).frame(height: 20)
                            .background(Capsule().fill(options.format == format ? ReceiptStyle.paper : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(format == .story ? L("竖版 9:16") : L("动态 4:5"))
                    .help(format == .story ? L("竖版 9:16") : L("动态 4:5"))
                    .accessibilityAddTraits(options.format == format ? .isSelected : [])
                }
            }
            .padding(2).background(Capsule().fill(Color.white.opacity(0.07)))
        }
        .frame(height: Self.switchHeight)
    }

    /// Drawn by hand, since the system checkbox does not survive offscreen rendering.
    private func check(_ title: String, key: WritableKeyPath<WrappedStoryOptions, Bool>) -> some View {
        let on = options[keyPath: key]
        return Button {
            stopForAction()
            sharing.changePrivacy(key)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(on ? Theme.claude : Color.white.opacity(0.62))
                Text(title).font(.system(size: 12)).foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(minHeight: Self.switchHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Sharing

    @ViewBuilder
    private func actions(_ data: WrappedStoryData, slide: WrappedStorySlide, count: Int) -> some View {
        if revealed {
            // The private look is never what gets shared. Going back shows the exact picture
            // that will be copied or saved, before any of the sharing buttons can be pressed.
            actionButton(L("查看将要分享的图片"), primary: true) {
                sharing.revealed = false
                status = nil
            }
        } else {
            AnnualShareActions(offscreen: offscreen, pause: stopForAction, report: { status = $0 }, copyPage: {
                WrappedStoryExport.copy(slide, data: data, options: options, selection: selection)
            }) {
                Button(L("保存图片")) {
                    stopForAction()
                    report(WrappedStoryExport.save(slide, data: data, options: options, selection: selection))
                }
                Button(L("保存全部 %@ 张", count)) {
                    stopForAction()
                    report(WrappedStoryExport.saveAll(data: data, options: options, selection: selection))
                }
                Divider()
                Button(L("自定义总结")) { open(.summary) }
                Button(L("文案")) { open(.caption) }
            } render: { [options, selection] wholeYear in
                if wholeYear {
                    return WrappedStoryExport.longImage(data: data, options: options, selection: selection)
                }
                return WrappedStoryExport.image(slide, data: data, options: options, selection: selection)?
                    .cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            .id(options)
            .id(model.year)
            .frame(height: Self.actionHeight)
        }
    }

    /// The caption: generated from the selected highlights, editable, and only ever copied.
    private func captionEditor(_ data: WrappedStoryData) -> some View {
        let generated = data.caption(selection: selection, options: options, text: ReceiptStyle.text)
        return VStack(alignment: .leading, spacing: 8) {
            Text(L("分享文案")).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tPrimary)
            Group {
                if offscreen {
                    Text(captionDraft ?? generated).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8)
                } else {
                    TextEditor(text: Binding(get: { captionDraft ?? generated }, set: { captionDraft = $0 }))
                        .scrollContentBackground(.hidden).padding(4)
                }
            }
            .font(.system(size: 12.5)).foregroundStyle(.white)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.07)))
            Text(L("文案只在本机生成，不会自动发布到任何平台。"))
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                actionButton(L("重置")) { captionDraft = nil }
                Spacer(minLength: 0)
                actionButton(L("复制文案"), primary: true) {
                    status = WrappedStoryExport.copy(caption: captionDraft ?? generated) ? L("文案已复制") : L("文案没能复制")
                }
                .frame(maxWidth: 170)
                actionButton(L("完成")) { editing = nil }
            }
        }
    }

    /// Choose the final receipt's headline, up to three supporting stats and a badge. Only
    /// facts that may be shared under the current privacy settings are offered.
    private func summaryEditor(_ data: WrappedStoryData) -> some View {
        let chosen = data.resolved(selection, options: options)
        let facts = data.highlights(options: options, text: ReceiptStyle.text)
        let badges = data.achievements(options)
        func pick(_ change: (inout WrappedSummarySelection) -> Void) {
            var next = chosen
            change(&next)
            selection = data.resolved(next, options: options)
            WrappedSummaryStore.save(selection, year: data.year)
            captionDraft = nil
        }
        func stat(_ index: Int) -> Binding<WrappedHighlight?> {
            Binding(get: { index < chosen.stats.count ? chosen.stats[index] : nil }, set: { value in
                pick { $0.setStat(value, at: index) }
            })
        }
        return VStack(alignment: .leading, spacing: 9) {
            Text(L("自定义总结小票")).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tPrimary)
            editorRow(L("主打数字")) {
                Picker("", selection: Binding(get: { chosen.headline }, set: { value in pick { $0.setHeadline(value) } })) {
                    ForEach(facts) { Text("\($0.label) · \($0.value)").tag($0.id) }
                }
            }
            ForEach(0..<3, id: \.self) { index in
                editorRow(L("辅助数据 %@", index + 1)) {
                    Picker("", selection: stat(index)) {
                        Text(L("不显示")).tag(WrappedHighlight?.none)
                        ForEach(facts.filter { $0.id != chosen.headline }) {
                            Text("\($0.label) · \($0.value)").tag(WrappedHighlight?.some($0.id))
                        }
                    }
                }
            }
            editorRow(L("徽章")) {
                Picker("", selection: Binding(get: { chosen.badge }, set: { value in pick { $0.badge = value } })) {
                    Text(L("不显示")).tag("")
                    ForEach(badges) { Text(WrappedAchievement.displayTitle($0.title)).tag($0.title) }
                }
            }
            Text(L("被隐藏的内容不会出现在这里，已选的会自动换成可分享的数据。"))
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                actionButton(L("恢复自动")) {
                    selection = nil
                    WrappedSummaryStore.save(nil, year: data.year)
                    captionDraft = nil
                }
                Spacer(minLength: 0)
                actionButton(L("完成"), primary: true) {
                    editing = nil
                    jumpToSummary()
                }
                .frame(maxWidth: 150)
            }
        }
    }

    private func editorRow<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12)).foregroundStyle(.white.opacity(0.82))
                .frame(width: 96, alignment: .leading).lineLimit(1).minimumScaleFactor(0.7)
            content().labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 26)
    }

    // MARK: - Actions

    /// Choosing, editing and sharing all hold the story still.
    private func stopForAction() {
        playback.playing = false
        saved = nil
        status = nil
    }

    private func open(_ editor: Editor) {
        stopForAction()
        sharing.revealed = false
        editing = editor
    }

    private func resetPrivacy() {
        sharing.resetPrivacy()
        editing = nil
        status = nil
        saved = nil
        thumbnails = [:]
        renderedKey = nil
    }

    private func choose(_ year: Int) {
        guard year != model.year else { return }
        resetPrivacy()
        playback = WrappedStoryPlayback(playing: false)
        model.load(year: year)
    }

    private func jumpToSummary() {
        guard let count = model.data?.slides(shown).count, count > 0 else { return }
        stopForAction()
        editing = nil
        playback.jump(to: count - 1, count: count)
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
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .background(Circle().fill(AlbumInk.night.opacity(0.74)))
                .shadow(color: .black.opacity(0.27), radius: 8, y: 3)
                .overlay(Circle().stroke(.white.opacity(0.23), lineWidth: 0.85))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).foregroundStyle(AlbumInk.ivory)
        .opacity(disabled ? 0.53 : 1).disabled(disabled)
        .accessibilityLabel(name).help(name)
    }

    private func actionButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .frame(maxWidth: primary ? .infinity : nil, minHeight: Self.actionHeight)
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

/// The year-round entry to the posters and receipts from the stats page.
struct WrappedStoryEntry: View {
    /// Years with usage, newest first.
    let years: [Int]
    var offscreen = false
    var action: (Int) -> Void
    @State private var picked: Int?
    @State private var hovering = false

    private var year: Int { WrappedStory.selectedYear(picked, years: years) }

    var body: some View {
        HStack(spacing: 10) {
            Button { action(year) } label: {
                HStack(spacing: 10) {
                    StoryCoverStack(hovering: hovering).frame(width: 42, height: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("年度回顾")).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tPrimary)
                        Text(L("翻完年度小票，收藏三张海报")).font(.system(size: 11)).foregroundStyle(Theme.tSecondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(L("我的 %@ 年度回顾", String(year)))
            Spacer(minLength: 4)
            let label = HStack(spacing: 3) {
                Text(String(year)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
                if years.count > 1 { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .foregroundStyle(Theme.tSecondary)
            if years.count > 1, !offscreen {
                Menu {
                    ForEach(years, id: \.self) { item in Button(String(item)) { picked = item } }
                } label: { label }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L("选择年份"))
            } else {
                label
            }
            Button { action(year) } label: {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28).background(Color.white.opacity(0.08), in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("查看"))
            .help(L("查看"))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background { invitationSurface(hovering: hovering) }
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
    let poster: AnnualPage?
    var onFinish: () -> Void

    /// Seconds into the current slip. Negative while the slip is still printing.
    @State private var elapsed = 0.0
    @State private var timedSlide: WrappedStorySlide?

    private struct Playback: Equatable {
        let slide: WrappedStorySlide
        let poster: AnnualPage?
        let running: Bool
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                GeometryReader { proxy in
                    Capsule().fill(Color.white.opacity(0.22))
                    Capsule().fill(AlbumInk.gold)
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
        .task(id: Playback(slide: restart, poster: poster, running: running)) {
            if poster != nil {
                elapsed = 0
                timedSlide = nil
                return
            }
            if timedSlide != restart {
                elapsed = -delay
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
        if segment < current || (segment == current && poster != nil) { return 1 }
        if segment > current { return 0 }
        return CGFloat(min(1, max(running ? 0 : 0.16, elapsed / duration)))
    }
}

private func invitationSurface(hovering: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
    return ZStack {
        shape.fill(LinearGradient(colors: [Color(red: 0.06, green: 0.16, blue: 0.295),
                                            Color(red: 0.08, green: 0.115, blue: 0.19),
                                            Color(red: 0.20, green: 0.15, blue: 0.15)],
                                  startPoint: .leading, endPoint: .trailing))
        shape.fill(Color.white.opacity(hovering ? 0.045 : 0))
        shape.strokeBorder(Color(red: 1, green: 0.78, blue: 0.52).opacity(hovering ? 0.50 : 0.23))
    }
}

/// A miniature invitation. The high-resolution plate is loaded only after opening.
private struct StoryCoverStack: View {
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 64, size.height / 60)
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            let shape = Path(roundedRect: CGRect(x: -17, y: -23, width: 34, height: 46), cornerRadius: 4)
            let cream = Color(red: 1, green: 0.92, blue: 0.76)
            let sunset = Color(red: 1, green: 0.36, blue: 0.15)
            let sky = Color(red: 0.028, green: 0.080, blue: 0.19)
            for (offset, angle, color) in [(9.0, 14.0, sunset), (1.0, 2.0, cream), (-8.0, -10.0, sky)] {
                var card = context
                card.translateBy(x: offset, y: 0)
                card.rotate(by: .degrees(angle))
                card.fill(shape, with: .color(color))
                card.stroke(shape, with: .color(.white.opacity(0.35)), lineWidth: 0.8)
                guard offset < 0 else { continue }
                card.clip(to: shape)
                card.fill(Path(ellipseIn: CGRect(x: -5, y: -12, width: 13, height: 13)), with: .color(sunset))
                for (x, y) in [(-10.0, -14.0), (7, -18), (12, -4)] {
                    card.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)), with: .color(cream))
                }
                var wave = Path()
                wave.move(to: CGPoint(x: -18, y: 0))
                wave.addCurve(to: CGPoint(x: 8, y: 1), control1: CGPoint(x: -6, y: 0),
                              control2: CGPoint(x: 0, y: -16))
                wave.addCurve(to: CGPoint(x: 18, y: 5), control1: CGPoint(x: -3, y: -5),
                              control2: CGPoint(x: 0, y: 15))
                wave.addLine(to: CGPoint(x: 18, y: 24))
                wave.addLine(to: CGPoint(x: -18, y: 24))
                wave.closeSubpath()
                for (shift, tint) in [(0.0, Theme.codex), (3.0, Color(red: 0.04, green: 0.24, blue: 0.61))] {
                    card.translateBy(x: 0, y: shift)
                    card.fill(wave, with: .color(tint))
                }
                var foam = Path()
                foam.move(to: CGPoint(x: -18, y: 11))
                foam.addCurve(to: CGPoint(x: 18, y: 12), control1: CGPoint(x: -6, y: 2),
                              control2: CGPoint(x: 0, y: 18))
                card.stroke(foam, with: .color(cream.opacity(0.9)), lineWidth: 1.5)
            }
        }
        .rotationEffect(.degrees(hovering && !reduceMotion ? -6 : 0))
        .offset(y: hovering && !reduceMotion ? -2 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: hovering)
        .accessibilityHidden(true)
    }
}

/// Short decodes should go straight to the picture. Show the little jacket
/// only if loading takes long enough to be noticeable.
struct AnnualPrintWait: View {
    let title: String
    let active: Bool
    @State private var waiting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            StoryCoverStack(hovering: waiting && active).frame(width: 70, height: 70)
            Text(title).font(.system(size: 13, weight: .medium))
                .foregroundStyle(ReceiptStyle.paper)
        }
        .opacity(waiting ? 1 : 0)
        .accessibilityLabel(L("加载中…"))
        .task {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { waiting = true }
        }
    }
}

/// One opening target and a separate dismiss target, including on a 322 pt panel.
struct WrappedStoryBanner: View {
    let year: Int
    var estimate: AnnualEstimate? = nil
    let onDismiss: () -> Void
    let action: () -> Void
    @State private var hovering = false
    @State private var closing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func invitationText(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(title).font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.tPrimary).lineLimit(1).minimumScaleFactor(0.78)
                if let estimate {
                    Text(estimate.label).font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.tSecondary).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.white.opacity(0.085), in: Capsule())
                }
            }
            if let estimate {
                Text(verbatim: estimate.amount)
                    .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(AlbumInk.gold)
                    .lineLimit(1).minimumScaleFactor(0.72).allowsTightening(true)
                if let comparison = estimate.comparison {
                    Text(comparison).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.tSecondary).lineLimit(1).minimumScaleFactor(0.75).allowsTightening(true)
                }
            } else {
                Text(L("翻完年度小票，收藏三张海报")).font(.system(size: 11))
                    .foregroundStyle(Theme.tSecondary).lineLimit(2).minimumScaleFactor(0.9)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let title = L("我的 %@ 年度回顾", String(year))
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 10) {
                    StoryCoverStack(hovering: hovering).frame(width: estimate == nil ? 55 : 45, height: 54)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            invitationText(title).frame(minWidth: estimate == nil ? 115 : 215)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color(red: 1, green: 0.73, blue: 0.52))
                                .frame(width: 26, height: 26)
                                .background(Theme.claude.opacity(hovering ? 0.25 : 0.13), in: Circle())
                        }
                        invitationText(title)
                    }
                }
                .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(estimate == nil ? L("翻完年度小票，收藏三张海报") : L("成本按 API 价估算,非订阅实付"))
            .accessibilityLabel(([title] + (estimate?.lines ?? [])).joined(separator: " · "))
            .accessibilityHint(L("翻完年度小票，收藏三张海报"))
            .onHover { hovering = $0 }

            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(closing ? Theme.tPrimary : Theme.tTertiary)
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(closing ? 0.11 : 0), in: Circle())
                    .padding(3).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("本年度不再提醒，仍可在数据面板查看"))
            .accessibilityLabel(L("本年度不再提醒，仍可在数据面板查看"))
            .onHover { closing = $0 }
            .padding(.trailing, 5)
        }
        .background { invitationSurface(hovering: hovering) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
