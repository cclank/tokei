"""Muse desktop fixtures contain only synthetic chat data, separate from Muse Code."""
import json
from pathlib import Path
import tempfile
import unittest
from datetime import datetime, timedelta
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


class MuseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.root = self.home / ".tokei"
        self.source = self.home / "Library/Caches/com.meta.endo/HatchEmbedDurableCache/chat-main-transcript.json"
        self.archive = self.root / "muse_history.sqlite3"
        self.now = datetime(2026, 12, 17, 17).astimezone()
        day = self.now.replace(hour=0)
        self.bounds = {k: day - timedelta(days=n) for k, n in
                       dict(today=0, yesterday=1, week=3, last_week=10, last_week_end=3, month=16).items()}
        self.bounds["year"] = day.replace(month=1, day=1)
        self.settings = {"muse_enabled": True}
        for patch in [mock.patch.object(USAGE.sys, "platform", "darwin"),
                      mock.patch.object(USAGE, "HOME", str(self.home)),
                      mock.patch.object(USAGE, "_USER_DIR", str(self.root)),
                      mock.patch.object(USAGE, "_tokei_config", return_value=self.settings)]:
            patch.start()
            self.addCleanup(patch.stop)

    def row(self, key="private-message", inp=1100, out=120, span=1000, latency=1200, **other):
        return dict({"messageId": key, "role": "assistant", "isTextStreaming": False,
                     "createdAt": (self.now - timedelta(seconds=10)).isoformat(),
                     "content": "never-log-this-body\n[usage] context_tokens=%d response_tokens=%d "
                                "source=provider cost=unavailable" % (inp, out),
                     "analytics": {"clientSentAtMs": 5000, "clientFirstTokenMs": 5000+latency,
                                   "clientLastTokenMs": 5000+latency+span, "clientDoneMs": 5500+latency+span,
                                   "serverStartedAtMs": 5200, "serverCompletedAtMs": 5600+span}},
                    **other)

    def save(self, *rows, scope="private-account"):
        self.source.parent.mkdir(parents=True, exist_ok=True)
        self.source.write_text(json.dumps(dict(sourceKey=scope,
            messagesById={r["messageId"]: r for r in rows})))

    def scan(self):
        return USAGE.scan_muse_app(self.bounds, self.now)

    def test_off_by_default_does_not_open_cache_or_create_archive(self):
        with mock.patch.object(USAGE, "_muse_app_snapshot", side_effect=AssertionError):
            for value in (None, False, "true", 1):
                self.settings["muse_enabled"] = value
                self.assertIsNone(self.scan())
            self.settings.clear()
            self.assertIsNone(self.scan())
        self.assertFalse(self.root.exists())

    def test_counts_replay_redaction_and_source_loss(self):
        self.save(self.row())
        first = self.scan()
        self.assertEqual(first["ranges"]["today"]["input"], 1100)
        self.assertEqual(self.scan(), first)
        if not USAGE._IS_WINDOWS:
            self.assertEqual(self.archive.stat().st_mode & 0o777, 0o600)
        for private in (b"never-log-this-body", b"private-message", b"private-account"):
            self.assertNotIn(private, self.archive.read_bytes())
            self.assertNotIn(private, json.dumps(first).encode())
        self.save(self.row(key="second"))
        self.assertEqual(self.scan()["ranges"]["today"]["count"], 2)
        self.source.write_text("{")
        self.assertFalse(self.scan()["available"])
        self.source.unlink()
        self.assertEqual(self.scan()["ranges"]["today"]["count"], 2)
        self.settings["muse_enabled"] = False
        self.assertIsNone(self.scan())
        self.settings["muse_enabled"] = True
        self.save(self.row())
        self.assertEqual(self.scan()["ranges"]["all"]["input"], 2200)

    def test_only_final_provider_readings_and_late_timings(self):
        self.save(self.row(isTextStreaming=True), self.row("user", role="user"),
                  self.row("estimate", content="[usage] context_tokens=30 response_tokens=5 source=estimate"),
                  self.row("embedded", content="[usage] input_tokens=2 output_tokens=3 source=provider\nmore"),
                  self.row("partial", content="[usage] input_tokens=9 source=provider"),
                  self.row("negative", content="[usage] input_tokens=-1 output_tokens=4 source=provider"),
                  self.row("future", createdAt=(self.now + timedelta(days=1)).isoformat()),
                  self.row("incomplete", analytics={}))
        r = self.scan()["ranges"]["today"]
        self.assertEqual(r["count"], 1)
        self.assertNotIn("tps", r)
        self.save(self.row("incomplete"))
        r = self.scan()["ranges"]["today"]
        self.assertEqual((r["count"], r["speed_count"], r["tps"]), (1, 1, 120))
        self.save(self.row("incomplete", analytics={}))
        self.assertEqual(self.scan()["ranges"]["today"], r)

    def test_buffered_output_excluded_and_ttft_independent(self):
        self.save(self.row("a", out=34, span=0, latency=2258),
                  self.row("b", out=133, span=164, latency=1816),
                  self.row("c", out=467, span=4192, latency=1557))
        r = self.scan()["ranges"]["today"]
        self.assertEqual((r["output"], r["count"], r["speed_count"]), (634, 3, 1))
        self.assertAlmostEqual(r["ttft"], 1.816)
        self.assertAlmostEqual(r["tps"], 467 / 4.192)
        burst = self.row("burst", span=410)
        burst["analytics"]["serverCompletedAtMs"] = 13000
        self.save(self.row("d", out=340, span=3200), burst, self.row("short", out=5),
                  self.row("negative", span=-30), self.row("extreme", out=10000, span=1000))
        r = self.scan()["ranges"]["today"]
        self.assertEqual((r["count"], r["speed_count"]), (8, 2))
        self.assertAlmostEqual(r["tps"], 807 / 7.392)

    def test_invalid_clocks_do_not_skew_throughput_or_drop_usage(self):
        missing_done = self.row("no_end")
        del missing_done["analytics"]["clientDoneMs"]
        reversed_server = self.row("server")
        reversed_server["analytics"]["serverCompletedAtMs"] = 1
        self.save(self.row("before", latency=-1), self.row("timeout", latency=130000),
                  missing_done, reversed_server, self.row("suspend", span=1801000))
        r = self.scan()["ranges"]["today"]
        self.assertEqual((r["count"], r["output"], r["speed_count"]), (5, 600, 0))
        self.assertNotIn("tps", r)
        self.assertAlmostEqual(r["ttft"], 1.2)

    def test_midnight_week_and_account_snapshot_never_double_counts(self):
        self.save(self.row(), self.row("prev", createdAt=(self.now - timedelta(days=1)).isoformat()),
                  self.row("older", createdAt=(self.now - timedelta(days=7)).isoformat()),
                  self.row("q", role="user", content="/status"),
                  self.row("status", replyToMessageId="q", createdAt=self.now.isoformat(),
                           content="model=Muse total_input_tokens=90000 total_output_tokens=10000 usage=off"))
        stat = self.scan()
        self.assertEqual(stat["snapshot_total"], 100000)
        self.assertTrue(stat["usage_off"])
        self.assertEqual([stat["ranges"][r]["count"] for r in USAGE.RANGE_KEYS], [1, 1, 2, 1, 3, 3, 3])
        self.save()
        self.assertEqual(self.scan()["snapshot_total"], 100000)
        self.save(scope="other")
        self.assertNotIn("snapshot_total", self.scan())
        safe = USAGE._sync_safe_usage_payload({"muse": stat, "musecode": {}, "_errors": {"muse": "local"}})
        self.assertNotIn("muse", safe)
        self.assertIn("musecode", safe)
        self.assertNotIn("muse", safe["_errors"])

    def test_usage_ack_survives_replay_without_counting_commands_or_other_accounts(self):
        question = self.row("cmd", role="user", content="/usage on")
        ack = self.row("ack", replyToMessageId="cmd", content="Usage mode: \u2068on\u2069.")
        self.save(question)
        self.assertNotIn("usage_off", self.scan())
        self.save(question, dict(ack, content="Usage mode: off."))
        self.assertNotIn("usage_off", self.scan())
        self.save(ack, question)
        first = self.scan()
        self.assertIs(first["usage_off"], False)
        self.assertEqual(first["ranges"]["all"]["count"], 0)
        self.assertNotIn("snapshot_total", first)
        self.save()
        self.assertIs(self.scan()["usage_off"], False)
        self.save(scope="other")
        self.assertNotIn("usage_off", self.scan())
        self.save(dict(question, content="/usage off"),
                  dict(ack, content="Usage mode: off.", createdAt=self.now.isoformat()))
        self.assertIs(self.scan()["usage_off"], True)
        self.save(self.row("old"), scope="private-account")
        self.assertIs(self.scan()["usage_off"], True)
        self.save(self.row("new", createdAt=(self.now + timedelta(seconds=2)).isoformat()), scope="other")
        self.assertIs(self.scan()["usage_off"], False)
        self.save()
        self.assertIs(self.scan()["usage_off"], True)
        self.assertNotIn(b"private-account", self.archive.read_bytes())

    def test_later_provider_reply_overrides_old_status_in_same_scope_only(self):
        self.save(self.row("req", role="user", content="/status"),
                  self.row("status", replyToMessageId="req", content="total_input_tokens=20 total_output_tokens=7 usage=off"),
                  self.row("reply", createdAt=self.now.isoformat()))
        first = self.scan()
        self.assertIs(first["usage_off"], False)
        self.assertEqual(first["snapshot_total"], 27)
        self.save()
        self.assertEqual(self.scan(), first)
        self.save(scope="another")
        self.assertNotIn("usage_off", self.scan())

    def test_usage_excludes_displayed_subscription_and_context_percentages(self):
        self.save(self.row("quota", content="Weekly limit resets on Dec 24 48% used 6B tokens left"),
                  self.row("cmd", role="user", content="/status"),
                  self.row("status", replyToMessageId="cmd",
                           content="total_input_tokens=70 total_output_tokens=10 context_used_percent=83 usage=on"),
                  self.row("reply"))
        result = self.scan()
        self.assertEqual(set(result), {"ranges", "scope", "available", "snapshot_total", "snapshot_time", "usage_off"})
        self.assertEqual(result["snapshot_total"], 80)
        today = result["ranges"]["today"]
        self.assertEqual((today["count"], today["input"], today["output"], today["tps"]), (1, 1100, 120, 120))

    def test_muse_card_and_settings_only_use_local_stats(self):
        root = Path(__file__).resolve().parents[1] / "Tokei" / "Sources" / "Tokei"
        panel = (root / "PanelView.swift").read_text()
        card = panel.split("private func museBlock(", 1)[1].split("private func museMetrics(", 1)[0]
        settings = panel.split('CardPreference("muse", "Muse",', 1)[1].split("if museConfigError", 1)[0]
        source = card + settings + "".join(p.read_text() for p in root.glob("Muse*.swift"))
        for banned in ("WKWebView", "URLSession", "SecItemCopyMatching", "NSPasteboard",
                       "AXIsProcessTrusted", "AXUIElement", "CGEvent", "NSWorkspace",
                       "Privacy_Accessibility", "quotaRow(", "museQuotaSnapshot"):
            self.assertNotIn(banned, source)
        for banned in ("MuseQuota", "MuseDesktop"):
            self.assertNotIn(banned, source + (root / "main.swift").read_text())
        self.assertIn("museMetrics(r)", card)
        self.assertIn("/usage on", source)
