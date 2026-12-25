import AppKit

@main
struct AnnualPosterCheck {
    static func main() {
        L10n.forcedLanguage = .zh
        precondition(AnnualPoster.displayHeight(contentWidth: 610, contentHeight: 890) == 784)
        precondition(AnnualPoster.displayHeight(contentWidth: 410, contentHeight: nil) == 585)
        precondition(AnnualPoster.displayHeight(contentWidth: 410, contentHeight: 520) == 414)
        let days = (1...14).map { day in
            WrappedStoryDay(date: String(format: "2024-01-%02d", day), tokens: day)
        } + [
            WrappedStoryDay(date: "2024-01-01", tokens: 13), // second device on a shared day
            WrappedStoryDay(date: "2024-02-29", total: 5),
            WrappedStoryDay(date: "2024-02-30", tokens: 999),
            WrappedStoryDay(date: "2024-03-01", tokens: 999),
            WrappedStoryDay(date: "2023-12-31", tokens: 999)
        ]
        var hours = Array(repeating: 0, count: 24)
        hours[6] = 55
        hours[12] = 45
        let poster = AnnualPoster(year: 2024, through: "2024-02-29", devices: 3,
                                  dashboardTotal: 200, rows: days, hours: hours)
        precondition(poster.total == 200 && poster.months.reduce(0, +) == 118)
        precondition(poster.activeDays == 15 && poster.days.count == 14)
        precondition(poster.best(.peak) == 0 && poster.rank(.peak, at: 13) == 1)
        precondition(poster.median == 8.5 && poster.best(.vinyl) == 6)
        precondition(poster.coverage(.tide) == "覆盖 59.0%" && poster.coverage(.vinyl) == "覆盖 50.0%")
        precondition(poster.selection(.tide, x: 0.97, y: 0.88) == 11)
        precondition(poster.selection(.vinyl, x: 0.9, y: 782.0 / 1500) == 6)
        precondition(poster.selection(.vinyl, x: 0.5, y: 0.5) == nil)
        precondition(poster.selection(.peak, x: 1, y: 0.5) == 13)

        // Dated history only. Current-year totals must not follow a year switch.
        let historical = AnnualPoster(year: 2023, through: "2023-12-31", devices: 2,
                                      dashboardTotal: nil, rows: days, hours: [])
        precondition(historical.total == 999 && historical.median == nil && historical.days.count == 1)
        precondition(historical.hours == Array(repeating: 0, count: 24))
        let higher = AnnualPoster(year: 2024, through: "2024-02-29", devices: 3,
                                  dashboardTotal: 12_345_678_901, rows: days, hours: hours)
        precondition(higher.exact == "12,345,678,901")
        let cover = AnnualPosterRenderer.image(poster, page: .tide, selected: 0)!
        let large = AnnualPosterRenderer.image(higher, page: .tide, selected: 0)!
        let headline = CGRect(x: 50, y: 235, width: 900, height: 240)
        precondition(!CFEqual(cover.cropping(to: headline)!.dataProvider!.data,
                              large.cropping(to: headline)!.dataProvider!.data))
        let empty = AnnualPoster(year: 2022, through: "2022-12-31", devices: 1,
                                 dashboardTotal: 0, rows: [], hours: [])
        precondition(empty.coverage(.tide) == nil && empty.selection(.peak, x: 0, y: 0) == nil)

        let roll = AnnualPosterRenderer.longImage(poster, selections: [:])!
        precondition(roll.width == 1400 && roll.height == 6000)
        // A selected point belongs to its page only. Check actual pixels and top-to-bottom order.
        for page in AnnualPage.allCases {
            autoreleasepool {
                let moved = AnnualPosterRenderer.longImage(poster, selections: [page: 1])!
                for slot in AnnualPage.allCases {
                    let part = CGRect(x: 0, y: (slot.number - 1) * 2000, width: 1400, height: 2000)
                    func region(_ image: CGImage) -> Data {
                        let start = Int(part.minY) * image.bytesPerRow
                        let end = start + Int(part.height) * image.bytesPerRow
                        return (image.dataProvider!.data! as Data).subdata(in: start..<end)
                    }
                    precondition((region(roll) != region(moved)) == (page == slot))
                }
            }
        }

        for page in AnnualPage.allCases {
            autoreleasepool {
                let bytes = AnnualPosterRenderer.png(poster, page: page, selected: poster.best(page))!
                let bitmap = NSBitmapImageRep(data: bytes)!
                precondition(bitmap.pixelsWide == 2100 && bitmap.pixelsHigh == 3000)
                let preview = AnnualPosterRenderer.image(poster, page: page, selected: poster.best(page))!
                let changed = AnnualPosterRenderer.image(poster, page: page, selected: 1)!
                precondition(preview.width == 1050 && preview.height == 1500)
                precondition(!CFEqual(preview.dataProvider!.data, changed.dataProvider!.data))
                precondition(AnnualPosterRenderer.image(empty, page: page, selected: 999) != nil)
            }
        }
        print("Annual poster checks passed")
    }
}
