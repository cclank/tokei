import AppKit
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

    @MainActor private static func checkCardSizing(benchmark: Bool) throws {
        for count in [2, 32] {
            for ceiling: CGFloat in [792, 6000] {
                func fit(bounded: Bool) -> CGSize {
                    PanelPlacement.measure([0], ceiling: ceiling, layoutBeforeFitting: !bounded) { _ in
                        EqualHeightGrid(columns: 2, measurementCeiling: bounded ? ceiling : nil) {
                            ForEach(0..<count, id: \.self) { index in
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
                        }
                        .frame(width: 640)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                let reference = fit(bounded: false), result = fit(bounded: true)
                try expect(result.width == 640 && result.width == reference.width && result.height > 0 &&
                           min(result.height, ceiling) == min(reference.height, ceiling),
                           "screen-limited grid probes must match full layout")
                if benchmark {
                    var full = [Double](), bounded = [Double]()
                    for i in 0..<35 {
                        for limited in [i.isMultiple(of: 2), !i.isMultiple(of: 2)] {
                            autoreleasepool {
                                let start = DispatchTime.now().uptimeNanoseconds
                                _ = fit(bounded: limited)
                                let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                                if i >= 5 {
                                    if limited { bounded.append(ms) } else { full.append(ms) }
                                }
                            }
                        }
                    }
                    for (label, samples) in [("full", full), ("bounded", bounded)] {
                        let times = samples.sorted()
                        print(String(format: "%d cards, ceiling %.0f, %@ P50 %.3f ms P95 %.3f ms",
                                     count, Double(ceiling), label, times[14], times[28]))
                    }
                }
            }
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
