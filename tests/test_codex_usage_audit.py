import contextlib
from datetime import date, timedelta
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/codex_usage_audit.py"
SPEC = importlib.util.spec_from_file_location("codex_audit", SCRIPT)
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)


class CodexAuditTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.folder = self.home / ".tokei"
        self.folder.mkdir()
        self.today = date.today().isoformat()
        self.yesterday = (date.today() - timedelta(days=1)).isoformat()
        self.earlier = (date.today() - timedelta(days=2)).isoformat()
        self.save("ledger.json", {"v": 1, "tools": {
            "codex": {self.yesterday: {"in": 100, "cached": 80, "out": 6, "reason": 5,
                                       "_sources": {"private-id": {"in": 100}}},
                      self.today: {"in": 7, "out": 1}},
            "codex_reserve": {self.yesterday: {"in": 40, "out": 2}},
            "other": {self.today: {"in": 9_999}}}})
        self.card = {"codex": {"ranges": {
            "today": {"in": 2, "cached": 8, "out": 1},
            "all": {"in": 22, "cached": 88, "out": 7}}}}
        self.save("last_usage.json", self.card)

    def save(self, name, obj):
        (self.folder / name).write_text(json.dumps(obj), encoding="utf-8")

    def test_local_totals_include_retained_history_and_current_snapshot_once(self):
        before = [p.read_bytes() for p in sorted(self.folder.iterdir())]
        result = audit.compare(audit.local_counts(self.folder))
        self.assertEqual((result["local_main"], result["local_reserve"], result["local_total"]), (117, 42, 159))
        self.assertEqual(result["main_source"], "ledger_plus_today")
        self.assertIsNone(result["delta"])
        self.assertNotIn("private-id", json.dumps(result))
        self.assertEqual(before, [p.read_bytes() for p in sorted(self.folder.iterdir())])

    def test_inconsistent_or_stale_snapshot_does_not_assign_difference_to_today(self):
        self.card["codex"]["ranges"]["all"]["in"] += 50
        self.save("last_usage.json", self.card)
        report = audit.compare(audit.local_counts(self.folder))
        self.assertEqual((report["local_main"], report["main_source"]), (114, "snapshot_mismatch"))
        os.utime(self.folder / "last_usage.json", (1, 1))
        self.assertEqual(audit.compare(audit.local_counts(self.folder))["main_source"], "ledger")

    def test_daily_unmatched_dates_and_explicit_zero_are_distinct(self):
        account = audit.account_counts({"id": 2, "result": {"summary": {"lifetimeTokens": 206},
            "dailyUsageBuckets": [{"startDate": self.yesterday, "tokens": 0},
                                  {"startDate": self.earlier, "tokens": 197}]}})
        result = audit.compare(audit.local_counts(self.folder), account)
        self.assertEqual([r["delta"] for r in result["daily"]], [None, -148, None])
        self.assertEqual(result["first_different_shared_date"], self.yesterday)
        self.assertEqual(result["compared_days"], 1)
        coverage = result["coverage"]
        self.assertEqual(coverage["account_before_local"], 197)
        self.assertEqual(coverage["account_lifetime_minus_buckets"], 9)
        self.assertEqual(result["delta"], 47)
        self.assertEqual(result["delta"], coverage["shared_delta"] + coverage["account_only"]
                         - coverage["local_only"] + coverage["account_lifetime_minus_buckets"])

    def test_null_account_data_is_unavailable(self):
        value = audit.account_counts({"summary": {"lifetimeTokens": None}, "dailyUsageBuckets": None})
        result = audit.compare(audit.local_counts(self.folder), value)
        self.assertIsNone(result["delta"])
        self.assertIsNone(result["coverage"])
        self.assertEqual(result["compared_days"], 0)

    def test_decreases_are_not_account_gaps_and_missing_dates_are_not_zeros(self):
        old = {"_ledger": {"v": 1, "tools": {
            "codex": {self.yesterday: {"in": 150, "cached": 100, "out": 9}, self.earlier: {"in": 10, "out": 2}},
            "codex_reserve": {self.yesterday: {"in": 8, "out": 1}}}}, "_device": "sensitive"}
        self.save("old.json", old)
        with mock.patch.object(audit.Path, "home", return_value=self.home), \
                mock.patch.object(subprocess, "Popen", side_effect=AssertionError), \
                mock.patch.object(sys, "argv", ["audit", "--json", "--previous", str(self.folder / "old.json")]), \
                contextlib.redirect_stdout(io.StringIO()) as text:
            audit.main()
        output = json.loads(text.getvalue())
        self.assertIsNone(output["delta"])
        self.assertEqual(output["history"]["missing_dates"], [self.earlier])
        self.assertEqual(output["history"]["decrease_tokens"], 20)
        self.assertEqual(output["history"]["decreases"][0]["date"], self.yesterday)
        self.assertNotIn("sensitive", text.getvalue())

    def test_previous_reports_accept_only_consistent_daily_values(self):
        report = audit.compare(audit.local_counts(self.folder), (20, {self.earlier: 20}))
        old = audit.previous_counts(report)
        self.assertEqual(old, {self.yesterday: 148, self.today: 11})
        self.assertEqual(audit.local_history(report, old)["decrease_tokens"], 0)
        report["daily"].append(report["daily"][0])
        with self.assertRaises(ValueError):
            audit.previous_counts(report)
        report["daily"].pop()
        report["local_total"] += 1
        with self.assertRaises(ValueError):
            audit.previous_counts(report)

    def test_bad_input_cannot_silently_create_an_account_gap(self):
        row = {"startDate": self.today, "tokens": 7}
        for raw in ({"summary": {}, "dailyUsageBuckets": [row, row]},
                    {"summary": {}, "dailyUsageBuckets": [dict(row, tokens=-5)]},
                    {"summary": {}, "dailyUsageBuckets": [dict(row, startDate="abc")]},
                    {"summary": {"lifetimeTokens": False}},
                    {"summary": {}, "threadUsage": {"tokens": 20}},
                    {"error": {"message": "sensitive"}}):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                audit.account_counts(raw)

    def test_offline_command_never_runs_codex_or_prints_unknown_fields(self):
        self.save("input.json", {"summary": {"lifetimeTokens": 172, "private": "sensitive"}})
        with mock.patch.object(audit.Path, "home", return_value=self.home), \
                mock.patch.object(subprocess, "Popen", side_effect=AssertionError), \
                mock.patch.object(sys, "argv", ["audit", "--json", "--account-json", str(self.folder / "input.json")]), \
                contextlib.redirect_stdout(io.StringIO()) as text:
            audit.main()
        self.assertEqual(json.loads(text.getvalue())["delta"], 13)
        self.assertNotIn("sensitive", text.getvalue())

    def test_account_rpc_only_requests_aggregate_counters(self):
        proc = mock.Mock(stdin=io.BytesIO())
        with mock.patch.object(audit, "_read_reply", side_effect=[{"private": "sensitive"},
                             {"summary": {"lifetimeTokens": 50}}]):
            self.assertEqual(audit._request_account(proc), (50, None))
        requests = [json.loads(s) for s in proc.stdin.getvalue().splitlines()]
        self.assertEqual([r["method"] for r in requests], ["initialize", "initialized", "account/usage/read"])
        self.assertEqual(requests[-1], {"method": "account/usage/read", "id": 2})

    @unittest.skipUnless(sys.platform == "darwin" and sys.version_info >= (3, 11), "Mac only")
    def test_signed_cli_only_and_environment_allowlist(self):
        cli = self.home / "mock-cli"
        cli.touch()
        with mock.patch.object(audit.Path, "home", return_value=self.home), \
                mock.patch.object(audit, "_BUNDLED_CLI", cli.resolve()), \
                mock.patch.object(subprocess, "run") as verify, \
                mock.patch.object(subprocess, "Popen") as spawn, \
                mock.patch.object(audit, "_request_account", return_value=(87, None)):
            verify.side_effect = subprocess.CalledProcessError(1, ["codesign"])
            with self.assertRaises(subprocess.CalledProcessError):
                audit.read_account()
            spawn.assert_not_called()
            verify.side_effect = None
            self.assertEqual(audit.read_account(), (87, None))
            self.assertIn("--strict", verify.call_args.args[0])
            self.assertTrue(verify.call_args.kwargs["check"])
            self.assertEqual(set(spawn.call_args.kwargs["env"]), {"HOME", "PATH"})
            self.assertIn("stdio://", spawn.call_args.args[0])
            for key in ('model_provider="custom"', 'cli_auth_credentials_store="keyring"',
                        'chatgpt_base_url="https://example.invalid"'):
                (self.home / ".codex").mkdir(exist_ok=True)
                (self.home / ".codex/config.toml").write_text(key, encoding="utf-8")
                with self.assertRaises(ValueError):
                    audit.read_account()
            spawn.assert_called_once()
