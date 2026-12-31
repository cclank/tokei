import SwiftUI
import AppKit

/// Renders a shareable usage card image (generated to match native panel styling).
enum UsageShareImage {
    static let multiWidth: CGFloat = 380
    static let singleWidth: CGFloat = 340
    static let renderScale: CGFloat = 2

    // MARK: - Multi-tool (footer Copy)

    @MainActor
    static func render(
        usage: Usage,
        range: RangeKey,
        visibility: UsageToolVisibility,
        updated: String? = nil
    ) -> NSImage? {
        let lines = UsageSummaryBuilder.toolLines(
            usage: usage, range: range, visibility: visibility
        )
        return renderView(
            UsageShareOverviewView(
                range: range,
                lines: lines,
                totals: UsageSummaryBuilder.totals(for: lines),
                updatedLine: UsageSummaryBuilder.formatUpdatedLine(updated)
            )
        )
    }

    @MainActor
    static func pngData(
        usage: Usage,
        range: RangeKey,
        visibility: UsageToolVisibility,
        updated: String? = nil
    ) -> Data? {
        png(from: render(usage: usage, range: range, visibility: visibility, updated: updated))
    }

    @MainActor
    @discardableResult
    static func copyToPasteboard(
        usage: Usage,
        range: RangeKey,
        visibility: UsageToolVisibility,
        updated: String? = nil
    ) -> Bool {
        writeToPasteboard(
            render(usage: usage, range: range, visibility: visibility, updated: updated)
        )
    }

    // MARK: - Single tool (per-card Copy)

    @MainActor
    static func render(
        line: UsageSummaryBuilder.Line,
        range: RangeKey,
        updated: String? = nil
    ) -> NSImage? {
        renderView(
            UsageShareToolView(
                range: range,
                line: line,
                updatedLine: UsageSummaryBuilder.formatUpdatedLine(updated)
            )
        )
    }

    @MainActor
    static func pngData(
        line: UsageSummaryBuilder.Line,
        range: RangeKey,
        updated: String? = nil
    ) -> Data? {
        png(from: render(line: line, range: range, updated: updated))
    }

    @MainActor
    @discardableResult
    static func copyToPasteboard(
        line: UsageSummaryBuilder.Line,
        range: RangeKey,
        updated: String? = nil
    ) -> Bool {
        writeToPasteboard(render(line: line, range: range, updated: updated))
    }

    // MARK: - Helpers

    @MainActor
    private static func renderView<V: View>(_ content: V) -> NSImage? {
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, .dark))
        renderer.scale = renderScale
        guard let cg = renderer.cgImage else { return nil }
        let size = NSSize(width: CGFloat(cg.width) / renderScale,
                          height: CGFloat(cg.height) / renderScale)
        return NSImage(cgImage: cg, size: size)
    }

    private static func png(from image: NSImage?) -> Data? {
        guard let image,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    @MainActor
    private static func writeToPasteboard(_ image: NSImage?) -> Bool {
        guard let image else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        var ok = pb.writeObjects([image])
        if let data = png(from: image) {
            ok = pb.setData(data, forType: .png) || ok
        }
        return ok
    }

    static func tint(for name: String) -> Color {
        switch name {
        case "Claude Code": return Theme.claude
        case "Codex", "Luna Reserve": return Theme.codex
        case "Gemini": return Theme.gemini
        case "Cursor", L("Grok Build 账号"): return Theme.cursor
        case "z.ai", "z.ai / GLM": return Theme.zai
        case "Zed": return Theme.zed
        case "Sub2API": return Theme.sub2api
        case "OrcaRouter": return Theme.orcarouter
        case "Grok", "Grok Build CLI": return Theme.grok
        case "Grok Bot": return Theme.grokBot
        case "Doubao Work": return Theme.doubaoWork
        case "Skydive": return Theme.skydive
        case "Qoder Desktop": return Theme.qoder
        case "QoderWork": return Theme.qoderwork
        case "Qoder CLI": return Theme.qodercli
        case "Qoder CN": return Theme.qodercliCN
        case "Hermes": return Theme.hermes
        case "ZCode": return Theme.zcode
        case "MiMoCode": return Theme.mimocode
        case "DevEco Code": return Theme.deveco
        case "OpenClaw": return Theme.openclaw
        case "Pi": return Theme.pi
        case "WorkBuddy": return Theme.workbuddy
        case "WorkBuddy Intl.": return Theme.workbuddyAI
        case "CodeBuddy": return Theme.codebuddy
        case "OpenCode": return Theme.opencode
        case "Qwen Code": return Theme.qwencode
        case "Kimi Code": return Theme.kimicode
        case "Muse": return Theme.muse
        case "Muse Code": return Theme.musecode
        case "Command Code": return Theme.cmdcode
        case "Reasonix": return Theme.reasonix
        case "TRAE Code CLI": return Theme.traeCLI
        case "GitHub Copilot": return Theme.copilot
        case "Prime Agent": return Theme.primeAgent
        case "DeepSeek Harness": return Theme.deepseekHarness
        case "Devin": return Theme.devin
        case "MiniMax Code": return Theme.minimax
        default: return Theme.tTertiary
        }
    }
}

// MARK: - Overview (all tools)

struct UsageShareOverviewView: View {
    var range: RangeKey
    var lines: [UsageSummaryBuilder.Line]
    var totals: UsageSummaryBuilder.Totals
    var updatedLine: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            shareHeader(title: L("Tokei 用量"), subtitle: range.label, tint: Theme.claude)

            if lines.isEmpty {
                Text(L("当前范围无可分享的用量"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.tTertiary)
                    .padding(.vertical, 18)
            } else {
                VStack(spacing: 10) {
                    ForEach(lines) { line in
                        nativeToolCard(line, rangeLabel: range.label, compact: true)
                    }
                }

                detailedTotals
            }

            footerBrand(updatedLine)
        }
        .padding(16)
        .frame(width: UsageShareImage.multiWidth, alignment: .topLeading)
        .background(shareBackground)
    }

    private var detailedTotals: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("合计明细"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.tSecondary)

            if totals.tokens > 0 {
                CostHeadline(
                    value: Fmt.human(totals.tokens),
                    caption: L("%@ 总量", range.label),
                    tint: Theme.claude
                )
            } else if totals.calls > 0 {
                CostHeadline(
                    value: Fmt.human(totals.calls),
                    caption: L("%@ 响应", range.label),
                    tint: Theme.claude
                )
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                alignment: .leading,
                spacing: 9
            ) {
                if totals.cost > 0 || totals.cost_cny > 0 {
                    MetricCell(icon: "dollarsign.circle", label: L("≈成本"),
                               value: nativeMoney(totals.cost, totals.cost_cny), tint: Theme.claude)
                }
                MetricCell(icon: "square.grid.2x2", label: L("工具"),
                           value: "\(totals.tools)", tint: Theme.codex)
                if totals.sessions > 0 {
                    MetricCell(icon: "bubble.left.and.bubble.right", label: L("会话"),
                               value: "\(totals.sessions)", tint: Theme.gemini)
                }
                if totals.calls > 0 {
                    MetricCell(icon: "waveform", label: L("调用"),
                               value: "\(totals.calls)", tint: Theme.grok)
                }
                if totals.input > 0 {
                    MetricCell(icon: "arrow.down", label: L("输入"),
                               value: Fmt.human(totals.input), tint: Theme.claude)
                }
                if totals.output > 0 {
                    MetricCell(icon: "arrow.up", label: L("输出"),
                               value: Fmt.human(totals.output), tint: Theme.codex)
                }
                if totals.cacheRead > 0 {
                    MetricCell(icon: "bolt.fill", label: L("缓存读"),
                               value: Fmt.human(totals.cacheRead), tint: Theme.hermes)
                }
                if totals.cacheWrite > 0 {
                    MetricCell(icon: "square.stack.3d.up.fill", label: L("缓存写"),
                               value: Fmt.human(totals.cacheWrite), tint: Theme.pi)
                }
                if totals.reason > 0 {
                    MetricCell(icon: "brain", label: L("推理"),
                               value: Fmt.human(totals.reason), tint: Theme.gemini)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Color.black.opacity(0.30))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }
}

// MARK: - Single tool

struct UsageShareToolView: View {
    var range: RangeKey
    var line: UsageSummaryBuilder.Line
    var updatedLine: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            shareHeader(title: line.name, subtitle: "Tokei · \(range.label)",
                        tint: UsageShareImage.tint(for: line.name), sessions: line.sessions)
            nativeToolCard(line, rangeLabel: range.label, compact: false)
            footerBrand(updatedLine)
        }
        .padding(16)
        .frame(width: UsageShareImage.singleWidth, alignment: .topLeading)
        .background(shareBackground)
    }
}

// MARK: - Shared pieces (native panel look)

private var shareBackground: some View {
    RoundedRectangle(cornerRadius: 18, style: .continuous)
        .fill(
            LinearGradient(
                colors: [
                    Color(red: 0.20, green: 0.21, blue: 0.25),
                    Color(red: 0.12, green: 0.13, blue: 0.16),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
}

private func shareHeader(
    title: String, subtitle: String, tint: Color, sessions: Int? = nil
) -> some View {
    HStack(spacing: 9) {
        Image(systemName: "timer")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(tint)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.tPrimary)
                if let sessions, sessions > 0 {
                    Text("\(sessions)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(Capsule().fill(tint.opacity(0.14)))
                }
            }
            Text(subtitle)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.tTertiary)
        }
        Spacer(minLength: 0)
    }
}

private func nativeToolCard(
    _ line: UsageSummaryBuilder.Line,
    rangeLabel: String,
    compact: Bool
) -> some View {
    let tint = UsageShareImage.tint(for: line.name)
    return VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 7) {
            ToolCardMarker(toolID: line.id, tint: tint)
            Text(line.name)
                .font(.system(size: compact ? 13 : 14, weight: .bold))
                .foregroundStyle(Theme.tPrimary)
            if let sessions = line.sessions, sessions > 0 {
                Text("\(sessions)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().fill(tint.opacity(0.14)))
            }
            Spacer(minLength: 0)
        }

        if let label = line.activityLabel {
            CostHeadline(value: line.activityValue ?? Fmt.human(line.sessions ?? 0), caption: label, tint: tint)
        } else if let tokens = line.tokens, tokens > 0 {
            CostHeadline(value: Fmt.human(tokens), caption: line.id == "copilot" ? L("仅输出") : L("%@ 总量", rangeLabel), tint: tint)
        } else if let calls = line.calls, calls > 0 {
            CostHeadline(value: Fmt.human(calls), caption: L("%@ 响应", rangeLabel), tint: tint)
        }

        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            alignment: .leading,
            spacing: 8
        ) {
            if let cost = line.cost, line.id == "deveco" || cost > 0 || (line.cost_cny ?? 0) > 0 {
                MetricCell(icon: "dollarsign.circle", label: line.id == "deveco" ? L("已记录费用") : L("≈成本"),
                           value: nativeMoney(cost, line.cost_cny), tint: tint)
            }
            if let extra = line.extra, !extra.isEmpty, line.id != "copilot" || extra.contains(" Premium Requests") {
                MetricCell(icon: "circle.hexagongrid.fill", label: line.id == "copilot" ? "Premium Requests" : "Credits",
                           value: line.id == "copilot" ? extra.replacingOccurrences(of: L("仅输出") + " · ", with: "").replacingOccurrences(of: " Premium Requests", with: "") : extra.replacingOccurrences(of: " Credits", with: ""), tint: tint)
            }
            if let hit = line.hit, hit > 0 {
                RingMetricCell(value: hit, label: L("缓存命中"), tint: tint)
            }
            if let input = line.input, input > 0 {
                MetricCell(icon: "arrow.down", label: L("输入"), value: Fmt.human(input), tint: tint)
            }
            if let output = line.output, output > 0 {
                MetricCell(icon: "arrow.up", label: L("输出"), value: Fmt.human(output), tint: tint)
            }
            if let cr = line.cacheRead, cr > 0 {
                MetricCell(icon: "bolt.fill", label: L("缓存读"), value: Fmt.human(cr), tint: tint)
            }
            if let cw = line.cacheWrite, cw > 0 {
                MetricCell(icon: "square.stack.3d.up.fill", label: L("缓存写"),
                           value: Fmt.human(cw), tint: tint)
            }
            if let reason = line.reason, reason > 0 {
                MetricCell(icon: "brain", label: L("推理"), value: Fmt.human(reason), tint: tint)
            }
            if let speed = line.estimatedTPS {
                MetricCell(icon: "speedometer", label: L("平均输出速度"),
                           value: Fmt.tps(speed, estimated: true), tint: tint)
            }
            if let ttft = line.ttft {
                MetricCell(icon: "timer", label: L("TTFT 中位数"), value: Fmt.seconds(ttft), tint: tint)
            }
            if let calls = line.calls, calls > 0 {
                MetricCell(icon: "waveform", label: line.id == "muse" ? L("响应") : L("调用"),
                           value: "\(calls)", tint: tint)
            }
            if let extra = line.extra, !extra.isEmpty {
                if extra.contains("Credits") {
                    MetricCell(icon: "sparkles", label: L("额度"), value: extra, tint: tint)
                } else if extra.contains("消息") { // l10n-ignore
                    MetricCell(icon: "bubble.left", label: L("消息数"), value: extra, tint: tint)
                } else {
                    MetricCell(icon: "info.circle", label: L("信息"), value: extra, tint: tint)
                }
            }
        }
        if let caption = line.sourceCaption {
            Text(caption)
                .font(.system(size: Theme.fontSize(8.5)))
                .foregroundStyle(Theme.tTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    .padding(12)
    .background(
        RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
            .fill(Color.black.opacity(0.28))
            .overlay {
                if line.id == "muse" {
                    RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                        .fill(Theme.museWash)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [tint.opacity(0.35), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    )
}

private func footerBrand(_ updatedLine: String?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        if let updatedLine {
            Text(updatedLine)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Theme.tTertiary)
        }
        Text(L("Tokei · 知度"))
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(Theme.tTertiary.opacity(0.85))
    }
}
