import SwiftUI
import XCTest
@testable import Tokei

final class AlbumLayoutTests: XCTestCase {
    func testTimelineFollowsReceiptOrderAndHonorsArchiveCutoff() {
        let dates = AnnualMoment.available(year: 2026, through: "2026-12-24")
        XCTAssertEqual(dates.map(\.month), ["01","02","03","04","06","08","11","12"])
        XCTAssertEqual(AnnualMoment.available(year: 2026, through: "2026-08-04").last?.month, "06")
        XCTAssertEqual(AnnualMoment.available(year: 2026, through: "2026-08-05").last?.asset, "golden")
        XCTAssertEqual(AnnualMoment.available(year: 2026, through: "2027-01-02").last?.asset, "sakura")
        for year in [2025, 2027] {
            XCTAssertTrue(AnnualMoment.available(year: year, through: "2027-12-31").isEmpty)
        }
        for n in 2...12 {
            let sequence = (0..<(n+3)).map { AnnualMoment.index(page: $0, receipts: n, moments: 8) }
            XCTAssertEqual(sequence, sequence.sorted())
            XCTAssertEqual(sequence.first, 0)
            XCTAssertEqual(Array(sequence.suffix(4)), [7,7,7,7])
            if n >= 8 { XCTAssertEqual(Set(sequence), Set(0..<8)) }
        }
    }

    func testLocalArtworkAndAllTranslations() async throws {
        let images = MomentArtwork()
        let entries = AnnualMoment.available(year: 2026, through: "2026-12-31")
        XCTAssertEqual(entries.count, 8)
        for item in entries {
            let image = await images.image(item)
            XCTAssertEqual(image?.width, item.crop[2])
            XCTAssertEqual(image?.height, item.crop[3])
            for language in AppLanguage.allCases where language != .system {
                let lines = item.captions(language.rawValue)
                XCTAssertEqual(lines.count, 2)
                XCTAssertTrue(lines.allSatisfy { !$0.isEmpty })
            }
        }
    }

    func testFitsVisibleAreaAndNegativeDisplayOrigins() {
        for (width, height) in [(384, 620), (720, 1050), (840, 880), (860, 580), (1024, 695),
                                (1280, 701), (1440, 872), (1920, 1028), (2560, 1394)] {
            let screen = CGRect(x: -width, y: -310, width: width, height: height)
            let frame = AlbumLayout.frame(in: screen)
            XCTAssertTrue(screen.contains(frame))
            XCTAssertLessThan(abs(frame.midX - screen.midX), 1)
            XCTAssertLessThan(abs(frame.midY - screen.midY), 1)
            let layout = AlbumLayout(size: frame.size)
            XCTAssertLessThanOrEqual(layout.front, frame.width)
            XCTAssertGreaterThanOrEqual(layout.canvas.width, WrappedStoryView.pageWidth - 0.01)
            XCTAssertGreaterThanOrEqual(layout.canvas.height, 659.99)
            XCTAssertEqual(layout.canvas.width * layout.scale, frame.size.width, accuracy: 0.01)
        }
    }

    func testReceiptsAndPrintsFormOneFiniteReversibleSequence() {
        for n in 1...WrappedStorySlide.allCases.count {
            let all: [AnnualReadingOrder.Destination] =
                (0..<n).map { .receipt($0) } + AnnualPage.allCases.map { .poster($0) }
            for (i, item) in all.enumerated() {
                let order: AnnualReadingOrder
                switch item {
                case .receipt(let j):
                    order = AnnualReadingOrder(receipts: n, current: j, page: nil)
                case .poster(let page):
                    // Also covers taking the direct shortcut from receipt zero.
                    order = AnnualReadingOrder(receipts: n, current: 0, page: page)
                }
                XCTAssertEqual(order.index, i)
                XCTAssertEqual(order.count, all.count)
                XCTAssertEqual(order.canGoBack, i > 0)
                XCTAssertEqual(order.canGoForward, i + 1 < all.count)
                XCTAssertEqual(order.turn(-1), i > 0 ? all[i - 1] : nil)
                XCTAssertEqual(order.turn(1), i + 1 < all.count ? all[i + 1] : nil)
            }
        }
    }

    func testMarginFollowsSelectedPosterTimeAndPrivacy() {
        var w = WrappedData(total_tokens: 110, active_days: 2)
        w.achievements = [.init(icon: "", title: "破万刀", desc: "private cost"),
                          .init(icon: "", title: "focus", desc: "private project")]
        w.projects = [.init(name: "private project", tokens: 100, cost: 90)]
        w.hours = Array(repeating: 0, count: 24)
        w.hours[9] = 10
        w.hours[20] = 100
        let payload = WrappedStoryPayload(models: [], wrapped: w,
            daily: [.init(date: "2026-01-01", tokens: 10), .init(date: "2026-02-28", tokens: 100)])
        let data = WrappedStoryData(payload: payload, year: 2026, isClosed: false, othersName: "Other")
        let poster = AnnualPoster.snapshot(data)
        func scene(_ slide: WrappedStorySlide, _ page: AnnualPage? = nil, _ selected: Int? = nil) -> AnnualNarrative {
            AnnualNarrative(data: data, slide: slide, options: .init(),
                            order: .init(receipts: 9, current: 0, page: page),
                            poster: poster, selected: selected)
        }
        XCTAssertEqual(scene(.achievements).number, "1")
        XCTAssertEqual(scene(.summary, .vinyl).number, "20:00")
        XCTAssertEqual(scene(.summary, .vinyl, 9).number, "09:00")
        XCTAssertEqual(scene(.summary, .peak).number, "02.28")
        XCTAssertEqual(scene(.summary, .peak, 0).number, "01.01")
        XCTAssertEqual(scene(.summary, .peak, 0).line, "10 Tokens")
        XCTAssertEqual(scene(.summary, .peak, 999).number, "2026")
        for slide in WrappedStorySlide.allCases {
            let mark = scene(slide)
            XCTAssertFalse((mark.line + mark.number).contains("private"))
        }
    }
}
