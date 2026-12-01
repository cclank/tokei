import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class NativeBrowsingTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_project_search_and_dashboard_calendar(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "native-browsing-check"
            src = ROOT / "Tokei/Sources/Tokei"
            subprocess.run([
                "swiftc", "-module-cache-path", str(Path(tmp) / "modules"),
                str(src / "ProjectTrailOutput.swift"), str(src / "TrailProjectIndex.swift"),
                str(src / "DashboardHeatmapDates.swift"), str(src / "DashboardStreak.swift"),
                str(ROOT / "tests/swift/NativeBrowsingCheck.swift"), "-o", str(binary),
            ], check=True)
            subprocess.run([str(binary)], check=True)
