import SwiftUI

struct HeatmapFill: View {
    static let colors: [Color] = [
        Color.primary.opacity(0.04),                     // L0: 无活动
        Color(red: 0.45, green: 0.32, blue: 0.22),       // L1: 暗棕
        Color(red: 0.72, green: 0.42, blue: 0.25),       // L2: 暖铜
        Color(red: 0.90, green: 0.55, blue: 0.30),       // L3: 亮橙
        Color(red: 0.98, green: 0.72, blue: 0.35),       // L4: 金黄
    ]

    private let paths: [Path]

    init(layout: HeatmapGridLayout, level: (String?) -> Int) {
        var paths = Array(repeating: Path(), count: Self.colors.count)
        let corner = CGSize(width: layout.radius, height: layout.radius)
        for i in 0..<layout.slotCount {
            let color = level(layout.date(atSlot: i))
            paths[color].addRoundedRect(in: layout.rect(at: i), cornerSize: corner, style: .continuous)
        }
        self.paths = paths
    }

    var body: some View {
        Canvas { context, _ in
            for (level, path) in paths.enumerated() where !path.isEmpty {
                context.fill(path, with: .color(Self.colors[level]))
            }
        }
    }
}
