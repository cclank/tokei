import json
import hashlib
import time
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


ROOT = Path(__file__).resolve().parents[1]


def _summary_payload(gemini_week_rem=0.5, gemini_5h_rem=0.0, third_party_5h_rem=1.0,
                     gemini_5h_reset="2026-12-03T18:33:00Z", gemini_week_reset="2026-12-09T08:00:00Z"):
    return {
        "groups": [
            {
                "displayName": "Gemini Models",
                "buckets": [
                    {
                        "bucketId": "gemini-weekly",
                        "remainingFraction": gemini_week_rem,
                        "resetTime": gemini_week_reset,
                    },
                    {
                        "bucketId": "gemini-5h",
                        "remainingFraction": gemini_5h_rem,
                        "resetTime": gemini_5h_reset,
                    },
                ],
            },
            {
                "displayName": "Claude and GPT models",
                "buckets": [
                    {
                        "bucketId": "3p-weekly",
                        "remainingFraction": 0.8,
                        "resetTime": gemini_week_reset,
                    },
                    {
                        "bucketId": "3p-5h",
                        "remainingFraction": third_party_5h_rem,
                        "resetTime": gemini_5h_reset,
                    },
                ],
            },
        ]
    }


def _status_payload(email, plan="Google AI Pro"):
    return {
        "userStatus": {
            "email": email,
            "userTier": {"name": plan},
        }
    }


class AntigravityMultiAccountTests(unittest.TestCase):
    def setUp(self):
        self.old_user_dir = USAGE._USER_DIR
        self.old_cache = USAGE.PROVIDER_QUOTA_CACHE
        self.old_scan_cache = USAGE.ANTIGRAVITY_SCAN_CACHE
        self.old_credentials_cache = USAGE.ANTIGRAVITY_CREDENTIALS_CACHE
        self.old_accounts_cache = USAGE.ANTIGRAVITY_ACCOUNTS_CACHE
        self.old_env = dict(USAGE.os.environ)

    def tearDown(self):
        USAGE._USER_DIR = self.old_user_dir
        USAGE.PROVIDER_QUOTA_CACHE = self.old_cache
        USAGE.ANTIGRAVITY_SCAN_CACHE = self.old_scan_cache
        USAGE.ANTIGRAVITY_CREDENTIALS_CACHE = self.old_credentials_cache
        USAGE.ANTIGRAVITY_ACCOUNTS_CACHE = self.old_accounts_cache
        USAGE.os.environ.clear()
        USAGE.os.environ.update(self.old_env)

    def isolate(self, root: Path):
        os.environ["TOKEI_ANTIGRAVITY_HISTORY"] = "1"
        USAGE._USER_DIR = str(root)
        USAGE.PROVIDER_QUOTA_CACHE = str(root / "provider_quota_cache.json")
        USAGE.ANTIGRAVITY_SCAN_CACHE = str(root / "antigravity_scan_cache.json")
        USAGE.ANTIGRAVITY_CREDENTIALS_CACHE = str(root / "antigravity_credentials.json")
        USAGE.ANTIGRAVITY_ACCOUNTS_CACHE = str(root / "antigravity_accounts_cache.json")

    def test_single_account_has_no_other_accounts_while_running_or_closed(self):
        process = {"pid": 101, "csrf_token": "tok-a"}
        endpoints = [("https", 64101, "tok-a", True)]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.isolate(root)
            def fake_request(_ep, path, _body, **_kwargs):
                if path.endswith("GetUserStatus"):
                    return _status_payload("solo@gmail.com")
                return _summary_payload()

            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=fake_request):
                quota = USAGE.fetch_antigravity_quota()

            self.assertEqual(quota["account"], "solo@gmail.com")
            self.assertEqual(quota["other_accounts"], [])
            cache_file = root / "antigravity_accounts_cache.json"
            self.assertTrue(cache_file.is_file())
            if not USAGE._IS_WINDOWS:
                self.assertEqual(cache_file.stat().st_mode & 0o777, 0o600)
            saved = json.loads(cache_file.read_text(encoding="utf-8"))
            snap = saved["accounts"]["solo@gmail.com"]
            self.assertEqual(snap["plan"], "Google AI Pro")
            g5h = next(w for w in snap["windows"] if w["id"] == "antigravity-gemini-5h")
            self.assertEqual(g5h["used_pct"], 100.0)
            self.assertEqual(g5h["remaining_pct"], 0.0)
            self.assertIsNotNone(g5h["reset"])

            # Single-account user closing Antigravity must not see "other_accounts"
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[]):
                closed_quota = USAGE.fetch_antigravity_quota()
            self.assertEqual(closed_quota.get("other_accounts", []), [])
            # Once the 1h offline quota cache expires, single-account returns empty
            cache_path = Path(USAGE.PROVIDER_QUOTA_CACHE)
            cache = json.loads(cache_path.read_text(encoding="utf-8"))
            for item in cache["providers"]["antigravity"]["quota"]["entries"]:
                item["quota"]["updated"] -= USAGE._PROVIDER_QUOTA_FALLBACK_TTL + 60
            cache_path.write_text(json.dumps(cache), encoding="utf-8")
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[]):
                expired_closed = USAGE.fetch_antigravity_quota()
            self.assertEqual(expired_closed, {})

    def test_switching_accounts_archives_previous_and_surfaces_other_accounts(self):
        proc_a = {"pid": 101, "csrf_token": "tok-a"}
        proc_b = {"pid": 102, "csrf_token": "tok-b"}
        ep_a = [("https", 64101, "tok-a", True)]
        ep_b = [("https", 64102, "tok-b", True)]

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.isolate(root)

            def req_a(_ep, path, _body, **_kwargs):
                if path.endswith("GetUserStatus"):
                    return _status_payload("ka_demo_3@gmail.com")
                return _summary_payload(gemini_week_rem=0.47, gemini_5h_rem=0.0)

            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[proc_a]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=ep_a), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=req_a):
                first = USAGE.fetch_antigravity_quota()
            self.assertEqual(first["other_accounts"], [])

            def req_b(_ep, path, _body, **_kwargs):
                if path.endswith("GetUserStatus"):
                    return _status_payload("li_demo_3@gmail.com")
                return _summary_payload(gemini_week_rem=0.98, gemini_5h_rem=0.95)

            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[proc_b]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=ep_b), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=req_b):
                second = USAGE.fetch_antigravity_quota()

            self.assertEqual(second["account"], "li_demo_3@gmail.com")
            self.assertEqual([item["account"] for item in second["other_accounts"]], ["ka_demo_3@gmail.com"])
            other = second["other_accounts"][0]
            self.assertEqual(other["plan"], "Google AI Pro")
            g_week = next(w for w in other["windows"] if w["id"] == "antigravity-gemini-weekly")
            self.assertEqual(g_week["remaining_pct"], 47.0)
            self.assertEqual(g_week["used_pct"], 53.0)

            # Even when Antigravity IDE is closed and offline quota TTL expires, multi-account snapshots remain available
            cache_path = Path(USAGE.PROVIDER_QUOTA_CACHE)
            cache = json.loads(cache_path.read_text(encoding="utf-8"))
            for item in cache["providers"]["antigravity"]["quota"]["entries"]:
                item["quota"]["updated"] -= USAGE._PROVIDER_QUOTA_FALLBACK_TTL + 60
            cache_path.write_text(json.dumps(cache), encoding="utf-8")
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[]):
                closed = USAGE.fetch_antigravity_quota()
            self.assertFalse(closed["available"])
            self.assertEqual(
                {item["account"] for item in closed["other_accounts"]},
                {"ka_demo_3@gmail.com", "li_demo_3@gmail.com"},
            )

            # Sync snapshot payload must exclude antigravity & other_accounts completely
            sync_payload = USAGE._sync_safe_usage_payload({"claude": {}, "antigravity": second})
            self.assertNotIn("antigravity", sync_payload)
            self.assertNotIn("ka_demo_3@gmail.com", json.dumps(sync_payload))

    def test_same_pid_account_switch_breaks_exhausted_cache_and_force_refreshes(self):
        process = {"pid": 29592, "csrf_token": "same-csrf-token"}
        endpoints = [("https", 64200, "same-csrf-token", True)]
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.isolate(root)

            # 1) Exhausted Account A is cached (used_pct=100, future reset -> triggers 3600s sleep retention)
            future_reset = "2099-01-01T00:00:00Z"
            def req_exhausted(_ep, path, _body, **_kwargs):
                if path.endswith("GetUserStatus"):
                    return _status_payload("exhausted@gmail.com")
                return _summary_payload(gemini_week_rem=0.5, gemini_5h_rem=0.0, gemini_5h_reset=future_reset)

            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=req_exhausted):
                first = USAGE.fetch_antigravity_quota()
            self.assertEqual(first["account"], "exhausted@gmail.com")

            # Rewind cache age slightly (still well inside 300s/3600s cache)
            cache_path = Path(USAGE.PROVIDER_QUOTA_CACHE)
            cache = json.loads(cache_path.read_text(encoding="utf-8"))
            for item in cache["providers"]["antigravity"]["quota"]["entries"]:
                item["quota"]["updated"] -= 20
            cache_path.write_text(json.dumps(cache), encoding="utf-8")

            # 2) Staying on exhausted@gmail.com reuses cached quota after lightweight GetUserStatus check
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(
                        USAGE,
                        "_antigravity_request",
                        side_effect=[_status_payload("exhausted@gmail.com")],
                    ) as req:
                stayed = USAGE.fetch_antigravity_quota()
            self.assertEqual(stayed["account"], "exhausted@gmail.com")
            self.assertEqual(req.call_count, 1)
            self.assertTrue(req.call_args.args[1].endswith("/GetUserStatus"))

            # 3) Switching to healthy@gmail.com on the SAME PID immediately invalidates cache & archives exhausted@gmail.com
            def req_healthy(_ep, path, _body, **_kwargs):
                if path.endswith("GetUserStatus"):
                    return _status_payload("healthy@gmail.com")
                return _summary_payload(gemini_week_rem=0.9, gemini_5h_rem=0.8, gemini_5h_reset=future_reset)

            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=req_healthy):
                switched = USAGE.fetch_antigravity_quota()
            self.assertEqual(switched["account"], "healthy@gmail.com")
            self.assertEqual([item["account"] for item in switched["other_accounts"]], ["exhausted@gmail.com"])

            # 3b) Staying on healthy@gmail.com after 60s (< 300s) reuses cache without calling RetrieveUserQuotaSummary
            cache = json.loads(cache_path.read_text(encoding="utf-8"))
            for item in cache["providers"]["antigravity"]["quota"]["entries"]:
                item["quota"]["updated"] -= 60
            cache_path.write_text(json.dumps(cache), encoding="utf-8")
            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(
                        USAGE,
                        "_antigravity_request",
                        side_effect=[_status_payload("healthy@gmail.com")],
                    ) as req:
                stayed_healthy = USAGE.fetch_antigravity_quota()
            self.assertEqual(stayed_healthy["account"], "healthy@gmail.com")
            self.assertEqual(req.call_count, 1)
            self.assertTrue(req.call_args.args[1].endswith("/GetUserStatus"))

            # 4) force=True bypasses even brand-new cache
            def req_third(_ep, path, _body, **_kwargs):
                if path.endswith("GetUserStatus"):
                    return _status_payload("third@gmail.com")
                return _summary_payload(gemini_week_rem=0.85, gemini_5h_rem=0.75, gemini_5h_reset=future_reset)

            with mock.patch.object(USAGE, "_antigravity_running_processes", return_value=[process]), \
                    mock.patch.object(USAGE, "_antigravity_endpoints", return_value=endpoints), \
                    mock.patch.object(USAGE, "_antigravity_request", side_effect=req_third):
                forced = USAGE.fetch_antigravity_quota(force=True)
            self.assertEqual(forced["account"], "third@gmail.com")
            self.assertEqual(
                {item["account"] for item in forced["other_accounts"]},
                {"exhausted@gmail.com", "healthy@gmail.com"},
            )

    def test_account_history_opt_in_expiry_and_failed_lock_do_not_affect_live_quota(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.isolate(Path(tmp))
            history = Path(USAGE.ANTIGRAVITY_ACCOUNTS_CACHE)
            sample = {"available": True, "account": "fixture@example.com",
                      "windows": [{"id": "antigravity-gemini-weekly", "title": "Gemini", "used_pct": 60}],
                      "updated": int(time.time())}
            os.environ.pop("TOKEI_ANTIGRAVITY_HISTORY")
            self.assertFalse(USAGE._save_antigravity_account_snapshot(sample))
            self.assertFalse(history.exists())
            os.environ["TOKEI_ANTIGRAVITY_HISTORY"] = "1"
            with mock.patch.object(USAGE.os, "open", side_effect=PermissionError):
                self.assertFalse(USAGE._save_antigravity_account_snapshot(sample))
                self.assertEqual(USAGE._antigravity_other_accounts("other@example.com"), [])
            self.assertTrue(USAGE._save_antigravity_account_snapshot(sample))
            self.assertFalse(USAGE._save_antigravity_account_snapshot(sample))
            self.assertFalse(USAGE._save_antigravity_account_snapshot(dict(sample, updated=1)))
            self.assertFalse(USAGE._save_antigravity_account_snapshot(dict(sample, stale=True)))
            self.assertFalse(USAGE._save_antigravity_account_snapshot(dict(sample, windows=1)))
            self.assertEqual(len(USAGE._antigravity_other_accounts("other@example.com")), 1)
            os.environ["TOKEI_ANTIGRAVITY_HISTORY"] = "0"
            self.assertEqual(USAGE._antigravity_other_accounts("other@example.com"), [])

    def test_remove_antigravity_account_api_and_cli(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.isolate(root)
            USAGE._save_antigravity_account_snapshot({
                "available": True,
                "account": "Alpha@Gmail.com",
                "plan": "Google AI Pro",
                "windows": [{"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 100.0}],
                "updated": int(time.time()) - 100,
            })
            USAGE._save_antigravity_account_snapshot({
                "available": True,
                "account": "beta@gmail.com",
                "plan": "Google AI Pro",
                "windows": [{"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 10.0}],
                "updated": int(time.time()),
            })

            self.assertFalse(USAGE.remove_antigravity_account("   "))
            self.assertTrue(USAGE.remove_antigravity_account("alpha@gmail.com"))
            others = USAGE._antigravity_other_accounts("beta@gmail.com", quota_available=True)
            self.assertEqual(others, [])
            # Removing already-absent account stays idempotent
            self.assertTrue(USAGE.remove_antigravity_account("alpha@gmail.com"))

            # Test CLI flag --remove-antigravity-account in isolated HOME
            home = root / "cli-home"
            tokei_dir = home / ".tokei"
            tokei_dir.mkdir(parents=True)
            (tokei_dir / "antigravity_accounts_cache.json").write_text(json.dumps({
                "version": 1,
                "accounts": {
                    "one@gmail.com": {
                        "account": "one@gmail.com",
                        "plan": "Google AI Pro",
                        "windows": [{"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 100}],
                        "updated": int(time.time()) - 100,
                    },
                    "two@gmail.com": {
                        "account": "two@gmail.com",
                        "plan": "Google AI Pro",
                        "windows": [{"id": "antigravity-gemini-5h", "title": "Gemini 5h", "used_pct": 0}],
                        "updated": int(time.time()),
                    },
                },
            }), encoding="utf-8")
            env = {k: os.environ[k] for k in ("PATH", "SYSTEMROOT", "WINDIR", "TEMP", "TMP", "TMPDIR")
                   if k in os.environ}
            env.update(HOME=str(home), USERPROFILE=str(home), TOKEI_WINDOWS_STATE_DIR=str(tokei_dir))
            proc = subprocess.run(
                [sys.executable, str(ROOT / "usage.30s.py"), "--remove-antigravity-account",
                 hashlib.sha256(b"one@gmail.com").hexdigest()],
                capture_output=True, text=True, env=env, check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            self.assertNotIn("gmail.com", proc.stdout + proc.stderr)
            after = json.loads((tokei_dir / "antigravity_accounts_cache.json").read_text(encoding="utf-8"))
            self.assertEqual(list(after["accounts"].keys()), ["two@gmail.com"])
            for _ in range(2):
                clear = subprocess.run(
                    [sys.executable, str(ROOT / "usage.30s.py"), "--clear-antigravity-history"],
                    capture_output=True, text=True, env=env, check=False,
                )
                self.assertEqual(clear.returncode, 0, clear.stderr + clear.stdout)
                self.assertNotIn("gmail.com", clear.stdout + clear.stderr)
                self.assertFalse((tokei_dir / "antigravity_accounts_cache.json").exists())

    @unittest.skipUnless(sys.platform == "darwin", "Native Swift app tests require macOS")
    def test_swift_antigravity_account_monitor(self):
        src = ROOT / "Tokei" / "Sources" / "Tokei"
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "antigravity-account-monitor-check"
            compile_res = subprocess.run(
                [
                    "swiftc",
                    "-parse-as-library",
                    str(src / "Model.swift"),
                    str(src / "L10n.swift"),
                    str(src / "PanelTypography.swift"),
                    str(src / "Design.swift"),
                    str(src / "ProviderAccountLabel.swift"),
                    str(src / "SitReminder.swift"),
                    str(src / "AntigravityAccountMonitor.swift"),
                    str(ROOT / "tests" / "swift" / "AntigravityAccountMonitorCheck.swift"),
                    "-o",
                    str(binary),
                ],
                capture_output=True, text=True, cwd=ROOT,
            )
            self.assertEqual(compile_res.returncode, 0, compile_res.stderr)
            run_res = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(run_res.returncode, 0, run_res.stderr + run_res.stdout)
            self.assertIn("antigravity account monitor checks passed", run_res.stdout)


if __name__ == "__main__":
    unittest.main()
