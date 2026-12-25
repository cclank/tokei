import sys
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class QoderUsageModelTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_qoder_harness_models_keep_exact_usage_separate(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "qoder-usage-model-check"
            result = subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    str(ROOT / "Tokei/Sources/Tokei/Model.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                    str(ROOT / "tests/swift/QoderUsageModelCheck.swift"),
                    "-o",
                    str(binary),
                ],
                capture_output=True,
                text=True,
                cwd=ROOT,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("qoder usage model checks passed", result.stdout)

    def test_usage_decoder_does_not_fallback_qoderwork_to_qoder(self):
        source = (ROOT / "Tokei/Sources/Tokei/Model.swift").read_text()
        start = source.index("qoderwork =")
        end = source.index("qoder =", start)
        qoderwork_decode = source[start:end]

        self.assertIn("forKey: .qoderwork", qoderwork_decode)
        self.assertNotIn("forKey: .qoder)", qoderwork_decode)

    def test_qoder_cards_use_only_their_selected_ranges(self):
        source = (ROOT / "Tokei/Sources/Tokei/PanelView.swift").read_text()
        cards_start = source.index("private func toolCards(for u: Usage)")
        cards_end = source.index("private func toolCardsLayout", cards_start)
        cards = source[cards_start:cards_end]

        self.assertIn("active: qr.calls > 0 || qr.in + qr.cached + qr.out > 0", cards)
        self.assertIn("active: qwr.calls > 0 || qwr.totalTokens > 0", cards)
        self.assertIn("active: qclir.calls > 0 || qclir.totalTokens > 0", cards)
        self.assertIn("active: qclicnr.calls > 0 || qclicnr.totalTokens > 0", cards)
        self.assertIn("u.qodercliCN, qclicnr", cards, "国内版卡片只读自己的范围")

        work_start = source.index("func qoderworkBlock")
        cli_start = source.index("func qodercliBlock", work_start)
        work_block = source[work_start:cli_start]
        cli_end = source.index("// MARK:", cli_start + 20)
        cli_block = source[cli_start:cli_end]

        self.assertIn("Fmt.human(r.totalTokens)", work_block)
        self.assertIn("Fmt.human(r.totalTokens)", cli_block)
        self.assertIn('"缓存读"', cli_block)
        self.assertIn('"缓存写"', cli_block)
        self.assertIn('"Credits"', cli_block)

    def test_qoder_cli_summary_and_sync_use_cli_exact_tokens(self):
        summary = (ROOT / "Tokei/Sources/Tokei/UsageSummaryBuilder.swift").read_text()
        self.assertIn('appendQoderCli(&lines, id: "qodercli", name: "Qoder CLI",\n'
                      '                           range: usage.qodercli.ranges.get(range))', summary)
        self.assertIn('appendQoderCli(&lines, id: "qodercli_cn", name: "Qoder CN",\n'
                      '                           range: usage.qodercliCN.ranges.get(range))', summary)
        cli_start = summary.index("private static func appendQoderCli")
        cli_end = summary.index("if !line.isEmpty", cli_start)
        cli_line = summary[cli_start:cli_end]
        self.assertIn("tokens: r.totalTokens", cli_line)
        self.assertIn("input: r.in", cli_line)
        self.assertIn("cacheRead: r.cr", cli_line)
        self.assertIn("cacheWrite: r.cw", cli_line)

        sync = (ROOT / "Tokei/Sources/Tokei/SyncManager.swift").read_text()
        self.assertIn(
            "mergeRanges(&u.qodercli.ranges, peer.usage.qodercli.ranges, pairs)",
            sync,
        )
        self.assertIn(
            "mergeRanges(&u.qodercliCN.ranges, peer.usage.qodercliCN.ranges, pairs)",
            sync,
        )
        merge_start = sync.index("private static func mergeRanges(_ dst: inout QoderRanges")
        merge_end = sync.index("private static func mergeRanges(_ dst: inout QoderIdeRanges", merge_start)
        merge = sync[merge_start:merge_end]
        self.assertIn("d.cr += s.cr", merge)
        self.assertIn("d.cw += s.cw", merge)
        self.assertIn("d.credits += s.credits", merge)

    def test_qoder_cli_exact_tokens_reach_dashboard(self):
        dashboard = (ROOT / "Tokei/Sources/Tokei/DashboardView.swift").read_text()
        breakdown = (ROOT / "Tokei/Sources/Tokei/DashboardTokenBreakdown.swift").read_text()
        self.assertIn("usage.dashboardTools(key)", dashboard)
        self.assertIn("let cli = qodercli.ranges.get(key)", breakdown)
        self.assertIn("let cn = qodercliCN.ranges.get(key)", breakdown)
        self.assertIn('put("qodercli", cli.in, cli.out, cli.cr, cli.cw)', breakdown)
        self.assertIn('put("qodercli_cn", cn.in, cn.out, cn.cr, cn.cw)', breakdown)
        self.assertIn('("qodercli", "Qoder CLI", usage.qodercli)', dashboard)
        self.assertIn('("qodercli_cn", "Qoder CN", usage.qodercliCN)', dashboard)
        self.assertIn('case "qodercli_cn": return Theme.qodercliCN', dashboard)


if __name__ == "__main__":
    unittest.main()
