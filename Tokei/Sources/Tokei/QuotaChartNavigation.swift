import SwiftUI

/// A nil end follows the latest observation. A past window stays put during refreshes.
struct QuotaViewport: Equatable {
    static let maximum: TimeInterval = 7 * 86400
    static let minimum: TimeInterval = 3600
    var duration: TimeInterval = 86400
    var end: Date?

    func bounds(now: Date) -> ClosedRange<Date> {
        let right = min(now, max(now.addingTimeInterval(duration - Self.maximum), end ?? now))
        return right.addingTimeInterval(-duration)...right
    }

    func transformed(scale: Double = 1, anchor: Double = 0.5,
                     shift: Double = 0, now: Date) -> Self {
        guard scale.isFinite, scale > 0, anchor.isFinite, shift.isFinite else { return self }
        let length = min(Self.maximum, max(Self.minimum, duration / scale))
        let right = bounds(now: now).upperBound.addingTimeInterval(
            (length - duration) * (1 - min(1, max(0, anchor))) + shift * duration)
        let limit = now.addingTimeInterval(length - Self.maximum)
        let next = min(now, max(limit, right))
        return Self(duration: length, end: next >= now ? nil : next)
    }
}

final class QuotaPointer {
    var fraction: Double?
}

/// The host is inside a vertical SwiftUI ScrollView. Observe native events
/// before the enclosing scroll view or chart recognizers claim the gesture.
/// This monitor is local to Tokei and only handles the visible chart bounds.
struct QuotaInputRegion: NSViewRepresentable {
    @Binding var viewport: QuotaViewport
    let now: Date

    let pointer: QuotaPointer

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {
        view.pointer = pointer
        if view.lastRendered != viewport {
            view.cancelPending()
        }
        view.lastRendered = viewport
        view.binding = $viewport
        view.now = now
    }
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.stop() }

    final class Region: NSView {
        var binding: Binding<QuotaViewport>?
        var lastRendered: QuotaViewport?
        var now = Date()
        weak var pointer: QuotaPointer?
        private var anchor: Double?
        private var lastPinch = -Double.infinity
        private var pinching = false
        private var monitor: Any?
        private var dragX: CGFloat?
        private var pending: QuotaViewport?
        private var work: DispatchWorkItem?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .magnify, .scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp
            ]) { [weak self] event in
                self?.handle(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            anchor = nil
            lastPinch = -Double.infinity
            pinching = false
            cancelPending()
        }

        func cancelPending() {
            work?.cancel()
            work = nil
            dragX = nil
            pending = nil
        }

        func handle(_ event: NSEvent) -> Bool {
            guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
                  event.window == nil || event.window === window,
                  let binding else { return false }
            let point = convert(event.window == nil
                ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow, from: nil)
            if event.type == .leftMouseUp {
                let captured = dragX != nil
                dragX = nil
                return captured
            }
            let width = max(1, bounds.width)
            let current = pending ?? binding.wrappedValue
            if event.type == .leftMouseDragged, let origin = dragX {
                dragX = point.x
                enqueue(current.transformed(shift: (origin - point.x) / width, now: now))
                return true
            }
            // Use the input timestamp. Busy rendering can delay delivery of both events.
            let time = event.timestamp
            let inside = bounds.contains(point) && visibleRect.contains(point)
            let continuing = event.type == .magnify && !event.phase.contains(.began)
                && anchor != nil && (!event.phase.isEmpty || time - lastPinch < 0.5)
            // A pause during a phased pinch isn't an end event. Keep the short grace
            // interval for unphased gestures and momentum after release. A new scroll
            // gesture or a click recovers even if the system dropped the end event.
            if event.type == .scrollWheel && inside {
                if time - lastPinch < 0.24 { return true }
                if pinching && !event.phase.contains(.began) && time - lastPinch < 2 { return true }
                pinching = false
                anchor = nil
            }
            guard inside || continuing else { return false }
            switch event.type {
            case .magnify:
                // AppKit reports incremental deltas, not cumulative scale.
                let scale = exp(Double(event.magnification) * 1.8)
                if !continuing { anchor = pointer?.fraction ?? (point.x - bounds.minX) / width }
                lastPinch = time
                enqueue(current.transformed(scale: scale, anchor: anchor ?? 0.5, now: now))
                let ended = !event.phase.intersection([.ended, .cancelled]).isEmpty
                pinching = !event.phase.isEmpty && !ended
                if ended { anchor = nil }
            case .scrollWheel:
                let dx = event.scrollingDeltaX
                // Vertical gestures belong to the enclosing scroll view even over the plot.
                guard abs(dx) > abs(event.scrollingDeltaY) else { return false }
                let pixels = event.hasPreciseScrollingDeltas ? dx : dx * 12
                enqueue(current.transformed(shift: -pixels / width, now: now))
            case .leftMouseDown:
                anchor = nil
                pinching = false
                lastPinch = -Double.infinity
                dragX = point.x
                if event.clickCount == 2 { enqueue(QuotaViewport()) }
            default: return false
            }
            return true
        }

        // Account for every trackpad delta but render at most once per frame.
        private func enqueue(_ value: QuotaViewport) {
            pending = value
            guard work == nil else { return }
            let task = DispatchWorkItem { [weak self] in
                guard let self, let pending else { return }
                self.pending = nil
                self.work = nil
                lastRendered = pending
                if binding?.wrappedValue != pending { binding?.wrappedValue = pending }
            }
            work = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30, execute: task)
        }
    }
}
