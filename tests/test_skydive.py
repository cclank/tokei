"""Skydive source fixtures contain no real task content or account data."""
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


class SkydiveTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.base = self.home / "Library/Application Support/com.openai.sky.dive/Tasks"
        self.archive = self.home / ".tokei/skydive_history.json"
        self.now = datetime(2026, 12, 16, 22, 0).timestamp()
        self.day = datetime(2026, 12, 16)
        self.t = self.day.timestamp()
        self.bounds = {k: self.day - timedelta(days=v) for k, v in
                       dict(today=0, yesterday=1, week=2, last_week=9,
                            last_week_end=2, month=15).items()}
        self.bounds["year"] = self.day.replace(month=1, day=1)
        for patch in [mock.patch.object(USAGE, "HOME", str(self.home)),
                      mock.patch.object(USAGE, "_USER_DIR", str(self.archive.parent)),
                      mock.patch.object(USAGE.sys, "platform", "darwin")]:
            patch.start()
            self.addCleanup(patch.stop)

    def database(self, scope="scope-one"):
        path = self.base / scope / "primary.sqlite3"
        path.parent.mkdir(parents=True)
        db = sqlite3.connect(path)
        self.addCleanup(db.close)
        db.execute("PRAGMA journal_mode=wal")
        db.execute("CREATE TABLE history_items(id TEXT PRIMARY KEY, created REAL, record BLOB)")
        db.execute("CREATE TABLE tasks(id INTEGER PRIMARY KEY, record BLOB)")
        return db

    def events(self, db, session, *times):
        db.executemany("INSERT INTO history_items VALUES(?,?,?)", [
            (f"session{session}/window1/item{x}", self.t + x, b"private-body") for x in times])
        db.commit()

    def scan(self, reset=None):
        return USAGE.scan_skydive(self.bounds, reset=reset, now=self.now)

    def test_wal_metadata_only_history_survives_truncation_and_delete(self):
        db = self.database()
        db.execute("INSERT INTO tasks VALUES(1,?)", (json.dumps({
            "created": self.t, "title": "private-title", "request": "private-request"
        }).encode(),))
        db.execute("INSERT INTO tasks VALUES(2,?)", (b"malformed",))
        self.events(db, 1, 20, 30, 60)
        first = self.scan()
        self.assertEqual(first["ranges"]["today"], dict(seconds=40, sessions=1, tasks=1))
        with mock.patch.object(USAGE, "_atomic_write_json", side_effect=AssertionError), \
                mock.patch.object(USAGE, "_skydive_read", side_effect=AssertionError):
            self.assertEqual(self.scan(), first)
        db.execute("DELETE FROM history_items WHERE created < ?", (self.t + 30,))
        self.events(db, 1, 70)
        self.assertEqual(self.scan()["ranges"]["today"]["seconds"], 50)
        db.execute("DELETE FROM tasks")
        db.execute("DELETE FROM history_items")
        db.commit()
        self.assertEqual(self.scan()["ranges"]["today"], dict(seconds=50, sessions=1, tasks=1))
        db.close()
        (self.base / "scope-one/primary.sqlite3").unlink()
        self.assertEqual(self.scan()["ranges"]["week"]["seconds"], 50)
        for word in ("private", "scope-one", "session1", "item20", "window1"):
            self.assertNotIn(word, self.archive.read_text())
        if not USAGE._IS_WINDOWS:
            self.assertEqual(self.archive.stat().st_mode & 0o077, 0)

    def test_overlapping_scopes_midnight_and_cycle_clipping(self):
        self.events(self.database(), 1, -60, 80)
        self.events(self.database("scope-two"), 1, 20, 160)
        self.events(self.database("scope-three"), 2, 0)
        result = self.scan(int(self.t + 7 * 86400 + 40))
        self.assertEqual(result["ranges"]["today"], dict(sessions=3, tasks=0, seconds=160))
        self.assertEqual(result["ranges"]["yesterday"]["seconds"], 60)
        self.assertEqual(result["ranges"]["week"], dict(sessions=3, tasks=0, seconds=220))
        self.assertEqual(result["ranges"]["last_week"]["sessions"], 0)
        self.assertEqual(result["cycle_seconds"], 120)
        self.assertNotIn("cycle_seconds", self.scan(int(self.now)))
        self.assertNotIn("cycle_seconds", self.scan())

    def test_scope_id_reused_after_reset_does_not_bridge_gap(self):
        db = self.database()
        self.events(db, 1, 10, 20)
        self.scan()
        db.execute("DELETE FROM history_items")
        self.events(db, 1, 6000, 6010)
        self.assertEqual(self.scan()["ranges"]["today"], dict(seconds=20, sessions=2, tasks=0))

    def test_failure_cannot_erase_history_or_upload_it(self):
        db = self.database()
        self.events(db, 1, 10, 40)
        self.scan()
        self.events(db, 1, 50)
        with mock.patch.object(USAGE, "_skydive_read", side_effect=sqlite3.OperationalError):
            cached = self.scan()
        self.assertEqual(cached["ranges"]["all"]["seconds"], 30)
        self.assertTrue(cached["partial"])
        self.assertEqual(self.scan()["ranges"]["today"]["seconds"], 40)
        payload = {"skydive": cached, "_errors": {"skydive": "local only", "codex": "error"}}
        self.assertEqual(USAGE._sync_safe_usage_payload(payload), {"_errors": {"codex": "error"}})
        self.assertIn("skydive", payload)

    def test_unsupported_empty_malformed_and_future_events(self):
        self.assertIsNone(self.scan())
        db = self.database()
        self.events(db, "unknown", 20, 40)
        self.events(db, 2, 90000)
        self.assertIsNone(self.scan())
        self.events(db, 2, 100, 160)
        with mock.patch.object(USAGE.sys, "platform", "linux"):
            self.assertIsNone(self.scan())
        self.assertFalse(self.archive.exists())
        self.assertEqual(self.scan()["ranges"]["today"]["seconds"], 60)


@unittest.skipUnless(sys.platform == "darwin", "macOS native model")
class SkydiveNativeTests(unittest.TestCase):
    def test_model_estimate_and_quota(self):
        root = Path(__file__).resolve().parents[1]
        src = root / "Tokei/Sources/Tokei"
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "check"
            subprocess.run(["swiftc", "-parse-as-library", src / "Model.swift", src / "L10n.swift",
                            root / "tests/swift/SkydiveCheck.swift", "-o", binary], check=True)
            subprocess.run([binary], check=True, timeout=20)
