import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Tokei" / "Sources" / "Tokei"


class WrappedStoryTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native posters require macOS")
    def test_annual_poster_data_interaction_and_native_images(self):
        # Exercise the same resource layout as the installed app, without starting Tokei.
        with tempfile.TemporaryDirectory() as tmp:
            contents = Path(tmp) / "Check.app/Contents"
            binary = contents / "MacOS/Check"
            binary.parent.mkdir(parents=True)
            shutil.copytree(SOURCE / "Resources/AnnualPosters", contents / "Resources/AnnualPosters")
            sources = [SOURCE / (s + ".swift") for s in (
                "Model", "L10n", "WrappedData", "WrappedStory", "WrappedStoryPages",
                "AnnualPoster", "AnnualPosterRenderer")]
            subprocess.run(["swiftc", "-parse-as-library", *map(str, sources),
                            str(ROOT / "tests/swift/AnnualPosterCheck.swift"), "-o", str(binary)],
                           check=True, timeout=120)
            subprocess.run([str(binary)], check=True, timeout=45)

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
                "WrappedStory", "WrappedStoryPages", "WrappedReceiptView", "WrappedStoryView", "AnnualSharing",
                "AnnualPoster", "AnnualPosterRenderer", "AnnualPosterView", "AnnualCover", "AnnualScenery", "AnnualTimeline")]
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
        for source in ("WrappedStory", "WrappedStoryPages", "WrappedReceiptView", "WrappedStoryView",
                       "AnnualPoster", "AnnualPosterRenderer", "AnnualPosterView", "AnnualCover",
                       "AnnualAlbum", "AnnualScenery", "AnnualTimeline", "AnnualReviewPanel"):
            text = (SOURCE / f"{source}.swift").read_text()
            for network in ("URLSession", "URLRequest", "NSSharingService", "http://", "https://"):
                self.assertNotIn(network, text, f"{source}.swift")
        # Only the AppKit boundary may offer the standard, user-driven picker.
        share = (SOURCE / "AnnualSharing.swift").read_text()
        self.assertIn("NSSharingServicePicker(items:", share)
        for direct in ("URLSession", "URLRequest", "http://", "https://", "NSSharingService(",
                       ".perform(withItems:", "temporaryDirectory", "Process("):
            self.assertNotIn(direct, share)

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

    def test_album_focus_only_gates_playback_not_the_selected_image(self):
        poster = (SOURCE / "AnnualPosterView.swift").read_text()
        self.assertIn("while playing && visible && !Task.isCancelled", poster)
        rendering = poster[poster.index("private var preview: some View"):poster.index("private func export(")]
        self.assertIn("await images.render(", rendering)
        self.assertIn("AnnualPosterRenderer.image(snapshot", poster)
        self.assertNotIn("guard visible", rendering)
        self.assertNotIn("guard !visible", rendering)
        self.assertNotIn("offscreen: !visible", poster)

    def test_story_entries_share_one_isolated_album(self):
        panel = (SOURCE / "PanelView.swift").read_text()
        dashboard = (SOURCE / "DashboardView.swift").read_text()
        # Both the card and the dashboard use the same year-specific acknowledgement.
        self.assertEqual(panel.count("WrappedStoryBanner("), 1)
        self.assertIn("if let year = storyReminder", panel)
        self.assertIn("@AppStorage(WrappedStory.dismissedYearKey)", panel)
        self.assertIn("WrappedStory.reminderYear(dismissedYear: storyBannerDismissedYear) == year", panel)
        opening = panel[panel.index("private func openWrappedStory"):][:450]
        self.assertIn("acknowledgeStory(year)", opening)
        self.assertNotIn("WrappedStoryBanner(", dashboard)
        # All year round the stats page offers every year with usage, outside the seasonal check.
        self.assertEqual(dashboard.count("WrappedStoryEntry("), 1)
        entry = dashboard.index("WrappedStoryEntry(")
        self.assertNotIn("isInSeason", dashboard[entry:entry + 300])
        # Both entries leave the fixed menu popover alone, including in a full-screen Space.
        self.assertIn("DashboardView(store: store, measuring: measuring, onOpenStory: openWrappedStory)", panel)
        self.assertIn("onOpenReview(year)", opening)
        self.assertNotIn("mode = .wrappedStory", panel)
        main = (SOURCE / "main.swift").read_text()
        presenter = main[main.index("private func presentAnnualReview"):main.index("private func togglePopover(anchorButton")]
        self.assertIn("if resumeAnnualReview() { return }", presenter)
        self.assertIn("popover.performClose(nil)", presenter)
        self.assertNotIn("contentSize =", presenter)
        host = (SOURCE / "AnnualReviewPanel.swift").read_text()
        self.assertIn("WrappedStoryModel(year: year)", host)
        self.assertIn("AnnualReviewSession(model: model", host)
        self.assertIn("contentView = nil", host)
        album = (SOURCE / "AnnualAlbum.swift").read_text()
        self.assertIn("WrappedStoryView(model: model, initialYear: model.year, visible: visible", album)
        reader = (SOURCE / "WrappedStoryView.swift").read_text()
        self.assertIn("AnnualPosterDeck(poster: poster", reader)
        self.assertEqual(reader.count('navButton("chevron.right"'), 1)
        self.assertEqual(reader.count('navButton("chevron.left"'), 1)
        self.assertNotIn('icon("chevron.', (SOURCE / "AnnualPosterView.swift").read_text())
        self.assertIn("backgroundColor = .clear", host)
        self.assertIn("hasShadow = false", host)
        self.assertIn("event.window === self", host)
        self.assertNotIn("addGlobalMonitor", host)
        self.assertNotIn("AlbumOutline", album)
        self.assertNotIn("model.load(", album)
        self.assertIn("accessibilityReduceMotion", album)
        self.assertIn("Resources/AnnualPosters", (ROOT / "Tokei/package.sh").read_text())
        self.assertTrue((SOURCE / "Resources/AnnualPosters/voyage.jpg").is_file())
        self.assertNotIn("NSWindow(", (SOURCE / "WrappedStoryView.swift").read_text())

    def test_return_after_pasting_raises_the_existing_review(self):
        main = (SOURCE / "main.swift").read_text()
        reopen = main[main.index("func applicationShouldHandleReopen"):main.index("func autoFetchPricing")]
        toggle = main[main.index("private func togglePopover(anchorButton"):main.index("private func refitPanelForPage")]
        resume = main[main.index("private func resumeAnnualReview"):main.index("private func presentAnnualReview")]
        # Reopening from Finder must also work when macOS has hidden the status item.
        self.assertLess(reopen.index("self.resumeAnnualReview()"), reopen.index("button.window"))
        self.assertLess(toggle.index("resumeAnnualReview()"), toggle.index("store.refreshForPanel()"))
        self.assertNotIn("annualPanel.dismiss", main)
        self.assertIn("annualPanel.present()", resume)
        self.assertNotIn("AnnualReviewPanel(", resume)
        host = (SOURCE / "AnnualReviewPanel.swift").read_text()
        present = host[host.index("func present()"):host.index("func dismiss(back:")]
        self.assertIn("hidesOnDeactivate = false", host)
        self.assertIn("guard finish != nil", present)
        self.assertIn("NSApp.activate", present)
        self.assertIn("makeKeyAndOrderFront", present)
        self.assertNotIn("contentView =", present)
        self.assertNotIn("model.load", present)


if __name__ == "__main__":
    unittest.main()
