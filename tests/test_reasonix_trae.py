"""Synthetic Reasonix stats and TRAE Code CLI v2 rollouts, no account access."""
import json
import os
from datetime import datetime, timedelta
from pathlib import Path
import tempfile
import unittest
from unittest import mock

from test_codex_limits import USAGE as U


class LocalUsageLogTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.now = datetime.now().astimezone().replace(hour=12, minute=0)
        self.key = self.now.date().isoformat()
        self.stats = self.home / "reasonix" / "stats" / (self.key + ".jsonl")
        self.session = self.home / ".trae" / "cli" / "sessions" / self.now.strftime("%Y/%m/%d") / (
            "rollout-2026-10-22T10-12-36-12345678-aaaa-bbbb-cccc-111111111111.jsonl")
        self.cache = {"v": U._SCAN_CACHE_VERSION}
        for patch in (
            mock.patch.object(U, "HOME", str(self.home)),
            mock.patch.object(U, "_LEDGER_FILE", str(self.home / "ledger.json")),
            mock.patch.object(U, "_LEDGER_CACHE", {"data": None, "dirty": False, "urgent": False}),
            mock.patch.dict(os.environ, {"TRAECLI_HOME": "", "REASONIX_STATE_HOME": str(self.stats.parents[1]),
                                         "REASONIX_HOME": str(self.home / "other")}),
        ):
            patch.start()
            self.addCleanup(patch.stop)

    def write(self, file, *rows):
        file.parent.mkdir(parents=True, exist_ok=True)
        with file.open("a", encoding="utf-8") as f:
            for row in rows:
                f.write((row if isinstance(row, str) else json.dumps(row)) + "\n")

    def reason(self, **kwargs):
        return dict({"ts": self.now.isoformat(), "model": "private-route/deepseek-v4-flash",
                     "source": "cli", "prompt": 100, "completion": 20, "cache_hit": 60,
                     "cache_miss": 40, "cache_write": 10, "cache_write_billed": 12.5,
                     "reasoning": 5, "requests": 2, "estimated": False, "total": 120}, **kwargs)

    def rollout(self, watermark=1348536, when=None, model="Kimi-K2.7-Code", **changes):
        last = dict({"input_tokens": 60329, "cached_input_tokens": 59648, "output_tokens": 121,
                     "cache_creation_input_tokens": 0, "reasoning_output_tokens": 9,
                     "total_tokens": 60450}, **changes)
        return {"timestamp": (when or self.now).isoformat(), "type": "event_msg", "payload": {
            "type": "token_count", "context": {"model": model, "modelProviderId": "trae"},
            "info": {"last_token_usage": last, "total_token_usage": {"total_tokens": watermark}}}}

    def scan(self, tool):
        return U._scan_usage_logs(tool, U.range_bounds(), self.cache)["ranges"]

    def test_reasonix_cache_write_and_reasoning_are_subsets_no_fake_sessions(self):
        self.write(self.stats, self.reason(), self.reason(turn=True), self.reason(estimated=True),
                   self.reason(prompt=True), self.reason(cache_hit=91), self.reason(completion=-1),
                   self.reason(total=121), self.reason(ts="invalid"), self.reason(reasoning=21),
                   self.reason(requests="5"), self.reason(cache_write=5.5), self.reason(ts=None),
                   {"turn": True}, [], "{truncated")
        b = self.scan("reasonix")["today"]
        self.assertEqual([b[k] for k in ("in", "out", "cr", "cw", "reason")], [30, 15, 60, 10, 5])
        self.assertEqual(U.token_total(b), 120)
        self.assertEqual(b["sessions"], set())
        self.assertEqual(b["models"]["deepseek-v4-flash"]["requests"], 2)
        self.assertGreater(b["cost"], 0)
        self.assertNotIn("private-route", json.dumps(self.cache))

    def test_legacy_reasonix_and_alternate_folder_do_not_double_count(self):
        old = self.reason()
        for name in ("estimated", "requests", "cache_write", "cache_write_billed"):
            old.pop(name)
        self.write(self.stats, old)
        self.write(self.home / "other" / "stats" / self.stats.name, old, old)
        self.write(self.stats.parent / "other.jsonl", old)
        self.assertEqual(U.token_total(self.scan("reasonix")["all"]), 120)
        with mock.patch.dict(os.environ, {"REASONIX_STATE_HOME": ""}):
            self.assertEqual(list(U._usage_log_directories("reasonix")), [str(self.home / "other" / "stats")])

    def test_trae_counts_last_usage_once_not_the_initial_cumulative_snapshot(self):
        only_total = self.rollout()
        del only_total["payload"]["info"]["last_token_usage"]
        bad = self.rollout()
        bad["timestamp"] = "not a time"
        self.write(self.session, only_total, bad, self.rollout(), self.rollout(when=self.now + timedelta(seconds=3)),
                   self.rollout(watermark=1450000, input_tokens=-1),
                   self.rollout(watermark=1550000, cached_input_tokens=90000),
                   self.rollout(watermark=1650000, reasoning_output_tokens=500),
                   {"type": "response_item", "message": "DO-NOT-SAVE", "payload": self.rollout()["payload"]})
        b = self.scan("trae_cli")["today"]
        self.assertEqual(U.token_total(b), 60450)
        self.assertEqual([b[k] for k in ("in", "out", "cr", "cw", "reason")], [681, 112, 59648, 0, 9])
        self.assertEqual(len(b["sessions"]), 1)
        self.assertEqual(list(b["models"]), ["Kimi-K2.7-Code"])
        self.assertNotIn("DO-NOT-SAVE", json.dumps(self.cache))
        self.assertNotIn("12345678-aaaa", json.dumps(self.cache))
        self.assertNotIn("codex", self.cache)

    def test_copied_archived_rollout_and_log_cleanup_preserve_two_days(self):
        yesterday = self.now - timedelta(days=1)
        self.write(self.session, self.rollout(60450, yesterday), self.rollout(120900))
        archive = self.home / ".trae" / "cli" / "archived_sessions" / self.session.name
        self.write(archive, self.rollout(60450, yesterday))
        self.assertEqual(U.token_total(self.scan("trae_cli")["all"]), 120900)
        self.write(archive, self.rollout(120900))
        self.session.unlink()
        self.assertEqual(U.token_total(self.scan("trae_cli")["all"]), 120900)
        U.ledger_flush()
        U._LEDGER_CACHE["data"] = None
        archive.unlink()
        merged = self.scan("trae_cli")
        self.assertEqual(U.token_total(merged["today"]), 60450)
        self.assertEqual(U.token_total(merged["all"]), 120900)
        self.assertEqual(len(merged["all"]["sessions"]), 1)

    def test_trae_private_runtime_override_is_exclusive_and_keeps_archives(self):
        root = self.home / "custom CLI"
        self.write(self.session, self.rollout(90000))
        self.write(root / "sessions" / "rollout-other.jsonl", self.rollout())
        self.write(root / "archived_sessions" / "rollout-old.jsonl", self.rollout())
        self.write(root / "logs" / "rollout-not-a-session.jsonl", self.rollout())
        with mock.patch.dict(os.environ, {"TRAECLI_HOME": str(root), "TRAECLI_PERSONAL_ACCESS_TOKEN": "private"}):
            self.assertEqual(U.token_total(self.scan("trae_cli")["today"]), 120900)
            self.assertNotIn("private", json.dumps(self.cache))
            self.assertNotIn("custom CLI", json.dumps(self.cache))
        with mock.patch.dict(os.environ, {"TRAECLI_HOME": "~/custom CLI"}):
            self.assertEqual(U.token_total(self.scan("trae_cli")["today"]), 120900)

    def test_trae_rejects_remote_relative_and_codex_roots(self):
        root = self.home / "custom-codex"
        for invalid in ("../repo", "//server/share", r"\\server\share", "~//remote", "~/C:/other",
                        str(self.home / ".codex"),
                        str(root), str(self.home / "other" / ".." / "data"), os.path.abspath(os.sep)):
            with self.subTest(path=invalid), mock.patch.dict(os.environ, {
                    "TRAECLI_HOME": invalid, "TOKEI_CODEX_DIR": str(root / "sessions")}), \
                    mock.patch.object(os, "scandir", side_effect=AssertionError):
                self.assertEqual(U._usage_log_files("trae_cli"), {})

    @unittest.skipIf(os.name == "nt", "symlink fixture")
    def test_custom_cli_does_not_follow_indirect_links_to_another_collector(self):
        target = self.home / "real"
        self.write(target / "nested" / "cli" / "sessions" / "rollout-cross.jsonl", self.rollout())
        (self.home / "alias").symlink_to(target, target_is_directory=True)
        with mock.patch.dict(os.environ, {"TRAECLI_HOME": "~/alias/nested/cli"}), \
                mock.patch.object(os, "scandir", side_effect=AssertionError):
            self.assertFalse(U._usage_log_files("trae_cli"))

    def test_warm_refresh_skips_unchanged_files_and_updates_dashboard_and_review(self):
        self.write(self.session, self.rollout())
        self.write(self.stats, self.reason())
        for tool in ("reasonix", "trae_cli"):
            self.scan(tool)
        with mock.patch.object(U, "_read_usage_log", side_effect=AssertionError("unexpected rescan")):
            for tool in ("reasonix", "trae_cli"):
                self.scan(tool)
        self.write(self.stats, self.reason(ts=(self.now - timedelta(seconds=1)).isoformat()))
        self.assertEqual(U.token_total(self.scan("reasonix")["today"]), 240)
        for remove in (False, True):
            if remove:
                self.stats.unlink()
                self.session.unlink()
                self.scan("reasonix")
                self.scan("trae_cli")
            daily = U.build_daily_costs("30d", refresh=False, _cache=self.cache, _codex_days=({}, {}))
            wrapped = U.build_wrapped("30d", refresh=False, _cache=self.cache)
            self.assertEqual(daily["daily"][-1]["tokens"], 60690)
            self.assertEqual(wrapped["total_tokens"], 60690)
            self.assertEqual(sum(wrapped["hours"]), 60690)
            self.assertEqual({m["tool"] for m in daily["models"]}, {"reasonix", "trae_cli"})

    def test_bounded_lines_missing_cumulative_and_sensitive_labels(self):
        one = self.rollout(watermark=None, model="https://example.invalid/sensitive")
        self.write(self.session, "x" * (1024 * 1024), one, one, "{", {"type": "other"})
        b = self.scan("trae_cli")["today"]
        self.assertEqual(U.token_total(b), 60450)
        self.assertEqual(list(b["models"]), ["unknown"])
        self.assertEqual(b["cost"], 0)
        self.assertNotIn("sensitive", json.dumps(self.cache))

    def test_no_data_has_no_side_effects(self):
        for tool in ("reasonix", "trae_cli"):
            self.assertEqual(U.token_total(self.scan(tool)["all"]), 0)
            self.assertNotIn(tool, self.cache)
        self.assertFalse(U._LEDGER_CACHE["dirty"])

    @unittest.skipIf(os.name == "nt", "symlink and FIFO fixture")
    def test_links_and_pipes_are_ignored(self):
        other = self.home / "outside"
        self.write(other, self.reason())
        self.stats.parent.mkdir(parents=True)
        self.stats.symlink_to(other)
        os.mkfifo(self.stats.parent / "2026-12-01.jsonl" if self.key != "2026-12-01"
                  else self.stats.parent / "2026-12-02.jsonl")
        self.assertFalse(U._usage_log_files("reasonix"))
        directory = self.home / ".trae" / "cli"
        directory.mkdir(parents=True)
        self.write(self.home / self.session.name, self.rollout())
        (directory / "sessions").symlink_to(self.home, target_is_directory=True)
        self.assertFalse(U._usage_log_files("trae_cli"))
