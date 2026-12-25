import SwiftUI

enum BrandHoliday: Equatable {
    case christmas
    case badge(String)

    static func on(_ date: Date, in timeZone: TimeZone = .current) -> Self? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let local = calendar.dateComponents([.month, .day], from: date)
        switch (local.month, local.day) {
        case (12, 24), (12, 25): return .christmas
        case (1, 1): return .badge("🎉")
        case (10, 31): return .badge("🎃")
        case (2, 14): return .badge("❤️")
        case (2, 16), (2, 17), (2, 18): return .badge("🧧")
        default: return nil
        }
    }
}

/// Limit calendar updates to this overlay. They never change the header's layout.
struct BrandDecoration: View {
    var wordmark = false
    @State private var holiday = BrandHoliday.on(Date())

    private static let hat: NSImage? = {
        // package.sh installs the SVG directly inside the signed app. For CLI previews
        // look up SwiftPM's sibling bundle optionally: a copied binary can lack it.
        let main = Bundle.main
        let bundle = main.bundleURL.pathExtension == "app" ? main
            : Bundle(url: main.bundleURL.appendingPathComponent("Tokei_Tokei.bundle"))
        return bundle?.url(forResource: "SantaHat", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
    }()

    var body: some View {
        Color.clear
            .overlay(alignment: holiday == .christmas ? .topLeading : .topTrailing) {
                if holiday == .christmas, let image = Self.hat {
                    let scale = PanelFontSize.current.scale
                    let width = (wordmark ? 16 : 22) * scale
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: width, height: width * 0.7)
                        .offset(x: (wordmark ? -1 : 1) * scale, y: (wordmark ? -5 : -8) * scale)
                } else if !wordmark, case let .badge(emoji) = holiday {
                    Text(emoji).font(.system(size: PanelFontSize.scaled(11))).offset(x: 7, y: -7)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in refresh() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in refresh() }
    }

    private func refresh() {
        holiday = BrandHoliday.on(Date())
    }
}
