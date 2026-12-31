import contextlib
import io
import json
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from datetime import date
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


class SyncSnapshotSafetyTests(unittest.TestCase):
    def test_serialization_keeps_totals_without_local_identifiers(self):
        secret = "/private/fixture"
        source_id = "a" * 64
        record = {"in": 100, "cached": 10, "out": 20, "cost": 1.5,
                  "sessions": [secret, source_id], "projects": {secret: {"in": 100, "sessions": [secret]}},
                  "_sources": {source_id: {"in": 80, "cwd": secret, "projects": [secret]},
                               "legacy": {"in": 20, "sid": secret}}}
        period = {"projects": [{"name": secret, "tokens": 120}], "day_projects": {"d": [secret]},
                  "peak_days": [{"tokens": 120, "projects": [secret]}], "project_count": 1}
        payload = {"claude": {"session_name": secret, "session_total": 120},
                   "_errors": {"codex": secret}, "_annual_estimate": {"cost": 1.5},
                   "_ledger": {"tools": {"codex": {"d": record}}},
                   "_dashboard": {"wrapped": {"all": period}}}
        before = json.dumps(payload)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertTrue(USAGE._write_sync_snapshot(tmp, "fixture", payload))
            raw = Path(tmp, "fixture.json").read_text()
            self.assertNotIn(secret, raw)
            snapshot = json.loads(raw)
        self.assertEqual(before, json.dumps(payload))
        self.assertNotIn("_errors", snapshot)
        self.assertNotIn("_annual_estimate", snapshot)
        self.assertEqual(USAGE._sync_public_snapshot(snapshot), snapshot)
        safe = snapshot["_ledger"]["tools"]["codex"]["d"]
        self.assertEqual((safe["in"], safe["out"], safe["cost"]), (100, 20, 1.5))
        self.assertEqual(safe["sessions"][1], source_id)
        self.assertEqual(sum(s["in"] for s in safe["_sources"].values()), 100)
        self.assertIn("legacy", safe["_sources"])
        alias = snapshot["_dashboard"]["wrapped"]["all"]["projects"][0]["name"]
        self.assertIn(alias, safe["projects"])
        self.assertEqual(safe["_sources"][source_id]["projects"], [alias])

    def test_app_auto_sync_runs_after_launch_and_reports_git_result(self):
        root = Path(__file__).resolve().parents[1]
        main = (root / "Tokei/Sources/Tokei/main.swift").read_text()
        sync = (root / "Tokei/Sources/Tokei/SyncManager.swift").read_text()

        self.assertIn("autoSyncStartupWorkItem", main)
        self.assertIn("DispatchQueue.main.asyncAfter(deadline: .now() + 5", main)
        self.assertIn('@Published var syncStatus = ""', main)
        self.assertIn("completion: @escaping (GitSyncResult) -> Void", sync)
        self.assertNotIn("git push origin HEAD:main 2>/dev/null", sync)

    @unittest.skipUnless(shutil.which("swiftc"), "requires Swift Foundation")
    def test_reopening_settings_preserves_timer_and_initial_sync(self):
        source = (Path(__file__).resolve().parents[1] / "Tokei/Sources/Tokei/main.swift").read_text()
        methods = source[source.index("    func startAutoSync("):].split("\n}", 1)[0]
        harness = """import Foundation
        final class Schedule {
            var offline = false, syncEnabled = true
            var autoSyncTimer: Timer?
            var autoSyncStartupWorkItem: DispatchWorkItem?
            func doSync() {}
        """ + methods + """
        }
        let schedule = Schedule()
        schedule.startAutoSync(minutes: 5)
        let timer = schedule.autoSyncTimer!, startup = schedule.autoSyncStartupWorkItem!
        schedule.startAutoSync(minutes: 5)
        precondition(schedule.autoSyncTimer === timer && schedule.autoSyncStartupWorkItem === startup)
        schedule.startAutoSync(minutes: 30)
        precondition(!timer.isValid && startup.isCancelled && schedule.autoSyncTimer!.timeInterval == 1800)
        schedule.syncEnabled = false
        schedule.startAutoSync(minutes: 30)
        precondition(schedule.autoSyncTimer == nil && schedule.autoSyncStartupWorkItem == nil)
        """
        with tempfile.TemporaryDirectory() as tmp:
            main = Path(tmp, "main.swift")
            main.write_text(harness)
            binary = Path(tmp, "schedule")
            subprocess.run(["swiftc", "-module-cache-path", str(Path(tmp, "modules")), str(main),
                            "-o", str(binary)], check=True, capture_output=True)
            subprocess.run([str(binary)], check=True, capture_output=True)

    def test_replaces_destination_symlink_without_touching_its_target(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sync_dir = root / "sync"
            sync_dir.mkdir()
            victim = root / "victim.json"
            victim.write_text("keep", encoding="utf-8")
            destination = sync_dir / "device.json"
            destination.symlink_to(victim)

            self.assertTrue(USAGE._write_sync_snapshot(
                str(sync_dir), "device", {"value": 42}))

            self.assertEqual(victim.read_text(encoding="utf-8"), "keep")
            self.assertFalse(destination.is_symlink())
            self.assertEqual(json.loads(destination.read_text(encoding="utf-8")), {"value": 42})
            if not USAGE._IS_WINDOWS:
                self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o600)

    def test_rejects_path_traversal_and_control_characters(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sync_dir = root / "sync"
            sync_dir.mkdir()

            self.assertFalse(USAGE._write_sync_snapshot(
                str(sync_dir), "../escaped", {"value": 1}))
            self.assertFalse(USAGE._write_sync_snapshot(
                str(sync_dir), "bad\nname", {"value": 1}))
            self.assertFalse((root / "escaped.json").exists())

    def test_preserves_regular_unicode_device_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            sync_dir = Path(tmp) / "sync"
            sync_dir.mkdir()

            self.assertTrue(USAGE._write_sync_snapshot(
                str(sync_dir), "办公室 Mac", {"value": 7}))
            self.assertEqual(
                json.loads((sync_dir / "办公室 Mac.json").read_text(encoding="utf-8")),
                {"value": 7},
            )

    def test_app_refresh_can_skip_snapshot_while_remote_json_keeps_compatibility(self):
        payload = {"value": 9}
        with mock.patch.object(USAGE, "compute", return_value=payload.copy()), \
             mock.patch.object(USAGE, "_load_json", return_value={}), \
             mock.patch.object(USAGE, "_write_configured_sync_snapshot") as writer, \
             mock.patch.object(sys, "argv", ["usage.30s.py", "--json", "--no-sync-snapshot"]), \
             contextlib.redirect_stdout(io.StringIO()):
            USAGE.main_json()
            writer.assert_not_called()

        with mock.patch.object(USAGE, "compute", return_value=payload.copy()), \
             mock.patch.object(USAGE, "_load_json", return_value={}), \
             mock.patch.object(USAGE, "_write_configured_sync_snapshot") as writer, \
             mock.patch.object(sys, "argv", ["usage.30s.py", "--json"]), \
             contextlib.redirect_stdout(io.StringIO()):
            USAGE.main_json()
            writer.assert_called_once()

    def test_headless_sync_uses_only_local_readouts(self):
        with mock.patch.object(USAGE, "compute", return_value={}) as scan, \
             mock.patch.object(USAGE, "_load_json", return_value={}), \
             mock.patch.object(USAGE, "_load_ledger", return_value={}), \
             mock.patch.object(USAGE, "_load_quota_anchors", return_value={}), \
             mock.patch.object(USAGE, "_write_configured_sync_snapshot", return_value=True):
            self.assertEqual(USAGE.write_sync_snapshot(local_only=True), 0)
            scan.assert_called_once_with(local_only=True)

    def test_mac_sync_keeps_local_claude_readout_without_credentials(self):
        import os
        import time
        now = int(time.time())
        allowed = {"q5": 34, "q5_reset": now + 90, "q_updated": now}
        payload = dict(allowed, session_id="private", auth="private")
        with mock.patch.object(USAGE, "compute", side_effect=lambda **kw: {"claude": {"ranges": {}}}) as scan, \
             mock.patch.object(USAGE, "_load_json", return_value={}), \
             mock.patch.object(USAGE, "_load_ledger", return_value={}), \
             mock.patch.object(USAGE, "_load_quota_anchors", return_value={}), \
             mock.patch.object(USAGE, "_write_configured_sync_snapshot", return_value=True) as writer, \
             mock.patch.dict(os.environ, {"TOKEI_CLAUDE_QUOTA_JSON": json.dumps(payload)}):
            self.assertEqual(USAGE.write_sync_snapshot(local_only=True), 0)
            scan.assert_called_once_with(local_only=True)
            result = writer.call_args.args[0]["claude"]
            self.assertEqual({k: result[k] for k in allowed}, allowed)
            self.assertFalse(result["q5_stale"])
            self.assertNotIn("private", json.dumps(result))
            for invalid in ({"q5": "private"}, {"q7": -1}, {"q5_reset": {"value": "private"}},
                            {"q_updated": float("inf")}, {"qf": 101}):
                os.environ["TOKEI_CLAUDE_QUOTA_JSON"] = json.dumps(dict(payload, **invalid))
                self.assertIsNone(USAGE._claude_quota_from_environment())

    def test_explicit_sync_snapshot_reports_writer_result(self):
        with mock.patch.object(USAGE, "compute", return_value={}), \
             mock.patch.object(USAGE, "_load_json", return_value={}), \
             mock.patch.object(USAGE, "_write_configured_sync_snapshot", return_value=True):
            self.assertEqual(USAGE.write_sync_snapshot(), 0)

        with mock.patch.object(USAGE, "compute", return_value={}), \
             mock.patch.object(USAGE, "_load_json", return_value={}), \
             mock.patch.object(USAGE, "_write_configured_sync_snapshot", return_value=False):
            self.assertEqual(USAGE.write_sync_snapshot(), 1)

    def test_explicit_sync_snapshot_preserves_copilot_daily_usage(self):
        today = date.today().isoformat()
        for cost in (0, 1.25):
            with self.subTest(cost=cost), tempfile.TemporaryDirectory() as tmp:
                ledger = {"tools": {"copilot": {
                    today: {"out": 13, "reason": 7, "credits": 2, "cost": cost}}}}
                config = {"sync_dir": tmp, "device_id": "test-device"}
                with mock.patch.object(USAGE, "compute", return_value={}), \
                     mock.patch.object(USAGE, "_pricing_metadata", return_value={}), \
                     mock.patch.object(USAGE, "_load_quota_anchors", return_value={}), \
                     mock.patch.object(USAGE, "_load_tokei_config", return_value=config), \
                     mock.patch.object(USAGE, "_load_scan_cache", return_value={}), \
                     mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
                    self.assertEqual(USAGE.write_sync_snapshot(), 0)
                snapshot = json.loads((Path(tmp) / "test-device.json").read_text(encoding="utf-8"))
                self.assertEqual(snapshot["_device"], "test-device")
                self.assertEqual(snapshot["_ledger"], ledger)
                daily = snapshot["_dashboard"]["daily"]
                self.assertEqual(len(daily), 1)
                self.assertEqual(daily[0]["date"], today)
                self.assertEqual(daily[0]["copilot"], cost)
                self.assertEqual(daily[0]["total"], cost)
                self.assertEqual(daily[0]["tokens"], 20)


if __name__ == "__main__":
    unittest.main()
