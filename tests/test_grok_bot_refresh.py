"""Exercise the macOS collector with an inert legacy helper, no credentials or network."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import datetime
from unittest import mock

try:
    from .test_codex_limits import USAGE as u
except ImportError:
    from test_codex_limits import USAGE as u


@unittest.skipUnless(sys.platform == "darwin", "macOS Grok Bot collector")
class GrokBotMeterRefreshTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.grant = self.root / "consent"
        self.grant.write_bytes(b"historical grant")
        self.original = self.grant.stat()
        self.cache = self.root / "quota.json"
        self.runs = self.root / "runs"
        self.now = int(time.time())
        self.script = self.root / "old helper"
        self.script.write_text("""#!/bin/sh
set -eu
cd "$(dirname "$0")"
test -f "$TOKEI_GROK_BOT_AUTH_MARKER"
test "$TOKEI_GROK_BOT_AUTH_MARKER" != "$PWD/consent"
printf '%s\\n' "$*" >>runs
case "$1" in
  --grok-bot-data-json) cat data ;;
  --grok-bot-quota-json)
    test "$#" = 1
    test -f meter || { rm -f "$TOKEI_GROK_BOT_AUTH_MARKER"; exit 2; }
    cat meter ;;
  *) exit 99 ;;
esac
""")
        self.script.chmod(0o700)
        self.partial = {
            "quotaFetched": False, "usageFetched": True, "updated": self.now,
            "usageStartDate": str(int(datetime.now().replace(hour=0, minute=0, second=0,
                                                             microsecond=0).timestamp()) * 1000),
            "totalUsageEventsCount": 2,
            "usageEventsDisplay": [{"timestamp": str(self.now * 1000), "model": "test",
                                    "tokenUsage": {"inputTokens": 42}}],
        }
        (self.root / "data").write_text(json.dumps(self.partial))
        self.account = "a" * 64
        for patch in (
            mock.patch.object(u, "PROVIDER_QUOTA_CACHE", str(self.cache)),
            mock.patch.object(u, "GROK_BOT_AUTH_MARKER", str(self.grant)),
            mock.patch.object(u, "_grok_bot_active_account_id", side_effect=lambda: self.account),
            mock.patch.dict(os.environ, {"TOKEI_GROK_BOT_HELPER": str(self.script),
                                        "TOKEI_ZED_ACCESS_TOKEN": "fixture", "SUB2API_API_KEY": "fixture",
                                        "TOKEI_GROK_BOT_QUOTA": "1", "TOKEI_GROK_BOT_HELPER_BLOCKED": "0"}),
            mock.patch.object(u, "_cursor_session", side_effect=AssertionError("unexpected account lookup")),
        ):
            patch.start()
            self.addCleanup(patch.stop)
        self.marker = u._grok_bot_native_marker()
        self.result, self.state = map(Path, u._grok_bot_helper_files())
        self.processes = []
        popen = subprocess.Popen

        def spawn(*args, **kw):
            self.assertNotIn("TOKEI_ZED_ACCESS_TOKEN", kw["env"])
            self.assertNotIn("SUB2API_API_KEY", kw["env"])
            child = popen(*args, **kw)
            self.processes.append(child)
            return child

        patch = mock.patch.object(u.subprocess, "Popen", side_effect=spawn)
        patch.start()
        self.addCleanup(patch.stop)

    def tearDown(self):
        for child in self.processes:
            child.wait(timeout=5)
        self.assertEqual(list(self.root.glob(".grok-bot-consent-*")), [])
        if self.grant.exists():
            self.assertEqual(self.grant.read_bytes(), b"historical grant")
            self.assertEqual(self.original.st_mtime_ns, self.grant.stat().st_mtime_ns)
            self.assertEqual(self.original.st_ino, self.grant.stat().st_ino)

    def seed(self, age=210):
        old = u._normalize_grok_bot_quota({"usagePercent": 35}, updated=self.now - age - 12)
        u._save_provider_quota_cache("grok_bot", self.marker, old, fetched_at=self.now - age)
        return old

    def partial_result(self):
        self.state.write_text(json.dumps({"marker": self.marker, "started": self.now - 10}))
        self.result.write_text(json.dumps(self.partial))

    def test_retry_only_meter_once_and_preserve_usage_and_timestamps(self):
        old = self.seed()
        (self.root / "meter").write_text('{"usagePercent": 58}')
        with mock.patch.object(u._time, "sleep", side_effect=AssertionError("blocking a warm scan")):
            self.assertEqual(u.fetch_grok_bot_quota(), old)
        self.assertEqual(self.processes[0].wait(timeout=5), 0)
        stale = u.fetch_grok_bot_quota()
        self.assertTrue(stale["stale"])
        self.assertEqual(stale["updated"], old["updated"])
        self.assertEqual(stale["usage"]["ranges"]["today"]["tokens"], 42)
        self.assertEqual(stale["usage_fetch"]["status"], "partial")
        self.assertEqual(json.loads(self.cache.read_text())["providers"]["grok_bot"]["fetched_at"],
                         self.now - 210)
        self.assertEqual(self.processes[1].wait(timeout=5), 0)
        self.assertEqual(self.runs.read_text().splitlines(), ["--grok-bot-data-json", "--grok-bot-quota-json"])
        os.utime(self.result, (self.now - 18, self.now - 18))
        with mock.patch.object(u, "_grok_bot_merge_events", side_effect=AssertionError("events replayed")):
            fresh = u.fetch_grok_bot_quota()
        self.assertFalse(fresh["stale"])
        self.assertEqual(fresh["windows"][0]["used_pct"], 58)
        self.assertEqual(fresh["updated"], self.now - 18)
        self.assertEqual(fresh["usage"], stale["usage"])
        self.assertEqual(fresh["usage_fetch"], stale["usage_fetch"])
        self.assertEqual(u.fetch_grok_bot_quota(), fresh)
        self.assertEqual(len(self.processes), 2)
        self.assertFalse(self.result.exists())
        self.assertTrue(self.grant.is_file())

    def test_retry_timeout_backs_off_without_refreshing_old_quota_or_consent(self):
        old = self.seed(age=490)
        self.partial_result()
        first = u.fetch_grok_bot_quota()
        self.assertEqual(self.processes[0].wait(timeout=5), 2)
        for _ in range(5):
            self.assertEqual(u.fetch_grok_bot_quota(), first)
        self.assertTrue(first["stale"])
        self.assertEqual(first["updated"], old["updated"])
        self.assertEqual(self.runs.read_text().splitlines(), ["--grok-bot-quota-json"])
        self.assertTrue(self.grant.exists())
        state = json.loads(self.state.read_text())
        state["started"] = self.now - u._PROVIDER_QUOTA_TTL
        self.state.write_text(json.dumps(state))
        with mock.patch.object(u._time, "sleep", side_effect=AssertionError("blocking stale scan")):
            u.fetch_grok_bot_quota()
        self.assertEqual(self.processes[1].wait(timeout=5), 0)
        self.assertTrue(self.runs.read_text().splitlines()[-1].startswith("--grok-bot-data-json"))

    def test_retry_on_cold_start_does_not_wait_for_usage_only_cache_expiry(self):
        self.partial_result()
        (self.root / "meter").write_text('{"usagePercent": 0}')
        self.assertFalse(u.fetch_grok_bot_quota()["available"])
        self.assertEqual(self.processes[0].wait(timeout=5), 0)
        actual = u.fetch_grok_bot_quota()
        self.assertTrue(actual["available"])
        self.assertEqual(actual["windows"][0]["used_pct"], 0)
        self.assertEqual(actual["usage"]["ranges"]["today"]["tokens"], 42)

    def test_no_retry_for_success_or_explicitly_empty_meter(self):
        for meter in ({"usagePercent": 0}, {"hasNonZeroIncludedLimit": False}):
            self.partial_result()
            self.result.write_text(json.dumps(dict(self.partial, quotaFetched=True, sandUsage=meter)))
            u.fetch_grok_bot_quota()
            self.assertFalse(self.processes)

    def test_no_retry_after_consent_change_or_disable(self):
        for env in ({"TOKEI_GROK_BOT_HELPER_BLOCKED": "1"}, {"TOKEI_GROK_BOT_QUOTA": "0"}):
            with mock.patch.dict(os.environ, env):
                self.assertEqual(u._grok_bot_helper_start(self.marker, quota_only=True), (False, False))
        self.account = "b" * 64
        self.assertEqual(u._grok_bot_helper_start(self.marker, quota_only=True), (False, False))
        self.account = "a" * 64
        self.grant.unlink()
        self.assertEqual(u._grok_bot_helper_start(self.marker, quota_only=True), (False, False))
        self.assertFalse(self.processes)
        self.assertFalse(self.grant.exists())

    def test_old_account_response_cannot_replace_new_account_meter(self):
        self.seed()
        self.partial_result()
        (self.root / "meter").write_text('{"usagePercent": 87}')
        u.fetch_grok_bot_quota()
        self.assertEqual(self.processes[0].wait(timeout=5), 0)
        self.account = "c" * 64
        self.marker = u._grok_bot_native_marker()
        other = self.seed(age=2)
        self.assertEqual(u.fetch_grok_bot_quota(), other)
        self.assertFalse(self.result.exists())
        self.assertEqual(len(self.processes), 1)


    def test_corrupt_or_expired_retry_cannot_reset_freshness(self):
        old = self.seed(age=500)
        for response, age in (("{}", 0), ("not JSON", 0), ('{"usagePercent":96}', 7200)):
            self.result.write_text(response)
            os.utime(self.result, (self.now - age, self.now - age))
            self.state.write_text(json.dumps({"marker": self.marker, "mode": "quota", "started": self.now}))
            result = u.fetch_grok_bot_quota()
            self.assertTrue(result["stale"])
            self.assertEqual(result["updated"], old["updated"])
            self.assertEqual(result["windows"], old["windows"])
            self.assertFalse(self.result.exists())
        self.assertFalse(self.processes)

    def test_explicit_no_limit_on_retry_drops_old_meter_but_keeps_usage(self):
        self.seed()
        self.partial_result()
        (self.root / "meter").write_text('{"hasNonZeroIncludedLimit": false}')
        first = u.fetch_grok_bot_quota()
        self.assertEqual(self.processes[0].wait(timeout=5), 0)
        second = u.fetch_grok_bot_quota()
        self.assertFalse(second["available"])
        self.assertEqual(second["windows"], [])
        self.assertEqual(second["usage"], first["usage"])
        self.assertEqual(u.fetch_grok_bot_quota(), second)
        self.assertEqual(len(self.processes), 1)

    def test_no_events_still_allow_recovery_when_authenticated(self):
        old = self.seed()
        self.partial["usageEventsDisplay"] = []
        self.partial_result()
        (self.root / "meter").write_text('{"usagePercent": 12}')
        stale = u.fetch_grok_bot_quota()
        self.assertEqual(stale["updated"], old["updated"])
        self.assertTrue(stale["stale"])
        self.assertEqual(self.processes[0].wait(timeout=5), 0)
        self.assertEqual(u.fetch_grok_bot_quota()["windows"][0]["used_pct"], 12)

    def test_no_extra_fetch_if_full_helper_failed_before_event_reply(self):
        old = self.seed()
        self.state.write_text(json.dumps({"marker": self.marker, "started": self.now - 12, "pid": 42}))
        with mock.patch.object(u, "_grok_bot_helper_running", return_value=False):
            for _ in range(3):
                result = u.fetch_grok_bot_quota()
                self.assertTrue(result["stale"])
                self.assertEqual(result["updated"], old["updated"])
        self.assertFalse(self.processes)
        self.assertEqual(u._provider_quota_recent_attempt_result("grok_bot", self.marker, 300), "failed")

    def test_foreign_pending_job_is_not_relabelled_or_overlapped(self):
        self.state.write_text(json.dumps({"marker": "previous", "pid": 42, "started": self.now}))
        with mock.patch.object(u, "_grok_bot_helper_running", return_value=True):
            self.assertEqual(u._grok_bot_helper_start(self.marker), (True, False))
        self.assertFalse(self.processes)
        self.assertEqual(json.loads(self.state.read_text())["marker"], "previous")
