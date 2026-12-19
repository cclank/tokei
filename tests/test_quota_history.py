import shutil
import sys
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class QuotaHistoryTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_snapshot_ranges_windows_and_dst(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "snapshot-check"
            sources = ROOT / "Tokei/Sources/Tokei"
            subprocess.run([
                "swiftc", "-module-cache-path", str(Path(tmp) / "modules"),
                str(sources / "QuotaHistoryPoint.swift"), str(sources / "QuotaHistoryProjection.swift"),
                str(ROOT / "tests/swift/QuotaHistorySnapshotCheck.swift"), "-o", str(binary),
            ], check=True)
            subprocess.run([str(binary)], check=True)

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_chart_navigation_in_popover(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "quota-navigation-check"
            subprocess.run([
                "swiftc", "-parse-as-library",
                str(ROOT / "Tokei/Sources/Tokei/QuotaChartNavigation.swift"),
                str(ROOT / "tests/swift/QuotaChartNavigationCheck.swift"),
                "-o", str(binary),
            ], check=True, cwd=ROOT)
            result = subprocess.run([str(binary)], capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("quota navigation checks passed", result.stdout)

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_minute_aggregation_activity_and_retention(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "quota-history-check"
            subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    "-framework", "Combine",
                    str(ROOT / "Tokei/Sources/Tokei/QuotaHistoryPoint.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/QuotaHistoryStore.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/QuotaHistoryProjection.swift"),
                    str(ROOT / "Tokei/Sources/Tokei/L10n.swift"),
                    str(ROOT / "tests/swift/QuotaHistoryStoreCheck.swift"),
                    "-o", str(binary),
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
            self.assertIn("quota history store checks passed", result.stdout)


if __name__ == "__main__":
    unittest.main()
