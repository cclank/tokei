import builtins
import atexit
import importlib.util
import json
import os
import shutil
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "usage.30s.py"

# usage.30s.py 在导入时就把 HOME 展开成 ~/.codex、~/.tokei/ledger.json 等路径常量,
# 必须在 exec_module 之前换成沙箱,否则真实账本会把毕生用量并进 scan 结果。
_SANDBOX_HOME = tempfile.mkdtemp(prefix="tokei-test-home-")
os.environ["HOME"] = _SANDBOX_HOME
os.environ["USERPROFILE"] = _SANDBOX_HOME
os.environ.pop("T3CODE_HOME", None)
os.environ.setdefault("TOKEI_AUTO_PRICING", "0")
atexit.register(shutil.rmtree, _SANDBOX_HOME, True)

SPEC = importlib.util.spec_from_file_location("tokei_usage", SCRIPT)
USAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(USAGE)

# ledger_reconcile 会兜底回填"仅账本有"的天,进程内缓存不清会让前一个用例的天数漏进后一个。
_TESTCASE_RUN = unittest.TestCase.run


def _run_with_clean_ledger(self, *args, **kwargs):
    USAGE._LEDGER_CACHE["data"] = None
    USAGE._LEDGER_CACHE["dirty"] = False
    return _TESTCASE_RUN(self, *args, **kwargs)


unittest.TestCase.run = _run_with_clean_ledger


class _Response:
    def __init__(self, payload, url=None):
        self.payload = json.dumps(payload).encode()
        self.url = url or USAGE._CODEX_USAGE_URL

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False

    def geturl(self):
        return self.url

    def read(self, limit):
        return self.payload[:limit]


class CodexQuotaValuesTests(unittest.TestCase):
    def setUp(self):
        self.patchers = [
            mock.patch.object(USAGE, "_codex_is_custom_provider", return_value=False),
        ]
        for patcher in self.patchers:
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_three_day_old_active_week_is_stale_until_a_real_reading_arrives(self):
        now = 1_800_000_000
        limits = {"secondary": {"used_percent": 56, "resets_at": now + 86400}}
        old = USAGE._codex_quota_values(limits, now, updated=now - 3 * 86400)
        self.assertEqual(old["pw"], 56)
        self.assertTrue(old["pw_stale"])
        self.assertFalse(old["p5_stale"])
        self.assertFalse(USAGE._codex_quota_values(limits, now, updated=now - 3600)["pw_stale"])
        fresh = {"secondary": {"used_percent": 6, "resets_at": now + 6 * 86400}}
        current = USAGE._codex_quota_values(fresh, now, updated=now)
        self.assertEqual(current["pw"], 6)
        self.assertFalse(current["pw_stale"])

    def test_monthly_only_workspace_limit_is_remaining_and_never_a_weekly_or_5h_reading(self):
        now, reset = 1_800_000_000, 1_801_000_000
        for unit in ("credit", "usd", None):
            details = {"limit": "5000", "used": "650", "remaining_percent": 87, "reset_at": reset}
            if unit:
                details["unit"] = unit
            limits = USAGE._codex_live_to_limits({"plan_type": "enterprise", "rate_limit": None,
                "spend_control": {"individual_limit": details, "reached": False}})
            self.assertTrue(USAGE._codex_limits_have_active_window(limits, now))
            self.assertNotIn("5000", json.dumps(limits))
            self.assertNotIn("650", json.dumps(limits))
            self.assertEqual(USAGE._codex_week_slot(limits), (None, None))
            values = USAGE._codex_quota_values(limits, now, updated=now)
            self.assertIsNone(values["p5"])
            self.assertIsNone(values["pw"])
            self.assertEqual(values["monthly_quota"],
                             {"remaining": 87, "reset": reset, "below_one": False, "stale": False})
            synced = USAGE._sync_safe_usage_payload({"codex": values})["codex"]
            self.assertNotIn("monthly_quota", synced)
            self.assertIn("monthly_quota", values)
            for at, read in ((reset, reset - 10), (now, now - 3 * 86400)):
                old = USAGE._codex_quota_values(limits, at, consumed={"p5": 0, "pw": 0}, updated=read)
                self.assertTrue(old["monthly_quota"]["stale"])
                self.assertEqual(old["monthly_quota"]["remaining"], 87)

    def test_monthly_log_snapshot_alongside_two_independent_limits(self):
        data = {"limit_id": "codex", "plan_type": "enterprise",
                "primary": {"window_minutes": 300, "used_percent": 20, "resets_at": 1000},
                "secondary": {"window_minutes": 10080, "used_percent": 23, "resets_at": 2000},
                "individual_limit": {"unit": "usd", "limit": "500", "used": "499.99",
                                     "remaining_percent": 0, "resets_at": 3000},
                "spend_control_reached": False}
        usage = USAGE._codex_quota_values(data, now_epoch=100)
        self.assertEqual((usage["p5"], usage["pw"]), (20, 23))
        self.assertEqual(usage["monthly_quota"],
                         {"remaining": 0, "below_one": True, "reset": 3000, "stale": False})
        data["spend_control_reached"] = True
        self.assertFalse(USAGE._codex_quota_values(data, 100)["monthly_quota"]["below_one"])
        for days in (28, 29, 30, 31):
            monthly = {"window_minutes": days * 1440, "used_percent": 13, "resets_at": 3000}
            for name in ("primary", "secondary"):
                result = USAGE._codex_quota_values({name: monthly}, now_epoch=100)
                self.assertEqual(result["monthly_quota"]["remaining"], 87)
                self.assertIsNone(result["p5"])
                self.assertIsNone(result["pw"])

    def test_skip_unlimited_missing_and_malformed_workspace_limits(self):
        for patch in ({"unit": "other"}, {"limit": "unlimited"}, {"remaining_percent": -1},
                      {"remaining_percent": 101}, {"remaining_percent": False}, {"remaining_percent": None},
                      {"reset_at": "bad"}, {"reset_at": -1}):
            item = {"remaining_percent": 87, "unit": "credit", "reset_at": 1800000000, **patch}
            self.assertIsNone(USAGE._codex_live_to_limits({"spend_control": {"individual_limit": item}}))
        self.assertIsNone(USAGE._codex_live_to_limits({"plan_type": "enterprise"}))

    def test_legacy_primary_5h_secondary_week(self):
        limits = {
            "primary": {"used_percent": 25.0, "window_minutes": 300, "resets_at": 200},
            "secondary": {"used_percent": 40.0, "window_minutes": 10080, "resets_at": 300},
        }

        self.assertEqual(
            USAGE._codex_quota_values(limits, now_epoch=100),
            {"p5": 25.0, "pw": 40.0, "r5": 200, "rw": 300,
             "p5_stale": False, "pw_stale": False},
        )

    def test_week_only_primary(self):
        limits = {
            "primary": {"used_percent": 1.0, "window_minutes": 10080, "resets_at": 300},
            "secondary": None,
        }

        self.assertEqual(
            USAGE._codex_quota_values(limits, now_epoch=100),
            {"p5": None, "pw": 1.0, "r5": None, "rw": 300,
             "p5_stale": False, "pw_stale": False},
        )

    def test_expired_window_without_local_usage_cannot_prove_a_full_balance(self):
        limits = {
            "primary": {"used_percent": 90.0, "window_minutes": 10080, "resets_at": 99},
        }

        self.assertEqual(
            USAGE._codex_quota_values(limits, now_epoch=100, consumed={"pw": 0}),
            {"p5": None, "pw": 90.0, "r5": None, "rw": 99,
             "p5_stale": False, "pw_stale": True},
        )

    def test_each_reset_waits_for_an_observation_in_the_new_window(self):
        limits = {"primary": {"used_percent": 0, "window_minutes": 300, "resets_at": 100},
                  "secondary": {"used_percent": 24, "window_minutes": 10080, "resets_at": 200}}
        for now, expired in [(99, (False, False)), (100, (True, False)), (200, (True, True))]:
            values = USAGE._codex_quota_values(limits, now, {"p5": 0, "pw": 0}, updated=90)
            self.assertEqual((values["p5_stale"], values["pw_stale"]), expired)
            self.assertEqual((values["p5"], values["pw"]), (0, 24))
            self.assertEqual((values["r5"], values["rw"]), (100, 200))

    def test_malformed_window_cannot_poison_an_independent_reading(self):
        for bad in ({"used_percent": 0, "resets_at": "broken"}, {"used_percent": False},
                    {"used_percent": -1}, {"used_percent": 101}, {"used_percent": float("nan")}):
            limits = {"primary": bad, "secondary": {"used_percent": 24, "resets_at": 200}}
            values = USAGE._codex_quota_values(limits, 100)
            self.assertIsNone(values["p5"])
            self.assertEqual(values["pw"], 24)
        for bad in ({"used_percent": False}, {"used_percent": "nan"}, {"used_percent": 24, "reset_at": "bad"}):
            live = USAGE._codex_live_to_limits({"rate_limit": {
                "primary_window": bad, "secondary_window": {"used_percent": 24, "reset_at": 200}}})
            self.assertIsNone(live["primary"])
            self.assertEqual(live["secondary"]["used_percent"], 24)

    def test_cache_damage_or_write_failure_does_not_discard_a_valid_account_reading(self):
        now = int(datetime.now().timestamp())
        data = {"rate_limit": {"primary_window": {"used_percent": 24,
                 "limit_window_seconds": 604800, "reset_at": now + 300}}}
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(Path(tmp, "quota.json"))), \
                mock.patch.object(USAGE, "CODEX_AUTH", str(Path(tmp, "auth.json"))), \
                mock.patch.object(USAGE, "_codex_verified_get", return_value=json.dumps(data)) as get, \
                mock.patch.object(USAGE, "_atomic_write_json", side_effect=OSError("read-only cache")):
            Path(USAGE.CODEX_AUTH).write_text(json.dumps({"tokens": {
                "access_token": "fixture-token", "account_id": "fixture-account"}}))
            for state in ([], {"fetched_at": now, "limits": {"primary": ["bad"]}}, {}):
                Path(USAGE.CODEX_QUOTA_CACHE).write_text(json.dumps(state))
                limits, _, updated = USAGE.fetch_codex_live_limits()
                self.assertEqual(USAGE._codex_quota_values(limits, now, updated=updated)["pw"], 24)
            self.assertEqual(get.call_count, 3)

    def test_expired_window_with_usage_is_stale(self):
        limits = {
            "primary": {"used_percent": 90.0, "window_minutes": 10080, "resets_at": 99},
        }

        self.assertEqual(
            USAGE._codex_quota_values(limits, now_epoch=100, consumed={"pw": 12345}),
            {"p5": None, "pw": 90.0, "r5": None, "rw": 99,
             "p5_stale": False, "pw_stale": True},
        )

    def test_expired_window_without_consumption_data_is_stale(self):
        limits = {
            "primary": {"used_percent": 90.0, "window_minutes": 10080, "resets_at": 99},
        }

        self.assertEqual(
            USAGE._codex_quota_values(limits, now_epoch=100, consumed=None),
            {"p5": None, "pw": 90.0, "r5": None, "rw": 99,
             "p5_stale": False, "pw_stale": True},
        )

    def test_live_quota_rejects_cross_origin_redirect(self):
        payload = {
            "rate_limit": {
                "primary_window": {
                    "used_percent": 25,
                    "limit_window_seconds": 604800,
                    "reset_at": 200,
                },
            },
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            auth_path = Path(temp_dir) / "auth.json"
            cache_path = Path(temp_dir) / "cache.json"
            auth_path.write_text(json.dumps({
                "tokens": {
                    "access_token": "test-token",
                    "account_id": "test-account",
                },
            }))
            response = _Response(payload, url="https://example.com/usage")
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open", return_value=response):
                self.assertIsNone(USAGE.fetch_codex_live_limits())

    def test_live_quota_uses_initial_request_only_credentials(self):
        payload = {
            "rate_limit": {
                "primary_window": {
                    "used_percent": 25,
                    "limit_window_seconds": 604800,
                    "reset_at": 200,
                },
            },
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            auth_path = Path(temp_dir) / "auth.json"
            cache_path = Path(temp_dir) / "cache.json"
            auth_path.write_text(json.dumps({
                "tokens": {
                    "access_token": "test-token",
                    "account_id": "test-account",
                },
            }))
            opener = mock.Mock(return_value=_Response(payload))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open", opener):
                limits, _, _ = USAGE.fetch_codex_live_limits()

        request = opener.call_args.args[0]
        self.assertNotIn("Authorization", request.headers)
        self.assertEqual(
            request.unredirected_hdrs["Authorization"],
            "Bearer test-token",
        )
        self.assertEqual(limits["primary"]["used_percent"], 25.0)

    def test_recent_failure_uses_active_official_cache(self):
        now = USAGE.datetime.now().timestamp()
        auth = {
            "tokens": {
                "access_token": "test-token",
                "account_id": "test-account",
            },
        }
        account_key = USAGE._codex_auth_context(auth)["account_key"]
        limits = {
            "primary": {
                "used_percent": 69.0,
                "window_minutes": 10080,
                "resets_at": int(now + 3 * 24 * 3600),
            },
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            auth_path = Path(temp_dir) / "auth.json"
            auth_path.write_text(json.dumps(auth))
            cache_path.write_text(json.dumps({
                "fetched_at": now - 3600,
                "last_failure_at": now,
                "limits": limits,
                "plan": "pro",
                "account_key": account_key,
            }))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open") as opener:
                cached_limits, plan, fetched_at = USAGE.fetch_codex_live_limits()

        opener.assert_not_called()
        self.assertEqual(cached_limits["primary"]["used_percent"], 69.0)
        self.assertEqual(plan, "pro")
        self.assertEqual(fetched_at, now - 3600)

    def test_recent_failure_rejects_cache_after_window_reset(self):
        now = USAGE.datetime.now().timestamp()
        auth = {
            "tokens": {
                "access_token": "test-token",
                "account_id": "test-account",
            },
        }
        account_key = USAGE._codex_auth_context(auth)["account_key"]
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            auth_path = Path(temp_dir) / "auth.json"
            auth_path.write_text(json.dumps(auth))
            cache_path.write_text(json.dumps({
                "fetched_at": now - 3600,
                "last_failure_at": now,
                "limits": {
                    "primary": {
                        "used_percent": 69.0,
                        "window_minutes": 10080,
                        "resets_at": int(now - 1),
                    },
                },
                "plan": "pro",
                "account_key": account_key,
            }))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)):
                self.assertIsNone(USAGE.fetch_codex_live_limits())

    def test_official_cache_is_scoped_to_codex_account(self):
        now = USAGE.datetime.now().timestamp()
        auth = {
            "tokens": {
                "access_token": "test-token",
                "account_id": "current-account",
            },
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            auth_path = Path(temp_dir) / "auth.json"
            auth_path.write_text(json.dumps(auth))
            cache_path.write_text(json.dumps({
                "fetched_at": now - 3600,
                "last_failure_at": now,
                "limits": {
                    "primary": {
                        "used_percent": 69.0,
                        "window_minutes": 10080,
                        "resets_at": int(now + 3600),
                    },
                },
                "account_key": "different-account",
            }))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open", side_effect=OSError("offline")):
                self.assertIsNone(USAGE.fetch_codex_live_limits())

    def test_newer_local_snapshot_wins_over_stale_official_cache(self):
        self.assertFalse(USAGE._codex_live_snapshot_is_current(
            1_700_000_000, "2023-11-14T22:13:21+00:00"))
        self.assertTrue(USAGE._codex_live_snapshot_is_current(
            1_700_000_002, "2023-11-14T22:13:21+00:00"))

    def test_exhausted_limits_sleeps_until_reset(self):
        """额度用尽 (used_percent >= 100) 且离重置仍有时长时，在重置前不发网络请求。"""
        now = USAGE.datetime.now().timestamp()
        auth = {
            "tokens": {
                "access_token": "test-token",
                "account_id": "current-account",
            },
        }
        account_key = USAGE._codex_auth_context(auth)["account_key"]
        auth_key = USAGE._codex_auth_context(auth)["auth_key"]
        limits = {
            "primary": {
                "used_percent": 100.0,
                "window_minutes": 300,
                "resets_at": int(now + 1800),
            },
            "secondary": {
                "used_percent": 45.0,
                "window_minutes": 10080,
                "resets_at": int(now + 86400),
            },
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            auth_path = Path(temp_dir) / "auth.json"
            auth_path.write_text(json.dumps(auth))
            cache_path.write_text(json.dumps({
                "fetched_at": now - 600,  # 10 分钟前获取，已超过 300s TTL
                "limits": limits,
                "plan": "plus",
                "account_key": account_key,
                "auth_key": auth_key,
            }))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open") as opener:
                cached_limits, plan, fetched_at = USAGE.fetch_codex_live_limits()

        opener.assert_not_called()
        self.assertEqual(cached_limits["primary"]["used_percent"], 100.0)
        self.assertEqual(plan, "plus")
        self.assertEqual(fetched_at, now - 600)

    def test_exhausted_limits_recheck_hourly(self):
        """耗尽时放慢到每小时复查，不是一直睡到重置：提前重置、升级套餐要能看到。"""
        now = USAGE.datetime.now().timestamp()
        limits = {
            "primary": {"used_percent": 100.0, "window_minutes": 300,
                        "resets_at": int(now + 86400)},
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            cache_path.write_text(json.dumps({
                "fetched_at": now,
                "limits": limits,
            }))
            recheck = USAGE._QUOTA_EXHAUSTED_RECHECK_TTL
            with mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)):
                self.assertIsNotNone(USAGE._cached_codex_live_limits(
                    USAGE._CODEX_QUOTA_TTL, now_epoch=now + recheck - 60))
                self.assertIsNone(USAGE._cached_codex_live_limits(
                    USAGE._CODEX_QUOTA_TTL, now_epoch=now + recheck + 60))

    def test_exhausted_limits_do_not_hide_another_windows_reset(self):
        """周额度耗尽时，5h 窗口过了重置时刻照样要刷新。"""
        now = USAGE.datetime.now().timestamp()
        limits = {
            "primary": {"used_percent": 60.0, "resets_at": int(now - 1)},
            "secondary": {"used_percent": 100.0, "resets_at": int(now + 86400)},
        }
        self.assertIsNone(USAGE._codex_limits_exhausted_reset_at(limits, now_epoch=now))
        limits["primary"]["resets_at"] = int(now + 60)
        self.assertEqual(
            USAGE._codex_limits_exhausted_reset_at(limits, now_epoch=now),
            int(now + 86400))

    def test_recent_cache_expires_at_the_first_reset_even_with_a_live_week(self):
        now = 1_800_000_000
        cached = {"fetched_at": now - 20, "limits": {
            "primary": {"used_percent": 95, "window_minutes": 300, "resets_at": now},
            "secondary": {"used_percent": 15, "window_minutes": 10080, "resets_at": now + 86400}}}
        with mock.patch.object(USAGE, "_load_json", return_value=cached):
            self.assertIsNotNone(USAGE._cached_codex_live_limits(300, now_epoch=now - 1))
            self.assertIsNone(USAGE._cached_codex_live_limits(300, now_epoch=now))
            self.assertIsNone(USAGE._cached_codex_live_limits(300, now_epoch=now + 2))
            cached["fetched_at"] = now + 900
            self.assertIsNone(USAGE._cached_codex_live_limits(300, now_epoch=now - 1))

    def test_exhausted_limits_refreshes_once_reset_reached(self):
        """重置时间一到，缓存视为过期，立即发起联网请求更新额度。"""
        now = USAGE.datetime.now().timestamp()
        auth = {
            "tokens": {
                "access_token": "test-token",
                "account_id": "current-account",
            },
        }
        account_key = USAGE._codex_auth_context(auth)["account_key"]
        auth_key = USAGE._codex_auth_context(auth)["auth_key"]
        cached_limits = {
            "primary": {
                "used_percent": 100.0,
                "window_minutes": 300,
                "resets_at": int(now - 1),  # 已到达重置时间
            },
        }
        fresh_payload = {
            "rate_limit": {
                "primary_window": {
                    "used_percent": 0.0,
                    "limit_window_seconds": 18000,
                    "reset_at": int(now + 18000),
                },
            },
            "plan_type": "plus",
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            auth_path = Path(temp_dir) / "auth.json"
            auth_path.write_text(json.dumps(auth))
            cache_path.write_text(json.dumps({
                "fetched_at": now - 900,
                "limits": cached_limits,
                "plan": "plus",
                "account_key": account_key,
                "auth_key": auth_key,
            }))
            opener = mock.Mock(return_value=_Response(fresh_payload))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open", opener):
                limits, plan, fetched_at = USAGE.fetch_codex_live_limits()

        opener.assert_called_once()
        self.assertEqual(limits["primary"]["used_percent"], 0.0)

    def test_exhausted_limits_with_positive_credits_does_not_sleep(self):
        """如果有正余额 Credits 可供调用，不视为彻底耗尽。"""
        now = USAGE.datetime.now().timestamp()
        auth = {
            "tokens": {
                "access_token": "test-token",
                "account_id": "current-account",
            },
        }
        account_key = USAGE._codex_auth_context(auth)["account_key"]
        auth_key = USAGE._codex_auth_context(auth)["auth_key"]
        cached_limits = {
            "primary": {
                "used_percent": 100.0,
                "window_minutes": 300,
                "resets_at": int(now + 1800),
            },
            "credits": {
                "has_credits": True,
                "balance": "25.0",
            },
        }
        fresh_payload = {
            "rate_limit": {
                "primary_window": {
                    "used_percent": 100.0,
                    "limit_window_seconds": 18000,
                    "reset_at": int(now + 1500),
                },
            },
            "credits": {"has_credits": True, "balance": "24.0"},
            "plan_type": "plus",
        }
        with tempfile.TemporaryDirectory() as temp_dir:
            cache_path = Path(temp_dir) / "cache.json"
            auth_path = Path(temp_dir) / "auth.json"
            auth_path.write_text(json.dumps(auth))
            cache_path.write_text(json.dumps({
                "fetched_at": now - 900,
                "limits": cached_limits,
                "plan": "plus",
                "account_key": account_key,
                "auth_key": auth_key,
            }))
            opener = mock.Mock(return_value=_Response(fresh_payload))
            with mock.patch.object(USAGE, "CODEX_AUTH", str(auth_path)), \
                    mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(cache_path)), \
                    mock.patch("urllib.request.OpenerDirector.open", opener):
                limits, plan, fetched_at = USAGE.fetch_codex_live_limits()

        opener.assert_called_once()


def _epoch(year, month, day, hour=0, minute=0):
    return int(datetime(year, month, day, hour, minute).timestamp())


class CodexUsedSinceTests(unittest.TestCase):
    def days(self):
        boundary = [0] * 24
        boundary[3] = 40
        boundary[9] = 80
        later = [0] * 24
        later[1] = 230
        return {
            "2026-08-09": {"in": 500, "out": 50, "hours": [0] * 24},
            "2026-08-10": {"in": 100, "out": 20, "hours": boundary},
            "2026-08-11": {"in": 200, "out": 30, "hours": later},
        }

    def test_boundary_day_is_sliced_from_the_reset_hour(self):
        self.assertEqual(
            USAGE._codex_used_since(self.days(), _epoch(2026, 8, 10, 6)), 310)

    def test_reset_at_midnight_keeps_the_whole_boundary_day(self):
        self.assertEqual(
            USAGE._codex_used_since(self.days(), _epoch(2026, 8, 10)), 350)

    def test_reset_in_the_future_reports_no_usage(self):
        self.assertEqual(
            USAGE._codex_used_since(self.days(), _epoch(2026, 8, 12)), 0)

    def test_boundary_day_without_hours_counts_the_whole_day(self):
        days = self.days()
        days["2026-08-10"].pop("hours")

        self.assertEqual(
            USAGE._codex_used_since(days, _epoch(2026, 8, 10, 6)), 350)

    def test_missing_reset_time_is_unknown_not_zero(self):
        self.assertIsNone(USAGE._codex_used_since(self.days(), None))


class CodexScanFreshnessTests(unittest.TestCase):
    RESET = _epoch(2024, 1, 8, 2)

    def token_count(self, hour, minute, total, last, rate_limits=None):
        payload = {
            "type": "token_count",
            "info": {
                "total_token_usage": {
                    "input_tokens": total[0],
                    "cached_input_tokens": total[1],
                    "output_tokens": total[2],
                    "reasoning_output_tokens": total[3],
                },
                "last_token_usage": {
                    "input_tokens": last[0],
                    "cached_input_tokens": last[1],
                    "output_tokens": last[2],
                    "reasoning_output_tokens": last[3],
                },
            },
        }
        if rate_limits:
            payload["rate_limits"] = rate_limits
        return json.dumps({
            "timestamp": datetime(2024, 1, 8, hour, minute).astimezone().isoformat(),
            "type": "event_msg",
            "payload": payload,
        })

    def bounds(self):
        day = datetime(2024, 1, 8, tzinfo=timezone.utc)
        return {
            "today": day,
            "yesterday": day - timedelta(days=1),
            "week": day,
            "last_week": day - timedelta(days=7),
            "last_week_end": day,
            "month": day.replace(day=1),
            "year": day.replace(month=1, day=1),
        }

    def scan(self, tmp, live=None):
        limits = {
            "limit_id": "codex",
            "plan_type": "pro",
            "primary": {"used_percent": 90.0, "window_minutes": 10080,
                        "resets_at": self.RESET},
            "secondary": None,
        }
        path = Path(tmp) / "rollout-freshness.jsonl"
        path.write_text("\n".join([
            json.dumps({
                "timestamp": "2024-01-08T00:00:00Z",
                "type": "session_meta",
                "payload": {"id": "freshness", "cwd": "/tmp/project"},
            }),
            self.token_count(0, 30, (100, 80, 10, 4), (100, 80, 10, 4),
                             rate_limits=limits),
            self.token_count(5, 0, (150, 120, 15, 6), (50, 40, 5, 2)),
        ]) + "\n", encoding="utf-8")

        with mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR",
                                  str(Path(tmp) / "archived_sessions")), \
                mock.patch.object(USAGE, "fetch_codex_live_limits", return_value=live):
            return USAGE.scan_codex(self.bounds(), {"v": USAGE._SCAN_CACHE_VERSION})

    def test_current_limits_and_plan_always_come_from_the_same_snapshot(self):
        live = {"primary": {"used_percent": 10, "window_minutes": 10080, "resets_at": self.RESET}}
        for plan, expected in [("promax", "promax"), ("prolite", "prolite"), (None, None), (42, None)]:
            with self.subTest(plan=plan), tempfile.TemporaryDirectory() as tmp:
                result = self.scan(tmp, (live, plan, self.RESET))
                self.assertEqual(result["plan"], expected)
                self.assertEqual(result["limits"]["primary"]["used_percent"], 10)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.scan(tmp, (dict(live, plan_type="promax"), None, self.RESET))["plan"],
                             "promax")
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.scan(tmp, (live, "promax", self.RESET - 7200))["plan"], "pro")

    def test_week_replay_needs_fresh_evidence_and_preserves_new_deadlines(self):
        at = self.RESET - 600
        def stamp(seconds):
            return datetime.fromtimestamp(seconds, timezone.utc).isoformat()
        def limits(used, reset):
            return {"plan_type": "pro", "primary": {"window_minutes": 10080,
                    "resets_at": reset, "used_percent": used}}
        for used, offset, expected in [(100, -86400, 0), (0, 90, 0), (1, 90, 1), (2, 0, 2)]:
            reset = self.RESET + 86400
            source = limits(used, reset + offset)
            entry = {"limits": source, "limits_ts": stamp(at), "week_since": stamp(at - 500),
                     "plan": "pro"}
            live = (limits(0 if offset else 25, reset), "pro", at - 20)
            chosen, observed = USAGE._codex_resolve_week(entry, [], live, at)
            self.assertEqual(chosen["primary"]["used_percent"], expected)
            self.assertEqual(observed, at if expected == used else at - 20)
            self.assertEqual(source["primary"]["used_percent"], used)
            self.assertEqual(USAGE._codex_resolve_week(entry, [], (*live[:2], at - 400), at), (source, at))

    def test_two_resumed_sessions_preserve_a_third_refill_and_new_five_hour_window(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(Path(tmp, "archive"))):
            def write(name, minute, used, reset):
                limits = {"limit_id": "codex", "plan_type": "pro",
                          "primary": {"window_minutes": 300, "used_percent": 0 if minute == 8 else 99,
                                      "resets_at": self.RESET + minute * 60},
                          "secondary": {"window_minutes": 10080, "used_percent": used, "resets_at": reset}}
                with Path(tmp, "rollout-" + name + ".jsonl").open("a") as out:
                    out.write(self.token_count(1, minute, (10, 0, 1, 0), (10, 0, 1, 0), limits) + "\n")
            write("a", 1, 100, self.RESET)
            write("b", 2, 100, self.RESET)
            write("fresh", 6, 0, self.RESET + 86400)
            write("a", 7, 100, self.RESET)
            write("b", 8, 100, self.RESET)
            result = USAGE.scan_codex(self.bounds(), {}, local_only=True)
            slots = USAGE._codex_quota_values(result["limits"], now_epoch=0)
            self.assertEqual((slots["pw"], slots["rw"]), (0, self.RESET + 86400))
            self.assertEqual((slots["p5"], slots["r5"]), (0, self.RESET + 480))
            write("b", 14, 100, self.RESET)
            older = USAGE.scan_codex(self.bounds(), {}, local_only=True)
            self.assertEqual(older["limits"]["secondary"]["used_percent"], 100)

    def test_resumed_session_cannot_replay_an_older_week_or_a_stale_percentage(self):
        def row(minute, used, reset):
            return self.token_count(1, minute, (100, 80, 10, 4), (100, 80, 10, 4),
                                    {"limit_id": "codex", "plan_type": "pro",
                                     "primary": {"window_minutes": 10080, "used_percent": used,
                                                 "resets_at": reset}})
        reset = self.RESET + 86400
        for old, current, old_reset, expected in [
                (100, 0, self.RESET, 0), (76, 78, reset, 78),
                (0, 2, reset + 86400, 0), (0, 2, reset, 0), (80, 78, reset, 80)]:
            with self.subTest(old=old, current=current, reset=old_reset), tempfile.TemporaryDirectory() as tmp, \
                    mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                    mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(Path(tmp, "archive"))):
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                resumed = Path(tmp, "rollout-resumed.jsonl")
                resumed.write_text(row(1, old, old_reset) + "\n")
                Path(tmp, "rollout-active.jsonl").write_text(row(6, current, reset) + "\n")
                first = USAGE.scan_codex(self.bounds(), cache, local_only=True)
                with resumed.open("a") as handle:
                    handle.write(row(7, old, old_reset) + "\n")
                result = USAGE.scan_codex(self.bounds(), cache, local_only=True)
                self.assertEqual(result["limits"]["primary"]["used_percent"], expected)
                if expected == current:
                    self.assertEqual(result["limits_updated"], first["limits_updated"])

    def test_resuming_replayed_five_hour_slot_cannot_hide_exhaustion(self):
        def row(minute, used, remaining_offset=0, week=15, plan="pro", week_offset=0):
            limits = {"limit_id": "codex", "plan_type": plan,
                      "primary": {"window_minutes": 300, "used_percent": used,
                                  "resets_at": self.RESET + remaining_offset},
                      "secondary": {"window_minutes": 10080, "used_percent": week,
                                    "resets_at": self.RESET + 86400 + week_offset}}
            return self.token_count(1, minute, (10, 0, 1, 0), (10, 0, 1, 0), limits)

        for latest, offset, plan, minute, initial, observed_week, expected in [
                (95, -60, "pro", 7, {}, 16, 100), (95, 0, "pro", 7, {}, 16, 100),
                (95, 0, "free", 7, {}, 16, 95), (95, 0, "pro", 15, {}, 16, 95),
                (95, -1200, "pro", 7, {}, 16, 95), (0, 0, "pro", 7, {}, 16, 0),
                (96, 0, "pro", 7, {}, 16, 96), (95, 0, "pro", 7, {"plan": "free"}, 16, 95),
                (95, 0, "pro", 7, {"week_offset": 86400}, 16, 95),
                (95, 0, "pro", 7, {}, 27, 95), (95, 0, "pro", 7, {}, 1, 95)]:
            with self.subTest(latest=latest, offset=offset, plan=plan, minute=minute), \
                    tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                    mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(Path(tmp, "archive"))):
                resumed = Path(tmp, "rollout-old.jsonl")
                resumed.write_text(row(1, 95, **initial) + "\n")
                Path(tmp, "rollout-active.jsonl").write_text(row(6, 100, offset, observed_week, plan) + "\n")
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                USAGE.scan_codex(self.bounds(), cache, local_only=True)
                with resumed.open("a") as handle:
                    handle.write(row(minute, latest) + "\n")
                for source in (cache, {}):
                    result = USAGE.scan_codex(self.bounds(), source, local_only=True)
                    values = USAGE._codex_quota_values(result["limits"], now_epoch=0)
                    self.assertEqual(values["p5"], expected)
                    if expected == 100:
                        self.assertEqual((values["pw"], values["r5"]), (16, self.RESET + offset))
                        self.assertEqual(result["limits_updated"], _epoch(2024, 1, 8, 1, 6))

    def test_scan_reports_reading_time_and_usage_since_reset(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = self.scan(tmp)

        self.assertEqual(result["limits_updated"], _epoch(2024, 1, 8, 0, 30))
        # 重置点在 02:00,只有 05:00 那笔(50 输入 + 5 输出)算在窗口翻篇之后
        self.assertEqual(result["limits_consumed"], {"p5": None, "pw": 55})

    def test_current_official_balance_survives_a_newer_log_with_only_a_retired_window(self):
        at = _epoch(2024, 1, 8, 1, 30)
        for bad in ({"used_percent": 0, "resets_at": at - 120},
                    {"used_percent": 0, "resets_at": "bad"}, {}):
            with tempfile.TemporaryDirectory() as tmp, \
                    mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                    mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(Path(tmp, "archive"))):
                Path(tmp, "rollout-retired.jsonl").write_text(self.token_count(
                    1, 30, (10, 0, 1, 0), (10, 0, 1, 0),
                    {"limit_id": "codex", "secondary": bad}) + "\n")
                live = {"secondary": {"used_percent": 24, "resets_at": at + 86400}}
                with mock.patch.object(USAGE, "fetch_codex_live_limits", return_value=(live, "pro", at - 30)):
                    result = USAGE.scan_codex(self.bounds(), {})
                self.assertEqual((result["limits"], result["limits_updated"]), (live, at - 30))
                self.assertEqual(result["ranges"]["all"]["in"], 10)

    def test_failed_quota_refresh_does_not_hide_usage_and_recovers_without_rescanning(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(Path(tmp, "archive"))):
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            def limits(used, reset):
                return {"limit_id": "codex", "primary": {"window_minutes": 10080,
                        "used_percent": used, "resets_at": reset}}
            Path(tmp, "rollout-206.jsonl").write_text(
                self.token_count(0, 10, (100, 80, 10, 4), (100, 80, 10, 4),
                                 limits(50, self.RESET)) + "\n")
            now = self.RESET + 60
            for live, used, stale in [(None, 50, True), ((limits(24, now + 604800), "pro", now), 24, False),
                                      ((limits(0, now + 604800), "pro", now), 0, False)]:
                with mock.patch.object(USAGE, "fetch_codex_live_limits", return_value=live):
                    result = USAGE.scan_codex(self.bounds(), cache)
                values = USAGE._codex_quota_values(result["limits"], now, result["limits_consumed"],
                                                   updated=result["limits_updated"])
                self.assertEqual((values["pw"], values["pw_stale"]), (used, stale))
                self.assertEqual(result["ranges"]["all"]["in"], 100)
                self.assertEqual(result["ranges"]["all"]["out"], 10)

    def test_invalid_log_quota_does_not_drop_the_token_count(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "CODEX_DIR", tmp), \
                mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(Path(tmp, "archive"))):
            Path(tmp, "rollout-bad-quota.jsonl").write_text(
                self.token_count(0, 10, (100, 0, 10, 0), (100, 0, 10, 0), ["unusable"]) + "\n")
            result = USAGE.scan_codex(self.bounds(), {}, local_only=True)
            self.assertEqual(result["ranges"]["all"]["in"], 100)
            self.assertIsNone(result["limits"])

    def test_expired_reading_with_usage_is_reported_stale(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = self.scan(tmp)

        values = USAGE._codex_quota_values(
            result["limits"], now_epoch=self.RESET + 3600,
            consumed=result["limits_consumed"])

        self.assertTrue(values["pw_stale"])
        self.assertEqual(values["pw"], 90.0)
        self.assertEqual(values["rw"], self.RESET)


class CodexCustomProviderTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.config_path = Path(self.tmp.name) / "config.toml"
        self.quota_cache_path = Path(self.tmp.name) / "quota_cache.json"
        self.reset_cards_cache_path = Path(self.tmp.name) / "reset_cards_cache.json"
        self.auth_path = Path(self.tmp.name) / "auth.json"
        self.auth_path.write_text(json.dumps({
            "tokens": {"access_token": "test-token", "account_id": "test-account"}
        }))
        self.patchers = [
            mock.patch.object(USAGE, "CODEX_CONFIG", str(self.config_path)),
            mock.patch.object(USAGE, "CODEX_QUOTA_CACHE", str(self.quota_cache_path)),
            mock.patch.object(USAGE, "CODEX_RESET_CARDS_CACHE", str(self.reset_cards_cache_path)),
            mock.patch.object(USAGE, "CODEX_AUTH", str(self.auth_path)),
        ]
        for patcher in self.patchers:
            patcher.start()
            self.addCleanup(patcher.stop)

    def _write_config(self, text):
        self.config_path.write_text(text)

    def test_is_custom_provider_with_explicit_custom(self):
        self._write_config('model_provider = "custom"\nmodel = "deepseek-v4-flash"\n')
        self.assertTrue(USAGE._codex_is_custom_provider())

    def test_is_not_custom_provider_with_openai(self):
        self._write_config('model_provider = "openai"\nmodel = "gpt-5.5"\n')
        self.assertFalse(USAGE._codex_is_custom_provider())

    def test_is_not_custom_provider_without_config(self):
        self.assertFalse(USAGE._codex_is_custom_provider())

    def test_declared_but_unused_provider_block_stays_official(self):
        # 只准备了 provider 段、没把 model_provider 指过去的人还在用官方额度，
        # 误判成第三方会把他们的额度卡整块藏掉。
        self._write_config('[model_providers.packycode]\nbase_url = "https://x"\n')
        self.assertFalse(USAGE._codex_is_custom_provider())

    def test_custom_provider_detected_without_tomllib(self):
        # macOS 自带的 /usr/bin/python3 是 3.9，没有 tomllib；模块级 import 会让
        # 整个脚本崩掉，所以走惰性导入 + 回退解析，这里锁住回退路径。
        self._write_config('model_provider = "packycode"\n'
                           '[model_providers.packycode]\nbase_url = "https://x"\n')
        real_import = builtins.__import__

        def no_tomllib(name, *args, **kwargs):
            if name == "tomllib":
                raise ImportError("no tomllib on 3.9")
            return real_import(name, *args, **kwargs)

        with mock.patch.object(builtins, "__import__", side_effect=no_tomllib):
            self.assertEqual(USAGE._codex_config()["model_provider"], "packycode")
            self.assertTrue(USAGE._codex_is_custom_provider())

    def test_live_quota_skipped_for_custom_provider(self):
        self._write_config('model_provider = "custom"\n')
        # Pre-populate a stale official cache to prove it gets cleared.
        self.quota_cache_path.write_text(json.dumps({
            "fetched_at": 1_785_000_000,
            "limits": {"primary": {"used_percent": 80.0}},
            "plan": "pro",
        }))
        opener = mock.Mock(side_effect=AssertionError("should not call API"))
        with mock.patch("urllib.request.OpenerDirector.open", opener):
            self.assertIsNone(USAGE.fetch_codex_live_limits())
        self.assertFalse(self.quota_cache_path.exists())

    def test_reset_cards_survive_for_custom_provider(self):
        # 重置卡挂在 OpenAI 账号上，临时切到第三方中转不会让卡消失；
        # 按 provider 屏蔽会既藏掉卡、又删掉本地缓存。
        self._write_config('model_provider = "custom"\n')
        now = 1_785_000_000
        auth_context = USAGE._codex_auth_context(json.loads(self.auth_path.read_text()))
        self.reset_cards_cache_path.write_text(json.dumps({
            "account_key": auth_context["account_key"],
            "auth_key": auth_context["auth_key"],
            "next_attempt_at": now + 3600,
            "cards": {"count": 1, "expires": [now + 86400], "updated": now - 60},
        }))
        opener = mock.Mock(side_effect=AssertionError("should not call API"))
        with mock.patch("urllib.request.OpenerDirector.open", opener):
            cards = USAGE.fetch_codex_reset_cards(now_epoch=now)
        self.assertEqual(cards["count"], 1)
        self.assertEqual(cards["expires"], [now + 86400])
        self.assertTrue(self.reset_cards_cache_path.exists())

    def test_iter_records_parses_token_count_with_ordinal_field(self):
        """Custom-provider Codex logs insert an 'ordinal' field between timestamp and type."""
        session_path = Path(self.tmp.name) / "rollout-ordinal.jsonl"
        session_path.write_text(json.dumps({
            "timestamp": "2026-08-07T08:00:01.000Z",
            "ordinal": 0,
            "type": "session_meta",
            "payload": {"model": "deepseek-v4-flash"}
        }) + "\n" + json.dumps({
            "timestamp": "2026-08-07T08:00:04.000Z",
            "ordinal": 18,
            "type": "event_msg",
            "payload": {
                "type": "token_count",
                "info": {
                    "last_token_usage": {
                        "input_tokens": 1000,
                        "cached_input_tokens": 800,
                        "output_tokens": 200,
                        "reasoning_output_tokens": 50,
                    }
                }
            }
        }) + "\n")
        records = list(USAGE._iter_codex_usage_records(str(session_path)))
        self.assertEqual(len(records), 2)
        self.assertEqual(records[0], ("model", "deepseek-v4-flash"))
        self.assertEqual(records[1][0], "token")


if __name__ == "__main__":
    unittest.main()
