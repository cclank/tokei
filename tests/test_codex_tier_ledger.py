"""Compile the same Swift views and interaction state used by Tokei's menu bar."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "macOS SwiftUI")
class CodexTierLedgerTests(unittest.TestCase):
    def test_tier_labels_rates_shares_placement_and_selection(self):
        root = Path(__file__).resolve().parents[1]
        sources = root / "Tokei" / "Sources" / "Tokei"
        files = [sources / (stem + ".swift") for stem in (
            "Model", "L10n", "PanelTypography", "Design", "CodexTierLedger", "CodexRatePanel")]
        with tempfile.TemporaryDirectory(prefix="tokei-tier-check-") as tmp:
            binary = Path(tmp) / "CodexTierLedgerCheck"
            env = dict(os.environ, HOME=tmp, CFFIXED_USER_HOME=tmp)
            compiled = subprocess.run(
                ["swiftc", "-parse-as-library", "-j", "2", "-module-cache-path", str(Path(tmp) / "modules"),
                 *map(str, files), str(root / "tests/swift/CodexTierLedgerCheck.swift"), "-o", str(binary)],
                capture_output=True, text=True, timeout=150, env=env)
            self.assertEqual(compiled.returncode, 0, compiled.stderr)
            result = subprocess.run([str(binary)], env=env, capture_output=True, text=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Codex tier ledger checks passed", result.stdout)
