import SwiftUI
import AppKit

/// A transparent, fixed coordinate space. Only the paper and its controls
/// cast shadows. There is no outer window surface or frame.
struct AlbumLayout {
    let size: CGSize
    var scale: CGFloat { min(1, size.width / WrappedStoryView.pageWidth, size.height / 660) }
    var front: CGFloat { min(size.width, size.height * 2 / 3) }
    var canvas: CGSize { CGSize(width: size.width / scale, height: size.height / scale) }

    static func frame(in screen: CGRect) -> CGRect {
        let room = screen.insetBy(dx: min(18, screen.width * 0.025), dy: min(18, screen.height * 0.025))
        let height = floor(min(884, room.height, max(660, room.width * 1.52)))
        let width = floor(min(room.width, 1160, max(660, height * 1.32)))
        return CGRect(x: floor(screen.midX - width / 2), y: floor(screen.midY - height / 2),
                      width: width, height: height)
    }
}

struct AnnualAlbum: View {
    @ObservedObject var model: WrappedStoryModel
    var offscreen = false
    let close: (Bool) -> Void
    @State private var visible = true
    @State private var replay = 0

    var body: some View {
        GeometryReader { geometry in
            AlbumPresentation(model: model, layout: AlbumLayout(size: geometry.size),
                               visible: visible, offscreen: offscreen, close: close,
                               replay: { replay += 1 })
                .id(replay)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            visible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            visible = true
        }
    }
}

private struct AlbumPresentation: View {
    @ObservedObject var model: WrappedStoryModel
    let layout: AlbumLayout
    let visible: Bool
    let offscreen: Bool
    let close: (Bool) -> Void
    let replay: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var titleSet = false
    @State private var skipped = false
    @State private var unfolded = false
    private var open: Bool { unfolded || offscreen }
    private var still: Bool { reduceMotion || skipped || offscreen }
    private var ready: Bool {
        model.phase == .empty || model.phase == .failed ||
            (model.phase == .ready && (titleSet || still))
    }

    var body: some View {
        let canvas = layout.canvas
        ZStack {
            if open {
                WrappedStoryView(model: model, initialYear: model.year, visible: visible,
                                 offscreen: offscreen, instantOpen: skipped,
                                 replay: replay, dismiss: { close(false) }, onClose: { close(true) })
                    .fittingPanel(height: canvas.height, width: canvas.width)
                    .padding(Theme.outerPad)
                    .frame(width: canvas.width, height: canvas.height)
                    .scaleEffect(layout.scale)
                    .transition(still ? .identity : .opacity.combined(with: .scale(scale: 0.965)))
            } else {
                AnnualCover(year: model.year, still: still, visible: visible,
                            loading: model.phase == .loading, skip: { skipped = true }, close: { close(false) })
                    .frame(width: layout.front, height: layout.size.height)
                    .transition(still ? .identity : .opacity.combined(with: .scale(scale: 1.06)))
                    .zIndex(1)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        // Fade only the last few pixels of local shadows. This keeps hard
        // clipping edges off white desktops without ever dimming controls.
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .white, location: 0.009),
                .init(color: .white, location: 0.991), .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .task {
            if ready { unfold(); return }
            guard !still else { return }
            do { try await Task.sleep(for: .milliseconds(940)) } catch { return }
            titleSet = true
        }
        .onChange(of: ready) { if $0 { unfold() } }
    }

    private func unfold() {
        guard !open else { return }
        let animate = !still && model.phase == .ready
        withAnimation(animate ? .timingCurve(0.22, 0.78, 0.16, 1, duration: 0.62) : nil) {
            unfolded = true
        }
    }
}
