import SwiftUI
import AppKit

extension AnnualPoster {
    static func snapshot(_ data: WrappedStoryData) -> AnnualPoster {
        let end = "\(data.year)-12-31"
        return AnnualPoster(year: data.year, through: min(data.today ?? end, end),
                            devices: data.scope.devices, dashboardTotal: data.wrapped.total_tokens,
                            rows: data.days + data.costOnlyDays, hours: data.wrapped.hours)
    }
}

enum AnnualPosterExport {
    static func save(_ poster: AnnualPoster, pages: [AnnualPage], selections: [AnnualPage: Int],
                     into parent: URL) throws -> URL {
        func write(_ page: AnnualPage, to folder: URL) throws -> URL {
            let index = selections[page] ?? poster.best(page)
            guard let png = AnnualPosterRenderer.png(poster, page: page, selected: index)
            else { throw CocoaError(.fileWriteUnknown) }
            let name = "Tokei-\(poster.year)-0\(page.number)-\(page.rawValue).png"
            return try WrappedStoryFiles.save(png, to: folder.appendingPathComponent(name))
        }
        if pages.count == 1 { return try write(pages[0], to: parent) }
        return try WrappedStoryFiles.saveSet(into: parent, year: poster.year) { directory in
            for page in pages {
                _ = try autoreleasepool { try write(page, to: directory) }
            }
        }
    }
}

extension AnnualPage {
    var label: String {
        switch self {
        case .tide: return L("年度总量")
        case .vinyl: return L("黑胶时钟")
        case .peak: return L("用量山峰")
        }
    }
}

/// At most one 1050 × 1500 preview per print. This cache belongs to the open
/// review. No project names, user text, or screen captures ever enter it.
@MainActor
final class AnnualPosterImages: ObservableObject {
    private struct Print {
        var id: UUID
        var index: Int
        var image: CGImage
    }

    private var frames: [AnnualPage: Print] = [:]

    func cached(_ poster: AnnualPoster, _ page: AnnualPage, _ index: Int) -> CGImage? {
        guard let frame = frames[page], frame.id == poster.id, frame.index == index else { return nil }
        return frame.image
    }

    func render(_ poster: AnnualPoster, _ page: AnnualPage, _ index: Int) async -> CGImage? {
        if let image = cached(poster, page, index) { return image }
        let drawing = Task.detached(priority: .userInitiated) { [snapshot = poster] in
            AnnualPosterRenderer.image(snapshot, page: page, selected: index)
        }
        let image = await drawing.value
        if let image, !Task.isCancelled { frames[page] = Print(id: poster.id, index: index, image: image) }
        return image
    }
}

/// The reader owns the arrows and keyboard shortcuts for both formats.
/// This view only draws the artwork and its time / sharing controls.
struct AnnualPosterDeck: View {
    let poster: AnnualPoster
    let page: AnnualPage
    let height: CGFloat
    let stageHeight: CGFloat
    let controlsWidth: CGFloat
    let visible: Bool
    let images: AnnualPosterImages
    @Binding var selections: [AnnualPage: Int]
    let selectPage: (AnnualPage) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previous: CGImage?
    @State private var painted: AnnualPage?
    @State private var failed = false
    @State private var reverse = false
    @State private var playing = false
    @State private var saving = false
    @State private var message = ""

    private var index: Int { selections[page] ?? poster.best(page) }
    private var count: Int { poster.values(page).count }
    private var canSeek: Bool { count > 1 && poster.values(page).contains(where: { $0 > 0 }) }

    private func seek(_ value: Int) {
        playing = false
        guard (0..<count).contains(value) else { return }
        selections[page] = value
    }

    private func icon(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
    }

    var body: some View {
        VStack(spacing: 8) {
            preview.frame(height: stageHeight)
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    ForEach(AnnualPage.allCases, id: \.self) { item in
                        Button {
                            if item != page { selectPage(item) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item == .tide ? "water.waves" : item == .vinyl ? "record.circle" : "mountain.2")
                                    .font(.system(size: 12))
                                Text(item.label).lineLimit(1).minimumScaleFactor(0.72)
                            }
                            .padding(.horizontal, 11).frame(height: 27)
                            .foregroundStyle(item == page ? AlbumInk.ivory : .white.opacity(0.64))
                            .background(Capsule().fill(.white.opacity(item == page ? 0.11 : 0)))
                            .overlay(Capsule().stroke(AlbumInk.gold.opacity(item == page ? 0.32 : 0)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain).accessibilityLabel(item.label)
                        .accessibilityAddTraits(item == page ? .isSelected : [])
                    }
                }.frame(height: 28)

                HStack(spacing: 8) {
                    icon(playing ? "pause.fill" : "play.fill", playing ? L("暂停") : L("播放")) {
                        playing.toggle()
                    }.keyboardShortcut(.space, modifiers: [])
                    Slider(value: Binding(get: { Double(index) }, set: { seek(Int($0.rounded())) }),
                           in: 0...Double(max(1, count - 1)))
                        .controlSize(.small).tint(AlbumInk.gold)
                        .accessibilityLabel(page.label)
                        .accessibilityValue(readout)
                        .accessibilityAdjustableAction { direction in
                            seek(index + (direction == .increment ? 1 : -1))
                        }
                    icon("scope", L("回到最高点")) { seek(poster.best(page)) }
                }.frame(height: 24).disabled(!canSeek)
                AnnualShareActions(offscreen: false, pause: { playing = false }, report: { message = $0 }) {
                    Button(L("保存图片")) { export() }
                    Button(L("保存全部 %@ 张", "3")) { export(all: true) }
                } render: { [poster, page, index, selections] wholeYear in
                    await Task.detached(priority: .userInitiated) {
                        wholeYear ? AnnualPosterRenderer.longImage(poster, selections: selections)
                            : AnnualPosterRenderer.image(poster, page: page, selected: index, scale: 2)
                    }.value
                }
                .frame(height: 32)
                .disabled(painted != page || failed || saving)
                Text(saving ? L("正在打印…") : message.isEmpty ? readout : message)
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.69))
                    .lineLimit(1).minimumScaleFactor(0.78).frame(height: 16)
            }
            .annualTools(width: controlsWidth)
        }
        .font(.system(size: 12, weight: .medium))
        .onChange(of: page) { _ in playing = false; message = "" }
        .onChange(of: visible) { if !$0 { playing = false } }
        .onChange(of: reduceMotion) { if $0 { playing = false } }
        .task(id: playing) {
            while playing && visible && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: page == .peak ? 140_000_000 : 650_000_000) }
                catch { return }
                guard !Task.isCancelled else { return }
                selections[page] = (index + 1) % max(count, 1)
            }
        }
        .task(id: message) {
            guard !message.isEmpty else { return }
            do { try await Task.sleep(nanoseconds: 2_200_000_000) } catch { return }
            message = ""
        }
    }

    private var readout: String {
        let values = poster.values(page)
        guard values.indices.contains(index) else { return L("暂无数据") }
        let value = values[index] > 0 ? WrappedStoryData.grouped(values[index]) + " Tokens" : L("暂无数据")
        switch page {
        case .tide: return "\(poster.year) · \(poster.exact) Tokens · " + L("%@ 月", String(index + 1)) + " · " + value
        case .vinyl: return String(format: "%02d:00 · ", index) + value
        case .peak: return poster.days[index].date + " · " + value
        }
    }

    private var preview: some View {
        ZStack {
            if failed {
                Text(L("未能载入年度回顾"))
            } else if let frame = previous ?? images.cached(poster, page, index) {
                Image(decorative: frame, scale: 1).resizable().interpolation(.high)
                    .overlay {
                        PaperGlint(active: visible && !reduceMotion, reverse: reverse)
                            .allowsHitTesting(false)
                    }
                    .id(painted ?? page)
                    .transition(reduceMotion ? .identity : .annualTurn(reverse: reverse))
            } else {
                AnnualPrintWait(title: page.label, active: visible)
            }
        }
        .frame(width: height * 0.7, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.32), radius: 16, y: 7)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(readout)
        .accessibilityValue(message)
        .gesture(DragGesture(minimumDistance: 0).onChanged { event in
            guard canSeek, let value = poster.selection(page, x: event.location.x / (height * 0.7),
                                                       y: event.location.y / height) else { return }
            seek(value)
        })
        // Keep the old print visible until the replacement is decoded. Losing
        // focus pauses time but must not cancel display of a chosen frame.
        .task(id: "\(page.rawValue)-\(index)") {
            let current = page, selected = index
            if painted == current {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            let result = await images.render(poster, current, selected)
            guard !Task.isCancelled else { return }
            let turn = painted != current && !reduceMotion
            reverse = current.number < (painted?.number ?? 1)
            withAnimation(turn ? .timingCurve(0.22, 0.75, 0.19, 1, duration: 0.43) : nil) {
                previous = result
                painted = current
                failed = result == nil
            }
            // Prepare just the adjacent artwork once, without preloading
            // poster resources on a regular receipt or during a scrub.
            if turn, current.number < AnnualPage.allCases.count {
                let next = AnnualPage.allCases[current.number]
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                _ = await images.render(poster, next, selections[next] ?? poster.best(next))
            }
        }
    }

    private func export(all: Bool = false) {
        playing = false
        message = ""
        saving = true
        let snapshot = poster, current = page, points = selections
        let folder = WrappedStoryExport.downloads
        Task { @MainActor in
            defer { saving = false }
            let result = await Task.detached {
                guard let folder else { return false }
                return (try? AnnualPosterExport.save(snapshot, pages: all ? AnnualPage.allCases : [current],
                                                     selections: points, into: folder)) != nil
            }.value
            message = result ? L("已保存到“下载”文件夹") : L("图片没能保存")
        }
    }
}
