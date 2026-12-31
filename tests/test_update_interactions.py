"""Exercise the shipping SwiftUI label, tooltip and real update state machine offline."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "Tokei/Sources/Tokei"


@unittest.skipUnless(sys.platform == "darwin", "requires the macOS updater")
class UpdateInteractionTests(unittest.TestCase):
    def run_swift(self, name, source):
        harness = (ROOT / f"tests/swift/{name}.swift.in").read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory(prefix="tokei-update-interaction-") as tmp:
            swift = Path(tmp) / "source.swift"
            binary = Path(tmp) / "check"
            swift.write_text(source + "\n" + harness, encoding="utf-8")
            compiled = subprocess.run(
                ["swiftc", "-parse-as-library", str(swift), "-o", str(binary)],
                capture_output=True, text=True, timeout=180,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            return run.stdout

    def test_update_pill_click_target(self):
        design = (SRC / "Design.swift").read_text(encoding="utf-8")
        panel = (SRC / "PanelView.swift").read_text(encoding="utf-8")
        tip = design[design.index("private class PassthroughView"):design.index("// 设计系统")]
        pill = panel[panel.index("private struct UpdatePill"):panel.index("struct PanelView: View")]
        output = self.run_swift("UpdatePillCheck", tip + "\n" + pill)
        self.assertIn("upgrade hits 98, retry hits 6", output)

    def test_click_joins_or_refreshes_latest_once(self):
        security = (SRC.parent / "TokeiUpdateSecurity/UpdateSecurity.swift").read_text(encoding="utf-8")
        updater = (SRC / "Updater.swift").read_text(encoding="utf-8")
        config = "let config = URLSessionConfiguration.ephemeral"
        self.assertEqual(updater.count(config), 1)
        updater = updater.replace("import TokeiUpdateSecurity", "").replace(
            config, config + "\n        config.protocolClasses = [FeedFixture.self]"
        )
        output = self.run_swift("UpdateFlowCheck", security + "\n" + updater)
        self.assertIn("single verified download per action", output)


if __name__ == "__main__":
    unittest.main()
