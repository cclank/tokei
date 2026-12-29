import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime as RealDateTime, timezone
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE

REPORT = """Estimated Usage | resets on 2027-01-01 | KIRO PRO+
Credits (1470.38 of 2000 covered in plan), 73.5%
Overages: Disabled
"""


class KiroQuotaTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.cache = self.home / "quota.json"
        self.config = self.home / "config.json"
        for field, value in (("_USER_DIR", str(self.home)), ("PROVIDER_QUOTA_CACHE", str(self.cache)),
                             ("HOME", str(self.home))):
            change = mock.patch.object(USAGE, field, value)
            change.start()
            self.addCleanup(change.stop)
        self.config.write_text('{"kiro_quota_enabled":true}', encoding="utf-8")

    def parse(self, report=REPORT):
        return USAGE._kiro_quota_from_text(report, 1797000000)

    def test_exact_remaining_and_percent_without_rounding_cli_percent_twice(self):
        quota = self.parse("\033[35m" + REPORT + "\033[0mSession credits used: 121.2")
        self.assertEqual(quota["plan"], "Kiro Pro+")
        self.assertEqual(quota["windows"], [
            {"id": "kiro-month", "title": "月剩余", "used_pct": 73.519,
             "remaining_label": "26.5%", "detail": "529.62 Credits"}])
        self.assertEqual(quota["details"], [
            {"label": "本月已用", "value": "1,470.38 / 2,000 · 73.5%"},
            {"label": "重置日期", "value": "2027-01-01"}])
        self.assertNotIn("usage", quota)
        self.assertNotIn("tokens", quota)
        self.assertNotIn("reset", quota["windows"][0])

    def test_bonus_credits_are_separate_and_grant_labels_private(self):
        report = """Estimated Usage | resets on 2027-01-01 | KIRO FREE
Bonus credits
private-grant-name: 2505.18/4000 credits used, expires in 26 days
another-grant: 1.5/10 credits used, expires in 6 days
Credits (0.00 of 50 covered in plan), 0.0%
This session: 34/40 credits used
user@example.com"""
        q = self.parse(report)
        self.assertEqual(q["windows"][0]["used_pct"], 0)
        self.assertEqual(q["windows"][0]["detail"], "50 Credits")
        self.assertIn({"label": "赠送剩余", "value": "1,503.32 Credits"}, q["details"])
        self.assertNotRegex(json.dumps(q), "private-grant-name|example.com|another-grant")

    def test_older_format_and_fractional_credits(self):
        q = self.parse("| KIRO FREE |\n██ 25%\n(12.50 of 50 covered in plan), resets on 01/15\n"
                       "Bonus credits: 5.00/10 credits used, expires in 7 days\n")
        self.assertEqual(q["windows"][0]["detail"], "37.5 Credits")
        self.assertEqual(q["details"][-1]["value"], "01/15")
        self.assertEqual(q["details"][1]["value"], "5 Credits")
        window = self.parse("Credits (1,999.99 of 2,000 covered in plan)")["windows"][0]
        self.assertEqual(window["detail"], "0.01 Credits")
        self.assertEqual(window["remaining_label"], "<0.1%")

    def test_ignore_invalid_reset_and_unknown_account_labels(self):
        q = self.parse("Estimated Usage | resets on 2026-02-30 | KIRO user@example.org\n"
                       "Credits (0.01 of 5000 covered in plan)")
        self.assertIsNone(q["plan"])
        self.assertEqual(len(q["details"]), 1)
        self.assertIn("<0.1%", q["details"][0]["value"])

    def test_no_guessed_values_for_summary_session_or_conflicting_reports(self):
        for report in (None, "Plan: KIRO PRO MAX | 1 usage breakdowns", "Credits used: 12",
                       "Session Credits (9 of 30 covered in plan)", "Remaining credits: 42%",
                       "Credits (-1 of 20 covered in plan)", "Credits (NaN of 20 covered in plan)",
                       REPORT + "Credits (1 of 2000 covered in plan)", "n" * 65537 + REPORT,
                       "Bonus credits: 2/3 credits used"):
            with self.subTest(report=str(report)[:20]):
                self.assertIsNone(self.parse(report))

    def test_zero_limit_and_exhausted_allowance(self):
        q = self.parse("Credits (0.00 of 0 covered in plan)")
        self.assertFalse(q["windows"])
        self.assertNotIn("%", str(q))
        q = self.parse("Credits (150 of 100 covered in plan)")
        self.assertEqual(q["windows"][0]["used_pct"], 100)
        self.assertEqual(q["windows"][0]["detail"], "0 Credits")
        self.assertIn("150%", q["details"][0]["value"])

    def test_explicit_boolean_opt_in_and_live_panel_only(self):
        with mock.patch.object(USAGE, "_kiro_executable") as discover, \
                mock.patch.dict(os.environ, {"TOKEI_KIRO_QUOTA": "1"}):
            for value in (False, "false", "yes", 1, None):
                self.config.write_text(json.dumps({"kiro_quota_enabled": value}), encoding="utf-8")
                self.assertEqual(USAGE.scan_kiro_quota(), {})
            discover.assert_not_called()
        with mock.patch.object(USAGE, "scan_kiro_quota", return_value=self.parse()) as call, \
                mock.patch.object(USAGE, "scan_grok_quota", return_value={}), \
                mock.patch.object(USAGE, "_provider_quota_enabled", side_effect=lambda name: name == "kiro"):
            self.assertNotIn("kiro", USAGE.scan_provider_quotas())
            call.assert_not_called()
            self.assertEqual(USAGE.scan_provider_quotas(kiro_quota=True)["kiro"], self.parse())
            call.assert_called_once()

    def test_no_cli_no_launch_or_sync(self):
        with mock.patch.object(USAGE, "_kiro_executable", return_value=None), \
                mock.patch.object(USAGE, "_kiro_usage") as run:
            self.assertEqual(USAGE.scan_kiro_quota()["status"], "missing_cli")
            run.assert_not_called()
        data = {"kiro": self.parse(), "other": {}, "_errors": {"kiro_quota": "private", "other": "kept"}}
        self.assertEqual(USAGE._sync_safe_usage_payload(data), {"other": {}, "_errors": {"other": "kept"}})
        self.assertIn("kiro", data)

    @unittest.skipIf(os.name == "nt", "POSIX executable permissions")
    def test_untrusted_path_and_writable_binaries_ignored(self):
        exe = self.home / ".local/bin/kiro-cli"
        exe.parent.mkdir(parents=True)
        exe.write_text("not a CLI", encoding="utf-8")
        exe.chmod(0o755)
        with mock.patch.dict(os.environ, {"PATH": str(self.home)}):
            self.assertEqual(USAGE._kiro_executable(), str(exe.resolve()))
            exe.chmod(0o777)
            self.assertNotEqual(USAGE._kiro_executable(), str(exe.resolve()))
            exe.rename(self.home / "kiro-cli")
            self.assertNotEqual(USAGE._kiro_executable(), str(self.home / "kiro-cli"))

    def test_cache_reuse_failure_cooldown_and_month_rollover(self):
        class Clock(RealDateTime):
            @classmethod
            def now(cls, tz=None):
                return cls.fromtimestamp(timestamp, tz)
        timestamp = RealDateTime(2026, 12, 31, 23, 59, tzinfo=timezone.utc).timestamp()
        with mock.patch.object(USAGE, "datetime", Clock), \
                mock.patch.object(USAGE, "_kiro_executable", return_value="/kiro"), \
                mock.patch.object(USAGE, "_kiro_usage", side_effect=[
                    self.parse(), subprocess.TimeoutExpired("private", 8), self.parse()]) as call:
            for _ in range(2):
                self.assertEqual(USAGE.scan_kiro_quota(), self.parse())
            call.assert_called_once()
            timestamp += 120
            for _ in range(2):
                self.assertEqual(USAGE.scan_kiro_quota(), {"available": False, "status": "unavailable"})
            self.assertEqual(call.call_count, 2)
            timestamp += 301
            self.assertEqual(USAGE.scan_kiro_quota(), self.parse())
            self.assertEqual(call.call_count, 3)
            self.assertNotIn("private", self.cache.read_text(encoding="utf-8"))

    def test_signed_out_never_invokes_chat(self):
        with mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(returncode=1)) as check, \
                mock.patch.object(USAGE.subprocess, "Popen") as popen:
            self.assertEqual(USAGE._kiro_usage("kiro-cli")["status"], "check_login")
            self.assertEqual(check.call_args.args[0], ["kiro-cli", "whoami", "--format", "json"])
            self.assertEqual(check.call_args.kwargs["stdout"], subprocess.DEVNULL)
            popen.assert_not_called()

    def run_fixture(self, code, timeout=8):
        real_popen = subprocess.Popen
        launches = []

        def run(command, **options):
            self.assertEqual(command, ["kiro-cli", "chat", "--no-interactive", "--v2", "--agent",
                                       "tokei-usage", "/usage"])
            self.assertEqual(options["stdin"], subprocess.DEVNULL)
            self.assertEqual(options["stderr"], subprocess.DEVNULL)
            self.assertFalse(options.get("shell"))
            self.assertNotIn("ZED_TOKEN", options["env"])
            self.assertNotIn("KIRO_API_KEY", options["env"])
            self.assertNotIn("ANTHROPIC_API_KEY", options["env"])
            agent = Path(options["cwd"]) / ".kiro/agents/tokei-usage.json"
            config = json.loads(agent.read_text(encoding="utf-8"))
            self.assertFalse(config["tools"] or config["mcpServers"] or config["includeMcpJson"])
            settings = Path(options["cwd"]) / ".kiro/settings/cli.json"
            self.assertTrue(json.loads(settings.read_text(encoding="utf-8"))["chat.disableInheritingDefaultResources"])
            launches.append(agent)
            return real_popen([sys.executable, "-I", "-c", code], **options)

        with mock.patch.dict(os.environ, {name: "fixture-private" for name in
                                        ("ZED_TOKEN", "KIRO_API_KEY", "ANTHROPIC_API_KEY")}), \
                mock.patch.object(USAGE.subprocess, "run", return_value=mock.Mock(returncode=0)), \
                mock.patch.object(USAGE.subprocess, "Popen", side_effect=run), \
                mock.patch.object(USAGE, "_KIRO_TIMEOUT", timeout):
            result = USAGE._kiro_usage("kiro-cli")
        self.assertEqual(len(launches), 1)
        self.assertFalse(launches[0].exists())
        return result

    def test_real_child_environment_and_no_retry_on_incomplete_summary(self):
        self.assertEqual(self.run_fixture("print(%r)" % REPORT)["windows"], self.parse()["windows"])
        self.assertEqual(self.run_fixture("print('Plan: KIRO FREE | 1 usage breakdowns')")["status"],
                         "no_details")

    def test_nonzero_oversize_and_hung_process_cleanup(self):
        self.assertIsNone(self.run_fixture("print(%r); raise SystemExit(1)" % REPORT))
        self.assertIsNone(self.run_fixture("print('x'*70000)"))
        self.assertIsNone(self.run_fixture("import time; time.sleep(10)", timeout=0.2))
