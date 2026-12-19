import Foundation

struct CardGridRows {
    private(set) var heights: [CGFloat] = []
    private(set) var height: CGFloat = 0

    init(count: Int, columns: Int, spacing: CGFloat, ceiling: CGFloat?,
         cellHeight: (Int) -> CGFloat) {
        for row in stride(from: 0, to: count, by: columns) {
            if row > 0 { height += spacing }
            var tallest: CGFloat = 0
            for cell in row..<min(row + columns, count) {
                tallest = max(tallest, cellHeight(cell))
                if let ceiling, height + tallest >= ceiling {
                    // An offscreen size probe only needs a lower bound once the panel fills its screen.
                    heights.append(tallest)
                    height += tallest
                    return
                }
            }
            heights.append(tallest)
            height += tallest
        }
    }
}
