import Foundation

@main
struct CardGridRowsCheck {
    static func main() {
        // Vary both the number of columns and the last row's occupancy, including empty grids.
        for count in 0...33 {
            let cells = (0..<count).map { CGFloat(100 + ($0 % 5) * 40) }
            for columns in 1...2 {
                let expected = stride(from: 0, to: count, by: columns).map { start in
                    cells[start..<min(start + columns, count)].max()!
                }
                let fullHeight = expected.reduce(0, +) + CGFloat(max(0, expected.count - 1)) * 13
                let live = CardGridRows(count: count, columns: columns, spacing: 13, ceiling: nil) { cells[$0] }
                precondition(live.heights == expected && live.height == fullHeight)
                for ceiling: CGFloat in [99, 100, 101, 140, 153, 792, 1240, fullHeight + 1] {
                    var calls = 0
                    let probe = CardGridRows(count: count, columns: columns, spacing: 13, ceiling: ceiling) { i in
                        precondition(i == calls)
                        calls += 1
                        return cells[i]
                    }
                    precondition(min(fullHeight, ceiling) == min(probe.height, ceiling))
                    precondition(probe.height <= fullHeight)
                    if fullHeight < ceiling { precondition(calls == count && probe.heights == expected) }
                    if count >= 2 && ceiling <= cells[0] { precondition(calls == 1) }
                    if count == 32 && columns == 2 && ceiling == 792 {
                        print("32-card grid, ceiling 792: measured \(calls) of \(count) cards")
                    }
                }
            }
        }
    }
}
