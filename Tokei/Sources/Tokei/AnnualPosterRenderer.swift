import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// The plates contain no copy or numbers. Preview and PNG use the same 1050 × 1500 drawing.
final class AnnualPosterRenderer {
    private static let art = NSCache<NSString, CGImage>()
    private let context: CGContext
    private let poster: AnnualPoster
    private static let cream = color(0xfff2dd), blue = color(0x082681), orange = color(0xff733a)
    private static func color(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    private static func plate(_ page: AnnualPage) -> CGImage? {
        let name = page.rawValue as NSString
        if let image = art.object(forKey: name) { return image }
        var bundle = Bundle.main
        #if SWIFT_PACKAGE
        // package.sh puts these files directly in Contents/Resources in a packaged app.
        if bundle.bundleURL.pathExtension != "app" { bundle = .module }
        #endif
        guard let url = bundle.url(forResource: page.rawValue, withExtension: "png", subdirectory: "AnnualPosters"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        art.setObject(image, forKey: name)
        return image
    }

    private init(_ poster: AnnualPoster, _ context: CGContext) {
        self.poster = poster
        self.context = context
    }

    static func image(_ poster: AnnualPoster, page: AnnualPage, selected: Int, scale: Int = 1) -> CGImage? {
        guard (1...2).contains(scale) else { return nil }
        return compose(poster, pages: [page], selections: [page: selected], width: 1050 * scale)
    }

    static func longImage(_ poster: AnnualPoster, selections: [AnnualPage: Int]) -> CGImage? {
        compose(poster, pages: AnnualPage.allCases, selections: selections, width: 1400)
    }

    /// Draw straight into the final bitmap. This preserves each selected point
    /// without holding three decoded full-resolution exports at the same time.
    private static func compose(_ poster: AnnualPoster, pages: [AnnualPage],
                                selections: [AnnualPage: Int], width: Int) -> CGImage? {
        let height = width * 10 / 7
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height * pages.count, bitsPerComponent: 8,
                                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        for (i, page) in pages.enumerated() {
            guard let background = plate(page) else { return nil }
            c.saveGState()
            c.translateBy(x: 0, y: CGFloat(height * (pages.count - 1 - i)))
            c.scaleBy(x: CGFloat(width) / 1050, y: CGFloat(height) / 1500)
            c.clip(to: CGRect(x: 0, y: 0, width: 1050, height: 1500))
            draw(poster, in: c, page: page, background: background,
                 selected: selections[page] ?? poster.best(page))
            c.restoreGState()
        }
        return c.makeImage()
    }

    private static func draw(_ poster: AnnualPoster, in c: CGContext, page: AnnualPage,
                             background: CGImage, selected: Int) {
        c.interpolationQuality = .high
        c.draw(background, in: CGRect(x: 0, y: 0, width: 1050, height: 1500))
        let painter = AnnualPosterRenderer(poster, c)
        painter.masthead(page)
        let index = poster.values(page).indices.contains(selected) ? selected : poster.best(page)
        switch page {
        case .tide: painter.year(index)
        case .vinyl: painter.clock(index)
        case .peak: painter.peak(index)
        }
    }

    static func png(_ poster: AnnualPoster, page: AnnualPage, selected: Int) -> Data? {
        let bytes = NSMutableData()
        guard let image = image(poster, page: page, selected: selected, scale: 2),
              let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? bytes as Data : nil
    }

    private enum Align { case left, center, right }

    /// Fit glyph bounds (including ascenders, decimals and CJK fallback glyphs) to the type area.
    @discardableResult private func text(_ string: String, _ x: CGFloat, _ y: CGFloat,
                                        _ width: CGFloat, _ height: CGFloat, _ color: CGColor = cream,
                                        _ align: Align = .left, _ weight: NSFont.Weight = .heavy,
                                        fill: Bool = false, kern: CGFloat = 0) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: 120, weight: weight),
            .kern: kern, .foregroundColor: NSColor(cgColor: color) ?? NSColor.white
        ]))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard b.width > 0, b.height > 0 else { return 0 }
        let sx = fill ? width / b.width : min(width / b.width, height / b.height)
        let sy = fill ? height / b.height : min(height / b.height, sx * 1.35)
        let w = b.width * sx
        let left = x - (align == .right ? w : align == .center ? w / 2 : 0)
        context.saveGState()
        context.translateBy(x: left - b.minX * sx, y: 1500 - y - b.maxY * sy - (height - b.height * sy) / 2)
        context.scaleBy(x: sx, y: sy)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
        return w
    }

    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor) {
        context.setFillColor(color)
        context.fill(CGRect(x: x, y: 1500 - y - h, width: w, height: h))
    }

    private func masthead(_ page: AnnualPage) {
        let ink = page == .tide ? Self.blue : Self.cream
        text(L("TOKEI  知度"), 60, 34, 222, 36, ink, .left, .black, fill: true)
        text("\(poster.year)  ·  \(page.number)/3", 992, 39, 190, 28, ink, .right, .semibold, kern: 4)
        rect(60, 92, 930, 2, ink.copy(alpha: 0.65) ?? ink)
    }

    private func amount(_ n: Int, headline: Bool = false) -> (String, String) {
        if L10n.isChinese {
            if n >= 100_000_000 { return (String(format: "%.1f", Double(n) / 1e8), L("亿")) }
            if n >= 10_000 { return (String(format: headline ? "%.2f" : "%.1f", Double(n) / 1e4), L("万")) }
        } else {
            for (scale, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where Double(n) >= scale {
                return (String(format: "%.1f", Double(n) / scale), unit)
            }
        }
        return (String(n), "")
    }

    private func compact(_ n: Int) -> String {
        let (number, unit) = amount(n)
        return number + unit
    }

    private func date(_ iso: String) -> String {
        L("%@月%@日", String(Int(iso.dropFirst(5).prefix(2)) ?? 0), String(Int(iso.suffix(2)) ?? 0))
    }

    private func year(_ index: Int) {
        let blue = Self.blue
        text(L("这一年，你用了"), 54, 137, 493, 62, blue, .left, .black)
        text(poster.scope + " · " + L("截至 %@", date(poster.through)), 991, 161, 435, 31, blue, .right, .bold)
        let (number, unit) = amount(poster.total, headline: true)
        let width = text(number, 52, 242, unit.isEmpty ? 920 : 755, 218, blue, .left, .black,
                         fill: number.count >= 5, kern: -3)
        text(unit, 76 + width, 315, 160, 144, Self.color(0xee4413), .left, .black)
        text(poster.exact + " Tokens", 58, 504, 634, 42, blue, kern: -1.5)
        text(L("活跃 %@ 天", String(poster.activeDays)), 990, 506, 258, 39, blue, .right)

        text(L("每月用量"), 60, 1102, 208, 40)
        if let coverage = poster.coverage(.tide) {
            text(coverage, 273, 1112, 245, 29, Self.color(0xd9e8ff), .left, .semibold)
        }
        let maximum = poster.months.max() ?? 0, value = poster.months[index]
        let label = value > 0 && value == maximum ? L("%@ 月最高", String(index + 1)) : L("%@ 月", String(index + 1))
        text(label + " · " + (value > 0 ? compact(value) : L("暂无数据")), 989, 1106, 448, 36, Self.cream, .right, .bold)
        for (i, count) in poster.months.enumerated() {
            let x = 60 + (CGFloat(i) + 0.5) * 77.5
            if count > 0 {
                let height = max(2, 148 * CGFloat(count) / CGFloat(maximum))
                rect(x - 26, 1323 - height, 52, height, index == i ? Self.orange : Self.cream)
            } else {
                rect(x - 12, 1319, 24, 4, Self.color(0x92b7db))
            }
            text(String(format: "%02d", i + 1), x, 1346, 52, 28, i == index ? Self.color(0xff9c68) : Self.cream,
                 .center, i == index ? .black : .semibold)
        }
    }

    private func clock(_ index: Int) {
        guard let maximum = poster.hours.max(), maximum > 0 else {
            text(L("暂无时段数据"), 516, 753, 330, 42, Self.cream, .center)
            return
        }
        let count = poster.hours[index], top = count == maximum
        let time = String(format: "%02d:00", index)
        text(index == 23 && L10n.isChinese ? L("深夜十一点，") : time, 56, 122, 767, 63, Self.cream, .left, .black)
        let width = text(top ? L("你的 AI 最忙") : L("这一小时的用量"), 56, 201, 764, 63, Self.cream, .left, .black)
        text(L10n.isChinese ? "。" : ".", 64 + width, 240, 50, 22, Self.orange)
        for (i, n) in poster.hours.enumerated() {
            sector(hour: i, fraction: CGFloat(n) / CGFloat(maximum), active: i == index)
        }
        text(time, 516, 709, 356, 102, Self.cream, .center, .heavy, fill: true, kern: -5)
        let tag = top ? L("用量最高的一小时") : L("时段用量第 %@ 名", String(poster.rank(.vinyl, at: index)))
        text(tag, 516, 843, 297, 26, Self.cream, .center, .semibold, kern: 6)
        rect(68, 1318, 5, 27, Self.orange)
        text(time + String(format: " — %02d:00", index + 1), 95, 1318, 245, 24, Self.cream, .left, .semibold)
        text(L("全年累计 %@", compact(count) + " Tokens"), 366, 1317, 366, 27, Self.cream, .left, .bold)
        if let coverage = poster.coverage(.vinyl) {
            text(coverage, 986, 1318, 226, 28, Self.color(0xdfd1c1), .right, .semibold)
        }
    }

    private func sector(hour: Int, fraction: CGFloat, active: Bool) {
        let step = CGFloat.pi / 12, angle = CGFloat(hour) * step - .pi / 2
        let c = context
        c.saveGState()
        c.translateBy(x: 516, y: 1500 - 782)
        c.scaleBy(x: 1, y: -498 / 482)
        func point(_ a: CGFloat, _ r: CGFloat) -> CGPoint { CGPoint(x: cos(a) * r, y: sin(a) * r) }
        func ray(_ a: CGFloat, _ start: CGFloat, _ end: CGFloat, _ color: CGColor, _ width: CGFloat) {
            c.setStrokeColor(color)
            c.setLineWidth(width)
            c.strokeLineSegments(between: [point(a, start), point(a, end)])
        }
        if active {
            let a = angle - step / 2, b = angle + step / 2
            c.addArc(center: .zero, radius: 388, startAngle: a, endAngle: b, clockwise: false)
            c.addArc(center: .zero, radius: 216, startAngle: b, endAngle: a, clockwise: true)
            c.setFillColor(Self.color(0xff5e11, alpha: 0.16))
            c.fillPath()
            for edge in [a, b] { ray(edge, 216, 388, Self.color(0xff7a42, alpha: 0.5), 1.5) }
            c.setShadow(offset: .zero, blur: 14, color: Self.orange)
            c.setStrokeColor(Self.orange)
            c.setLineWidth(7)
            c.addArc(center: .zero, radius: 388, startAngle: a, endAngle: b, clockwise: false)
            c.strokePath()
            let p = point(angle, 388)
            c.setFillColor(Self.cream)
            c.fillEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
        }
        if fraction > 0 {
            let ink = active ? Self.orange : Self.color(hour.isMultiple(of: 2) ? 0xcce4fb : 0xffc08f)
            for k in -7...7 {
                c.setAlpha(k.isMultiple(of: 2) ? (active ? 0.94 : 0.25) : (active ? 0.52 : 0.13))
                let a = angle + CGFloat(k) * step / 16
                ray(a, 216, 216 + 162 * fraction, ink, active ? 1.8 : 1.1)
                if active { ray(a, 216 + 104 * fraction, 216 + 162 * fraction, Self.cream, 1.5) }
            }
        }
        c.setAlpha(1)
        ray(angle, 386, 400, active ? Self.orange : Self.cream, 2)
        c.restoreGState()
        text(String(format: "%02d", hour), 516 + 422 * cos(angle), 772 + 436 * sin(angle), 43, active ? 25 : 21,
             active ? Self.orange : Self.cream, .center, active ? .heavy : .semibold)
    }

    private func peak(_ index: Int) {
        guard poster.days.indices.contains(index) else {
            text(L("暂无数据"), 53, 230, 810, 60)
            return
        }
        let day = poster.days[index], rank = poster.rank(.peak, at: index)
        let stamp = day.date.suffix(5).replacingOccurrences(of: "-", with: ".")
        var caption = rank == 1 ? L("这是你全年最忙的一天。") : L("这一天的用量")
        if let median = poster.median {
            let ratio = Double(day.tokens) / median
            let multiple = ratio < 0.05 ? "<0.1" : String(format: ratio >= 100 ? "%.0f" : "%.1f", ratio)
            text(multiple, 52, 125, 544, 373, Self.cream, .left, .black, fill: true, kern: -4)
            text("×", 618, 140, 229, 232, Self.cream, .left, .black, fill: true)
            caption = ratio > 10 && ratio < 11 ? L("一天的用量，超过了平常十天。") : L("与活跃日中位数相比")
            let usual = median < 1000 && median.rounded() != median
                ? String(format: "%.1f", median) : compact(Int(median.rounded()))
            text(L("活跃日中位数 %@", usual), 987, 1318, 388, 29, Self.blue, .right, .bold)
        } else {
            text(stamp, 55, 156, 710, 156, Self.cream, .left, .black)
        }
        text(caption, 59, 535, 576, 37)
        if let coverage = poster.coverage(.peak) { text(L("日明细%@", coverage), 60, 604, 474, 30) }
        rect(896, 346, 128, 48, Self.cream)
        context.setStrokeColor(Self.cream)
        context.setLineWidth(3)
        context.strokeLineSegments(between: [CGPoint(x: 834, y: 1080), CGPoint(x: 898, y: 1127)])
        text(stamp, 960, 357, 106, 25, Self.blue, .center, .black, kern: -3)
        text(date(day.date), 60, 1097, 468, 73, Self.blue, .left, .black, kern: -3)
        text(compact(day.tokens) + " Tokens", 56, 1190, 855, 99, Self.blue, .left, .black)
        text(rank == 1 ? L("全年单日用量最高") : L("活跃日用量第 %@ 名", String(rank)), 60, 1308, 518, 40, Self.blue)
    }
}
