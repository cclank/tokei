import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class NativeBrowsingTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_dashboard_payload_rankings(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp, "dashboard-payload-check")
            subprocess.run(["swiftc", "-module-cache-path", str(Path(tmp, "modules")),
                            str(ROOT / "Tokei/Sources/Tokei/DashboardPayload.swift"),
                            str(ROOT / "tests/swift/DashboardPayloadCheck.swift"), "-o", str(binary)], check=True)
            subprocess.run([str(binary)], check=True)

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_project_search_and_dashboard_calendar(self):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "native-browsing-check"
            src = ROOT / "Tokei/Sources/Tokei"
            subprocess.run([
                "swiftc", "-module-cache-path", str(Path(tmp) / "modules"),
                str(src / "UsageRefreshOutput.swift"), str(src / "ProjectTrailOutput.swift"), str(src / "TrailProjectIndex.swift"),
                str(src / "ChipFlowLayoutCache.swift"), str(src / "DashboardHeatmapDates.swift"), str(src / "DashboardStreak.swift"),
                str(ROOT / "tests/swift/NativeBrowsingCheck.swift"), "-o", str(binary),
            ], check=True)
            subprocess.run([str(binary)], check=True)

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_settings_open_and_concurrent_edits(self):
        source = (ROOT / "Tokei/Sources/Tokei/PanelView.swift").read_text()
        method = source[source.index("    private func loadProviderSettings("):source.index("    private func saveProviderSettings(")]
        template = (ROOT / "tests/swift/SettingsReadCheck.swift.in").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp, "main.swift")
            main.write_text(template.replace("// LOAD_PROVIDER_SETTINGS", method.replace("private func", "func", 1)))
            binary = Path(tmp, "settings-read")
            subprocess.run(["swiftc", "-module-cache-path", str(Path(tmp, "modules")), str(main), "-o", str(binary)],
                           check=True)
            subprocess.run([str(binary)], check=True, timeout=15)
