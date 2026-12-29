"""Antigravity cycle attribution, retention and forecasts use synthetic data only."""
import json
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class AntigravityQuotaCycleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.now = 1_800_000_000
        for name, file in [("_QUOTA_ANCHOR_FILE", "cycles.json"),
                           ("_QUOTA_HISTORY_FILE", "history.json"),
                           ("_ANTIGRAVITY_QUOTA_USAGE_FILE", "events.json")]:
            patcher = mock.patch.object(USAGE, name, str(Path(self.tmp.name) / file))
            patcher.start(); self.addCleanup(patcher.stop)

    def event(self, identity, amount=100, model="gemini-flash-worker-agy", offset=-60):
        return {"id": identity, "timestamp": datetime.fromtimestamp(self.now + offset, timezone.utc).isoformat(),
                "model": model, "tokens": {"input": amount, "output": 20, "cached": amount // 2, "thoughts": 5}}

    def cache(self, events, signature="one"):
        entry = {"sid": "ag-session", "rank": 3, "v": USAGE._GEMINI_PARSE_VERSION,
                 "sig": signature, "updated": "2027-01-15", "mtime": 1, "events": events}
        return {"gemini": {"/synthetic/conversations/session.db": entry}}

    def payload(self, argon=False):
        windows = [
            {"id": "antigravity-gemini-weekly", "used_pct": 10, "reset": self.now + 6 * 86400 + 23 * 3600},
            {"id": "antigravity-gemini-5h", "used_pct": 40, "reset": self.now + 4 * 3600},
            {"id": "antigravity-3p-weekly", "used_pct": 20, "reset": self.now + 6 * 86400 + 23 * 3600},
            {"id": "antigravity-3p-5h", "used_pct": 80, "reset": self.now + 4 * 3600},
        ]
        if argon:
            windows.append({"id": "antigravity-gemini-argon-weekly", "used_pct": 30,
                            "reset": self.now + 6 * 86400 + 23 * 3600})
        return {"antigravity": {"available": True, "stale": False, "windows": windows}}

    def all_cycles(self, payload, cache):
        devices = [(USAGE._QUOTA_SELF_DEVICE, {}, None, {})]
        with mock.patch.object(USAGE, "_quota_detail_inputs", return_value=(payload, cache)), \
             mock.patch.object(USAGE, "_quota_device_ledgers", return_value=(devices, [])), \
             mock.patch.object(USAGE, "datetime", wraps=datetime) as clock:
            clock.now.return_value = datetime.fromtimestamp(self.now, timezone.utc)
            result = USAGE.build_quota_detail()
        return [cycle for cycle in result["cycles"] if cycle["tool"] == "antigravity"]

    def cycles(self, payload, cache):
        return {cycle["window_id"]: cycle for cycle in self.all_cycles(payload, cache) if cycle["current"]}

    def test_gemini_cli_and_duplicate_db_copies_are_excluded(self):
        events = [self.event("ag"), self.event("claude", 200, "claude-sonnet-4-6")]
        cache = self.cache(events)
        entry = next(iter(cache["gemini"].values()))
        cache["gemini"]["/copied/session.db"] = dict(entry, mtime=2)
        cache["gemini"]["/gemini/chats/cli.jsonl"] = dict(entry, rank=2, sid="cli", events=[self.event("cli", 9_000_000)])
        cycles = self.cycles(self.payload(), cache)
        self.assertEqual(len(cycles), 2)
        for key in ("antigravity-gemini-weekly",):
            self.assertEqual(cycles[key]["tokens"], 125, "cached tokens are already part of input")
            self.assertEqual(cycles[key]["usage_scope"], "local")
            self.assertTrue(cycles[key]["projection_available"])
        self.assertEqual(cycles["antigravity-3p-weekly"]["tokens"], 225)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["used_pct"], 10)
        self.assertNotIn("antigravity-gemini-5h", cycles)
        self.assertNotIn("antigravity-3p-5h", cycles)
        self.assertTrue(all(cycle["window"] == "week" for cycle in cycles.values()))

    def test_explicit_argon_pool_is_not_double_counted_as_shared_gemini(self):
        cache = self.cache([self.event("worker"), self.event("argon", 200, "gemini-pro-orchestrator-g1-pro")])
        cycles = self.cycles(self.payload(argon=True), cache)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        self.assertEqual(cycles["antigravity-gemini-argon-weekly"]["tokens"], 225)
        self.assertEqual(sum(cycles[key]["tokens"] for key in ("antigravity-gemini-weekly", "antigravity-gemini-argon-weekly")), 350)

    def test_deleted_logs_retain_usage_and_current_prices_are_reapplied(self):
        cache = self.cache([self.event("one")])
        first = self.cycles(self.payload(), cache)
        with mock.patch.object(USAGE, "_gemini_event_cost", return_value=.42):
            after = self.cycles(self.payload(), {})
        key = "antigravity-gemini-weekly"
        self.assertEqual(first[key]["tokens"], after[key]["tokens"])
        self.assertEqual(after[key]["cost"], .42)
        saved = json.loads(Path(USAGE._ANTIGRAVITY_QUOTA_USAGE_FILE).read_text())
        self.assertEqual(len(saved["events"]), 1)
        self.assertNotIn("/synthetic", json.dumps(saved), "retain metrics, not source paths or conversation text")

    def test_cycle_boundaries_and_now_are_exact(self):
        cache = self.cache([self.event("before", offset=-3601), self.event("start", offset=-3600),
                            self.event("now", offset=0), self.event("future", offset=1)])
        cycles = self.cycles(self.payload(), cache)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 250)

    def test_stale_unknown_and_expired_readings_do_not_become_live_forecasts(self):
        cache = self.cache([self.event("one")])
        payload = self.payload()
        self.cycles(payload, cache)
        payload["antigravity"]["stale"] = True
        cycles = self.cycles(payload, cache)
        self.assertTrue(all(cycle["used_pct"] is None for cycle in cycles.values()))
        self.assertTrue(all(not cycle["projection_available"] for cycle in cycles.values()))
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        payload["antigravity"]["stale"] = False
        for window in payload["antigravity"]["windows"]:
            window["reset"] = self.now
        self.assertEqual(USAGE._quota_antigravity_readings(payload, self.now), {})
        payload = self.payload()
        for window in payload["antigravity"]["windows"]:
            window["usage_known"] = False
        self.assertEqual(USAGE._quota_antigravity_readings(payload, self.now), {})

    def test_unassigned_models_keep_approximate_forecasts_for_known_usage(self):
        cache = self.cache([self.event("known"), self.event("unknown", model="unassigned")])
        cycles = self.cycles(self.payload(), cache)
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        self.assertTrue(cycles["antigravity-gemini-weekly"]["projection_available"])
        self.assertTrue(cycles["antigravity-gemini-weekly"]["approx"])

    def test_zero_token_unknown_record_does_not_disable_other_pools(self):
        empty = self.event("zero", 0, "unknown")
        empty["tokens"].update(output=0, thoughts=0)
        cycles = self.cycles(self.payload(), self.cache([self.event("known"), empty]))
        self.assertEqual(cycles["antigravity-gemini-weekly"]["tokens"], 125)
        self.assertTrue(cycles["antigravity-gemini-weekly"]["projection_available"])
        self.assertFalse(cycles["antigravity-gemini-weekly"]["approx"])

    def test_small_positive_weekly_usage_is_ready_for_direct_projection(self):
        payload = self.payload()
        payload["antigravity"]["windows"][0]["used_pct"] = .5
        cycles = self.cycles(payload, self.cache([self.event("known")]))
        self.assertEqual(cycles["antigravity-gemini-weekly"]["used_pct"], .5)
        self.assertTrue(cycles["antigravity-gemini-weekly"]["projection_available"])

    def test_mixed_usage_does_not_reassign_the_current_cycle_or_lose_history(self):
        payload = self.payload()
        cache = self.cache([self.event("before-switch")])
        original = self.cycles(payload, cache)
        self.assertTrue(original["antigravity-gemini-weekly"]["projection_available"])
        before = USAGE._load_quota_anchors()
        quota = payload["antigravity"]
        quota.update(accounts=[{"account_id": "a"}, {"account_id": "b"}], mixed_since=self.now)
        quota["windows"][0]["used_pct"] = 99
        self.assertEqual(self.cycles(payload, cache), {})
        self.assertEqual(USAGE._load_quota_anchors(), before)
        quota["accounts"] = [{"account_id": "b"}]
        self.assertEqual(self.cycles(payload, cache), {})
        self.assertEqual(USAGE._load_quota_anchors(), before)
        self.now += 7 * 86400
        quota["mixed_since"] = self.now
        completed = self.all_cycles(payload, {})
        self.assertTrue(any(row["tokens"] == 125 and not row["current"] for row in completed))

    def test_live_reset_restores_whole_week_after_a_temporary_later_zero(self):
        payload = self.payload()
        window = payload["antigravity"]["windows"][0]
        key = window["id"]
        reset = self.now + 5 * 86400
        later = reset + 12 * 3600
        anchors = {}
        USAGE._record_quota_anchor(anchors, key, reset, 4, self.now - 2 * 86400)
        USAGE._record_quota_anchor(anchors, key, later, 0, self.now - 36 * 3600)
        window.update(reset=reset + 84, used_pct=7.037526)
        events = [self.event("before", offset=-2 * 86400 - 1),
                  self.event("early", offset=-40 * 3600), self.event("recent")]
        USAGE._save_quota_anchors(anchors)
        def gemini_cycles():
            return [c for c in self.all_cycles(payload, self.cache(events)) if c["window_id"] == key]

        active, = gemini_cycles()
        self.assertEqual((active["start"], active["end"]), (reset - 7 * 86400, reset))
        self.assertEqual((active["tokens"], active["used_pct"]), (250, 7.037526))
        self.assertTrue(active["current"] and active["projection_available"])
        self.assertEqual(len(USAGE._load_quota_anchors()[key]), 2)

        self.now = reset + 120
        window.update(reset=reset + 7 * 86400, used_pct=0)
        new, old = gemini_cycles()
        self.assertEqual((new["start"], new["used_pct"], new["tokens"]), (reset, 0, 0))
        self.assertEqual((old["end"], old["tokens"], old["current"]), (reset, 250, False))

    def test_low_usage_live_window_with_confirmed_history_projects_immediately(self):
        payload = self.payload()
        window = payload["antigravity"]["windows"][0]
        reset = window["reset"]
        anchors = {}
        USAGE._record_quota_anchor(anchors, window["id"], reset - 7 * 86400, 80, self.now - 86400)
        # Simulate an existing unconfirmed row from an older installation.
        anchors[window["id"]].append(dict(reset=reset, first_seen=self.now - 120,
                                          last_seen=self.now - 120, max_used=0.5, window="week"))
        # A zero-usage anchor between cycles keeps the low new reading unconfirmed.
        USAGE._record_quota_anchor(anchors, window["id"], reset - 2 * 86400, 0, self.now - 86400)
        USAGE._save_quota_anchors(anchors)
        window["used_pct"] = 0.5
        cycle = self.cycles(payload, self.cache([self.event("new")]))[window["id"]]
        self.assertEqual((cycle["end"], cycle["used_pct"]), (reset, 0.5))
        self.assertTrue(cycle["projection_available"])

    def test_recent_cached_reading_is_labelled_and_never_overrides_a_new_window(self):
        payload = self.payload()
        quota = payload["antigravity"]
        window = quota["windows"][0]
        key = window["id"]
        cache = self.cache([self.event("one")])
        self.cycles(payload, cache)
        quota.update(stale=True, source="cache", updated=self.now - 300)
        cycle = self.cycles(payload, cache)[key]
        self.assertEqual((cycle["used_pct"], cycle.get("cached_reading_at")), (10, self.now - 300))
        self.assertFalse(cycle["projection_available"])
        quota["updated"] = self.now - USAGE._PROVIDER_QUOTA_FALLBACK_TTL - 1
        self.assertIsNone(self.cycles(payload, cache)[key]["used_pct"])
        self.now += 600
        quota.update(stale=False, source="antigravity-local", updated=self.now)
        old_reset = window["reset"]
        window.update(reset=old_reset + 600, used_pct=0)
        current = self.cycles(payload, cache)[key]
        self.assertEqual((current["end"], current["used_pct"]), (old_reset + 600, 0))
        self.now += 60
        quota.update(stale=True, source="cache", updated=self.now - 700)
        window.update(reset=old_reset, used_pct=10)
        current = self.cycles(payload, cache)[key]
        self.assertEqual(current["end"], old_reset + 600)
        self.assertIsNone(current["used_pct"])
        self.assertIsNone(current.get("cached_reading_at"))

    def test_reusing_one_sample_does_not_extend_its_observation(self):
        payload = self.payload()
        quota = payload["antigravity"]
        quota["updated"] = self.now - 120
        key = quota["windows"][0]["id"]
        USAGE._record_local_quota_readings(payload, self.now)
        self.cycles(payload, self.cache([]))
        anchor, = USAGE._load_quota_anchors()[key]
        self.assertEqual((anchor["first_seen"], anchor["last_seen"]), (quota["updated"], quota["updated"]))

    def test_same_deadline_refill_replays_history_and_preserves_exact_event_boundaries(self):
        payload = self.payload()
        quota = payload["antigravity"]
        quota.update(account="test", account_id="a" * 64, updated=self.now)
        window = quota["windows"][0]
        key, reset = window["id"], window["reset"]
        anchors = {}
        USAGE._record_quota_anchor(anchors, key, reset, 38.31, self.now - 3300)
        USAGE._save_quota_anchors(anchors)
        at = self.now - 1200
        series = [(at - 60, 61.69), (at, 99.87), (at + 60, 99.87), (at + 300, 99.32)]
        points = [{"timestamp": ts, "antigravityRemaining": {quota["account_id"] + ":" + key: value}}
                  for ts, value in reversed(series)]
        history = Path(USAGE._QUOTA_HISTORY_FILE)
        history.write_text(json.dumps({"version": 1, "points": points}))
        cache = self.cache([self.event("before", amount=300, offset=-1201),
                            self.event("exact", amount=200, offset=-1200),
                            self.event("recent", amount=100),
                            self.event("other", model="claude-opus-5-5", offset=-2200)])
        cycles = self.all_cycles(payload, cache)
        current, earlier = [c for c in cycles if c["window_id"] == key]
        self.assertEqual((current["start"], current["end"], current["tokens"]), (at, reset, 350))
        self.assertEqual((earlier["end"], earlier["tokens"], earlier["current"]), (at, 325, False))
        self.assertAlmostEqual(earlier["used_pct"], 38.31)
        self.assertEqual(current["used_pct"], 10)
        self.assertTrue(current["inferred_refill"] and current["projection_available"])
        self.assertTrue(current["approx"] and earlier["approx"])
        self.assertFalse(earlier["projection_available"])
        self.assertEqual([c["tokens"] for c in cycles if c["window_id"] != key], [125])
        history.unlink()
        with mock.patch.object(USAGE, "_load_quota_history_points", side_effect=AssertionError("replayed twice")):
            self.assertEqual(self.all_cycles(payload, {}), cycles)
        # Future peaks belong to the shorter, post-refill segment alone.
        self.now += 600
        quota["updated"] = self.now
        window["used_pct"] = 25
        self.all_cycles(payload, {})
        self.now = reset + 100
        quota["updated"] = self.now
        window.update(reset=reset + 7 * 86400, used_pct=0)
        new, past, old = [c for c in self.all_cycles(payload, {}) if c["window_id"] == key]
        self.assertEqual((new["start"], past["end"], past["used_pct"]), (reset, reset, 25))
        self.assertAlmostEqual(old["used_pct"], 38.31)
        self.assertEqual(old["tokens"] + past["tokens"] + new["tokens"], 675)

    def test_live_refill_needs_independent_readings_and_tracks_multiple_cuts(self):
        payload = self.payload()
        quota = payload["antigravity"]
        quota.update(account="A", account_id="a" * 64)
        window = quota["windows"][0]
        key = window["id"]
        def record(offset, value):
            window["used_pct"] = value
            quota["updated"] = self.now + offset
            USAGE._record_local_quota_readings(payload, self.now + offset)
        record(-3000, 39)
        record(-2700, 0.1)
        # Reusing one cached observation cannot confirm a refill.
        USAGE._record_local_quota_readings(payload, self.now - 2400)
        pending = self.cycles(payload, {})[key]
        self.assertFalse(pending["projection_available"])
        self.assertNotIn("inferred_refill", pending)
        record(-2400, 0.3)
        record(-1800, 25)
        record(-1200, 0.2)
        record(-900, 0.2)
        record(-1000, 90)  # A delayed result cannot raise the new segment's peak.
        record(0, 4)
        rows = [c for c in self.all_cycles(payload, {}) if c["window_id"] == key]
        self.assertEqual([c["start"] - self.now for c in rows], [-1200, -2700, -3600])
        self.assertEqual([c["used_pct"] for c in rows], [4, 25, 39])
        self.assertEqual([c["current"] for c in rows], [True, False, False])

    def test_sustained_overnight_refill_keeps_the_deadline_and_counts_only_post_refill_events(self):
        payload = self.payload()
        quota = payload["antigravity"]
        quota.update(account="A", account_id="a" * 64)
        window = quota["windows"][0]
        window["reset"] = self.now + 5 * 86400
        at = self.now - 5 * 3600
        def record(stamp, used):
            quota["updated"] = stamp
            window["used_pct"] = used
            USAGE._record_local_quota_readings(payload, stamp)
        record(at - 37000, 14.29)
        record(at - 36240, 14.10)
        record(at, 0)
        # The same successful probe can back several refreshes after wake.
        USAGE._record_local_quota_readings(payload, at + 100)
        record(at + 300, 0)
        self.assertNotIn("cuts", USAGE._load_quota_anchors()[window["id"]][0]["_refill"])
        record(at + 610, 0)
        record(at + 1200, 1.28)
        record(self.now, 2.74)
        cache = self.cache([self.event("overnight", amount=300, offset=at - self.now - 1),
                            self.event("first", amount=200, offset=at - self.now),
                            self.event("last", amount=100)])
        current, past = [c for c in self.all_cycles(payload, cache) if c["window_id"] == window["id"]]
        self.assertEqual((current["start"], current["end"], current["tokens"]), (at, window["reset"], 350))
        self.assertTrue(current["inferred_refill"] and current["projection_available"])
        self.assertEqual((past["end"], past["used_pct"], past["tokens"]), (at, 14.29, 325))
        self.assertEqual(current["used_pct"], 2.74)
        self.assertTrue(current["approx"] and past["approx"])

    def test_sleep_confirmation_timeout_matches_minute_history_despite_poll_jitter(self):
        # 06:02:03 -> 06:17:29 -> 06:22:36. A poll a few seconds late
        # should produce the same cut in the live collector and after restart.
        for second, third, expected in [(929, 1236, True), (960, 1260, False),
                                        (305, 1236, True), (305, 1260, False)]:
            for history in (False, True):
                with self.subTest(second=second, third=third, history=history):
                    state = {"scope": "a" * 64}
                    for offset, used in [(-36240, 14), (3, 0), (second, 0), (third, 1)]:
                        stamp = self.now + (offset // 60 * 60 if history else offset)
                        USAGE._observe_antigravity_week(state, stamp, used, minute_history=history)
                    self.assertEqual(bool(state.get("cuts")), expected)
                    self.assertNotIn("pending", state)

    def test_upgrade_repairs_missed_overnight_refill_once_even_with_the_same_cached_probe(self):
        payload = self.payload()
        quota = payload["antigravity"]
        quota.update(account="A", account_id="a" * 64, updated=self.now)
        key = quota["windows"][0]["id"]
        reset = self.now + 5 * 86400
        quota["windows"] = [dict(quota["windows"][0], used_pct=2.74, reset=reset)]
        at = self.now - 5 * 3600
        anchors = {}
        USAGE._record_quota_anchor(anchors, key, reset, 14.29, at - 42000)
        row = anchors[key][0]
        row.update(last_seen=self.now, _refill={"scope": quota["account_id"], "at": self.now,
                                               "used": 2.74, "peak": 14.29})
        USAGE._save_quota_anchors(anchors)
        # A brief wake recorded 06:02. The next full probe wasn't until 06:17.
        series = [(-40000, 85.71), (-36240, 85.90), (0, 100), (900, 100), (960, 100),
                  (1200, 98.72), (3600, 96.75), (7200, 97.26)]
        points = [{"timestamp": at + offset, "antigravityRemaining": {quota["account_id"] + ":" + key: v}}
                  for offset, v in reversed(series)]
        Path(USAGE._QUOTA_HISTORY_FILE).write_text(json.dumps({"version": 1, "points": points}))
        USAGE._record_local_quota_readings(payload, self.now)
        state = USAGE._load_quota_anchors()[key][0]["_refill"]
        self.assertEqual(len(state["cuts"]), 1)
        self.assertEqual(state["cuts"][0][0], at)
        self.assertAlmostEqual(state["cuts"][0][1], 14.29)
        self.assertAlmostEqual(state["peak"], 3.25)
        with mock.patch.object(USAGE, "_load_quota_history_points", side_effect=AssertionError("hot path")):
            USAGE._record_local_quota_readings(payload, self.now)
            current, past = self.all_cycles(payload, {})
        self.assertEqual((current["start"], past["end"]), (at, at))
        self.assertEqual(current["end"], reset)

    def test_upgrade_uses_final_probe_once_and_never_crosses_an_account_switch(self):
        payload = self.payload()
        quota = payload["antigravity"]
        scope = "a" * 64
        key = quota["windows"][0]["id"]
        reset = self.now + 5 * 86400
        quota.update(account="A", account_id=scope, updated=self.now,
                     windows=[{"id": key, "reset": reset, "used_pct": 1}])
        for switched in (False, True):
            with self.subTest(switched=switched):
                anchors = {}
                USAGE._record_quota_anchor(anchors, key, reset, 28, self.now - 45000)
                old_cut = [self.now - 44000, 28]
                anchors[key][0].update(last_seen=self.now, _refill={
                    "scope": scope, "at": self.now, "used": 1, "peak": 14, "cuts": [old_cut]})
                points = [{"timestamp": self.now + offset, "antigravityRemaining": {scope + ":" + key: value}}
                          for offset, value in [(-43000, 86), (-1200, 100), (-300, 100)]]
                if switched:
                    points.append({"timestamp": self.now - 4000,
                                   "antigravityRemaining": {"b" * 64 + ":" + key: 76}})
                with mock.patch.object(USAGE, "_load_quota_history_points", return_value=points):
                    USAGE._record_antigravity_weekly_readings(anchors, payload, self.now)
                state = anchors[key][0]["_refill"]
                expected = [old_cut] if switched else [old_cut, [self.now - 1200, 14]]
                self.assertEqual(state["cuts"], expected)
                self.assertNotIn("pending", state)

    def test_spikes_drift_gaps_and_account_switches_do_not_split_the_week(self):
        for name, values in [
                ("temporary", [(-900, 38, "a"), (-600, 0, "a"), (-300, 39, "a")]),
                ("drift", [(-900, 3, "a"), (-600, 1, "a"), (-300, 1.2, "a")]),
                ("partial", [(-900, 38, "a"), (-600, 15, "a"), (-300, 16, "a")]),
                ("offline", [(-3000, 38, "a"), (-600, 0, "a"), (-300, 1, "a")]),
                ("anonymous", [(-3000, 38, None), (-900, 0, None), (-600, 0, None), (-300, 0, None)]),
                ("rebound", [(-3000, 38, "a"), (-900, 0, "a"), (-600, 0, "a"), (-300, 38, "a")]),
                ("not-full", [(-3000, 38, "a"), (-900, 0.3, "a"), (-600, 0.4, "a"), (-300, 1, "a")]),
                ("other-account", [(-3000, 38, "a"), (-900, 0, "b"), (-600, 0, "b"), (-300, 0, "b")]),
                ("switch", [(-900, 38, "a"), (-600, 0, "b"), (-300, 1, "b")])]:
            with self.subTest(name=name):
                USAGE._save_quota_anchors({})
                payload = self.payload()
                quota = payload["antigravity"]
                window = quota["windows"][0]
                for offset, value, account in values:
                    quota.update(updated=self.now + offset, account=account, account_id=account * 64 if account else None)
                    window["used_pct"] = value
                    USAGE._record_local_quota_readings(payload, self.now + offset)
                only, = [c for c in self.all_cycles(payload, {}) if c["window_id"] == window["id"]]
                self.assertEqual(only["start"], self.now - 3600)
                self.assertTrue(only["projection_available"])
                self.assertNotIn("inferred_refill", only)

    def test_migration_never_joins_other_accounts_or_transient_cached_minute_samples(self):
        payload = self.payload()
        quota = payload["antigravity"]
        quota.update(account="A", account_id="a" * 64, updated=self.now)
        window = quota["windows"][0]
        key, reset = window["id"], window["reset"]
        anchors = {}
        USAGE._record_quota_anchor(anchors, key, reset, 38, self.now - 3000)
        USAGE._save_quota_anchors(anchors)
        samples = []
        for prefix in ("", "b" * 64 + ":", "a" * 64 + ":"):
            for offset, value in [(-1800, 62), (-1500, 100), (-1440, 100), (-1260, 100),
                                  (-1200, 60 if prefix.startswith("a") else 99), (60, 100), (360, 99)]:
                samples.append({"timestamp": self.now + offset, "antigravityRemaining": {prefix + key: value}})
        Path(USAGE._QUOTA_HISTORY_FILE).write_text(json.dumps({"version": 1, "points": samples}))
        only, = [c for c in self.all_cycles(payload, {}) if c["window_id"] == key]
        self.assertEqual(only["start"], self.now - 3600)
        self.assertNotIn("inferred_refill", only)

    def test_warm_retention_skips_rows_and_repairs_replaced_or_deleted_history(self):
        cache = self.cache([self.event("one")])

        def retain():
            USAGE._remember_antigravity_quota_usage(cache["gemini"], self.now, scan_cache=cache)

        retain()
        history = Path(USAGE._ANTIGRAVITY_QUOTA_USAGE_FILE)
        # A subsequent collector reads the checkpoint from its on-disk cache manifest.
        with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(self.tmp.name) / "scan.json")):
            USAGE._save_scan_cache(cache)
            cache, damaged = USAGE._read_scan_cache_file()
        self.assertFalse(damaged)
        cache["_dirty"] = False
        with mock.patch.object(USAGE.json, "load", side_effect=AssertionError("reread warm history")):
            retain()
        self.assertFalse(cache["_dirty"])

        # A concurrent writer retained another session. Keep that session during the next refresh.
        other = self.cache([self.event("two")], "two")["gemini"]
        next(iter(other.values()))["sid"] = "another-session"
        USAGE._remember_antigravity_quota_usage(other, self.now)
        retain()
        self.assertEqual(len(json.loads(history.read_bytes())["events"]), 2)
        for damage in (None, b"broken"):
            if damage is None:
                history.unlink()
            else:
                history.write_bytes(damage)
            retain()
            self.assertEqual(len(json.loads(history.read_bytes())["events"]), 1)

        entry = next(iter(cache["gemini"].values()))
        entry.update(sig="updated", mtime=3, events=[self.event("one", 300)])
        with mock.patch.object(USAGE.os, "replace", side_effect=OSError("write failed")):
            retain()
        retain()
        rows = USAGE._remember_antigravity_quota_usage({}, self.now)
        self.assertEqual([row[2] for row in rows.values()], [300])

    def test_delayed_snapshot_cannot_replace_a_newer_event_but_can_backfill_missing_ids(self):
        latest = self.cache([self.event("same", 200)], "latest")["gemini"]
        next(iter(latest.values()))["mtime"] = 2
        USAGE._remember_antigravity_quota_usage(latest, self.now)
        older = self.cache([self.event("same", 100), self.event("backfill", 300)], "older")["gemini"]
        rows = USAGE._remember_antigravity_quota_usage(older, self.now)
        self.assertEqual(sorted(row[2] for row in rows.values()), [200, 300])

    def test_newer_source_corrections_can_reduce_an_event_without_double_counting(self):
        original = self.cache([self.event("same", 200)], "original")["gemini"]
        USAGE._remember_antigravity_quota_usage(original, self.now)
        corrected = self.cache([self.event("same", 100)], "corrected")["gemini"]
        next(iter(corrected.values()))["mtime"] = 2
        rows = USAGE._remember_antigravity_quota_usage(corrected, self.now)
        self.assertEqual(len(rows), 1)
        self.assertEqual(next(iter(rows.values()))[2], 100)

    def test_deleted_v1_rows_with_identical_counters_stay_separate_until_identified(self):
        import hashlib
        path = Path(USAGE._ANTIGRAVITY_QUOTA_USAGE_FILE)
        event = dict(self.event("one"), response_id="shared")
        row = [self.now - 60, event["model"], 100, 20, 50, 5]
        keys = [hashlib.sha256((sid + ":one").encode()).hexdigest()[:32]
                for sid in ("ag-session", "temporarily-missing")]
        path.write_text(json.dumps({"version": 1, "sources": {}, "events": dict.fromkeys(keys, row)}))
        cache = self.cache([event])["gemini"]
        retained = USAGE._remember_antigravity_quota_usage(cache, self.now)
        self.assertEqual(len(retained), 2)
        cache["back.db"] = dict(next(iter(cache.values())), sid="temporarily-missing")
        self.assertEqual(len(USAGE._remember_antigravity_quota_usage(cache, self.now)), 1)

    def test_newer_history_format_is_not_overwritten(self):
        path = Path(USAGE._ANTIGRAVITY_QUOTA_USAGE_FILE)
        original = json.dumps({"version": 99, "events": {}, "sources": {}})
        path.write_text(original)
        meta = {}
        USAGE._remember_antigravity_quota_usage(self.cache([self.event("one")])["gemini"],
                                                self.now, out_meta=meta)
        self.assertTrue(meta["failed"])
        self.assertEqual(path.read_text(), original)

    def test_cycle_preview_from_old_scan_does_not_prevent_response_id_upgrade(self):
        cache = self.cache([self.event("one")])
        files = cache["gemini"]
        files["copy.db"] = dict(next(iter(files.values())), sid="copy")
        earlier = USAGE._remember_antigravity_quota_usage(files, self.now, scan_cache=cache)
        self.assertEqual(len(earlier), 2)
        for entry in files.values():
            entry.update(response_id_checked=True, events=[dict(self.event("one"), response_id="shared")])
        updated = USAGE._remember_antigravity_quota_usage(files, self.now, scan_cache=cache)
        self.assertEqual(len(updated), 1)

    def test_forked_sessions_with_same_response_id_count_once_in_cycles(self):
        shared_parent = dict(self.event("parent.db:0:0", 200), response_id="resp-shared")
        shared_child = dict(self.event("child.db:0:0", 200), response_id="resp-shared")
        child_only = dict(self.event("child.db:1:0", 300), response_id="resp-child")
        no_id_parent = self.event("parent.db:2:0", 50)
        no_id_child = self.event("child.db:2:0", 60)
        cache = {
            "gemini": {
                "/synthetic/conversations/parent.db": {
                    "sid": "parent", "rank": 3, "v": USAGE._GEMINI_PARSE_VERSION,
                    "sig": "p", "updated": "2027-01-15", "mtime": 1,
                    "events": [shared_parent, no_id_parent],
                },
                "/synthetic/conversations/child.db": {
                    "sid": "child", "rank": 3, "v": USAGE._GEMINI_PARSE_VERSION,
                    "sig": "c", "updated": "2027-01-15", "mtime": 2,
                    "events": [shared_child, child_only, no_id_child],
                },
            }
        }
        cycle = self.cycles(self.payload(), cache)["antigravity-gemini-weekly"]
        # Input: 200 (shared once) + 300 + 50 + 60 = 610; Output+Thoughts: 4 * 25 = 100 -> 710.
        self.assertEqual(cycle["tokens"], 710)


if __name__ == "__main__":
    unittest.main()
