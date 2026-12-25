"""Additional local session roots must not add copies, leak paths to sync or erase the ledger."""
from datetime import datetime
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

from test_codex_limits import USAGE as U


class LocalSessionDirectoriesTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.pi = self.home / ".pi" / "agent" / "sessions"
        self.other = self.home / "Agent [custom]" / "sessions"
        self.cache = {"v": U._SCAN_CACHE_VERSION}
        self.now = datetime.now().astimezone().replace(microsecond=0).isoformat()
        for patch in (
            mock.patch.multiple(U, HOME=str(self.home), _USER_DIR=str(self.home / ".tokei"),
                                PI_AGENT_DIR=str(self.pi.parent), PI_SESSION_DIR=str(self.pi),
                                OMP_SESSION_DIR=str(self.home / "omp"),
                                _LEDGER_FILE=str(self.home / "ledger.json"), _LEDGER_TODAY_FLUSH_INTERVAL=0),
            mock.patch.dict(os.environ, {"TOKEI_QODERCLI_DIR": str(self.home / "qoder"),
                                         "TOKEI_QODERCLI_CN_DIR": str(self.home / "qoder-cn")}),
            mock.patch.dict(U._LEDGER_CACHE, data=None, dirty=False, urgent=False),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        Path(U._USER_DIR).mkdir()
        self.set_config()

    def set_config(self, **config):
        Path(U._USER_DIR, "config.json").write_text(json.dumps(config), encoding="utf-8")

    def write(self, path, rows):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")

    def pi_rows(self, sid="a", output=3):
        return [{"type": "session", "id": sid},
                {"type": "message", "timestamp": self.now, "message": {
                    "role": "assistant", "model": "fixture",
                    "usage": {"input": 10, "output": output}}}]

    def scan_pi(self):
        return U.token_total(U.scan_pi(U.range_bounds(), self.cache)["ranges"]["all"])

    def test_pi_counts_additions_once_across_card_dashboard_wrapped_and_restarts(self):
        main = self.pi / "project" / "a.jsonl"
        self.write(main, self.pi_rows())
        self.write(self.other / "b.jsonl", self.pi_rows("b", 5))
        self.write(self.other / "copy.jsonl", self.pi_rows())
        self.assertEqual(self.scan_pi(), 13)
        self.set_config(pi_session_dirs=["~/Agent [custom]/sessions", str(self.other),
                                         str(self.pi / "project")])
        self.assertEqual(self.scan_pi(), 28)
        with mock.patch.object(U, "_pi_same_prefix", side_effect=AssertionError("warm read")):
            self.assertEqual(self.scan_pi(), 28)
        # A growing live log and an archived prefix still represent one session.
        self.write(main, self.pi_rows() + self.pi_rows("a", 7)[1:])
        self.assertEqual(self.scan_pi(), 45)
        daily = U.build_daily_costs("1d", refresh=False, _cache=self.cache)
        wrapped = U.build_wrapped("1d", refresh=False, _cache=self.cache)
        self.assertEqual((daily["daily"][0]["tokens"], wrapped["total_tokens"]), (45, 45))
        self.assertNotIn(str(self.other), json.dumps(daily))
        # Remove the extra directory from settings. Do not delete the original or its ledger.
        self.set_config()
        self.assertEqual(self.scan_pi(), 45)
        self.assertTrue((self.other / "b.jsonl").exists())
        self.set_config(pi_session_dirs=[str(self.other)])
        self.cache = {"v": U._SCAN_CACHE_VERSION}
        self.assertEqual(self.scan_pi(), 45)

    def test_distinct_pi_shards_and_malformed_custom_records(self):
        self.set_config(pi_session_dirs=[str(self.other)])
        self.write(self.pi / "main.jsonl", self.pi_rows("shared", 3))
        self.write(self.other / "part.jsonl", [
            None, ["usage"], {"type": "message", "message": ["usage"]},
            {"type": "message", "timestamp": self.now,
             "message": {"role": "assistant", "usage": {"output": "unknown"}}},
            *self.pi_rows("shared", 4)])
        self.assertEqual(self.scan_pi(), 27)

    def test_ignores_invalid_and_overbroad_roots_and_linked_logs(self):
        outside = self.home / "other"
        self.write(outside / "private.jsonl", self.pi_rows())
        self.other.mkdir(parents=True)
        self.set_config(pi_session_dirs=[None, {}, "relative", "~", str(self.home), str(self.home.parent),
                                         str(self.home.anchor), "bad\x00name"])
        self.assertEqual(U._extra_session_dirs("pi"), [])
        self.set_config(pi_session_dirs=str(outside))
        self.assertEqual(U._extra_session_dirs("pi"), [])
        self.set_config(pi_session_dirs=[str(self.other)])
        try:
            (self.other / "d").symlink_to(outside, target_is_directory=True)
            (self.other / "l.jsonl").symlink_to(outside / "private.jsonl")
        except OSError:
            self.skipTest("creating symlinks is not allowed")
        if hasattr(os, "mkfifo"):
            os.mkfifo(self.other / "pipe.jsonl")
        self.assertEqual(list(U._session_jsonl_paths([str(self.other)])), [])
        self.assertEqual(self.scan_pi(), 0)

    def test_qoder_alias_keeps_its_cache_key_after_canonical_comparison(self):
        alias = self.home / "qoder"
        self.write(self.other / "p" / "session.jsonl", [{
            "type": "assistant", "timestamp": self.now,
            "message": {"usage": {"request_id": "one", "output_tokens": 100}}}])
        try:
            alias.symlink_to(self.other, target_is_directory=True)
        except OSError:
            self.skipTest("creating symlinks is not allowed")
        self.set_config(qodercli_session_dirs=[str(self.other)])
        result = U.scan_qodercli(U.range_bounds(), self.cache)["ranges"]["all"]
        self.assertEqual((U.token_total(result), result["sessions"]), (100, 1))
        paths = [p for p in self.cache["qodercli"] if not p.startswith("_")]
        self.assertEqual(paths, [str(alias / "p" / "session.jsonl")])

    def test_an_ambiguous_custom_qoder_root_is_not_counted_twice(self):
        self.set_config(qodercli_session_dirs=[str(self.other)],
                        qodercli_cn_session_dirs=[str(self.other / "projects")])
        self.write(self.other / "projects" / "p" / "log.jsonl", [
            {"type": "assistant", "timestamp": self.now, "message": {
                "usage": {"request_id": "one", "output_tokens": 100}}}])
        for tool in ("qodercli", "qodercli_cn"):
            result = U.scan_qodercli(U.range_bounds(), self.cache, tool)["ranges"]["all"]
            self.assertEqual(U.token_total(result), 0)

    def test_mac_card_aliases_stay_out_of_sync_and_sharing(self):
        src = Path(__file__).resolve().parents[1] / "Tokei" / "Sources" / "Tokei"
        panel = (src / "PanelView.swift").read_text(encoding="utf-8")
        settings = (src / "SessionDirectorySettings.swift").read_text(encoding="utf-8")
        for tool in ("pi", "qodercli", "qodercli_cn"):
            self.assertIn(f'sessionNames.title(for: "{tool}"', panel)
        for key in ("piCardAlias", "qoderCliCardAlias", "qoderCliCNCardAlias"):
            self.assertIn(f'@AppStorage("{key}")', settings)
        for file in ("UsageSummaryBuilder.swift", "UsageShareImage.swift", "SyncManager.swift"):
            self.assertNotRegex((src / file).read_text(encoding="utf-8"), r"CardAlias|LocalSessionCardNames")

    def test_qoder_cn_keeps_its_own_requests_including_subagents(self):
        def reply(rid):
            return {"type": "assistant", "timestamp": self.now,
                    "message": {"model": "fixture", "usage": {
                        "request_id": rid, "input_tokens": 100, "output_tokens": 8,
                        "cache_read_input_tokens": 30, "credits": 1.5}}}
        self.set_config(qodercli_cn_session_dirs=[str(self.other), str(self.other / "projects")])
        self.write(self.other / "projects" / "p" / "log.jsonl", [[], reply("first")])
        self.write(self.other / "projects" / "p" / "log" / "subagents" / "child.jsonl",
                   [reply("first"), reply("child")])
        self.write(self.home / "qoder-cn" / "p" / "log.jsonl", [reply("first")])
        for _ in range(2):
            res = U.scan_qodercli(U.range_bounds(), self.cache, "qodercli_cn")["ranges"]["all"]
            self.assertEqual((U.token_total(res), res["usage_calls"], res["credits"]), (216, 2, 3))
            self.assertEqual(U.token_total(U.scan_qodercli(U.range_bounds(), self.cache)["ranges"]["all"]), 0)
        self.set_config()
        res = U.scan_qodercli(U.range_bounds(), self.cache, "qodercli_cn")["ranges"]["all"]
        self.assertEqual(U.token_total(res), 216)
