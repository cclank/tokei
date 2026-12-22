"""A time-zone change must not create a second copy of a recorded response."""
import json
import os
import tempfile
import time
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from test_claude_dedup import assistant
from test_codex_limits import USAGE as U
from test_codex_reserve import _token_usage_record_line, _usage
from test_gemini_usage import gemini_message


@unittest.skipUnless(hasattr(time, "tzset"), "requires local time-zone switching")
class UsageTimezoneTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.addCleanup(time.tzset)
        env = patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        self.zone("America/Los_Angeles")
        for key, value in (
            ("_LEDGER_FILE", str(self.root / "ledger.json")),
            ("_SCAN_CACHE_FILE", str(self.root / "cache.json")),
            ("_LEDGER_TODAY_FLUSH_INTERVAL", 0),
            ("CLAUDE_DIR", str(self.root)),
            ("GEMINI_DIR", str(self.root)),
            ("GEMINI_DIRS", [str(self.root)]),
            ("_load_tokei_config", lambda: {}),
        ):
            mock = patch.object(U, key, value)
            mock.start()
            self.addCleanup(mock.stop)
        self.reset()
        self.addCleanup(self.reset)
        self.stamp = datetime(2025, 12, 2, 1, tzinfo=timezone.utc)

    @staticmethod
    def zone(name):
        os.environ["TZ"] = name
        time.tzset()

    @staticmethod
    def reset():
        U._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)

    def restart(self):
        U.ledger_flush()
        self.reset()

    def test_claude_across_date_line_with_missing_file_append_and_restart(self):
        path = self.root / "active.jsonl"
        archived = self.root / "archived.jsonl"
        record = assistant("a", 100, timestamp=self.stamp)
        path.write_text(json.dumps(record) + "\n")
        archived.write_text(json.dumps(assistant("b", 40, timestamp=self.stamp)) + "\n")
        def scan(cache):
            return U.scan_claude(U.range_bounds(), cache)["ranges"]["all"]

        cache = {}
        self.assertEqual(scan(cache)["in"], 140)
        self.restart()
        archived.unlink()
        self.zone("Asia/Hong_Kong")
        self.assertEqual(scan(cache)["in"], 140)
        self.restart()
        self.assertEqual(scan({})["in"], 140)
        self.assertEqual(set(U._load_ledger()["tools"]["claude"]), {"2025-12-01"})
        with path.open("a") as f:
            f.write(json.dumps(assistant("c", 13, timestamp=self.stamp)) + "\n")
        # A pruned legacy day can protect only the larger of its two totals.
        # Reintroducing the archived source must not create a second day.
        archived.write_text(json.dumps(assistant("b", 40, timestamp=self.stamp)) + "\n")
        self.assertEqual(scan(cache)["in"], 153)
        self.restart()
        self.zone("America/Los_Angeles")
        self.assertEqual(scan({})["in"], 153)

    def test_gemini_uses_the_original_day_after_cache_loss(self):
        path = self.root / "session-one.json"
        path.write_text(json.dumps({"sessionId": "one", "messages": [
            gemini_message("one", 100, self.stamp.isoformat())]}))
        for zone in ("Asia/Hong_Kong", "America/Los_Angeles", "Asia/Hong_Kong"):
            self.zone(zone)
            result = U.scan_gemini(U.range_bounds(), {})
            self.assertEqual(result["ranges"]["all"]["in"], 100)
            self.assertEqual(set(result["days"]), {"2025-12-02"})
            self.restart()

    def test_antigravity_db_uses_original_accounting_date_after_travel(self):
        stamp = int(self.stamp.timestamp())
        events = {"a": [stamp, "gemini-4-neon", 100, 40, 20, 4]}
        for zone in ("Asia/Hong_Kong", "America/Los_Angeles", "Asia/Hong_Kong"):
            self.zone(zone)
            U._observe_usage_zone()
            days = U._antigravity_retained_days(events, U.gemini_price)
            self.assertEqual(list(days), ["2025-12-02"])
            self.assertEqual(days["2025-12-02"]["hours"][9], 144)
            self.restart()

    def test_codex_full_reparse_and_hour_survive_zone_change(self):
        path = self.root / "rollout-one.jsonl"
        path.write_text(_token_usage_record_line(self.stamp.isoformat(), "r", _usage(100, 40, 8)) + "\n")
        for zone in ("America/Los_Angeles", "Asia/Hong_Kong"):
            self.zone(zone)
            with patch.object(U, "_codex_rollout_files", return_value=[str(path)]):
                row = U.scan_codex(U.range_bounds(), {}, local_only=True)["ranges"]["all"]
            self.assertEqual((row["in"], row["cached"], row["out"]), (100, 40, 8))
            days = U._load_ledger()["tools"]["codex"]
            self.assertEqual(set(days), {"2025-12-01"})
            self.assertEqual(days["2025-12-01"]["hours"][17], 108)
            self.restart()

    def test_new_activity_uses_new_zone_and_retains_the_prior_calendar(self):
        path = self.root / "session.jsonl"
        first = self.stamp
        second = first + timedelta(hours=2)
        path.write_text(json.dumps(assistant("a", 100, timestamp=first)) + "\n")

        def collect(when):
            with patch.object(U._time, "time", return_value=when.timestamp()):
                cache = {}
                total = U.scan_claude(U.range_bounds(), cache)["ranges"]["all"]["in"]
                self.restart()
                U._load_ledger()
                return total, cache

        self.assertEqual(collect(first + timedelta(minutes=5))[0], 100)
        self.zone("Asia/Hong_Kong")
        with path.open("a") as f:
            f.write(json.dumps(assistant("b", 35, timestamp=second)) + "\n")
        total, cache = collect(second + timedelta(minutes=5))
        self.assertEqual(total, 135)
        self.zone("America/Los_Angeles")
        total, cache = collect(second + timedelta(days=1))
        self.assertEqual(total, 135)
        days = U._load_ledger()["tools"]["claude"]
        self.assertEqual(days["2025-12-01"]["hours"][17], 100)
        self.assertEqual(days["2025-12-02"]["hours"][11], 35)
        events = U._quota_claude_events(cache)
        self.assertEqual(events, U._quota_claude_events({"claude": cache["claude"]}))
        tools = {"claude": days}
        devices = [(U._QUOTA_SELF_DEVICE, tools, None, U._quota_daily_from_tools(tools))]
        for lo, hi, expect in ((-1, 1, 100), (1, 3, 35), (-1, 3, 135)):
            start, end = (int((first + timedelta(hours=h)).timestamp()) for h in (lo, hi))
            got = U._quota_window_tokens(devices, "claude", "c", start, end, events)[0]
            self.assertEqual(got, expect)

    def test_full_quota_day_without_event_files_follows_the_saved_zone(self):
        self.zone("Asia/Hong_Kong")
        U._observe_usage_zone()
        self.restart()
        self.zone("America/Los_Angeles")
        U._observe_usage_zone()
        start = int(datetime(2025, 12, 1, 16, tzinfo=timezone.utc).timestamp())
        tools = {"claude": {"2025-12-02": {"in": 100, "hours": [0] * 22 + [100, 0], "cost": 0.01}}}
        daily = U._quota_daily_from_tools(tools)
        # Both devices have a 22:00 entry. Only the local device changed zones.
        devices = [(U._QUOTA_SELF_DEVICE, tools, None, daily), ("peer", tools, {}, daily)]
        tokens, per_device, _, cost = U._quota_window_tokens(
            devices, "claude", "c", start, start + 86400, None)
        self.assertEqual(tokens, 100)
        self.assertEqual(per_device, {U._QUOTA_SELF_DEVICE: 100, "peer": 0})
        self.assertAlmostEqual(cost, 0.01)

    def test_prior_dst_offset_and_cross_year(self):
        try:
            from zoneinfo import ZoneInfo
            ZoneInfo("America/New_York")
        except (ImportError, KeyError):
            self.skipTest("requires IANA time zone data")

        self.zone("America/New_York")
        U._observe_usage_zone()
        self.restart()
        self.zone("Pacific/Auckland")
        U._observe_usage_zone()
        for month, hour in ((1, 19), (7, 20)):
            ts = datetime(2025, month, 1, tzinfo=timezone.utc)
            local = U._usage_local_time(ts.timestamp())
            self.assertEqual(local.hour, hour)
            self.assertEqual(local.day, 31 if month == 1 else 30)

    def test_fractional_offset_survives_utc_placeholder(self):
        self.zone("Asia/Kathmandu")
        with patch.object(U, "_local_timezone_name", return_value="UTC"):
            U._observe_usage_zone()
            self.restart()
            self.zone("UTC")
            U._observe_usage_zone()
        local = U._usage_local_time(self.stamp.timestamp())
        self.assertEqual((local.hour, local.minute), (6, 45))

    def test_invalid_optional_calendar_does_not_hide_archived_data(self):
        original = {"v": 1, "tools": {"claude": {"2025-12-01": {"in": 45}}}}
        path = Path(U._LEDGER_FILE)
        for invalid in (1, {"zone": "invalid"}, {"past": [None]}, {"past": [["", 2, 4]]},
                        {"through": 10 ** 400, "zone": "UTC", "offset": 0, "past": []}):
            path.write_text(json.dumps(dict(original, _usage_calendar=invalid)))
            self.assertEqual(U._load_ledger_from_disk(), original)

    def test_device_time_zone_history_stays_out_of_sync(self):
        U._observe_usage_zone()
        U._load_ledger()["tools"]["claude"] = {"2025-12-01": {"in": 45}}
        with patch.object(U, "compute", return_value={}), \
             patch.object(U, "_load_quota_anchors", return_value={}), \
             patch.object(U, "_write_configured_sync_snapshot", return_value=True) as writer:
            self.assertEqual(U.write_sync_snapshot(), 0)
        snapshot = writer.call_args.args[0]["_ledger"]
        self.assertNotIn("_usage_calendar", snapshot)
        self.assertIn("_usage_calendar", U._load_ledger())
        self.assertEqual(snapshot["tools"]["claude"]["2025-12-01"]["in"], 45)
