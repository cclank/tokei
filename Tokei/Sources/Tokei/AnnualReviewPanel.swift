import AppKit
import SwiftUI

/// One short-lived host per visit. The NSWindow frame is constant while the
/// pages unfold. In particular, nothing here can trigger a popover refit.
@MainActor
final class AnnualReviewPanel: NSPanel, NSWindowDelegate {
    private var finish: ((Bool) -> Void)?
    private var returning = false
    private weak var reader: WrappedStoryModel?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(on screen: NSScreen, year: Int, store: Store, finish: @escaping (Bool) -> Void) {
        self.finish = finish
        let frame = AlbumLayout.frame(in: screen.visibleFrame)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        delegate = self
        title = L("我的 %@ 年度回顾", String(year))
        appearance = NSAppearance(named: .darkAqua)
        isOpaque = false
        backgroundColor = .clear
        // The receipt casts its own shadow. A window shadow outlines even a
        // nearly transparent sky and can stay stale while the artwork changes.
        hasShadow = false
        animationBehavior = .none
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        let model = WrappedStoryModel(year: year)
        reader = model
        let root = AnnualAlbum(model: model, close: { [weak self] in self?.dismiss(back: $0) })
            .modifier(AnnualReviewSession(model: model, store: store, initialYear: year))
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: frame.size)
        contentView = host
    }

    func present() {
        // Closing releases the host on the next run-loop turn. Do not raise
        // a closing window if a second menu-bar click arrives in that gap.
        guard finish != nil else { return }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
    }

    func dismiss(back: Bool) {
        guard finish != nil else { return }
        returning = back
        close()
    }

    // An NSHostingView in a borderless panel does not reliably install SwiftUI
    // arrow shortcuts. Handle only the two plain arrows sent to this window.
    // Text editing, modified shortcuts and accessibility adjustments stay native.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.window === self, isKeyWindow,
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
           event.keyCode == 123 || event.keyCode == 124,
           !(firstResponder is NSText), let reader {
            reader.turns.send(event.keyCode == 124 ? 1 : -1)
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) { dismiss(back: false) }
    override func performClose(_ sender: Any?) { dismiss(back: false) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            dismiss(back: false)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let bounds = screen?.visibleFrame, isVisible,
              frame.height > bounds.height || frame.width > bounds.width else { return }
        setFrame(AlbumLayout.frame(in: bounds), display: true)
    }

    func windowWillClose(_ notification: Notification) {
        let completed = finish, back = returning
        finish = nil
        // Dismantle the hierarchy (including sharing, timers and the private
        // preview) before enabling the old menu bar window on the next turn.
        orderOut(nil)
        DispatchQueue.main.async { [self] in
            contentView = nil
            completed?(back)
        }
    }
}

/// Switching formats must never fetch a different snapshot in the same visit.
struct AnnualReviewSession: ViewModifier {
    @ObservedObject var model: WrappedStoryModel
    @ObservedObject var store: Store
    let initialYear: Int
    @AppStorage(WrappedStory.dismissedYearKey) private var dismissed = 0

    // Peers and the initial merged snapshot can arrive together. Start a
    // single read, then freeze the figures during normal background polling.
    private var sources: [String] {
        guard store.syncEnabled && store.showAllDevices else { return [] }
        return [store.allDevicesUsage == nil ? "pending" : "merged"] + store.peers.map(\.id).sorted()
    }

    private func load(_ year: Int) {
        model.project = { [weak store] payload, year in
            let all = store?.syncEnabled == true && store?.showAllDevices == true
            return AnnualReviewProjection.make(payload, year: year, peers: all ? store?.peers ?? [] : [],
                                               local: store?.localUsage, combined: store?.allDevicesUsage)
        }
        model.load(year: year, clearPrevious: true)
    }

    func body(content: Content) -> some View {
        content
            .onAppear { load(initialYear) }
            .onChange(of: sources) { _ in load(model.year) }
            .onChange(of: model.year) { year in
                if WrappedStory.reminderYear(dismissedYear: dismissed) == year { dismissed = year }
            }
    }
}
