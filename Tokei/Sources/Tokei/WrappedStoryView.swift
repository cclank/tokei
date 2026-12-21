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
    private var requests = WrappedStoryRequests()

    init(year: Int) {
        self.year = year
        years = [year]
    }

    /// Starts with numbers already in hand, for offline rendering.
    init(year: Int, data: WrappedStoryData) {
        self.year = year
        self.data = data
        years = WrappedStory.selectableYears(data.knownYears + [year], defaultYear: year)
        phase = data.slides.isEmpty ? .empty : .ready
    }

    /// Reads a year. Numbers already on screen for the same year stay there until the new ones
    /// arrive; a different year clears them at once. The collector runs off the main thread, and
    /// an answer for a year the person has since moved away from is dropped.
    func load(year: Int) {
        let request = requests.begin()
        if self.year != year {
            data = nil
            self.year = year
        }
        if data == nil { phase = .loading }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DataLoader.runScriptRaw(args: ["--dashboard", "--period", String(year)], timeout: 60)
            let payload = result.exitCode == 0 && !result.timedOut
                ? try? JSONDecoder().decode(WrappedStoryPayload.self, from: result.stdoutData)
                : nil
            DispatchQueue.main.async {
                guard self.requests.isCurrent(request) else { return }
                guard let payload, payload.wrapped.period == String(year) else {
                    fputs("Tokei wrapped story failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
                    if self.data == nil { self.phase = .failed }
                    return
                }
                let data = WrappedStoryData(payload: payload, year: year,
                                            isClosed: WrappedStory.isClosed(year: year),
                                            othersName: L("其他"))
                self.revision = request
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
                    ("banner", AnyView(WrappedStoryBanner(year: year, onDismiss: {}) {}
                        .padding(Theme.outerPad).frame(width: Theme.panelWidth).background(panel))),
                    ("banner-wide", AnyView(WrappedStoryBanner(year: year) {}
                        .padding(Theme.outerPad).frame(width: 420).background(panel))),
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

/// The story page of the menu bar panel: one slip at a time, with paging, a thumbnail strip, the
/// privacy switches and the sharing actions. It replaces the panel's content the way the
/// settings page does.
struct WrappedStoryView: View {
    static let slipScale: CGFloat = 0.85
    /// The slip is never drawn smaller than this; a shorter panel scrolls instead.
    static let minimumSlipScale: CGFloat = 0.68
    /// Narrowest panel that fits a slip with a paging button on each side.
    static let pageWidth: CGFloat = 440
    /// A slip of this size takes roughly 1.3 s to come out of a shop's receipt printer. The feed
    /// here runs a little faster than that, at a constant speed like the real thing.
    static let feedDuration: Double = 1.1
    /// How long each slip stays up before the story moves on by itself.
    static let slideDuration: Double = 7

    private static let spacing: CGFloat = 7
    private static let barHeight: CGFloat = 24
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
    var onClose: () -> Void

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
    @State private var playback = WrappedStoryPlayback()
    /// True while the pointer is held down on the slip, which pauses it for that long.
    @GestureState private var holding = false
    @State private var status: String?
    @State private var saved: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: WrappedStoryModel, initialYear: Int, measuring: Bool = false, visible: Bool = true,
         offscreen: Bool = false, initialOptions: WrappedStoryOptions = WrappedStoryOptions(),
         onClose: @escaping () -> Void) {
        self.model = model
        self.initialYear = initialYear
        self.measuring = measuring
        self.visible = visible
        self.offscreen = offscreen
        self.onClose = onClose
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
    func fittingPanel(height: CGFloat?) -> Self {
        guard let height else { return self }
        var view = self
        let available = height - 2 * Theme.outerPad - Self.controlsHeight
        view.scale = min(Self.slipScale, max(Self.minimumSlipScale, available / ReceiptStyle.size.height))
        return view
    }

    var body: some View {
        VStack(spacing: Self.spacing) {
            topBar
            switch model.phase {
            case .loading:
                placeholder { ProgressView().controlSize(.small); Text(L("正在打印…")) }
            case .failed:
                placeholder {
                    Text(L("年度小票没能打印出来"))
                    Button(L("重试")) { model.load(year: model.year) }
                }
            case .empty:
                placeholder { Text(L("%@ 年还没有可打印的用量", String(model.year))) }
            case .ready:
                if let data = model.data, !data.slides.isEmpty { story(data) }
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            guard !measuring, !offscreen else { return }
            // With Reduce Motion on, nothing moves until the user asks for it.
            if reduceMotion { playback.playing = false }
            selection = WrappedSummaryStore.load(year: initialYear)
            model.load(year: initialYear)
        }
        .onChange(of: reduceMotion) { if $0 { playback.playing = false } }
        .onChange(of: visible) { isOpen in
            guard !measuring, !offscreen else { return }
            if isOpen {
                model.load(year: model.year)
            } else {
                // The popover is retained across visits. Never reopen it into
                // the unmasked preview, a private draft or stale thumbnails.
                resetPrivacy()
            }
        }
        .onChange(of: model.year) { year in
            selection = WrappedSummaryStore.load(year: year)
            captionDraft = nil
            status = nil
            saved = nil
        }
        .onChange(of: model.data?.slides(shown) ?? []) { [previous = model.data?.slides(shown) ?? []] slides in
            playback.reconcile(from: previous, to: slides)
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Button(action: onClose) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold))
                    Text(L("返回")).font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(Theme.tSecondary)
                .frame(minHeight: Self.barHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            yearSelector
            Text(model.data?.includesCursor == true ? L("本机") + " + Cursor" : L("本机"))
                .font(.system(size: 11)).foregroundStyle(Theme.tTertiary).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if model.phase == .ready {
                iconButton("slider.horizontal.3", L("自定义总结")) { open(.summary) }
                iconButton("forward.end.fill", L("跳到总结")) { jumpToSummary() }
                let play = iconButton(playback.playing ? "pause.fill" : (playback.finished ? "arrow.counterclockwise" : "play.fill"),
                                      playback.playing ? L("暂停") : L("播放"), action: togglePlaying)
                // While text is being edited, the space bar belongs to the text.
                if editing == nil { play.keyboardShortcut(.space, modifiers: []) } else { play.disabled(true) }
            }
        }
        .frame(height: Self.barHeight)
    }

    /// The year on show, as a menu when there is more than one to choose from.
    @ViewBuilder
    private var yearSelector: some View {
        let label = HStack(spacing: 3) {
            Text(String(model.year)).font(.system(size: 13, weight: .bold)).monospacedDigit()
            if model.years.count > 1 { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
        }
        .foregroundStyle(Theme.tPrimary)
        if model.years.count > 1, !offscreen {
            Menu {
                ForEach(model.years, id: \.self) { year in
                    Button(String(year)) { choose(year) }
                }
            } label: { label }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("选择年份"))
            .help(L("选择年份"))
        } else {
            label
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
            .frame(height: slipArea.height + Self.controlsHeight - Self.barHeight - Self.spacing)
    }

    // MARK: - Story

    @ViewBuilder
    private func story(_ data: WrappedStoryData) -> some View {
        let slides = data.slides(shown)
        let current = min(playback.index, slides.count - 1)
        let slide = slides[current]

        WrappedStoryProgress(count: slides.count, current: current,
                             running: playback.playing && visible && !holding && !measuring && editing == nil,
                             duration: Self.slideDuration,
                             // The timer starts once the slip has finished printing.
                             delay: reduceMotion ? 0.15 : Self.feedDuration,
                             restart: slide) {
            playback.advance(count: slides.count)
        }

        if let editing {
            Group {
                switch editing {
                case .caption: captionEditor(data)
                case .summary: summaryEditor(data)
                }
            }
            .frame(height: slipArea.height + Self.slotHeight + Self.thumbnailHeight + Self.switchHeight
                   + Self.actionHeight + 3 * Self.spacing, alignment: .top)
        } else {
            HStack(spacing: 8) {
                navButton("chevron.left", L("上一张"), disabled: current == 0) { move(-1, count: slides.count) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                VStack(spacing: 0) {
                    // One slip view stays on screen: its header holds still while the roll of paper
                    // below it feeds, the way paper leaves a receipt printer. It is drawn from the
                    // same options as the export, so this is the picture that goes out.
                    WrappedReceiptSlideView(slide: slide, data: data, number: current + 1, count: slides.count,
                                            options: shown, selection: selection, desk: .clear, roll: slides,
                                            // With Reduce Motion on the slip changes in place.
                                            feed: reduceMotion ? nil : .linear(duration: Self.feedDuration))
                        .scaleEffect(scale, anchor: .top)
                        .frame(width: slipArea.width, height: ReceiptStyle.size(options.format).height * scale,
                               alignment: .top)
                        // Press and hold the slip to keep it up a little longer.
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .updating($holding) { _, state, _ in state = true })
                    // The printer's slot, at the bottom: the paper comes up out of it.
                    Capsule().fill(Color.black.opacity(0.8))
                        .frame(width: slipArea.width + 14, height: 12)
                        .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
                        .padding(.top, -6)
                        .zIndex(1)
                }
                navButton("chevron.right", L("下一张"), disabled: current == slides.count - 1) { move(1, count: slides.count) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .frame(height: slipArea.height + Self.slotHeight)

            thumbnailStrip(data, slides: slides, current: current)
            switches(data)
            actions(data, slide: slide, count: data.slides(options).count)
        }

        HStack(spacing: 8) {
            Text(revealed ? L("私下查看中，导出的图片仍按隐藏设置") : (status ?? L("方向键翻页 · 空格键暂停")))
                .lineLimit(1).minimumScaleFactor(0.75)
            if let saved, !revealed {
                Button(L("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    .buttonStyle(.plain).foregroundStyle(Theme.claude)
            }
        }
        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.62))
        .frame(maxWidth: .infinity, minHeight: Self.statusHeight)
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
        .task(id: visible ? key : nil) {
            guard visible, !measuring, !offscreen, key != renderedKey else { return }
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
            check(L("隐藏费用"), key: \.hideCosts)
            Button {
                stopForAction()
                sharing.revealed.toggle()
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
            HStack(spacing: 6) {
                // Saving or copying stops the story, so the slip does not change under the pointer.
                actionButton(L("保存图片"), primary: true) {
                    stopForAction()
                    report(WrappedStoryExport.save(slide, data: data, options: options, selection: selection))
                }
                actionButton(L("复制")) {
                    stopForAction()
                    status = WrappedStoryExport.copy(slide, data: data, options: options, selection: selection)
                        ? L("已复制") : L("图片没能复制")
                }
                .keyboardShortcut("c", modifiers: .command)
                actionButton(L("保存全部 %@ 张", count)) {
                    stopForAction()
                    report(WrappedStoryExport.saveAll(data: data, options: options, selection: selection))
                }
                actionButton(L("文案")) { open(.caption) }
            }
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

/// The year-round way into the story from the stats page: pick a year and print it.
struct WrappedStoryEntry: View {
    /// Years with usage, newest first.
    let years: [Int]
    var offscreen = false
    var action: (Int) -> Void
    @State private var picked: Int?

    private var year: Int { WrappedStory.selectedYear(picked, years: years) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "scroll").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.claude)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("年度小票")).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.tPrimary)
                Text(L("把一年的用量打成一叠可以分享的小票")).font(.system(size: 11)).foregroundStyle(Theme.tTertiary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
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
                Text(L("打印")).font(.system(size: 12, weight: .bold)).foregroundStyle(ReceiptStyle.ink)
                    .padding(.horizontal, 12).frame(minHeight: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ReceiptStyle.paper))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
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
