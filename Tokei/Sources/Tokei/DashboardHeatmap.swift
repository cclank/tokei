import SwiftUI

private struct HeatmapLayoutRange: PreferenceKey {
    static let defaultValue: Int? = nil
    static func reduce(value: inout Int?, nextValue: () -> Int?) {
        value = nextValue() ?? value
    }
}

struct DashboardHeatmap: View {
    let days: DashboardDays
    let calendarDates: DashboardHeatmapDates
    @Environment(\.layoutDirection) private var direction

    @State private var heatRange = 2  // 0=日(7天) 1=月 2=年
    @State private var selectedCell: String? = nil

    var body: some View {
        if !days.rows.isEmpty {
            Divider().opacity(0.15)
            heatmapSection
        }
    }

    private var heatmapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("活跃热力"))
                    .font(.system(size: Theme.fontSize(13), weight: .bold))
                Spacer()
                Picker("", selection: $heatRange) {
                    Text(L("周")).tag(0); Text(L("月")).tag(1); Text(L("年")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
                .controlSize(.mini)
                .onChange(of: heatRange) { _ in selectedCell = nil }
            }
            if heatRange == 0 { weekStrip } else { heatmapGrid }
            if let sel = selectedCell, let day = days[sel] {
                HeatDetailCard(day: day) { selectedCell = nil }
            }
            heatmapLegend
        }
    }

    private func select(_ date: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            selectedCell = selectedCell == date ? nil : date
        }
    }

    private var weekStrip: some View {
        let dates = calendarDates.columns(days: 7).suffix(7)
        let dayLabels = Fmt.weekdayLabels
        let byDate = days
        let maxActivity = days.maximumActivity

        return HStack(alignment: .top, spacing: 4) {
            VStack(spacing: 2) {
                ForEach(0..<7, id: \.self) { r in
                    Text(dayLabels[r])
                        .font(.system(size: Theme.fontSize(8), weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 14, height: 20)
                }
            }
            VStack(spacing: 2) {
                ForEach(dates, id: \.self) { date in
                    let ds = date ?? ""
                    let day = byDate[ds]
                    let activity = Double(day?.tokens ?? 0)
                    let cost = day?.total ?? 0
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(HeatmapFill.colors[HeatmapGridLayout.level(activity, maximum: maxActivity)])
                            .frame(width: 20, height: 20)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(selectedCell == ds ? Theme.claude : .clear, lineWidth: 1.5)
                            )
                            .onTapGesture { if let date { select(date) } }
                        Text(String(ds.suffix(5)))
                            .font(.system(size: Theme.fontSize(9), design: .monospaced))
                            .foregroundStyle(Theme.tTertiary)
                            .frame(width: 38, alignment: .leading)
                        if cost > 0 || (day?.cost_cny ?? 0) > 0 {
                            Text(nativeMoney(cost, day?.cost_cny))
                                .font(.system(size: Theme.fontSize(10), weight: .semibold, design: .monospaced))
                                .foregroundStyle(Theme.tSecondary)
                        }
                    }
                }
            }
        }
    }

    private var heatmapGrid: some View {
        let dates = calendarDates.columns(days: heatRange == 1 ? 35 : 371)
        let layout = HeatmapGridLayout(dates: dates, month: heatRange == 1, rightToLeft: direction == .rightToLeft)
        let dayLabels = Fmt.weekdayLabels

        return HStack(alignment: .top, spacing: 4) {
            VStack(spacing: layout.gap) {
                ForEach(0..<7, id: \.self) { r in
                    Text(dayLabels[r])
                        .font(.system(size: heatRange == 2 ? 8 : 10, weight: .medium))
                        .foregroundStyle(Theme.tTertiary)
                        .frame(width: 16, height: layout.cellSize)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: layout.gap) {
                        gridContent(layout)
                        Color.clear.frame(width: 1, height: 1).id("heatEnd")
                    }
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: HeatmapLayoutRange.self,
                                               value: geometry.size.width > 0 ? heatRange : nil)
                    })
                }
                .onPreferenceChange(HeatmapLayoutRange.self) { range in
                    if range != nil { proxy.scrollTo("heatEnd", anchor: .trailing) }
                }
            }
        }
    }

    private func gridContent(_ layout: HeatmapGridLayout) -> some View {
        HeatmapTiles(layout: layout, days: days)
            .equatable()
            .overlay {
                if let selectedCell, let index = layout.dates.firstIndex(of: selectedCell) {
                    let rect = layout.rect(at: index)
                    RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                        .strokeBorder(Theme.claude, lineWidth: 2)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .id(selectedCell)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: layout.size.width, height: layout.size.height)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                if let date = layout.date(at: tap.location) { select(date) }
            })
            .accessibilityRepresentation {
                ZStack {
                    ForEach(layout.dates.indices, id: \.self) { i in
                        if let date = layout.dates[i] {
                            let rect = layout.rect(at: i)
                            Button { select(date) } label: {
                                Color.clear.frame(width: rect.width, height: rect.height)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: date))
                            .accessibilityValue(Text("\(days[date]?.tokens ?? 0) Token"))
                            .accessibilityAddTraits(selectedCell == date ? .isSelected : [])
                            .position(x: rect.midX, y: rect.midY)
                        }
                    }
                }
            }
            // The layout maps logical columns to physical coordinates for drawing and input.
            .environment(\.layoutDirection, .leftToRight)
    }

    private var heatmapLegend: some View {
        HStack(spacing: 5) {
            Spacer()
            Text(L("少")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
            ForEach(HeatmapFill.colors.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(HeatmapFill.colors[i])
                    .frame(width: 12, height: 12)
            }
            Text(L("多")).font(.system(size: Theme.fontSize(10))).foregroundStyle(Theme.tTertiary)
        }
    }
}

/// The outline changes independently when selecting a day. Keep the color paths across selections.
private struct HeatmapTiles: View, Equatable {
    let layout: HeatmapGridLayout
    let days: DashboardDays

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.days === rhs.days && lhs.layout == rhs.layout
    }

    var body: some View {
        HeatmapFill(layout: layout) { date in
            let tokens = date.flatMap { days[$0]?.tokens } ?? 0
            return HeatmapGridLayout.level(Double(tokens), maximum: days.maximumActivity)
        }
    }
}
