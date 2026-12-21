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
    static func pixels(_ data: Data) -> Data {
        let bitmap = NSBitmapImageRep(data: data)!
        precondition(bitmap.pixelsWide == 1080 && bitmap.pixelsHigh == 1920)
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

    static func story(_ name: String, hasHours: Bool = true) -> WrappedStoryData {
        var wrapped = WrappedData()
        wrapped.period = "2026"
        wrapped.total_tokens = 1_000_000
        wrapped.active_days = 1
        wrapped.streak_max = 1
        wrapped.hours = hasHours ? [1_000_000] + Array(repeating: 0, count: 23) : []
        wrapped.total_cost = 25.50
        wrapped.cost_cny = 47.20
        wrapped.projects = [WrappedProject(name: name, tokens: 1_000_000, cost: 25.50)]
        wrapped.peak_days = [WrappedPeakDay(date: "2026-01-01", tokens: 1_000_000, projects: [name])]
        wrapped.achievements = [WrappedAchievement(icon: "scope", title: "专一", desc: "主项目占 100%")]
        let model = WrappedStoryModelRow(name: "Sample", cost: 25.5, cost_cny: 47.2, tool: "claude",
                                         in: 800_000, out: 200_000)
        let payload = WrappedStoryPayload(models: [model], wrapped: wrapped)
        return WrappedStoryData(payload: payload, year: 2026, isClosed: true, othersName: L("其他"))
    }

    @MainActor static func main() throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        for lang in [AppLanguage.en, .zhHant, .zhHK] {
            L10n.forcedLanguage = lang
            let first = story("private-a")
            let second = story("completely different name")
            let visible = WrappedStoryExport.image(.projects, data: first, hideProjects: false)!
            let masked = WrappedStoryExport.image(.projects, data: first, hideProjects: true)!
            let other = WrappedStoryExport.image(.projects, data: second, hideProjects: true)!
            let redacted = pixels(WrappedStoryExport.png(masked)!)
            precondition(sameImage(redacted, pixels(WrappedStoryExport.png(other)!)))
            precondition(!sameImage(redacted, pixels(WrappedStoryExport.png(visible)!)))
            precondition(WrappedStoryExport.copy(.projects, data: first, hideProjects: true, to: clipboard))
            guard let copied = clipboard.data(forType: .png) else {
                fatalError("Missing pasteboard PNG. Types: \(String(describing: clipboard.types))")
            }
            precondition(sameImage(pixels(copied), redacted), "Pasted pixels differ for \(lang)")
            precondition(ReceiptStyle.money(47.20, cny: true) == "CN¥47.20")
            precondition(ReceiptStyle.money(25.5) == "US$25.50")
        }

        // An additional rhythm slide shifts the project image to a different filename.
        let open = WrappedStoryExport.saveAll(data: story("secret", hasHours: false),
                                               hideProjects: false, into: folder)!
        let masked = WrappedStoryExport.saveAll(data: story("secret"), hideProjects: true, into: folder)!
        precondition(open != masked)
        let names = try FileManager.default.contentsOfDirectory(atPath: masked.path).sorted()
        precondition(names.count == 9 && names.filter { $0.hasSuffix("-projects.png") }.count == 1)
        let changed = story("another-client")
        for (slide, file) in zip(changed.slides, names) {
            let saved = try Data(contentsOf: masked.appendingPathComponent(file))
            let control = WrappedStoryExport.image(slide, data: changed, hideProjects: true)!
            precondition(sameImage(pixels(saved), pixels(WrappedStoryExport.png(control)!)),
                         "Private project affected \(file)")
        }
        print("Wrapped image and private pasteboard checks passed")
    }
}
