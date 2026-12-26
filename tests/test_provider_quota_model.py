import sys
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class ProviderQuotaModelTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_swift_model_decodes_provider_quota(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "provider-quota-model-check"
            result = subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    str(ROOT / "Tokei/Sources/Tokei/Model.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                    str(ROOT / "tests/swift/ProviderQuotaModelCheck.swift"),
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
            self.assertIn("provider quota model checks passed", result.stdout)

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_fmt_local_time_and_remaining(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "fmt-time-check"
            result = subprocess.run(
                ["swiftc", "-parse-as-library",
                 str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                 str(ROOT / "Tokei/Sources/Tokei/Model.swift"),
                 str(ROOT / "tests/swift/FmtTimeCheck.swift"),
                 "-o", str(binary)],
                capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(result.returncode, 0, result.stderr)
            result = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("fmt time checks passed", result.stdout)

    def test_codex_reset_cards_no_longer_pin_beijing_time(self):
        source = (ROOT / "Tokei/Sources/Tokei/PanelView.swift").read_text()
        self.assertNotIn("北京时间", source)
        self.assertNotIn("beijingTime", source)

    def test_gemini_card_shows_quota_without_selected_range_usage(self):
        source = (ROOT / "Tokei/Sources/Tokei/PanelView.swift").read_text()
        start = source.index('ToolCardItem(id: "gemini"')
        end = source.index('ToolCardItem(id: "cursor"', start)
        gemini_card = source[start:end]

        self.assertIn("active: geminiRange.hasUsage", gemini_card)
        self.assertIn("antigravity.available", gemini_card)
        self.assertNotIn("displayRange", source)

    def test_build_card_accepts_quota_but_not_an_empty_account(self):
        source = (ROOT / "Tokei/Sources/Tokei/PanelView.swift").read_text()
        start = source.index('ToolCardItem(id: "cursor"')
        end = source.index('ToolCardItem(id: "zed"', start)
        cursor_card = source[start:end]

        self.assertIn("active: cursorUsage.totalTokens > 0 || cursorUsage.requests > 0", cursor_card)
        self.assertIn("u.cursor.available && (!u.cursor.windows.isEmpty || !u.cursor.details.isEmpty)", cursor_card)
        self.assertIn('u.cursor.status == "protected_login"', cursor_card)
        self.assertIn("无需重新登录", cursor_card)
        self.assertIn('L("Grok Build 账号")', cursor_card)
        self.assertIn('expiresAtReset: isBuild', source)

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_sync_manager_provider_config_typechecks(self):
        result = subprocess.run(
            [
                "swiftc",
                "-typecheck",
                str(ROOT / "Tokei/Sources/Tokei/Model.swift"),
                str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                str(ROOT / "Tokei/Sources/Tokei/SyncManager.swift"),
                str(ROOT / "Tokei/Sources/Tokei/PanelTypography.swift"),
                str(ROOT / "Tokei/Sources/Tokei/Design.swift"),
                str(ROOT / "Tokei/Sources/Tokei/SessionDirectorySettings.swift"),
                str(ROOT / "tests/swift/SyncManagerProviderConfigTypes.swift"),
            ],
            capture_output=True,
            text=True,
            cwd=ROOT,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
