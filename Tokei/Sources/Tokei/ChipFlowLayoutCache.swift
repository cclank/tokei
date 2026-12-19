import Foundation

/// Each chip has one intrinsic size, independent of the proposed row width.
struct ChipFlowLayoutCache {
    let sizes: [CGSize]
    private var lastWidth: CGFloat?
    private var lastSpacing: CGFloat?
    private(set) var origins: [CGPoint] = []
    private(set) var height: CGFloat = 0

    init(sizes: [CGSize]) {
        self.sizes = sizes
    }

    mutating func arrange(width: CGFloat?, spacing: CGFloat) {
        guard width != lastWidth || spacing != lastSpacing else { return }
        lastWidth = width
        lastSpacing = spacing
        let limit = width ?? .infinity
        origins.removeAll(keepingCapacity: true)
        origins.reserveCapacity(sizes.count)
        var start = 0
        var y: CGFloat = 0
        while start < sizes.count {
            var end = start
            var x: CGFloat = 0
            var rowHeight: CGFloat = 0
            repeat {
                let size = sizes[end]
                origins.append(CGPoint(x: x, y: y))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
                end += 1
            } while end < sizes.count && x + sizes[end].width <= limit
            for index in start..<end {
                origins[index].y += (rowHeight - sizes[index].height) / 2
            }
            y += rowHeight
            if end < sizes.count { y += spacing }
            start = end
        }
        height = y
    }
}
