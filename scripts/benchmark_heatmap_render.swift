import AppKit
import SwiftUI

// Reproduce the pre-Canvas month/year grid, including the per-tile border and gesture.
private struct StackedHeatmap: View {
    let layout: HeatmapGridLayout
    let level: (String?) -> Int

    var body: some View {
        HStack(spacing: layout.gap) {
            ForEach(0..<(layout.slotCount / 7), id: \.self) { column in
                VStack(spacing: layout.gap) {
                    ForEach(0..<7, id: \.self) { row in
                        let shape = RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                        shape.fill(HeatmapFill.colors[level(layout.date(atSlot: column * 7 + row))])
                            .frame(width: layout.cellSize, height: layout.cellSize)
                            .overlay(shape.strokeBorder(Color.clear, lineWidth: 2))
                            .onTapGesture {}
                    }
                }
                .id(column)
            }
        }
    }
}

@main
private struct HeatmapRenderBenchmark {
    @MainActor static func main() {
        _ = NSApplication.shared
        for count in [35, 371] {
            let dates = (0..<count).map { String($0) }
            let levels = Dictionary(uniqueKeysWithValues: dates.enumerated().map { ($1, $0 % 5) })
            let layout = HeatmapGridLayout(dates: [nil, nil] + dates, month: count == 35, rightToLeft: false)
            let width = Int(layout.size.width) * 2, height = Int(layout.size.height) * 2
            let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            func level(_ date: String?) -> Int { date.flatMap { levels[$0] } ?? 0 }

            func draw<V: View>(@ViewBuilder _ content: () -> V) {
                let renderer = ImageRenderer(content: content()
                    .frame(width: layout.size.width, height: layout.size.height)
                    .environment(\.layoutDirection, .leftToRight)
                    .environment(\.colorScheme, .light))
                renderer.scale = 2
                guard let image = renderer.cgImage, image.width == width, image.height == height else {
                    preconditionFailure("Expected a 2× bitmap of the entire grid")
                }
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                bitmap.clear(bounds)
                bitmap.draw(image, in: bounds)
            }

            func centerPixels() -> [UInt32] {
                let bytes = bitmap.data!.assumingMemoryBound(to: UInt32.self)
                return (0..<layout.slotCount).map { slot in
                    let rect = layout.rect(at: slot)
                    return bytes[Int(rect.midY * 2) * width + Int(rect.midX * 2)]
                }
            }

            draw { StackedHeatmap(layout: layout, level: level) }
            let reference = centerPixels()
            draw { HeatmapFill(layout: layout, level: level) }
            let matches = zip(reference, centerPixels()).allSatisfy { old, new in
                // Drawing to the same sRGB target can round the last channel bit differently.
                [0, 8, 16, 24].allSatisfy { shift in
                    abs(Int((old >> shift) & 255) - Int((new >> shift) & 255)) <= 1
                }
            }
            precondition(Set(reference).count == 5 && matches, "Incorrect cell colors")
            if CommandLine.arguments.contains("--check") { continue }

            var stacked = [Double](), canvas = [Double]()
            for sample in 0..<55 {
                for useCanvas in [sample.isMultiple(of: 2), !sample.isMultiple(of: 2)] {
                    autoreleasepool {
                        let start = DispatchTime.now().uptimeNanoseconds
                        if useCanvas { draw { HeatmapFill(layout: layout, level: level) } }
                        else { draw { StackedHeatmap(layout: layout, level: level) } }
                        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                        if sample >= 5 {
                            if useCanvas { canvas.append(elapsed) } else { stacked.append(elapsed) }
                        }
                    }
                }
            }
            for (name, samples) in [("stacks", stacked), ("Canvas", canvas)] {
                let times = samples.sorted()
                print(String(format: "%d days %@ offscreen P50 %.3f ms, P95 %.3f ms",
                             count, name, times[24], times[47]))
            }
        }
    }
}
