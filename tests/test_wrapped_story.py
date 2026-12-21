import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Tokei" / "Sources" / "Tokei"


class WrappedStoryTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native SwiftUI images require macOS")
    def test_native_exports_and_private_pasteboard(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "wrapped-export-check"
            sources = [SOURCE / f"{name}.swift" for name in (
                "Model", "L10n", "PanelTypography", "Design", "WrappedData", "WrappedView",
                "WrappedStory", "WrappedReceiptView", "WrappedStoryView")]
            subprocess.run(["swiftc", "-parse-as-library", *map(str, sources),
                            str(ROOT / "tests/swift/WrappedExportCheck.swift"), "-o", str(binary)],
                           check=True, timeout=180)
            subprocess.run([str(binary), tmp], check=True, timeout=45)

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_story_data_and_remarks_follow_the_numbers(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "wrapped-story-check"
            subprocess.run(["swiftc", "-parse-as-library", str(SOURCE / "WrappedData.swift"),
                            str(SOURCE / "WrappedStory.swift"),
                            str(ROOT / "tests/swift/WrappedStoryCheck.swift"), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True, timeout=20)

    def test_story_asks_the_collector_for_a_fixed_year(self):
        story = (SOURCE / "WrappedStoryView.swift").read_text()
        self.assertIn('["--dashboard", "--period", String(year)]', story)

    def test_story_is_a_page_of_the_panel_offered_in_season(self):
        panel = (SOURCE / "PanelView.swift").read_text()
        dashboard = (SOURCE / "DashboardView.swift").read_text()
        # One banner on the main page (dismissible) and one on the stats page, both in season only.
        self.assertEqual(panel.count("WrappedStoryBanner("), 1)
        self.assertIn("if WrappedStory.isInSeason(), storyBannerDismissedYear != WrappedStory.year()", panel)
        self.assertEqual(dashboard.count("WrappedStoryBanner("), 1)
        self.assertIn("if WrappedStory.isInSeason()", dashboard)
        self.assertIn("WrappedStoryBanner(year: WrappedStory.year(), action: onOpenStory)", dashboard)
        # Both open the same page; the story never gets a window of its own.
        self.assertIn("DashboardView(store: store, measuring: measuring, onOpenStory: openWrappedStory)", panel)
        # The story holds still while the panel is closed.
        self.assertIn(
            "WrappedStoryView(model: wrappedStory, measuring: measuring, visible: store.popoverVisible)", panel)
        self.assertNotIn("NSWindow(", (SOURCE / "WrappedStoryView.swift").read_text())


if __name__ == "__main__":
    unittest.main()
