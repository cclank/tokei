import AppKit
import Foundation

// The renderer must never start a real collector or touch the user's clipboard.
enum DataLoader {
    static func runScriptRaw(args: [String], timeout: TimeInterval) -> (exitCode: Int, timedOut: Bool, stdoutData: Data) {
        fatalError("Unexpected collector call")
    }
}

@main
struct WrappedExportCheck {
    // PNG encoders can add per-write metadata. Compare the rendered pixels.
    static func pixels(_ data: Data, _ format: WrappedReceiptFormat = .story) -> Data {
        let bitmap = NSBitmapImageRep(data: data)!
        // 9:16 is 1080 x 1920 and 4:5 is 1080 x 1350, whatever the screen's own scale.
        precondition(bitmap.pixelsWide == 1080 && bitmap.pixelsHigh == (format == .story ? 1920 : 1350),
                     "\(bitmap.pixelsWide) x \(bitmap.pixelsHigh)")
        return Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    // AppKit rounds a few gradient samples differently after opening a pasteboard.
    // Allow at most two levels per 8-bit channel. A glyph change exceeds this.
    static func sameImage(_ a: Data, _ b: Data) -> Bool {
        if a == b { return true }
        guard a.count == b.count else { return false }
        return a.withUnsafeBytes { (lhs: UnsafeRawBufferPointer) in
            b.withUnsafeBytes { (rhs: UnsafeRawBufferPointer) in
                for i in lhs.indices where abs(Int(lhs[i]) - Int(rhs[i])) > 2 { return false }
                return true
            }
        }
    }

    /// A small synthetic year. Only the project name and the dollar amounts vary between calls.
    static func story(_ name: String, cost: Double = 25.50, hasHours: Bool = true) -> WrappedStoryData {
        var wrapped = WrappedData()
        wrapped.period = "2026"
        wrapped.total_tokens = 1_000_000
        wrapped.active_days = 1
        wrapped.streak_max = 1
        wrapped.hours = hasHours ? [1_000_000] + Array(repeating: 0, count: 23) : []
        wrapped.total_cost = cost
        wrapped.projects = [WrappedProject(name: name, tokens: 1_000_000, cost: cost)]
        wrapped.peak_days = [WrappedPeakDay(date: "2026-01-01", tokens: 1_000_000, projects: [name])]
        wrapped.achievements = [WrappedAchievement(icon: "scope", title: "专一", desc: "主项目占 100%"),
                                WrappedAchievement(icon: "banknote", title: "破千刀", desc: "≈$\(Int(cost))")]
        let model = WrappedStoryModelRow(name: "Sample", cost: cost, tool: "claude", in: 800_000, out: 200_000)
        let other = WrappedStoryModelRow(name: "Other", cost: cost * 2, tool: "claude", in: 0, out: 0, tokens: 0)
        var payload = WrappedStoryPayload(models: [model, other], wrapped: wrapped)
        payload.daily = [WrappedStoryDay(date: "2026-01-01", tokens: 1_000_000)]
        return WrappedStoryData(payload: payload, year: 2026, isClosed: true, othersName: L("其他"))
    }

    static func render(_ slide: WrappedStorySlide, _ data: WrappedStoryData, _ options: WrappedStoryOptions,
                       selection: WrappedSummarySelection? = nil, exportedPNG: Bool = false) -> Data {
        // This command-line test has no AppKit event loop to release temporary
        // full-resolution images between comparisons.
        autoreleasepool {
            MainActor.assumeIsolated {
                let image = WrappedStoryExport.image(slide, data: data, options: options, selection: selection)!
                // Compare the full-size bitmap that feeds the PNG encoder for the
                // privacy matrix. Exercise the actual PNG for disk and pasteboard checks.
                let bytes = exportedPNG ? WrappedStoryExport.png(image) : image.tiffRepresentation
                return pixels(bytes!, options.format)
            }
        }
    }

    @MainActor static func main() throws {
        _ = NSApplication.shared
        precondition(sameImage(Data([0, 255]), Data([2, 253])))
        precondition(!sameImage(Data([0, 255]), Data([0, 252])))
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let languages: [AppLanguage] = [.zh, .zhHant, .zhHK, .en, .fr, .ja, .ko]
        let priced = WrappedSummarySelection(headline: .cost, stats: [.tokens], badge: "破千刀")

        for language in languages {
            L10n.forcedLanguage = language
            // Exercise the blue annotation on a fresh system without optional language fonts.
            precondition(!render(.cover, story("private-a"), WrappedStoryOptions(), exportedPNG: true).isEmpty,
                         "Empty receipt cover for \(language)")
            precondition(WrappedStoryData.timesText(14.5) == "14.5×")
            precondition(WrappedStoryData.timesText(14.5, inSentence: true)
                         == (language == .zhHK ? "14.5 倍" : "14.5×"))
            // The amount is written the same way in every language, and never in another currency.
            precondition(ReceiptStyle.money(25.5) == "US$25.50" && ReceiptStyle.money(1234.5) == "US$1,234.50", "\(language)")
            let text = WrappedStoryCheckText.everything(story("private-a"), WrappedStoryOptions(hideProjects: false, hideCosts: false))
            precondition(text.contains("US$25.50"), "\(language)")
            precondition(!text.replacingOccurrences(of: "US$", with: "").contains("$"),
                         "Unqualified dollar amount in \(language)")
            for (badge, threshold) in WrappedStoryData.costBadges {
                precondition(ReceiptStyle.text.badgeTitle(badge).contains(threshold))
            }
            for other in ["¥", "CN¥", "HK$", "€", "25,50"] { precondition(!text.contains(other), "\(language): \(other)") }
        }

        // One continuous paper strip. Private values and the current single-page
        // crop must not affect it. Exercise the real PNG encoder and an isolated board.
        @MainActor func longPixels(_ fixture: WrappedStoryData, options: WrappedStoryOptions) -> Data {
            let image = WrappedStoryExport.longImage(data: fixture, options: options, selection: priced)!
            precondition(image.width == 1080 && image.height > 1920 && image.height < 16_384)
            let png = AnnualImageTransfer.png(image)!
            precondition(AnnualImageTransfer.copy(png, to: clipboard))
            precondition(NSImage(pasteboard: clipboard) != nil)
            precondition(!AnnualImageTransfer.copy(Data(), to: clipboard))
            precondition(clipboard.data(forType: .png) == png && clipboard.string(forType: .string) == nil)
            let bitmap = NSBitmapImageRep(data: png)!
            precondition(bitmap.pixelsWide == image.width && bitmap.pixelsHigh == image.height)
            return Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        autoreleasepool {
            let hidden = longPixels(story("private-a"), options: .init())
            precondition(sameImage(hidden, longPixels(story("private-b", cost: 9999), options: .init(format: .feed))))
            precondition(!sameImage(hidden, longPixels(story("private-a"), options: .init(hideProjects: false))))
            precondition(!sameImage(hidden, longPixels(story("private-a"), options: .init(hideCosts: false))))
        }

        for language in [AppLanguage.en, .zhHant, .zhHK] {
            L10n.forcedLanguage = language
            for format in WrappedReceiptFormat.allCases {
                let masked = WrappedStoryOptions(hideProjects: true, hideCosts: true, format: format)
                let named = WrappedStoryOptions(hideProjects: false, hideCosts: true, format: format)
                let costs = WrappedStoryOptions(hideProjects: true, hideCosts: false, format: format)
                let first = story("private-a"), renamed = story("completely different name")
                let pricier = story("private-a", cost: 9_876.54)

                // Hidden names: two different project names give the same picture on every slip.
                for slide in first.slides(masked) {
                    let reference = render(slide, first, masked, selection: priced)
                    precondition(sameImage(reference, render(slide, renamed, masked, selection: priced)),
                                 "\(language) \(format) \(slide): a hidden project name changed the picture")
                    // Hidden costs: two different bills give the same picture on every slip, even
                    // when the person had picked a cost headline and a money badge for the summary.
                    precondition(sameImage(reference, render(slide, pricier, masked, selection: priced)),
                                 "\(language) \(format) \(slide): a hidden cost changed the picture")
                }
                // Showing them does change the slips they belong on, so the switches are real.
                precondition(!sameImage(render(.projects, first, masked), render(.projects, first, named)))
                precondition(!sameImage(render(.cover, first, masked), render(.cover, first, costs)))
                precondition(!sameImage(render(.cover, first, costs), render(.cover, pricier, costs)))
                precondition(!sameImage(render(.tokens, first, masked), render(.tokens, first, costs)))
                precondition(!sameImage(render(.tokens, first, costs), render(.tokens, pricier, costs)))
                precondition(!sameImage(render(.summary, first, costs, selection: priced),
                                        render(.summary, pricier, costs, selection: priced)))

                // The clipboard gets exactly the picture that was rendered, in all four combinations.
                for options in [masked, named, costs, WrappedStoryOptions(hideProjects: false, hideCosts: false, format: format)] {
                    autoreleasepool {
                        precondition(WrappedStoryExport.copy(.projects, data: first, options: options, to: clipboard))
                        guard let copied = clipboard.data(forType: .png) else {
                            fatalError("Missing pasteboard PNG. Types: \(String(describing: clipboard.types))")
                        }
                        precondition(sameImage(pixels(copied, format), render(.projects, first, options, exportedPNG: true)),
                                     "Pasted pixels differ for \(language) \(format)")
                    }
                }
            }
        }

        // The caption goes to the clipboard as plain text and follows the same privacy settings.
        L10n.forcedLanguage = .en
        let hiddenOptions = WrappedStoryOptions(), shown = WrappedStoryOptions(hideProjects: false, hideCosts: false)
        let data = story("secret-client")
        let safe = data.caption(selection: priced, options: hiddenOptions, text: ReceiptStyle.text)
        let revealing = data.caption(selection: priced, options: shown, text: ReceiptStyle.text)
        precondition(WrappedStoryExport.copy(caption: safe, to: clipboard) && clipboard.string(forType: .string) == safe)
        precondition(!safe.contains("$") && !safe.contains("secret-client") && safe.contains("#TokeiWrapped"))
        precondition(revealing.contains("US$25.50") && !revealing.contains("secret-client"))
        precondition(clipboard.data(forType: .png) == nil)

        // Every complete batch gets a fresh folder, and the two shapes never share a file name.
        let story916 = WrappedStoryExport.saveAll(data: story("secret", hasHours: false), options: shown, into: folder)!
        let again = WrappedStoryExport.saveAll(data: story("secret"), options: hiddenOptions, into: folder)!
        let feedOptions = WrappedStoryOptions(hideProjects: true, hideCosts: true, format: .feed)
        let feed = WrappedStoryExport.saveAll(data: story("secret"), options: feedOptions, into: folder)!
        precondition(Set([story916, again, feed]).count == 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: again.path).sorted()
        let feedNames = try FileManager.default.contentsOfDirectory(atPath: feed.path).sorted()
        let slides = story("secret").slides(hiddenOptions)
        precondition(names.count == slides.count && names.allSatisfy { $0.hasSuffix("-9x16.png") })
        precondition(names.first?.contains("-01-cover-") == true && names.last?.contains("-10-summary-") == true)
        precondition(feedNames.count == slides.count && feedNames.allSatisfy { $0.hasSuffix("-4x5.png") })
        precondition(names.filter { $0.contains("-projects-") }.count == 1 && Set(names).isDisjoint(with: feedNames))
        // A single slip saved twice keeps both files.
        let once = WrappedStoryExport.save(.cover, data: data, options: hiddenOptions, into: folder)!
        let twice = WrappedStoryExport.save(.cover, data: data, options: hiddenOptions, into: folder)!
        precondition(once != twice && FileManager.default.fileExists(atPath: once.path))
        // A failed batch must leave no partial set or temporary folder.
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        do {
            _ = try WrappedStoryFiles.saveSet(into: folder, year: 2026) { staged in
                try Data([1]).write(to: staged.appendingPathComponent("unfinished.png"))
                throw CocoaError(.fileWriteUnknown)
            }
            preconditionFailure("Published an incomplete batch")
        } catch CocoaError.fileWriteUnknown {}
        let after = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        precondition(before == after)
        // What was saved is what a different private project would also have produced.
        let changed = story("another-client", cost: 4_321)
        for slide in slides {
            try autoreleasepool {
                let file = WrappedStoryExport.fileName(slide, data: changed, options: hiddenOptions)
                let saved = try Data(contentsOf: again.appendingPathComponent(file))
                precondition(sameImage(pixels(saved), render(slide, changed, hiddenOptions, exportedPNG: true)),
                             "Private data affected \(file)")
            }
        }
        print("Wrapped image, caption and private pasteboard checks passed")
    }
}

/// Everything the pictures and the caption can say, in the app's current language.
enum WrappedStoryCheckText {
    static func everything(_ data: WrappedStoryData, _ options: WrappedStoryOptions) -> String {
        let pages = data.slides(options).flatMap { data.page(for: $0, options: options, text: ReceiptStyle.text).allText }
        return (pages + [data.caption(selection: nil, options: options, text: ReceiptStyle.text)]).joined(separator: "\n")
    }
}
