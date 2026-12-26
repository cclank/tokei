"""Account-scoped Antigravity week sharing. All accounts and snapshots are synthetic."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE as U


class AntigravityWeekSyncTests(unittest.TestCase):
    now = 1_800_000_000
    week = 7 * 86400
    key = "antigravity-gemini-weekly"
    model = "gemini-flash-worker-agy"
    reset = now + 5 * 86400

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        for name in ("_QUOTA_ANCHOR_FILE", "_QUOTA_HISTORY_FILE", "_ANTIGRAVITY_QUOTA_USAGE_FILE"):
            patch = mock.patch.object(U, name, str(self.folder / name))
            patch.start()
            self.addCleanup(patch.stop)
        self.account = "alice@example.invalid"
        self.scope = U._antigravity_account_id({"account": self.account}, None)

    def fixture(self, first, n, *, used=20, lag=0, reset=None, scope=None, model=None):
        quota = {"available": True, "account": self.account, "account_id": scope or self.scope,
                 "windows": [{"id": self.key, "reset": reset or self.reset, "used_pct": used},
                             {"id": "antigravity-gemini-5h", "reset": self.now + 100, "used_pct": 99}],
                 "updated": self.now - lag}
        payload = {"antigravity": quota}
        anchors = {}
        U._record_antigravity_weekly_readings(anchors, payload, self.now - lag)
        rows = {f"{i:032x}": [self.now - 3600, model or self.model, 100_000_000, 0, 25_000_000, 0]
                for i in range(first, first + n)}
        return payload, anchors, rows

    def snapshot(self, device, fixture, *, when=None):
        payload, anchors, rows = fixture
        snapshots = {}
        with mock.patch.object(U, "_remember_antigravity_quota_usage", return_value=rows):
            U._quota_antigravity_cycles(payload, {}, anchors, when or self.now, export=snapshots)
        return {"_device": device, "_ts": when or self.now, U._AG_WEEK_KEY: snapshots}

    def cycles(self, local, *peers, device="A", enabled=True, when=None):
        payload, anchors, rows = local
        cfg = {"sync_antigravity_weekly": enabled, "device_id": device}
        devices = [(U._QUOTA_SELF_DEVICE, {}, None, {})]
        devices.extend((s["_device"], {}, s, {}) for s in peers)
        with mock.patch.object(U, "_remember_antigravity_quota_usage", return_value=rows), \
             mock.patch.object(U, "_load_tokei_config", return_value=cfg):
            return U._quota_antigravity_cycles(payload, {}, anchors, when or self.now, devices=devices)

    def test_invalid_rows_never_inflate_usage_or_export_a_partial_week(self):
        for index, value in ((2, True), (3, 0.25), (4, 100_000_001), (5, -1)):
            with self.subTest(index=index):
                a = self.fixture(0, 2)
                a[2][f"{1:032x}"][index] = value
                local, = self.cycles(a)
                self.assertEqual(local["tokens"], 100_000_000)
                self.assertTrue(local["approx"])
                self.assertFalse(self.snapshot("A", a)[U._AG_WEEK_KEY])

    def test_both_views_keep_local_and_project_one_account_reading(self):
        a = self.fixture(0, 2, used=19, lag=150)
        b = self.fixture(2, 6)
        left, = self.cycles(a, self.snapshot("B", b))
        right, = self.cycles(b, self.snapshot("A", a), device="B")
        self.assertEqual((left["tokens"], right["tokens"]), (200_000_000, 600_000_000))
        for cycle in (left, right):
            s = cycle["synced_usage"]
            self.assertEqual(s["tokens"], 800_000_000)
            self.assertEqual(s["used_pct"], 20)
            self.assertEqual(s["tokens"] * 100 / s["used_pct"], 4_000_000_000)
            self.assertEqual(s["cost"], round(left["cost"] + right["cost"], 4))
            self.assertTrue(s["projection_available"])
            self.assertFalse(s["partial"])
        self.assertEqual(right["synced_usage"]["devices"], {"A": left["tokens"], "本机": right["tokens"]})

    def test_mirrors_are_deduplicated_in_both_directions_including_history(self):
        a, b = self.fixture(0, 2), self.fixture(1, 6)
        for at in (self.now, self.reset + 90):
            left, = self.cycles(a, self.snapshot("B", b, when=at), when=at)
            right, = self.cycles(b, self.snapshot("A", a, when=at), device="B", when=at)
            for cycle in (left, right):
                s = cycle["synced_usage"]
                self.assertEqual(s["tokens"], 700_000_000)
                self.assertEqual(sum(s["devices"].values()), s["tokens"])
                self.assertEqual(s["projection_available"], at == self.now)
            self.assertEqual(right["tokens"], 600_000_000)
            self.assertEqual(right["synced_usage"]["devices"]["本机"], 500_000_000)

    def test_ambiguous_boundaries_or_accounts_never_cross(self):
        own = self.fixture(0, 1)
        for peer in (self.fixture(1, 1, scope="b" * 64), self.fixture(1, 1, reset=self.reset + 180),
                     self.fixture(1, 1, model="new-unknown-provider")):
            self.assertNotIn("synced_usage", self.cycles(own, self.snapshot("B", peer))[0])
        peer = self.snapshot("B", self.fixture(1, 1))
        self.assertNotIn("synced_usage", self.cycles(own, peer, enabled=False)[0])
        self.assertNotIn("synced_usage", self.cycles(own, peer, device="b")[0])
        self.assertNotIn("synced_usage", self.cycles(own, peer, peer)[0])
        for change in ({"account": None}, {"stale": True}, {"mixed_since": self.now},
                       {"accounts": [{}, {}]}):
            mixed = self.fixture(0, 1)
            mixed[0]["antigravity"].update(change)
            self.assertFalse(self.snapshot("B", mixed)[U._AG_WEEK_KEY])
        for change in ({"pending": {"at": self.now - 1}}, {"cuts": [[self.now - 80, 30]]}):
            changed = self.fixture(1, 1)
            changed[1][self.key][0]["_refill"].update(change)
            self.assertFalse(self.snapshot("B", changed)[U._AG_WEEK_KEY])

    def test_bad_peers_or_incomplete_coverage_do_not_generate_predictions(self):
        own = self.fixture(0, 1)
        good = self.snapshot("B", self.fixture(1, 1))
        other = self.snapshot("C", self.fixture(2, 2, scope="e" * 64))
        merged = self.cycles(own, good, other)[0]["synced_usage"]
        self.assertEqual(merged["tokens"], 200_000_000)
        self.assertTrue(merged["partial"])
        self.assertFalse(merged["projection_available"])
        for key, bad in (("at", 1.5), ("used", float("nan")), ("events", []),
                         ("events", {"a" * 32: [1, -1]}), ("events", {"b" * 32: [True, 1]})):
            peer = self.snapshot("B", self.fixture(1, 1))
            next(iter(peer[U._AG_WEEK_KEY].values()))[key] = bad
            self.assertNotIn("synced_usage", self.cycles(own, peer)[0])
        stale = self.snapshot("B", self.fixture(1, 1, lag=8000), when=self.now - 8000)
        self.assertNotIn("synced_usage", self.cycles(own, stale)[0])
        conflict = self.snapshot("B", self.fixture(0, 1))
        block = next(iter(conflict[U._AG_WEEK_KEY].values()))
        next(iter(block["events"].values()))[0] -= 1
        self.assertNotIn("synced_usage", self.cycles(own, conflict)[0])

    def test_snapshot_is_opt_in_bounded_and_does_not_copy_identifiers(self):
        payload, anchors, rows = self.fixture(0, 2)
        U._save_quota_anchors(anchors)
        Path(U._ANTIGRAVITY_QUOTA_USAGE_FILE).write_text(json.dumps({
            "version": U._ANTIGRAVITY_QUOTA_USAGE_VERSION, "sources": {}, "events": rows}))
        cfg = {"device_id": "A", "sync_dir": str(self.folder)}
        with mock.patch.object(U, "_load_tokei_config", return_value=cfg), \
             mock.patch.object(U, "compute", side_effect=lambda: dict(payload, **{U._AG_WEEK_KEY: "raw"})), \
             mock.patch.object(U, "_load_ledger", return_value={"tools": {"gemini": {}}}), \
             mock.patch.object(U, "_read_scan_view", return_value={}), \
             mock.patch.object(U._time, "time", return_value=self.now):
            for flag in (False, True, False):
                cfg["sync_antigravity_weekly"] = flag
                self.assertEqual(U.write_sync_snapshot(), 0)
                snapshot = json.loads((self.folder / "A.json").read_text(encoding="utf8"))
                self.assertEqual(U._AG_WEEK_KEY in snapshot, flag)
                raw = json.dumps(snapshot)
                for field in (self.account, self.scope, self.model, "_refill", *rows):
                    self.assertNotIn(field, raw)
                if flag:
                    self.assertEqual(len(snapshot[U._AG_WEEK_KEY]), 1)
                    self.assertNotIn(str(self.now - 3600), raw)
        with mock.patch.object(U, "_AG_WEEK_EVENT_BUDGET", 1):
            self.assertFalse(U._antigravity_sync_weeks(payload, self.now))

    def test_real_snapshot_files_round_trip_without_polluting_local_anchors(self):
        shared = self.folder / "private-sync"
        shared.mkdir()
        cfg = {"device_id": "A", "sync_dir": str(shared), "sync_antigravity_weekly": True}
        fixtures = {"A": self.fixture(0, 2, used=19, lag=60), "B": self.fixture(2, 6)}
        ledger = {"tools": {"gemini": {}}}
        with mock.patch.object(U, "_load_tokei_config", return_value=cfg), \
             mock.patch.object(U, "_load_ledger", return_value=ledger), \
             mock.patch.object(U, "_read_scan_view", return_value={}), \
             mock.patch.object(U._time, "time", return_value=self.now):
            for stage in ("publish", "read"):
                for name, (payload, anchors, rows) in fixtures.items():
                    cfg["device_id"] = name
                    U._save_quota_anchors(anchors)
                    Path(U._ANTIGRAVITY_QUOTA_USAGE_FILE).write_text(json.dumps({
                        "version": U._ANTIGRAVITY_QUOTA_USAGE_VERSION, "sources": {}, "events": rows}))
                    if stage == "publish":
                        with mock.patch.object(U, "compute", return_value=dict(payload)):
                            self.assertEqual(U.write_sync_snapshot(), 0)
                        continue
                    devices, incoming = U._quota_device_ledgers()
                    self.assertEqual(len(devices), 2)
                    before = U._load_quota_anchors()
                    _, _, combined = U._quota_cycle_specs(payload, devices, incoming, self.now)
                    cycle, = U._quota_antigravity_cycles(payload, {}, combined, self.now, devices=devices)
                    self.assertEqual(cycle["synced_usage"]["tokens"], 800_000_000)
                    self.assertEqual(cycle["synced_usage"]["used_pct"], 20)
                    self.assertEqual(cycle["tokens"], len(rows) * 100_000_000)
                    self.assertEqual(U._load_quota_anchors(), before)
