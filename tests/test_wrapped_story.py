import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Tokei" / "Sources" / "Tokei"


class WrappedStoryTests(unittest.TestCase):
    def test_receipt_does_not_request_optional_fonts(self):
        # Named optional fonts can require a modal download on a clean Mac.
        source = (SOURCE / "WrappedReceiptView.swift").read_text()
        self.assertNotIn("NSFont(name:", source)
        self.assertNotIn(".custom(", source)

    @unittest.skipUnless(sys.platform == "darwin", "Native SwiftUI images require macOS")
    def test_native_exports_and_private_pasteboard(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "wrapped-export-check"
            sources = [SOURCE / f"{name}.swift" for name in (
                "Model", "L10n", "PanelTypography", "Design", "WrappedData", "WrappedView",
                "WrappedStory", "WrappedStoryPages", "WrappedReceiptView", "WrappedStoryView")]
            # Optimize the per-channel pixel comparisons. Swift -O keeps preconditions enabled.
            subprocess.run(["swiftc", "-O", "-parse-as-library", *map(str, sources),
                            str(ROOT / "tests/swift/WrappedExportCheck.swift"), "-o", str(binary)],
                           check=True, timeout=240)
            # This checks hundreds of full-resolution renders across languages,
            # both aspect ratios and every privacy setting on a shared CI VM.
            subprocess.run([str(binary), tmp], check=True, timeout=240)

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_story_data_and_remarks_follow_the_numbers(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "wrapped-story-check"
            subprocess.run(["swiftc", "-parse-as-library", str(SOURCE / "WrappedData.swift"),
                            str(SOURCE / "WrappedStory.swift"), str(SOURCE / "WrappedStoryPages.swift"),
                            str(ROOT / "tests/swift/WrappedStoryCheck.swift"), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True, timeout=20)

    def test_story_asks_the_collector_for_a_fixed_year(self):
        story = (SOURCE / "WrappedStoryView.swift").read_text()
        self.assertIn('["--dashboard", "--period", String(year)]', story)
        # A late answer is checked against the newest request before it touches the page.
        self.assertIn("guard self.requests.isCurrent(request) else { return }", story)
        # Nothing in the story opens a connection: it is the local collector, files and the clipboard.
        for source in ("WrappedStory", "WrappedStoryPages", "WrappedReceiptView", "WrappedStoryView"):
            text = (SOURCE / f"{source}.swift").read_text()
            for network in ("URLSession", "URLRequest", "NSSharingService", "http://", "https://"):
                self.assertNotIn(network, text, f"{source}.swift")

    def test_every_amount_in_wrapped_is_us_dollars(self):
        for source in ("WrappedStory", "WrappedStoryPages", "WrappedReceiptView", "WrappedStoryView", "WrappedView"):
            text = (SOURCE / f"{source}.swift").read_text()
            for other in ("CN¥", "¥", "nativeMoney", "cny: true", ".currency"):
                self.assertNotIn(other, text, f"{source}.swift formats a non-dollar amount")
        # The one formatter pins its own locale, so the Mac's region cannot change the amount.
        pages = (SOURCE / "WrappedStory.swift").read_text()
        formatter = pages[pages.index("static func usd(_ value: Double)"):][:500]
        self.assertIn('Locale(identifier: "en_US")', formatter)
        self.assertIn('"US$"', formatter)

    def test_story_is_a_page_of_the_panel_offered_in_season(self):
        panel = (SOURCE / "PanelView.swift").read_text()
        dashboard = (SOURCE / "DashboardView.swift").read_text()
        # One banner on the main page (dismissible) and one on the stats page, both in season only.
        self.assertEqual(panel.count("WrappedStoryBanner("), 1)
        self.assertIn("if WrappedStory.isInSeason(), storyBannerDismissedYear != WrappedStory.year()", panel)
        self.assertEqual(dashboard.count("WrappedStoryBanner("), 1)
        self.assertIn("if WrappedStory.isInSeason()", dashboard)
        self.assertIn("WrappedStoryBanner(year: WrappedStory.year()) { onOpenStory(WrappedStory.year()) }", dashboard)
        # All year round the stats page offers every year with usage, outside the seasonal check.
        self.assertEqual(dashboard.count("WrappedStoryEntry("), 1)
        entry = dashboard.index("WrappedStoryEntry(")
        self.assertLess(dashboard.index("WrappedStoryBanner("), entry)
        self.assertNotIn("isInSeason", dashboard[entry:entry + 300])
        # Both open the same page; the story never gets a window of its own.
        self.assertIn("DashboardView(store: store, measuring: measuring, onOpenStory: openWrappedStory)", panel)
        # Each visit opens on the year that was asked for, and holds still while the panel is closed.
        self.assertIn("WrappedStoryView(model: wrappedStory, initialYear: storyYear, measuring: measuring,", panel)
        self.assertIn("visible: store.popoverVisible)", panel)
        self.assertNotIn("NSWindow(", (SOURCE / "WrappedStoryView.swift").read_text())


if __name__ == "__main__":
    unittest.main()
