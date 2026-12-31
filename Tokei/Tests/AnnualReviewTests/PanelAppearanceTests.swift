import SwiftUI
import XCTest
@testable import Tokei

final class PanelAppearanceTests: XCTestCase {
    func testCardSearchDoesNotChangeVisibility() {
        let option = CardPreference("gemini", "Gemini / Antigravity", .purple, .constant(false))
        XCTAssertTrue(option.matches("ANTIGRAVITY"))
        XCTAssertTrue(option.matches("gemini"))
        XCTAssertTrue(option.matches(""))
        XCTAssertFalse(option.matches("Codex"))
        XCTAssertFalse(option.isOn.wrappedValue)
    }

    func testChineseUnitKeepsDigitHeight() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            for (size, weight, design) in [(CGFloat(23), Font.Weight.bold, Font.Design.rounded),
                                           (12.5, .semibold, .monospaced), (9.5, .regular, .monospaced)] {
                for scale in [CGFloat(1), 1.12] {
                    var reference: (digits: Int, suffix: Int, line: Int)?
                    for value in ["22.2M", "22.2亿", "22.2億"] {
                        let number = CardNumber.text(value, size: size * scale, weight: weight, design: design)
                        let renderer = ImageRenderer(content: number.fixedSize().foregroundColor(.white).background(.black))
                        renderer.scale = 2
                        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                        // Split at the gap before the unit, then compare actual ink and line height.
                        let gap = Int(size * scale * 2 * (design == .rounded ? 2.14 : 2.47))
                        func height(_ columns: Range<Int>) throws -> Int {
                            let rows = (0..<image.pixelsHigh).filter { y in
                                columns.contains { x in
                                    (image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.65
                                }
                            }
                            return try XCTUnwrap(rows.last) - XCTUnwrap(rows.first) + 1
                        }
                        let figures = try height(0..<gap)
                        let suffix = try height(gap..<image.pixelsWide)
                        if let reference {
                            XCTAssertEqual(figures, reference.digits, accuracy: 1)
                            XCTAssertEqual(suffix, reference.suffix, accuracy: 2)
                            XCTAssertEqual(image.pixelsHigh, reference.line, accuracy: 2)
                        } else {
                            reference = (figures, suffix, image.pixelsHigh)
                        }
                    }
                }
            }
        }
    }

    func testStatusIconsRenderInBothAppearances() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let metrics = [MenuBarMetric(kind: .quota(.claude5h), value: "62", remaining: 62),
                           MenuBarMetric(kind: .quota(.codexWeek), value: "44", remaining: 44, stale: true)]
            let title = MenuBarTitleRenderer.render(style: .products, density: .full, keepAwake: false, metrics: metrics).title
            for (index, stale) in [(0, false), (6, true)] {
                let attachment = try XCTUnwrap(title.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment)
                let image = try XCTUnwrap(attachment.image)
                for mode in [NSAppearance.Name.vibrantLight, .vibrantDark] {
                    let appearance = try XCTUnwrap(NSAppearance(named: mode))
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 28, pixelsHigh: 28,
                                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                                isPlanar: false, colorSpaceName: .deviceRGB,
                                                                bytesPerRow: 0, bitsPerPixel: 0))
                    let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    appearance.performAsCurrentDrawingAppearance {
                        image.draw(in: NSRect(x: 0, y: 0, width: 28, height: 28))
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    let colors = (0..<784).compactMap { bitmap.colorAt(x: $0 % 28, y: $0 / 28)?.usingColorSpace(.sRGB) }
                    let ink = colors.filter { $0.alphaComponent > 0.4 }
                    XCTAssertGreaterThan(ink.count, 90)
                    XCTAssertLessThan(ink.count, 600)
                    let shade = try XCTUnwrap(ink.first?.redComponent)
                    if mode == .vibrantDark { XCTAssertGreaterThan(shade, 0.75) }
                    else { XCTAssertLessThan(shade, 0.25) }
                    let opacity = try XCTUnwrap(ink.map(\.alphaComponent).max())
                    if stale { XCTAssertLessThan(opacity, 0.7) }
                    else { XCTAssertGreaterThan(opacity, 0.8) }
                }
            }
        }
    }
}
