import SwiftUI

struct EqualHeightGrid: Layout, Equatable {
    var columns = 2
    var hSpacing: CGFloat = 13
    var vSpacing: CGFloat = 13
    var measurementCeiling: CGFloat? = nil

    struct Measurement {
        let grid: EqualHeightGrid
        let columnWidth: CGFloat
        let rows: CardGridRows
    }

    func makeCache(subviews: Subviews) -> Measurement? { nil }

    private func rows(at columnWidth: CGFloat, subviews: Subviews, cache: inout Measurement?) -> CardGridRows {
        if let cached = cache, cached.columnWidth == columnWidth, cached.grid == self { return cached.rows }
        let proposal = ProposedViewSize(width: columnWidth, height: nil)
        let rows = CardGridRows(count: subviews.count, columns: columns, spacing: vSpacing,
                                ceiling: measurementCeiling) { subviews[$0].sizeThatFits(proposal).height }
        cache = Measurement(grid: self, columnWidth: columnWidth, rows: rows)
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measurement?) -> CGSize {
        let width = proposal.width ?? 600
        let measured = rows(at: colWidth(in: width), subviews: subviews, cache: &cache)
        return measured.heights.isEmpty ? .zero : CGSize(width: width, height: measured.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measurement?) {
        let colW = colWidth(in: bounds.width)
        let heights = rows(at: colW, subviews: subviews, cache: &cache).heights
        var y = bounds.minY
        for (rowIndex, rh) in heights.enumerated() {
            let row = rowIndex * columns
            for i in row..<min(row + columns, subviews.count) {
                let x = bounds.minX + CGFloat(i - row) * (colW + hSpacing)
                subviews[i].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                  proposal: .init(width: colW, height: rh))
            }
            y += rh + vSpacing
        }
    }

    private func colWidth(in total: CGFloat) -> CGFloat {
        (total - hSpacing * CGFloat(columns - 1)) / CGFloat(columns)
    }
}

// Only a detached sizing host owns a probe. Every omitted row still contributes
// its real padding and the inter-row gap, independent of the card contents.
final class CardGridPrefixProbe {
    let ceiling: CGFloat
    private(set) var omittedRows = false

    init(ceiling: CGFloat) { self.ceiling = ceiling }

    func tailHeight(count: Int, columns: Int, minimumCellHeight: CGFloat, spacing: CGFloat) -> CGFloat? {
        let rows = (count + columns - 1) / columns
        let rowFloor = minimumCellHeight + spacing
        // On tall screens a short prefix is unlikely to settle the measurement.
        // This cutoff only selects which probe to try.
        guard rows > 2, CGFloat(rows) * rowFloor - spacing >= ceiling / 2 else { return nil }
        omittedRows = true
        return CGFloat(rows - 2) * rowFloor
    }
}

extension EqualHeightGrid {
    @ViewBuilder func cards<Item, ID: Hashable, Cell: View>(
        _ items: [Item], id: KeyPath<Item, ID>, padding: CGFloat,
        probe: CardGridPrefixProbe?, @ViewBuilder cell: @escaping (Item) -> Cell
    ) -> some View {
        if let tail = probe?.tailHeight(count: items.count, columns: columns,
                                        minimumCellHeight: 2 * padding, spacing: vSpacing) {
            self { ForEach(items.prefix(2 * columns), id: id, content: cell) }
                .padding(.bottom, tail)
        } else {
            self { ForEach(items, id: id, content: cell) }
        }
    }
}
