import AppKit
import SwiftUI

/// One selection for the whole popover. Collapsing a model removes its anchor
/// but deliberately retains its pin. Changing page or losing the rate clears it.
@MainActor
final class CodexRatePresenter: ObservableObject {
    @Published private(set) var active: CodexTierID?
    private(set) var pinned: CodexTierID?
    private var hoverID: CodexTierID?
    private var pending: CodexTierID?
    private var focused: CodexTierID?
    private var timer: Task<Void, Never>?
    weak var host: CodexRateHost?

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        pending = nil
    }

    private func display(_ id: CodexTierID?) {
        cancelTimer()
        hoverID = id
        if active != (id ?? pinned) { active = id ?? pinned }
        host?.refresh()
    }

    func hover(_ id: CodexTierID, _ inside: Bool) {
        if inside && hoverID != nil { display(id); return }
        if !inside && (pending ?? hoverID) != id { return }
        cancelTimer()
        pending = inside ? id : nil
        timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: inside ? 150_000_000 : 90_000_000) }
            catch { return }
            self?.display(inside ? id : nil)
        }
    }

    func focus(_ id: CodexTierID, _ inside: Bool) {
        if inside { focused = id }
        else if focused == id { focused = nil }
        hover(id, inside)
    }

    func toggle(_ id: CodexTierID) {
        pinned = pinned == id ? nil : id
        display(id)
    }

    func disappear(_ id: CodexTierID) {
        if focused == id { focused = nil }
        if (pending ?? hoverID) == id { display(nil) }
    }

    func reconcile(_ ids: Set<CodexTierID>) {
        if let pinned, !ids.contains(pinned) { self.pinned = nil }
        if let focused, !ids.contains(focused) { self.focused = nil }
        if let pending, !ids.contains(pending) { cancelTimer() }
        if let active, !ids.contains(active) { display(nil) }
    }

    func reset() {
        focused = nil
        pinned = nil
        display(nil)
    }

    func handleKey(_ keyCode: UInt16) -> Bool {
        if keyCode == 53, active != nil || pending != nil || pinned != nil {
            pinned = nil
            display(nil)
            return true
        }
        if let focused, [36, 49, 76].contains(keyCode) {
            toggle(focused)
            return true
        }
        return false
    }
}

struct CodexTierAnchors: PreferenceKey {
    struct Entry {
        let bounds: Anchor<CGRect>
        let group: CodexTierGroup
    }
    static var defaultValue: [CodexTierID: Entry] { [:] }
    static func reduce(value: inout [CodexTierID: Entry], nextValue: () -> [CodexTierID: Entry]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

/// Resolve button bounds outside the scrolling content so the selected row's
/// position and visibility stay current even without mouse movement.
struct CodexRateOverlay: ViewModifier {
    let presenter: CodexRatePresenter
    let models: [TokenModelStat]
    let visible: Bool
    let range: RangeKey

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(CodexTierAnchors.self) { anchors in
            if visible {
                GeometryReader { proxy in
                    CodexRateBridge(presenter: presenter, targets: anchors.mapValues {
                        .init(bounds: proxy[$0.bounds], group: $0.group)
                    })
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .onChange(of: range) { _ in presenter.reset() }
        .onChange(of: visible) { if !$0 { presenter.reset() } }
        .onChange(of: Set(models.flatMap { model in
            (model.serviceTiers ?? []).map { CodexTierID(model: model.id, rate: $0.rate) }
        })) { presenter.reconcile($0) }
        .onDisappear { presenter.reset() }
    }
}

private struct CodexRateBridge: NSViewRepresentable {
    let presenter: CodexRatePresenter
    let targets: [CodexTierID: CodexRateHost.Target]

    func makeNSView(context: Context) -> CodexRateHost { CodexRateHost() }

    func updateNSView(_ view: CodexRateHost, context: Context) {
        view.presenter = presenter
        presenter.host = view
        view.targets = targets
        view.refresh()
    }

    static func dismantleNSView(_ view: CodexRateHost, coordinator: ()) {
        view.presenter = nil
        view.detach()
    }
}

struct CodexRatePlacement: Equatable {
    let frame: CGRect
    let onLeft: Bool
    let arrowY: CGFloat

    init(row: CGRect, size: CGSize, screen: CGRect) {
        let trailing = row.maxX + 11
        let leading = row.minX - 11 - size.width
        onLeft = trailing + size.width > screen.maxX &&
            (leading >= screen.minX || row.midX > screen.midX)
        let x = min(max(onLeft ? leading : trailing, screen.minX), screen.maxX - size.width)
        let y = min(max(row.midY - size.height / 2, screen.minY), screen.maxY - size.height)
        frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        arrowY = min(max(frame.maxY - row.midY, 12), size.height - 12)
    }
}

private final class RatePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        hasShadow = false
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }
}

struct CodexRateBubble: View {
    static let inset: CGFloat = 44
    let card: CodexRateCard
    let onLeft: Bool
    let arrowY: CGFloat

    var body: some View {
        card.overlay(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(CodexRateCard.surface)
                .frame(width: 9, height: 9)
                .rotationEffect(.degrees(45))
                .offset(x: (onLeft ? CodexRateCard.width : 0) - 4.5, y: arrowY - 4.5)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.45), radius: 16, y: 12)
        .padding(Self.inset)
    }
}

final class CodexRateHost: NSView {
    struct Target: Equatable {
        let bounds: CGRect
        let group: CodexTierGroup
    }
    weak var presenter: CodexRatePresenter?
    var targets: [CodexTierID: Target] = [:]
    private var keyMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var pending = false
    private var panel: RatePanel?
    private var content: NSHostingView<CodexRateBubble>?
    private var lastGroup: CodexTierGroup?
    private var lastID: CodexTierID?
    private var lastPlacement: CodexRatePlacement?
    private var size = CGSize.zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, let window, event.window === window, !event.isARepeat,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  self.presenter?.handleKey(event.keyCode) == true else { return event }
            return nil
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func detach() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        keyMonitor = nil
        screenObserver = nil
        hide()
    }

    func refresh() {
        guard !pending, presenter?.active != nil || panel != nil else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.present()
        }
    }

    private func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.close()
        self.panel = nil
        content = nil
        lastGroup = nil
        lastPlacement = nil
        lastID = nil
    }

    private func present() {
        guard let parent = window, parent.isVisible, let screen = parent.screen,
              let id = presenter?.active, let target = targets[id],
              let row = target.group.rows.first(where: { $0.id == id }),
              bounds.intersection(visibleRect).intersects(target.bounds) else { hide(); return }

        let anchor = parent.convertToScreen(convert(target.bounds, to: nil))
        let card = CodexRateCard(group: target.group, current: row)
        let changed = lastGroup != target.group || lastID != id
        if changed {
            size = NSHostingView(rootView: card).fittingSize
        }
        let position = CodexRatePlacement(row: anchor, size: size, screen: screen.visibleFrame)
        let bubble = CodexRateBubble(card: card, onLeft: position.onLeft, arrowY: position.arrowY)
        let windowFrame = position.frame.insetBy(dx: -CodexRateBubble.inset, dy: -CodexRateBubble.inset)
        if let content, let panel {
            if changed || position.onLeft != lastPlacement?.onLeft || position.arrowY != lastPlacement?.arrowY {
                content.rootView = bubble
            }
            if position.frame != lastPlacement?.frame { panel.setFrame(windowFrame, display: true) }
        } else {
            let panel = RatePanel()
            let content = NSHostingView(rootView: bubble)
            content.sizingOptions = []
            panel.contentView = content
            panel.level = parent.level
            panel.setFrame(windowFrame, display: true)
            panel.alphaValue = 0
            self.panel = panel
            self.content = content
            parent.addChildWindow(panel, ordered: .above)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
        lastID = id
        lastGroup = target.group
        lastPlacement = position
    }
}
