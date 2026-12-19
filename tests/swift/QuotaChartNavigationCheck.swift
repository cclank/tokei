import SwiftUI

// Synthetic events are dispatched within this test app and its own popover.
private final class ProbeEvent: NSEvent {
    var kind: NSEvent.EventType = .scrollWheel
    weak var owner: NSWindow?
    var pos = CGPoint.zero
    override var window: NSWindow? { owner }
    override var windowNumber: Int { owner!.windowNumber }
    override var type: NSEvent.EventType { kind }
    override var locationInWindow: NSPoint { pos }
    var scale: CGFloat = 0.5
    var dx: CGFloat = 88
    var dy: CGFloat = 0
    var clicks = 1
    override var clickCount: Int { clicks }
    override var magnification: CGFloat { scale }
    override var scrollingDeltaX: CGFloat { dx }
    override var scrollingDeltaY: CGFloat { dy }
    override var hasPreciseScrollingDeltas: Bool { true }
    var inputTime: TimeInterval = 100
    var inputPhase: NSEvent.Phase = .changed
    override var timestamp: TimeInterval { inputTime }
    override var phase: NSEvent.Phase { inputPhase }
}
@main struct QuotaChartNavigationCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -2000,y: -2000,width: 640,height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        let now = Date()
        var current = QuotaViewport()
        let binding = Binding(get: { current }, set: { current = $0 })
        let live = QuotaViewport()
        let full = live.transformed(scale: 0.01, now: now)
        precondition(full.duration == 7 * 86400)
        precondition(full.transformed(shift: -1, now: now) == full)
        precondition(live.transformed(scale: 100, now: now).duration == 3600)
        let past = live.transformed(shift: -1, now: now)
        precondition(past.bounds(now: now.addingTimeInterval(60)) == past.bounds(now: now))
        precondition(past.transformed(shift: 2, now: now).end == nil)
        let chart = Color.blue.frame(width: 500, height: 200)
            .overlay {
                QuotaInputRegion(viewport: binding, now: now, pointer: QuotaPointer())
                    .allowsHitTesting(false)
            }
        let host = NSHostingView(rootView: ScrollView { chart; Color.gray.frame(height: 450) })
        let anchor = NSView(frame: NSRect(x: 0,y: 0,width: 80,height: 40))
        window.contentView = anchor
        window.orderFrontRegardless()
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        let vc = NSViewController()
        vc.view = host
        popover.contentViewController = vc
        popover.contentSize = CGSize(width: 640, height: 400)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        host.window?.alphaValue = 0
        host.layoutSubtreeIfNeeded()
        // RunLoop.run(until:) can return after one long layout pass, before
        // the main queue has applied a pending 30 Hz chart update. Wait for
        // an actual queue turn and the expected state without resending input.
        func waitFor(_ label: String, until ready: () -> Bool) {
            let deadline = DispatchTime.now() + 3
            while !ready() && DispatchTime.now() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            guard ready() else {
                let details = "panel visible=\(host.window?.isVisible == true), viewport=\(current)"
                fatalError("Timeout waiting for \(label), \(details)")
            }
        }
        func settle() {
            var drained = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { drained = true }
            waitFor("main queue to drain") { drained }
        }
        let probe = ProbeEvent()
        func findRegion(_ v: NSView) -> QuotaInputRegion.Region? {
            if let r = v as? QuotaInputRegion.Region { return r }
            for child in v.subviews { if let r = findRegion(child) { return r } }
            return nil
        }
        settle()
        waitFor("visible chart inside the popover") {
            guard let panel = host.window, panel !== window, panel.isVisible,
                  let region = findRegion(host), region.window === panel,
                  region.binding != nil, region.pointer != nil,
                  !region.isHiddenOrHasHiddenAncestor else { return false }
            return region.visibleRect.contains(CGPoint(x: region.bounds.midX, y: region.bounds.midY))
        }
        guard let region = findRegion(host), let panel = host.window else { fatalError("chart detached") }
        probe.owner = panel
        precondition(region.bounds.width < 560 && region.bounds.width > 400)
        probe.pos = region.convert(CGPoint(x: region.bounds.midX, y: region.bounds.midY), to: nil)
        region.pointer?.fraction = 0.25
        defer { popover.close(); window.orderOut(nil) }
        probe.kind = .scrollWheel
        // Test pass-through directly. Synthetic NSEvents lack the OS scroll device context.
        probe.dy = 200
        precondition(!region.handle(probe), "vertical scroll did not reach the page")
        probe.dy = 0
        app.sendEvent(probe)
        waitFor("first horizontal pan via AppKit") { current.end != nil }
        probe.kind = .magnify
        app.sendEvent(probe)
        waitFor("pinch zoom in") { current.duration < 86400 }
        let zoomed = current
        let beforeZoom = now.addingTimeInterval(-86400 * 88 / region.bounds.width)
        let zoomCenter = beforeZoom.addingTimeInterval(-86400 * 0.75)
        precondition(abs(zoomed.bounds(now: now).lowerBound.addingTimeInterval(zoomed.duration * 0.25).timeIntervalSince(zoomCenter)) < 1)
        probe.kind = .scrollWheel
        probe.dy = 25
        probe.inputTime += 0.48  // Interleaved scroll arrives after the old 240ms grace period.
        app.sendEvent(probe); settle()
        precondition(current == zoomed, "scroll noise during pinch moved the chart")
        probe.dy = 0
        probe.kind = .magnify
        region.pointer?.fraction = 0.8
        probe.pos.x += 120
        // A pause within the same gesture must not replace its initial anchor.
        probe.inputTime += 0.55
        probe.scale = -0.1
        app.sendEvent(probe)
        waitFor("pinch zoom out") { current.duration > zoomed.duration }
        let newCenter = current.bounds(now: now).lowerBound.addingTimeInterval(current.duration * 0.25)
        precondition(abs(newCenter.timeIntervalSince(zoomCenter)) < 1, "pinch changed anchor")
        probe.pos.x -= 120
        probe.inputPhase = .ended
        probe.scale = 0
        app.sendEvent(probe); settle()
        probe.kind = .scrollWheel
        probe.inputPhase = .changed
        probe.inputTime += 0.10
        let released = current
        precondition(region.handle(probe))
        settle()
        precondition(current == released, "post-pinch momentum moved the chart")
        probe.inputTime += 0.25
        precondition(region.handle(probe))
        waitFor("horizontal scrolling to resume after release") { current != released }
        let fixed = current
        probe.kind = .scrollWheel
        probe.dy = 200
        _ = region.handle(probe); settle()
        precondition(current == fixed)
        probe.dy = 0
        let inside = probe.pos
        probe.pos = host.convert(CGPoint(x: 320, y: host.isFlipped ? 300 : 100), to: nil)
        precondition(!region.handle(probe), "the chart swallowed an outside gesture")
        precondition(current == fixed)
        probe.pos = inside
        probe.kind = .leftMouseDown
        app.sendEvent(probe)
        probe.kind = .leftMouseDragged
        probe.pos.x += 60
        app.sendEvent(probe)
        probe.kind = .leftMouseUp
        app.sendEvent(probe)
        waitFor("drag to an earlier interval") {
            current.bounds(now: now).upperBound < fixed.bounds(now: now).upperBound
        }
        probe.clicks = 2
        probe.kind = .leftMouseDown
        app.sendEvent(probe)
        waitFor("double click to reset the chart") { current == QuotaViewport() }
        print("quota navigation checks passed")
    }
}
