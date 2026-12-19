import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct HeatmapGridLayout: Equatable {
    let dates: [String?]
    let month: Bool
    let rightToLeft: Bool

    var cellSize: CGFloat { month ? 20 : 12 }
    var gap: CGFloat { month ? 3 : 2 }
    var radius: CGFloat { month ? 4 : 2.5 }
    private var pitch: CGFloat { cellSize + gap }
    private var columns: Int { (dates.count + 6) / 7 }
    var slotCount: Int { columns * 7 }
    var size: CGSize {
        CGSize(width: max(0, CGFloat(columns) * pitch - gap), height: 7 * pitch - gap)
    }

    func rect(at index: Int) -> CGRect {
        let column = index / 7
        let x = rightToLeft ? columns - 1 - column : column
        return CGRect(x: CGFloat(x) * pitch, y: CGFloat(index % 7) * pitch,
                      width: cellSize, height: cellSize)
    }

    func date(atSlot index: Int) -> String? {
        dates.indices.contains(index) ? dates[index] : nil
    }

    func date(at point: CGPoint) -> String? {
        guard point.x >= 0, point.x < size.width, point.y >= 0, point.y < size.height else { return nil }
        let x = Int(point.x / pitch)
        let row = Int(point.y / pitch)
        guard point.x - CGFloat(x) * pitch < cellSize,
              point.y - CGFloat(row) * pitch < cellSize else { return nil }
        let column = rightToLeft ? columns - 1 - x : x
        return date(atSlot: column * 7 + row)
    }

    static func level(_ activity: Double, maximum: Double) -> Int {
        guard activity > 0, maximum > 0 else { return 0 }
        let ratio = activity / maximum
        if ratio < 0.15 { return 1 }
        if ratio < 0.35 { return 2 }
        if ratio < 0.60 { return 3 }
        return 4
    }
}
