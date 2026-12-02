import AppKit
import QuartzCore
import SwiftUI

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct PopoverPlacementCheck {
    private struct RangeContent: View {
        @State var height: CGFloat
        var body: some View { Color.clear.frame(width: 322, height: height) }
    }

    @MainActor private static func checkSettingsColumns() throws {
        for heights: (CGFloat, CGFloat) in [(900, 1200), (500, 1200), (500, 450), (450, 500)] {
            var measured: [SettingsColumn] = []
            var rightBuilt = false
            func trailing() -> some View {
                rightBuilt = true
                return Color.clear.frame(height: heights.1)
            }
            func settings(_ column: SettingsColumn?) -> some View {
                VStack(spacing: 11) {
                    Color.clear.frame(height: 40)
                    SettingsColumns(width: 300, measuring: column) {
                        Color.clear.frame(height: heights.0)
                    } trailing: {
                        trailing()
                    }
                    Color.clear.frame(height: 30)
                }
                .fixedSize()
            }
            let ceiling: CGFloat = 792
            let complete = PanelPlacement.measure([0], ceiling: ceiling) { _ in settings(nil) }
            rightBuilt = false
            let split = PanelPlacement.measure([SettingsColumn.leading, .trailing], ceiling: ceiling,
                                               layoutBeforeFitting: false) { column in
                measured.append(column)
                return settings(column)
            }
            try expect(complete.width == 611 && split.width == complete.width &&
                       min(split.height, ceiling) == min(complete.height, ceiling),
                       "split settings probes must match the displayed two-column panel")
            if heights.0 >= ceiling {
                try expect(measured == [.leading] && !rightBuilt, "skip the trailing settings controls")
            } else {
                try expect(measured == [.leading, .trailing] && rightBuilt, "inspect both columns on taller screens")
            }
        }
    }

    private struct Cards: View {
        let count: Int
        let ceiling: CGFloat?
        let probe: CardGridPrefixProbe?

        var body: some View {
            EqualHeightGrid(columns: 2, measurementCeiling: ceiling)
                .cards(Array(0..<count), id: \.self, padding: 13, probe: probe) { index in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Account \(index)").font(.headline)
                        ForEach(0..<(index % 6 + 5), id: \.self) { row in
                            HStack {
                                Text("Model \(row)")
                                Spacer()
                                Text("123,456 tokens")
                            }
                        }
                    }.padding(13)
                }
                .frame(width: 640)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @MainActor private static func fitCards(count: Int, ceiling: CGFloat, prefix: Bool) -> CGSize {
        if prefix {
            return PanelPlacement.measureCards([0], ceiling: ceiling) { _, probe in
                Cards(count: count, ceiling: ceiling, probe: probe)
            }
        }
        // The performance branch before this change already stopped measuring at the ceiling.
        return PanelPlacement.measure([0], ceiling: ceiling, layoutBeforeFitting: false) { _ in
            Cards(count: count, ceiling: ceiling, probe: nil)
        }
    }

    @MainActor private static func checkCardSizing(benchmark: Bool) throws {
        for count in [2, 32] {
            for ceiling: CGFloat in [792, 6000] {
                let reference = PanelPlacement.measure([0], ceiling: ceiling) { _ in
                    Cards(count: count, ceiling: nil, probe: nil)
                }
                for prefix in [false, true] {
                    let result = fitCards(count: count, ceiling: ceiling, prefix: prefix)
                    try expect(result.width == 640 && result.width == reference.width && result.height > 0 &&
                               min(result.height, ceiling) == min(reference.height, ceiling),
                               "both probes must match the complete grid after screen clamping")
                }
                if benchmark {
                    try compare("\(count) cards ceiling \(Int(ceiling)) fit") { prefix in
                        let start = DispatchTime.now().uptimeNanoseconds
                        _ = fitCards(count: count, ceiling: ceiling, prefix: prefix)
                        return milliseconds(since: start)
                    }
                }
            }
        }
        // The first rows can be much shorter than the rest. If the bound does
        // not fill the screen, measure the real suffix, including an odd final row.
        var passes: [Bool] = []
        let exact = PanelPlacement.measureCards([0], ceiling: 792) { _, probe in
            passes.append(probe != nil)
            return EqualHeightGrid(columns: 2, measurementCeiling: 792)
                .cards(Array(0..<31), id: \.self, padding: 13, probe: probe) { i in
                    Color.clear.frame(height: i == 30 ? 90 : 1).padding(13)
                }.frame(width: 640).fixedSize(horizontal: false, vertical: true)
        }
        try expect(exact == CGSize(width: 640, height: 716) && passes == [true, false],
                   "inconclusive prefix must fit all rows")
        if benchmark { try checkPopoverDisplay() }
    }

    private static func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }

    @MainActor private static func compare(_ label: String, _ operation: (Bool) throws -> Double) throws {
        var before: [Double] = [], after: [Double] = []
        for i in 0..<35 {
            for prefix in [i.isMultiple(of: 2), !i.isMultiple(of: 2)] {
                try autoreleasepool {
                    let ms = try operation(prefix)
                    if i >= 5 {
                        if prefix { after.append(ms) } else { before.append(ms) }
                    }
                }
            }
        }
        for (version, samples) in [("previous", before), ("current", after)] {
            let times = samples.sorted()
            print(String(format: "%@ %@ P50 %.3f ms P95 %.3f ms", label, version, times[14], times[28]))
        }
    }

    @MainActor private static func checkPopoverDisplay() throws {
        let anchor = NSWindow(contentRect: NSRect(x: 120, y: 120, width: 80, height: 28),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 80, height: 28))
        anchor.contentView = button
        anchor.orderFrontRegardless()
        defer { anchor.orderOut(nil) }
        let popover = NSPopover()
        popover.animates = false
        let host = NSHostingController(rootView: ScrollView { Cards(count: 32, ceiling: nil, probe: nil) })
        host.sizingOptions = []
        popover.contentViewController = host
        // Keep the live host across openings, as the menu-bar app does. Exclude dismissal.
        try compare("32 cards open through first AppKit display") { prefix in
            let start = DispatchTime.now().uptimeNanoseconds
            let fitted = fitCards(count: 32, ceiling: 792, prefix: prefix)
            popover.contentSize = CGSize(width: fitted.width, height: min(fitted.height, 792))
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
            guard popover.isShown, let window = host.view.window else {
                throw TestFailure.assertion("AppKit could not show the benchmark popover")
            }
            window.display()
            CATransaction.flush()
            let ms = milliseconds(since: start)
            popover.close()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
            return ms
        }
    }

    @MainActor static func main() throws {
        _ = NSApplication.shared
        try checkSettingsColumns()
        try checkCardSizing(benchmark: CommandLine.arguments.contains("--benchmark"))
        var measured: [Int] = []
        var tallestRange: Int?
        let size = PanelPlacement.measure([360, 420, 440], ceiling: 410, layoutBeforeFitting: false, onTaller: { tallestRange = $0 }) { height in
            measured.append(height)
            return RangeContent(height: CGFloat(height))
        }
        try expect(size == CGSize(width: 322, height: 420) && measured == [360, 420],
                   "a reused host must install each range's state and stop at the screen ceiling")
        try expect(tallestRange == 420, "retain the tallest successful probe for the next opening")
        let tallest = PanelPlacement.measure([360, 420, 380], ceiling: 500) { height in
            RangeContent(height: CGFloat(height))
        }
        try expect(tallest.height == 420, "short ranges must use the tallest natural height")

        // 换页只在宽度真的变了时才请 App 重新摆放弹窗（issue #105），其余一律不动（issue #97）。
        let layout = PanelLayoutContext(contentSize: CGSize(width: 322, height: 600))
        var refits = 0
        layout.onPageWidthChange = { refits += 1 }
        layout.pageDidChange("cards", width: 322)
        try expect(refits == 0, "reporting the current page again must not refit")
        layout.pageDidChange("settings", width: 640)
        try expect(refits == 1 && layout.page == "settings", "a wider page must refit once")
        layout.pageDidChange("settings", width: 640)
        try expect(refits == 1, "staying on the same page must not refit")
        let wide = PanelLayoutContext(contentSize: CGSize(width: 640, height: 600))
        var wideRefits = 0
        wide.onPageWidthChange = { wideRefits += 1 }
        wide.pageDidChange("settings", width: 640)
        wide.pageDidChange("dashboard", width: 640)
        wide.pageDidChange("cards", width: 640)
        try expect(wideRefits == 0 && wide.page == "cards",
                   "pages with the same width keep the fixed frame")

        let external = NSRect(x: 1920, y: 0, width: 1920, height: 1040)
        let focused = NSRect(x: 0, y: 0, width: 1512, height: 900)

        try expect(
            PanelPlacement.maximumHeight(
                anchorVisibleFrame: external,
                fallbackVisibleFrame: focused
            ) == 1040 * PanelPlacement.heightRatio,
            "the status-item screen must take precedence over the focused screen"
        )
        try expect(
            PanelPlacement.maximumHeight(
                anchorVisibleFrame: nil,
                fallbackVisibleFrame: focused
            ) == 900 * PanelPlacement.heightRatio,
            "the fallback screen should be used only when the anchor screen is unavailable"
        )
        try expect(
            PanelPlacement.maximumHeight(
                anchorVisibleFrame: NSRect(x: 0, y: 0, width: 800, height: 300),
                fallbackVisibleFrame: nil
            ) == PanelPlacement.minimumHeight,
            "small screens should retain a usable minimum panel height"
        )
        // 内容要多少给多少：以前写死 840，在 1040 高的屏幕上白白少用一百多点。
        try expect(
            PanelPlacement.contentSize(
                fitting: CGSize(width: 322, height: 400),
                anchorVisibleFrame: external,
                fallbackVisibleFrame: focused
            ) == CGSize(width: 322, height: 400),
            "a panel shorter than the ceiling should keep its own height"
        )
        // 但不能超出这块屏幕装得下的范围。
        try expect(
            PanelPlacement.contentSize(
                fitting: CGSize(width: 640, height: 5000),
                anchorVisibleFrame: external,
                fallbackVisibleFrame: focused
            ) == CGSize(width: 640, height: (1040 * PanelPlacement.heightRatio).rounded(.up)),
            "content taller than the screen must be clamped to a share of it"
        )
        // 换一块屏幕就是另一个上限——没有哪台机器的数字被写死。
        try expect(
            PanelPlacement.contentSize(
                fitting: CGSize(width: 640, height: 5000),
                anchorVisibleFrame: focused
            ).height == (900 * PanelPlacement.heightRatio).rounded(.up),
            "the ceiling follows the screen, not a hardcoded constant"
        )
        // 小屏也要留住可用的最小高度。
        try expect(
            PanelPlacement.contentSize(
                fitting: CGSize(width: 322, height: 100),
                anchorVisibleFrame: NSRect(x: 0, y: 0, width: 800, height: 300)
            ).height == PanelPlacement.minimumHeight,
            "tiny content still gets a usable minimum height"
        )
        // 还没量到内容时给一个不离谱的起点，而不是 0。
        try expect(
            PanelPlacement.contentSize(
                fitting: .zero,
                anchorVisibleFrame: external
            ) == PanelPlacement.provisionalSize,
            "an unmeasured panel falls back to the provisional size"
        )

        print("popover placement checks passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool,
                               _ message: String) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
