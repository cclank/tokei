import csv
import io
import json
import os
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


class GrokBotTests(unittest.TestCase):
    def _write_blob(self, path, value):
        path.write_text(json.dumps({"schemaVersion": 1, "value": value}), encoding="utf-8")

    def test_keyed_transcripts_count_activity_without_copying_the_header_or_message(self):
        now = int(datetime.now().replace(hour=9).timestamp() * 1000)
        entries = [
            {"id": "1", "timestampMs": now, "kind": "message", "role": "user", "content": "secret-body"},
            {"id": "2", "timestampMs": now + 8000, "kind": "send-message", "requestId": "r1"},
        ]
        def keyed(path, suffix, items):
            key = "sand.client.slice.account.private%7Cuser." + suffix
            path.write_text(json.dumps(key) + "\n" + json.dumps({"schemaVersion": 1,
                "value": {"entries": items, "usage": {"tokens": 9999}}}), encoding="utf-8")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_blob(root / "old.blob", {"entries": entries})
            keyed(root / "a.kblob", "transcript.replicas.first", entries)
            keyed(root / "b.kblob", "transcript.replicas.second",
                  [dict(e, timestampMs=e["timestampMs"] + 100000) for e in entries])
            keyed(root / "ignored.kblob", "other.cache", [dict(entries[0], id="3")])
            (root / "malformed.kblob").write_text('"{bad"', encoding="utf-8")
            cache = {}
            with mock.patch.object(USAGE, "GROK_BOT_DIRS", [tmp]), \
                    mock.patch.object(USAGE, "_grok_bot_active_account_id", side_effect=AssertionError), \
                    mock.patch.object(USAGE, "_grok_bot_helper_path", side_effect=AssertionError):
                today = USAGE.scan_grok_bot(USAGE.range_bounds(), cache)["ranges"]["today"]
                with mock.patch.object(USAGE, "_grok_bot_parse_blob", side_effect=AssertionError):
                    self.assertEqual(USAGE.scan_grok_bot(USAGE.range_bounds(), cache)["ranges"]["today"], today)
        self.assertEqual((len(today["sessions"]), today["turns"], today["calls"], today["duration"]),
                         (2, 2, 2, 16))
        self.assertNotIn("tokens", today)
        for value in ("private%7Cuser", "secret-body", "transcript.replicas", '"tokens"'):
            self.assertNotIn(value, json.dumps(cache["grok_bot"]))

    def test_local_snapshots_count_activity_without_inventing_tokens(self):
        now = datetime.now().astimezone().replace(hour=10, minute=0, second=0, microsecond=0)
        base_ms = int(now.timestamp() * 1000)
        entries = [
            {"id": "u1", "kind": "message", "role": "user", "requestId": "r1",
             "timestampMs": base_ms},
            {"id": "a1", "kind": "send-message", "requestId": "r1",
             "timestampMs": base_ms + 1_000, "message": {"type": "text", "content": "one"}},
            {"id": "a2", "kind": "send-message", "requestId": "r1",
             "timestampMs": base_ms + 2_000, "message": {"type": "connector"}},
            {"id": "a3", "kind": "send-message", "requestId": "r1",
             "timestampMs": base_ms + 3_000, "message": {"type": "text", "content": "two"}},
            {"id": "u2", "kind": "message", "role": "user", "requestId": "r2",
             "timestampMs": base_ms + 400_000},
            {"id": "a4", "kind": "send-message", "requestId": "r2",
             "timestampMs": base_ms + 401_000, "message": {"type": "text", "content": "three"}},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write_blob(root / "transcript.blob", {"entries": entries})
            self._write_blob(root / "transcript-copy.blob", {"entries": entries})
            self._write_blob(root / "roster.blob", {"rows": [{
                "id": "agent-1", "path": "/tmp/grok-project", "newestEntryId": "a4",
            }]})
            (root / "broken.blob").write_text("not json", encoding="utf-8")
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            with mock.patch.object(USAGE, "GROK_BOT_DIRS", [str(root)]):
                result = USAGE.scan_grok_bot(USAGE.range_bounds(), cache)
                again = USAGE.scan_grok_bot(USAGE.range_bounds(), cache)

        today = result["ranges"]["today"]
        self.assertEqual(today["sessions"], {"agent-1"})
        self.assertEqual(today["turns"], 2)
        self.assertEqual(today["calls"], 2)
        self.assertEqual(today["tools"], 1)
        self.assertEqual(today["duration"], 4)
        self.assertNotIn("tokens", today)
        self.assertEqual(again["ranges"]["today"]["calls"], 2)
        transcripts = [row for row in cache["grok_bot"].values()
                       if isinstance(row, dict) and row.get("kind") == "transcript"]
        self.assertEqual(sum(row.get("sid") == "agent-1" for row in transcripts), 1)
        self.assertTrue(all("project" not in row for row in transcripts))

    def test_quota_is_split_from_sand_usage(self):
        start = datetime.now().astimezone().replace(microsecond=0)
        reset = start + timedelta(days=7)
        quota = USAGE._normalize_grok_bot_quota({
            "hasNonZeroIncludedLimit": True,
            "usagePercent": 12.5,
            "currentPeriodStart": int(start.timestamp()),
            "nextResetTimestampUtc": int(reset.timestamp()),
            "grokPlanLabel": "X Premium+",
        }, identity={"account": "person@example.com"}, updated=1_800_000_000)

        self.assertTrue(quota["available"])
        self.assertEqual(quota["plan"], "X Premium+")
        self.assertEqual(quota["windows"][0]["used_pct"], 12.5)
        self.assertEqual(quota["windows"][0]["window_minutes"], 7 * 24 * 60)
        self.assertIsNone(quota["account"])

    def test_missing_included_allowance_does_not_report_fake_quota(self):
        quota = USAGE._normalize_grok_bot_quota({
            "hasNonZeroIncludedLimit": False,
            "usagePercent": 0,
        })
        self.assertEqual(quota, {})

    def test_bridge_usage_adds_official_tokens_models_and_cost(self):
        now = datetime.now().astimezone().replace(microsecond=0)
        event = {
            "timestamp": str(int(now.timestamp() * 1000)),
            "model": "grok-code-fast-1",
            "clientType": "sand",
            "tokenUsage": {
                "inputTokens": 100,
                "outputTokens": 20,
                "cacheReadTokens": 300,
                "cacheWriteTokens": 10,
                "totalCents": 1.5,
            },
        }
        payload = {
            "quotaFetched": True,
            "usageFetched": True,
            "updated": int(now.timestamp()),
            "sandUsage": {
                "hasNonZeroIncludedLimit": True,
                "usagePercent": 25,
            },
            "usageEventsDisplay": [event, dict(event)],
        }

        data = USAGE._grok_bot_provider_data(payload)

        today = data["usage"]["ranges"]["today"]
        self.assertTrue(data["available"])
        self.assertEqual(today["tokens"], 430)
        self.assertEqual(today["requests"], 1)
        self.assertEqual(today["cost"], 0.015)
        self.assertEqual(today["models"][0]["name"], "Grok Code Fast 1")
        self.assertEqual(data["usage"]["ranges"]["all"]["coverage"], "本年")

    def test_bridge_usage_is_kept_when_quota_is_unavailable(self):
        now = datetime.now().astimezone().replace(microsecond=0)
        payload = {
            "quotaFetched": False,
            "usageFetched": True,
            "usageEventsDisplay": [{
                "timestamp": str(int(now.timestamp() * 1000)),
                "model": "grok-code-fast-1",
                "tokenUsage": {"inputTokens": 10, "outputTokens": 5},
            }],
        }

        data = USAGE._grok_bot_provider_data(payload)

        self.assertFalse(data["available"])
        self.assertEqual(data["usage"]["ranges"]["today"]["tokens"], 15)

    def test_usage_only_reply_preserves_current_quota_for_the_same_authorization(self):
        now = int(datetime.now().timestamp())
        old = USAGE._normalize_grok_bot_quota({
            "usagePercent": 53, "nextResetTimestampUtc": now + 3600,
        }, updated=now - 60, source="grok-bot-api")
        payload = {
            "quotaFetched": False,
            "usageFetched": True,
            "updated": now,
            "usageEventsDisplay": [{
                "timestamp": str(now * 1000),
                "model": "grok-code-fast-1",
                "tokenUsage": {"inputTokens": 10, "outputTokens": 5},
            }],
        }
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")), \
                mock.patch.object(USAGE, "_grok_bot_merge_events", side_effect=lambda data, **_: data):
            USAGE._save_provider_quota_cache("grok_bot", "account-one", old, fetched_at=now - 60)
            result = USAGE._grok_bot_native_result(payload, "account-one", None)
            self.assertEqual(result["windows"], old["windows"])
            self.assertTrue(result["stale"])
            self.assertEqual(result["updated"], now - 60)
            self.assertEqual(result["usage"]["ranges"]["today"]["tokens"], 15)
            self.assertEqual(USAGE._cached_provider_quota("grok_bot", "account-one", 300), old)
            self.assertFalse(USAGE._grok_bot_native_result(payload, "another-account", None)["available"])
            USAGE._save_provider_quota_cache("grok_bot", "account-one", old)
            no_limit = {**payload, "quotaFetched": True, "sandUsage": {"hasNonZeroIncludedLimit": False}}
            self.assertFalse(USAGE._grok_bot_native_result(no_limit, "account-one", None)["available"])

    def test_provider_scan_uses_native_grok_bot_without_cursor_login(self):
        native = {"available": True, "windows": [], "source": "grok-bot-api"}
        with mock.patch.object(
                USAGE, "_provider_quota_enabled",
                side_effect=lambda provider: provider == "grok_bot"), \
                mock.patch.object(USAGE, "_cursor_session", return_value=None) as cursor_session, \
                mock.patch.object(
                    USAGE, "fetch_grok_bot_quota", return_value=native) as fetch_native, \
                mock.patch.object(USAGE, "scan_grok_quota", return_value={}), \
                mock.patch.object(USAGE, "fetch_cursor_quota") as fetch_cursor:
            result = USAGE.scan_provider_quotas()

        self.assertEqual(result["grok_bot"], native)
        fetch_native.assert_called_once_with()
        fetch_cursor.assert_not_called()
        cursor_session.assert_not_called()

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_native_grok_bot_login_is_preferred_and_cached(self):
        reset = datetime.now().astimezone() + timedelta(days=7)
        payload = {
            "hasNonZeroIncludedLimit": True,
            "usagePercent": 37.5,
            "nextResetTimestampUtc": int(reset.timestamp()),
            "grokPlanLabel": "X Premium+",
        }
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")), \
                mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="a" * 64), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=1), \
                mock.patch.object(USAGE, "_grok_bot_helper_sand_usage", return_value=payload) as helper, \
                mock.patch.object(USAGE, "_cursor_session") as cursor_session:
            first = USAGE.fetch_grok_bot_quota()
            second = USAGE.fetch_grok_bot_quota()

        self.assertEqual(first["windows"][0]["used_pct"], 37.5)
        self.assertEqual(first["source"], "grok-bot-api")
        self.assertEqual(second, first)
        helper.assert_called_once_with()
        cursor_session.assert_not_called()

    def test_active_account_id_comes_from_plaintext_account_index(self):
        account_id = "b" * 64
        with tempfile.TemporaryDirectory() as tmp:
            secrets = Path(tmp) / "sand-secrets.json"
            secrets.write_text(json.dumps({
                "cursor-accounts": json.dumps({
                    "active": account_id,
                    "accounts": {account_id: {"cursor-access-token": "ciphertext"}},
                }),
            }), encoding="utf-8")
            parsed = USAGE._grok_bot_active_account_id(str(secrets))

        self.assertEqual(parsed, account_id)

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_native_auth_failure_is_backed_off_for_five_minutes(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")), \
                mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="c" * 64), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=2), \
                mock.patch.object(USAGE, "_grok_bot_helper_sand_usage", return_value=None) as helper, \
                mock.patch.object(USAGE, "_cursor_session", return_value=None) as cursor:
            self.assertEqual(USAGE.fetch_grok_bot_quota(), {})
            self.assertEqual(USAGE.fetch_grok_bot_quota(), {})

        helper.assert_called_once_with()
        cursor.assert_not_called()

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_recent_usage_cache_survives_missing_authorization_marker(self):
        now = datetime.now().astimezone().replace(microsecond=0)
        cached = USAGE._grok_bot_provider_data({
            "quotaFetched": True,
            "usageFetched": True,
            "updated": int(now.timestamp()),
            "sandUsage": {
                "hasNonZeroIncludedLimit": True,
                "usagePercent": 25,
            },
            "usageEventsDisplay": [{
                "timestamp": str(int(now.timestamp() * 1000)),
                "model": "grok-bot-default",
                "tokenUsage": {"inputTokens": 100, "outputTokens": 20},
            }],
        })
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")):
            USAGE._save_provider_quota_cache("grok_bot", "old-marker", cached)
            with mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="a" * 64), \
                    mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=None), \
                    mock.patch.object(USAGE, "_cursor_session", return_value=None):
                quota = USAGE.fetch_grok_bot_quota()

        self.assertTrue(quota["stale"])
        self.assertEqual(quota["source"], "cache")
        self.assertEqual(quota["usage"]["ranges"]["today"]["tokens"], 120)

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_historical_usage_has_no_quota_expiry(self):
        now = datetime.now().astimezone().replace(microsecond=0)
        cached = USAGE._grok_bot_provider_data({
            "quotaFetched": True,
            "usageFetched": True,
            "updated": int(now.timestamp()) - 2 * 60 * 60,
            "sandUsage": {
                "hasNonZeroIncludedLimit": True,
                "usagePercent": 25,
            },
            "usageEventsDisplay": [{
                "timestamp": str(int(now.timestamp() * 1000)),
                "model": "grok-bot-default",
                "tokenUsage": {"inputTokens": 100, "outputTokens": 20},
            }],
        })
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")):
            USAGE._save_provider_quota_cache(
                "grok_bot", "old-marker", cached,
                fetched_at=int(now.timestamp()) - 400 * 24 * 60 * 60,
            )
            with mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="a" * 64), \
                    mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=None), \
                    mock.patch.object(USAGE, "_cursor_session", return_value=None):
                quota = USAGE.fetch_grok_bot_quota()

        self.assertFalse(quota["available"])
        self.assertEqual(quota["windows"], [])
        self.assertTrue(quota["stale"])
        self.assertEqual(quota["usage"]["ranges"]["today"]["tokens"], 120)

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_missing_authorization_marker_never_launches_a_helper(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")), \
                mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="e" * 64), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=None), \
                mock.patch.object(USAGE, "_grok_bot_helper_sand_usage") as helper, \
                mock.patch.object(USAGE, "_cursor_session") as cursor, \
                mock.patch.object(USAGE.subprocess, "run") as launch:
            for _ in range(3):
                self.assertEqual(USAGE.fetch_grok_bot_quota(), {})
        helper.assert_not_called()
        cursor.assert_not_called()
        launch.assert_not_called()

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_missing_account_does_not_probe_other_keychain_credentials(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")), \
                mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value=None), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=None), \
                mock.patch.object(USAGE, "_cursor_session") as cursor, \
                mock.patch.object(USAGE.subprocess, "run") as launch:
            self.assertEqual(USAGE.fetch_grok_bot_quota(), {})
        cursor.assert_not_called()
        launch.assert_not_called()

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_blocked_legacy_helper_keeps_history_without_starting_any_helper(self):
        cached = {"available": False, "source": "cache", "stale": True, "usage": {"tokens": 120}}
        with mock.patch.dict(os.environ, {"TOKEI_GROK_BOT_HELPER_BLOCKED": "1"}), \
                mock.patch.object(USAGE, "_latest_cached_provider_quota", return_value=cached), \
                mock.patch.object(USAGE, "_grok_bot_helper_sand_usage") as helper, \
                mock.patch.object(USAGE, "_cursor_session") as cursor, \
                mock.patch.object(USAGE.subprocess, "run") as launch:
            for _ in range(3):
                self.assertEqual(USAGE.fetch_grok_bot_quota(), cached)
            self.assertIsNone(USAGE._grok_bot_helper_path())
        helper.assert_not_called()
        cursor.assert_not_called()
        launch.assert_not_called()

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_confirmed_empty_native_quota_does_not_fall_back_to_cursor(self):
        payload = {"hasNonZeroIncludedLimit": False, "usagePercent": 0}
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")), \
                mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="d" * 64), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=3), \
                mock.patch.object(USAGE, "_grok_bot_helper_sand_usage", return_value=payload) as helper, \
                mock.patch.object(USAGE, "_cursor_session") as cursor_session:
            self.assertEqual(USAGE.fetch_grok_bot_quota(), {})
            self.assertEqual(USAGE.fetch_grok_bot_quota(), {})

        helper.assert_called_once_with()
        cursor_session.assert_not_called()

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_quota_failure_uses_one_hour_stale_cache(self):
        session = {"marker": "cursor-marker"}
        marker = USAGE._provider_credential_marker("cursor-usage-v1", session["marker"])
        cached = {
            "available": True,
            "windows": [{"id": "grok-bot-period", "title": "本周期额度",
                         "used_pct": 20}],
            "source": "cursor-sand-api",
            "stale": False,
        }
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")):
            USAGE._save_provider_quota_cache(
                "grok_bot", marker, cached,
                fetched_at=int(datetime.now().timestamp()) - 10 * 60,
            )
            with mock.patch.object(USAGE, "_cursor_shared_status", side_effect=TimeoutError) as fetch:
                quota = USAGE.fetch_grok_bot_quota(session)

        fetch.assert_called_once_with(session)
        self.assertTrue(quota["stale"])
        self.assertEqual(quota["source"], "cache")


if __name__ == "__main__":
    unittest.main()


@unittest.skipUnless(sys.platform == "darwin", "Grok Bot subprocess helper is macOS-only")
class GrokBotBackgroundHelperTests(unittest.TestCase):
    """辅助程序拉全年用量可能要一分多钟：放到后台跑，不拖住刷新、也不因超时丢结果。"""

    PAYLOAD = {"quotaFetched": True, "usageFetched": False,
               "sandUsage": {"hasNonZeroIncludedLimit": True, "usagePercent": 42}}

    def helper(self, tmp, delay=0.0, exit_code=0):
        script = Path(tmp) / "helper.sh"
        counter = Path(tmp) / "runs"
        script.write_text(
            "#!/bin/sh\n"
            f"echo run >> '{counter}'\n"
            f"sleep {delay}\n"
            f"[ {exit_code} -eq 0 ] || exit {exit_code}\n"
            f"printf '%s' '{json.dumps(self.PAYLOAD)}'\n", encoding="utf-8")
        script.chmod(0o700)
        return str(script), counter

    def patches(self, tmp, script, wait):
        return [mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(tmp) / "quota.json")),
                mock.patch.object(USAGE, "_grok_bot_active_account_id", return_value="a" * 64),
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=1),
                mock.patch.object(USAGE, "_grok_bot_helper_path", return_value=script),
                mock.patch.object(USAGE, "_GROK_BOT_HELPER_WAIT", wait),
                mock.patch.object(USAGE, "_cursor_session", return_value=None)]

    def run_with(self, tmp, script, wait, steps):
        import contextlib
        with contextlib.ExitStack() as stack:
            for patch in self.patches(tmp, script, wait):
                stack.enter_context(patch)
            return [step() for step in steps]

    def test_a_slow_helper_finishes_in_the_background_and_is_picked_up_next_round(self):
        import time
        with tempfile.TemporaryDirectory() as tmp:
            script, counter = self.helper(tmp, delay=1.5)
            first, second = self.run_with(tmp, script, 0.3, [
                USAGE.fetch_grok_bot_quota,
                lambda: (time.sleep(2.5), USAGE.fetch_grok_bot_quota())[1],
            ])
            runs = counter.read_text().count("run")
        self.assertEqual(first, {}, "当轮没跑完：先用上一次的结果（这里没有）")
        self.assertEqual(second["windows"][0]["used_pct"], 42, "下一轮取到后台跑完的结果")
        self.assertEqual(runs, 1, "在跑的时候不重复启动")

    def test_a_fast_helper_is_still_answered_in_the_same_round(self):
        with tempfile.TemporaryDirectory() as tmp:
            script, _ = self.helper(tmp, delay=0)
            (quota,) = self.run_with(tmp, script, 5, [USAGE.fetch_grok_bot_quota])
        self.assertEqual(quota["windows"][0]["used_pct"], 42)

    def test_a_failing_helper_is_backed_off(self):
        with tempfile.TemporaryDirectory() as tmp:
            script, counter = self.helper(tmp, delay=0, exit_code=2)
            results = self.run_with(tmp, script, 5,
                                    [USAGE.fetch_grok_bot_quota, USAGE.fetch_grok_bot_quota])
            runs = counter.read_text().count("run")
        self.assertEqual(results, [{}, {}])
        self.assertEqual(runs, 1, "失败后五分钟内不再启动")


class GrokBotIncrementalEventsTests(unittest.TestCase):
    """用量事件按天存档，平时只拉最近两天，不再每次从年初全量拉。"""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        patch = mock.patch.object(USAGE, "PROVIDER_QUOTA_CACHE", str(Path(self.tmp.name) / "quota.json"))
        patch.start()
        self.addCleanup(patch.stop)
        self.today = datetime.now().astimezone().date()
        self.identity = ("fixture-account", "fixture-profile") if USAGE._IS_WINDOWS else None
        authorization = mock.patch.object(USAGE, "_grok_bot_authorized_identity",
                                          return_value=self.identity)
        authorization.start()
        self.addCleanup(authorization.stop)

    def ms(self, day, hour=12):
        return int(datetime(day.year, day.month, day.day, hour).timestamp() * 1000)

    def event(self, day, tokens, hour=12):
        return {"timestamp": str(self.ms(day, hour)), "model": "grok-bot-default",
                "tokenUsage": {"inputTokens": tokens, "outputTokens": 0}}

    def payload(self, start_day, events):
        return {"quotaFetched": True, "usageFetched": True,
                "usageStartDate": str(self.ms(start_day, 0)), "usageEventsDisplay": events,
                "totalUsageEventsCount": len(events),
                "sandUsage": {"hasNonZeroIncludedLimit": True, "usagePercent": 10}}

    def merge(self, payload):
        if self.identity:
            payload = dict(payload, _tokei_account=self.identity[0], _tokei_profile=self.identity[1])
        return USAGE._grok_bot_merge_events(payload, expected_identity=self.identity)

    def test_a_full_fetch_then_a_two_day_fetch_keep_the_whole_year(self):
        jan1 = self.today.replace(month=1, day=1)
        days = sorted({jan1, self.today - timedelta(days=2) if self.today.toordinal() - 2 >= jan1.toordinal() else jan1,
                       self.today})
        full = self.merge(self.payload(jan1, [self.event(day, 100) for day in days]))
        self.assertEqual(len(full["usageEventsDisplay"]), len(days))

        since = USAGE._grok_bot_events_since()
        self.assertEqual(since, self.ms(max(self.today - timedelta(days=1), jan1), 0),
                         "从最后一天的前一天零点起补拉")
        fresh = self.merge(self.payload(
            max(self.today - timedelta(days=1), jan1),
            [self.event(self.today, 100), self.event(self.today, 50, hour=13)]))
        tokens = sum(e["tokenUsage"]["inputTokens"] for e in fresh["usageEventsDisplay"])
        self.assertEqual(tokens, 100 * (len(days) - 1) + 150, "窗口里的今天整天替换，更早的留着")

    def test_quota_only_payload_still_shows_stored_usage(self):
        self.merge(self.payload(self.today, [self.event(self.today, 70)]))
        merged = self.merge({"quotaFetched": True, "usageFetched": False,
                             "sandUsage": {"hasNonZeroIncludedLimit": True, "usagePercent": 15}})
        self.assertEqual(merged["usageEventsDisplay"][0]["tokenUsage"]["inputTokens"], 70,
                         "这次没拉到用量时用存档")
        quota = USAGE._grok_bot_provider_data(merged)
        self.assertTrue(quota["available"])
        self.assertEqual(quota["usage_fetch"], {
            "status": "unavailable", "latest_day": self.today.isoformat(),
        })

    def test_dashboard_export_restores_missing_days_without_adding_duplicate_tokens(self):
        directory = Path(self.tmp.name)
        export = directory / "usage.csv"
        archive = directory / "saved.json"
        today = self.today.isoformat()
        event_time = datetime.fromtimestamp(self.ms(self.today) / 1000).astimezone().isoformat()
        past = self.today - timedelta(days=1)
        past_time = datetime.fromtimestamp(self.ms(past) / 1000).astimezone().isoformat()
        usage = json.dumps({"prompt-text-tokens": "18", "cached-prompt-text-tokens": "70",
                            "completion-text-tokens": "9", "cache-write-text-tokens": "3"})
        bill = ["bill-1", event_time, "grok-bot", "usage", "fixture-principal",
                usage, "grok-bot-default", "fixture@example.invalid"]
        with export.open("w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["Billing Item ID", "Event Time", "Product", "Charge Category",
                             "Principal ID", "Usage", "Model", "User Email"])
            writer.writerow(bill)
            writer.writerow(bill)
            writer.writerow(["bill-2", past_time, *bill[2:]])
            writer.writerow(["bill-3", event_time, "grok-build", *bill[3:]])

        cache_key = USAGE._grok_bot_provider_days_cache_key()
        cached = {cache_key: {past.isoformat(): {"tokens": 42}}}
        quotas = {"grok_bot": {"available": True, "usage_fetch": {"status": "unavailable"}}}
        argv = ["usage.30s.py", "--import-grok-bot-usage", str(export), today]
        with mock.patch.object(USAGE, "_grok_bot_export_path", return_value=str(archive)), \
                mock.patch.object(sys, "argv", argv), redirect_stdout(io.StringIO()) as output:
            self.assertEqual(USAGE.import_grok_bot_export(), 0)
            self.assertEqual(USAGE.import_grok_bot_export(), 0)
            USAGE._merge_grok_bot_provider_days(cached, quotas, cache_key)
            self.assertNotIn(today, cached[cache_key])
            self.assertEqual(json.loads(output.getvalue().splitlines()[0]), {
                "from": today, "through": today, "days": 1, "tokens": 100, "events": 1,
            })
            self.assertEqual(quotas["grok_bot"]["usage_fetch"]["latest_day"], today)
            self.assertTrue(quotas["grok_bot"]["usage_fetch"]["billing_latest"].startswith(today))
            self.assertNotIn("_billing", quotas["grok_bot"]["usage"]["days"])
            day = quotas["grok_bot"]["usage"]["ranges"]["today"]
            self.assertEqual(quotas["grok_bot"]["usage_fetch"]["latest_usage"], day)
            self.assertEqual((day["tokens"], day["in"], day["out"], day["cr"], day["cw"], day["requests"]),
                             (100, 18, 9, 70, 3, 1))
            self.assertEqual(day["models"][0]["tokens"], 100)
            dashboard = USAGE.build_daily_costs(refresh=False, _cache=cached)
            self.assertTrue(any(row["tool"] == "grok_bot" and row["tokens"] == 100
                                for row in dashboard["models"]))
            cached[cache_key][today] = {"tokens": 120}
            self.assertEqual(USAGE._grok_bot_usage_days_with_exports(cached[cache_key])[today],
                             {"tokens": 120})
        content = archive.read_text(encoding="utf-8")
        for private_value in ("bill-1", "fixture-principal", "fixture@example.invalid"):
            self.assertNotIn(private_value, content)

    def _bill(self, filename, items, principal="fixture-account"):
        path = Path(self.tmp.name) / filename
        with path.open("w", encoding="utf-8-sig", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["Billing Item ID", "Event Time", "Product", "Charge Category",
                             "Principal ID", "Usage", "Model"])
            for key, stamp, n in items:
                writer.writerow([key, stamp, "grok-bot", "usage", principal,
                                 json.dumps({"prompt-text-tokens": str(n)}), "grok-bot-default"])
        return str(path)

    def _import(self, archive, first, *more):
        argv = ["usage.30s.py", "--import-grok-bot-usage", first,
                (self.today - timedelta(days=7)).isoformat(), *more]
        with mock.patch.object(USAGE, "_grok_bot_export_path", return_value=str(archive)), \
                mock.patch.object(USAGE, "_grok_bot_helper_path", side_effect=AssertionError), \
                mock.patch.object(sys, "argv", argv), redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            return USAGE.import_grok_bot_export()

    @unittest.skipUnless(hasattr(time, "tzset"), "requires POSIX TZ override")
    def test_local_day_spans_consecutive_utc_statements_in_both_import_orders(self):
        self.addCleanup(time.tzset)
        with mock.patch.dict(os.environ, TZ="Asia/Shanghai"):
            time.tzset()
            late = datetime.now().date() - timedelta(days=2)
            early = late - timedelta(days=1)
            key = late.isoformat()
            a = self._bill("a.csv", [("1", f"{early}T20:00:00Z", 9)])
            b = self._bill("b.csv", [("2", f"{late}T01:15:00Z", 16),
                                     ("3", f"{late}T01:45:00Z", 0)])
            c = self._bill("c.csv", [("2", f"{late}T01:15:00Z", 16),
                                     ("4", f"{late}T02:45:00Z", 30)])
            for n, files in enumerate(((a, b), (b, a))):
                archive = Path(self.tmp.name) / f"billing{n}.json"
                for f in files:
                    self.assertEqual(self._import(archive, f), 0)
                self.assertEqual(json.loads(archive.read_text())[key]["tokens"], 25)
                self.assertEqual(self._import(archive, c, b, a, c), 0)
                self.assertEqual(self._import(archive, b), 0)
                quotas = {"grok_bot": {"usage_fetch": {"status": "partial", "reported_events": 638,
                                                        "accepted_events": 0, "received_events": 0}}}
                with mock.patch.object(USAGE, "_grok_bot_export_path", return_value=str(archive)):
                    USAGE._merge_grok_bot_provider_days({}, quotas, USAGE._grok_bot_provider_days_cache_key())
                data = quotas["grok_bot"]
                day = data["usage"]["days"][key]
                self.assertEqual((day["tokens"], day["requests"], day["models"]["grok-bot-default"]["in"]),
                                 (55, 3, 55))
                self.assertEqual(data["usage_fetch"]["status"], "partial")
                self.assertEqual(data["usage_fetch"]["billing_latest"], f"{key} 10:45")
                for value in ("fixture-account", "binding", "last_time", "_billing"):
                    self.assertNotIn(value, json.dumps(data))

    def test_billing_account_switch_conflicting_ids_and_invalid_counts_leave_archive_untouched(self):
        path = Path(self.tmp.name) / "billing.json"
        t = datetime.now().astimezone().isoformat()
        a = self._bill("ok.csv", [("entry", t, 90)])
        b = self._bill("other.csv", [("new", t, 900)], principal="other")
        bad = self._bill("bad.csv", [("entry", t, 800)])
        negative = self._bill("negative.csv", [("bad", t, -1)])
        self.assertEqual(self._import(path, a), 0)
        original = path.read_bytes()
        for files in ((b,), (a, b), (a, bad), (negative,)):
            self.assertEqual(self._import(path, *files), 1)
            self.assertEqual(path.read_bytes(), original)

    def test_damaged_billing_parts_do_not_get_overwritten(self):
        path = Path(self.tmp.name) / "billing.json"
        first = self._bill("usage.csv", [("entry", datetime.now().astimezone().isoformat(), 90)])
        self.assertEqual(self._import(path, first), 0)
        stored = json.loads(path.read_text())
        for value in ([], {"junk": None}, {"junk": {"tokens": 100}}):
            stored["_billing"]["parts"][self.today.isoformat()] = value
            path.write_text(json.dumps(stored))
            before = path.read_bytes()
            self.assertEqual(self._import(path, first), 1)
            self.assertEqual(path.read_bytes(), before)

    def test_rotated_hash_across_partial_replies_preserves_same_batch_multiplicity(self):
        def row(letter):
            return dict(self.event(self.today, 40), clientType="sand", eventKey=letter * 64)
        a, b, c = (row(x) for x in "abc")
        self.merge(self.payload(self.today, [a, b]))
        for batch in ([a, c], [c], [a, c], [b, c]):
            result = self.merge(dict(self.payload(self.today, batch), totalUsageEventsCount=9))
            self.assertEqual(result["usageFetch"]["accepted_events"], len(batch))
            self.assertEqual(result["usageFetch"]["status"], "partial")
            self.assertEqual(len(result["usageEventsDisplay"]), 2)
        # The same counters on explicitly different real usage IDs are distinct.
        x, y = (dict(row(v), usageEventId=v) for v in "de")
        self.merge(self.payload(self.today, [x]))
        events = self.merge(dict(self.payload(self.today, [y]), totalUsageEventsCount=2))
        self.assertEqual(len(events["usageEventsDisplay"]), 2)

    def test_similar_usage_at_different_prices_is_not_a_rotated_hash(self):
        def event(letter, cents):
            return dict(self.event(self.today, 18), clientType="sand", eventKey=letter * 64,
                        tokenUsage={"inputTokens": 18, "totalCents": cents})
        self.merge(self.payload(self.today, [event("a", 1)]))
        partial = dict(self.payload(self.today, [event("b", 2)]), totalUsageEventsCount=2)
        self.assertEqual(len(self.merge(partial)["usageEventsDisplay"]), 2)

    def test_statement_corrects_only_a_proven_whole_day_replay_without_deleting_history(self):
        today = self.today.isoformat()
        path = Path(self.tmp.name) / "billing.json"
        def event(hour, letter):
            return dict(self.event(self.today, 40, hour), clientType="sand", eventKey=letter * 64)
        events = [event(9, "a"), event(10, "b"), event(9, "c"), event(10, "d")]
        full = self.merge(self.payload(self.today, events))
        days = USAGE._grok_bot_provider_data(full)["usage"]["days"]
        raw = Path(USAGE._grok_bot_stored_days()[today])
        before = raw.read_bytes()
        def iso(hour):
            return datetime.fromtimestamp(self.ms(self.today, hour) / 1000).astimezone().isoformat()
        a = self._bill("partial.csv", [("a", iso(9), 40)])
        b = self._bill("full.csv", [("a", iso(9), 40), ("b", iso(10), 40), ("e", iso(11), 20)])
        def total():
            with mock.patch.object(USAGE, "_grok_bot_export_path", return_value=str(path)):
                return USAGE._grok_bot_usage_days_with_exports(days)[today]["tokens"]
        self.assertEqual(self._import(path, a), 0)
        self.assertEqual(total(), 160)
        # A higher count alone is insufficient, even with one matching receipt.
        unrelated = self._bill("other.csv", [("a", iso(9), 40), ("z", iso(11), 44)])
        unrelated_path = Path(self.tmp.name) / "other.json"
        self.assertEqual(self._import(unrelated_path, unrelated), 0)
        with mock.patch.object(USAGE, "_grok_bot_export_path", return_value=str(unrelated_path)):
            self.assertEqual(USAGE._grok_bot_usage_days_with_exports(days)[today]["tokens"], 160)
        self.assertEqual(self._import(path, b), 0)
        self.assertEqual(total(), 100)
        self.assertEqual(raw.read_bytes(), before)
        days[today].update(tokens=180, requests=5, **{"in": 180})
        self.assertEqual(total(), 180)

    def test_partial_success_preserves_days_and_adds_new_rows_without_double_counting(self):
        previous = self.today - timedelta(days=1)
        if previous.year != self.today.year:
            self.skipTest("Two days in the current year are required")
        common = self.event(self.today, 100, 8)
        self.merge(self.payload(previous, [self.event(previous, 90), common, self.event(self.today, 50, 9)]))
        old_file = Path(USAGE._grok_bot_stored_days()[previous.isoformat()])
        old_content = old_file.read_bytes()
        unknown_model = self.event(self.today, 30, 10)
        del unknown_model["model"]
        partial = self.payload(previous, [common, unknown_model])
        partial["totalUsageEventsCount"] = 4

        self.merge(partial)
        quota = USAGE._grok_bot_provider_data(self.merge(partial))

        self.assertTrue(quota["available"])
        self.assertFalse(quota["stale"])
        self.assertEqual(old_file.read_bytes(), old_content)
        self.assertEqual(quota["usage"]["ranges"]["yesterday"]["tokens"], 90)
        today = quota["usage"]["ranges"]["today"]
        self.assertEqual((today["tokens"], today["requests"]), (180, 3))
        self.assertTrue(any(m["name"] == "模型未提供" and m["tokens"] == 30 for m in today["models"]))
        self.assertEqual(quota["usage_fetch"], {
            "status": "partial", "reported_events": 4, "received_events": 2, "accepted_events": 2,
            "latest_day": self.today.isoformat(),
        })

        # A later complete response can apply a correction to an earlier event.
        complete = self.payload(self.today, [common, self.event(self.today, 60, 9), unknown_model])
        quota = USAGE._grok_bot_provider_data(self.merge(complete))
        self.assertEqual(quota["usage"]["ranges"]["today"]["tokens"], 190)
        self.assertEqual(quota["usage_fetch"]["status"], "complete")

    def test_partial_reply_cannot_overwrite_full_totals_saved_by_an_older_scan(self):
        cache_key = USAGE._grok_bot_provider_days_cache_key()
        previous = self.today - timedelta(days=1)
        if previous.year != self.today.year:
            self.skipTest("Two days in the current year are required")
        full = self.payload(previous, [self.event(previous, 100), self.event(previous, 50, 13)])
        cached_quota = USAGE._grok_bot_provider_data(full)
        cache = {cache_key: cached_quota["usage"]["days"]}
        self.assertFalse(USAGE._grok_bot_stored_days(), "the event archive is already missing")
        partial = self.payload(previous, [full["usageEventsDisplay"][0]])
        partial["totalUsageEventsCount"] = 2
        quotas = {"grok_bot": USAGE._grok_bot_provider_data(self.merge(partial))}

        USAGE._merge_grok_bot_provider_days(cache, quotas, cache_key)

        day = quotas["grok_bot"]["usage"]["ranges"]["yesterday"]
        self.assertEqual((day["tokens"], day["requests"]), (150, 2))
        self.assertEqual(quotas["grok_bot"]["usage_fetch"]["status"], "partial")

        # Yesterday's archive still contains only one event. A complete reply
        # for today must not lower yesterday's previously saved totals.
        complete = self.payload(self.today, [self.event(self.today, 20)])
        quotas["grok_bot"] = USAGE._grok_bot_provider_data(self.merge(complete))
        USAGE._merge_grok_bot_provider_days(cache, quotas, cache_key)
        ranges = quotas["grok_bot"]["usage"]["ranges"]
        self.assertEqual(ranges["today"]["tokens"], 20)
        self.assertEqual(ranges["yesterday"]["tokens"], 150)

    def test_issue_145_count_is_per_fetch_not_archive_and_never_guesses_missing_usage(self):
        rows = [dict(self.event(self.today, 1), eventKey=f"row-{i}") for i in range(226)]
        del rows[0]["model"]
        payload = dict(self.payload(self.today, rows), totalUsageEventsCount=287)
        for _ in range(2):
            data = USAGE._grok_bot_provider_data(self.merge(payload))
            fetch = data["usage_fetch"]
            self.assertEqual((fetch["status"], fetch["accepted_events"], fetch["reported_events"]),
                             ("partial", 226, 287))
            self.assertEqual(fetch["latest_day"], self.today.isoformat())
            self.assertEqual(data["usage"]["ranges"]["today"]["tokens"], 226)
        # Even a full-size reply containing a duplicate and a row without use
        # cannot replace the previous valid event history.
        bad = [rows[1], rows[1], dict(self.event(self.today, 0), eventKey="empty")]
        data = USAGE._grok_bot_provider_data(self.merge(self.payload(self.today, bad)))
        fetch = data["usage_fetch"]
        self.assertEqual((fetch["status"], fetch["received_events"], fetch["accepted_events"]), ("partial", 3, 1))
        self.assertEqual(data["usage"]["ranges"]["today"]["tokens"], 226)
        self.assertEqual(USAGE._normalize_cursor_usage_events([rows[0]])["ranges"]["today"]["models"][0]["name"],
                         "未知", "Cursor has a separate display policy")

    def test_second_based_event_survives_archiving_alongside_old_milliseconds(self):
        previous = self.event(self.today, 90, 8)
        self.merge(self.payload(self.today, [previous]))
        new = dict(self.event(self.today, 30, 9), model=" — ", clientType="sand",
                   timestamp=str(self.ms(self.today, 9) // 1000), usageEventId="new")
        for _ in range(2):
            quota = USAGE._grok_bot_provider_data(self.merge(self.payload(self.today, [previous, new])))
            self.assertEqual(quota["usage_fetch"]["accepted_events"], 2)
            self.assertEqual(quota["usage_fetch"]["status"], "complete")
            day = quota["usage"]["ranges"]["today"]
            self.assertEqual((day["requests"], day["tokens"]), (2, 120))
            self.assertTrue(any(m["name"] == "模型未提供" and m["tokens"] == 30 for m in day["models"]))
        archive = USAGE._grok_bot_provider_data(self.merge(self.payload(self.today, [new, dict(new, model="-")])))
        self.assertEqual(archive["usage_fetch"]["status"], "partial")
        self.assertEqual(archive["usage"]["ranges"]["today"]["tokens"], 120)

    def test_non_bot_rows_cannot_make_an_incomplete_reply_authoritative(self):
        previous = self.event(self.today, 90, 8)
        self.merge(self.payload(self.today, [previous]))
        foreign = dict(self.event(self.today, 800, 9), clientType="cursor")
        reply = self.merge(self.payload(self.today, [foreign]))
        self.assertEqual(reply["usageFetch"]["accepted_events"], 0)
        self.assertEqual(reply["usageFetch"]["status"], "partial")
        self.assertEqual(reply["usageEventsDisplay"], [previous])

    def test_fresh_quota_distinguishes_complete_empty_from_missing_detail(self):
        for reported, expected in ((0, "complete"), (287, "partial")):
            with self.subTest(reported=reported):
                reply = dict(self.payload(self.today, []), totalUsageEventsCount=reported)
                quota = USAGE._grok_bot_provider_data(self.merge(reply))
                self.assertTrue(quota["available"])
                self.assertNotIn("usage", quota)
                self.assertEqual(quota["usage_fetch"]["status"], expected)
                self.assertEqual(quota["usage_fetch"]["received_events"], 0)
                self.assertEqual(quota["usage_fetch"]["reported_events"], reported)

    def test_initial_backfill_accepts_the_reported_seventeen_megabyte_result(self):
        path, state = (Path(value) for value in USAGE._grok_bot_helper_files())
        payload = self.payload(self.today, [self.event(self.today, 123)])
        raw = json.dumps(payload).encode("utf-8")
        path.write_bytes(raw.ljust(17_378_979, b" "))
        USAGE._atomic_write_json(str(state), {"marker": "fixture", "done": False})
        self.assertEqual(USAGE._grok_bot_helper_take_result("fixture"), payload)
        self.assertFalse(path.exists())
        self.assertTrue(json.loads(state.read_text())["done"])

    def test_oversize_backfill_retries_recent_usage_for_the_same_authorization(self):
        path, state = (Path(value) for value in USAGE._grok_bot_helper_files())
        path.write_bytes(b"x" * 1025)
        USAGE._atomic_write_json(str(state), {"marker": "fixture", "done": False})
        with mock.patch.object(USAGE, "_GROK_BOT_HELPER_MAX_BYTES", 1024):
            self.assertIsNone(USAGE._grok_bot_helper_take_result("fixture"))
        start = max(self.today - timedelta(days=1), self.today.replace(month=1, day=1))
        expected = self.ms(start, 0)
        self.assertEqual(json.loads(state.read_text())["minimum_start"], expected)
        with mock.patch.object(USAGE, "_IS_WINDOWS", False), \
                mock.patch.object(USAGE, "_grok_bot_helper_path", return_value="/fixture/helper"), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=1), \
                mock.patch.object(USAGE, "_grok_bot_helper_running", return_value=True) as running, \
                mock.patch.object(USAGE.subprocess, "Popen", return_value=mock.Mock(pid=123)) as launch:
            self.assertEqual(USAGE._grok_bot_helper_start("fixture"), (True, True))
            self.assertEqual(launch.call_args.args[0][-2], str(expected))
            # The accounts share a result path. Simulate the first helper's
            # lifetime without probing an unrelated PID on the test host.
            self.assertEqual(USAGE._grok_bot_helper_start("other-account"), (True, False))
            launch.assert_called_once()
            self.assertEqual(json.loads(state.read_text())["marker"], "fixture")
            running.return_value = False
            self.assertEqual(USAGE._grok_bot_helper_start("other-account"), (True, True))
            self.assertEqual(launch.call_count, 2)
            self.assertEqual(launch.call_args.args[0][-2], "")

    def test_last_years_files_are_removed(self):
        directory = Path(USAGE._grok_bot_event_dir())
        directory.mkdir(parents=True)
        old = directory / f"{self.today.year - 1}-12-31.json"
        old.write_text("[]", encoding="utf-8")
        self.merge(self.payload(self.today, [self.event(self.today, 1)]))
        self.assertFalse(old.exists())

    @unittest.skipUnless(sys.platform == "darwin", "Uses the macOS Grok Bot helper and authorization")
    def test_the_helper_is_asked_only_for_recent_days(self):
        self.merge(self.payload(self.today, [self.event(self.today, 1)]))
        args_file = Path(self.tmp.name) / "args"
        script = Path(self.tmp.name) / "helper.sh"
        script.write_text(f"#!/bin/sh\necho \"$@\" > '{args_file}'\nexit 2\n", encoding="utf-8")
        script.chmod(0o700)
        with mock.patch.object(USAGE, "_grok_bot_helper_path", return_value=str(script)), \
                mock.patch.object(USAGE, "_grok_bot_authorization_generation", return_value=1):
            running, started = USAGE._grok_bot_helper_start("marker")
            import time
            for _ in range(50):
                if args_file.exists():
                    break
                time.sleep(0.05)
        self.assertTrue(running and started)
        self.assertEqual(args_file.read_text().split(),
                         ["--grok-bot-data-json", "--since", str(USAGE._grok_bot_events_since())])
