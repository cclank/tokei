import shutil
import sys
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TOKEI_SRC = ROOT / "Tokei" / "Sources" / "Tokei"


class MenuBarQuotaSourceTests(unittest.TestCase):
    def test_missing_quota_uses_icon_instead_of_token_total(self):
        source = (TOKEI_SRC / "main.swift").read_text()
        refresh = source.split("func updateStatusTitle()", 1)[1].split(
            "let presentation = MenuBarTitleRenderer.render", 1
        )[0]
        quota_branch = refresh.split("metrics = MenuBarQuotaSource.metrics(in: u)", 1)[1]
        self.assertTrue(quota_branch.startswith("\n            }\n            fallbackIcon = metrics.isEmpty"))

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_codex_5h_source_is_opt_in_and_does_not_disturb_weekly(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "menu-bar-quota-check"
            shutil.copytree(TOKEI_SRC / "Resources/ToolArt", Path(tmp) / "ToolArt")
            subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    # 输出名带连字符时 swiftc 推导出的 module 名非法，产物一跑就 SIGKILL。
                    "-module-name",
                    "MenuBarQuotaCheck",
                    str(TOKEI_SRC / "Model.swift"),
                    str(TOKEI_SRC / "L10n.swift"),
                    str(TOKEI_SRC / "Design.swift"),
                    str(TOKEI_SRC / "PanelTypography.swift"),
                    str(TOKEI_SRC / "SubscriptionQuotaState.swift"),
                    str(TOKEI_SRC / "QuotaDailyCharts.swift"),
                    str(TOKEI_SRC / "QuotaDetail.swift"),
                    str(TOKEI_SRC / "MenuBarTokens.swift"),
                    str(TOKEI_SRC / "MenuBarStyle.swift"),
                    str(ROOT / "tests/swift/MenuBarQuotaSourceCheck.swift"),
                    "-o",
                    str(binary),
                ],
                check=True,
                cwd=ROOT,
            )
            result = subprocess.run(
                [str(binary)],
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertIn("menu bar quota source checks passed", result.stdout)


if __name__ == "__main__":
    unittest.main()
