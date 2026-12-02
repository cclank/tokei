import platform
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class NativeBrowsingTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "SwiftUI bitmap rendering requires macOS")
    def test_heatmap_cell_colors(self):
        src = ROOT / "Tokei/Sources/Tokei"
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp, "heatmap-render")
            subprocess.run(["swiftc", "-O", "-target", f"{platform.machine()}-apple-macosx13.0",
                            "-module-cache-path", str(Path(tmp, "modules")),
                            str(src / "HeatmapGridLayout.swift"), str(src / "HeatmapFill.swift"),
                            str(ROOT / "scripts/benchmark_heatmap_render.swift"), "-o", str(binary)], check=True)
            subprocess.run([str(binary), "--check"], check=True)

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
                str(src / "ChipFlowLayoutCache.swift"), str(src / "DashboardHeatmapDates.swift"),
                str(src / "HeatmapGridLayout.swift"), str(src / "DashboardStreak.swift"),
                str(ROOT / "tests/swift/NativeBrowsingCheck.swift"), "-o", str(binary),
            ], check=True)
            subprocess.run([str(binary)], check=True, timeout=30)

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
