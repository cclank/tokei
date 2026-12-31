import io
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from unittest import mock
from urllib.parse import parse_qs, urlsplit

try:
    from .test_codex_limits import USAGE as u
except ImportError:
    from test_codex_limits import USAGE as u


class QoderIdeBillingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.profile = root / "private.json"
        self.config = root / "config.json"
        self.cache = root / "cache" / "qoder-ide"
        self.config.write_text('{"qoder_ide_enabled":true}')
        patch = mock.patch.multiple(u, _USER_DIR=str(root), _QODER_IDE_PROFILE=str(self.profile))
        patch.start()
        self.addCleanup(patch.stop)
        self.provision()
        self.now = datetime.now().replace(hour=12, minute=30, second=0, microsecond=0)
        clock = mock.patch.object(u._time, "time", return_value=self.now.timestamp())
        self.clock = clock.start()
        self.addCleanup(clock.stop)
        self.stamp = int(self.now.timestamp() * 1000)

    def provision(self, **kw):
        obj = dict(enabled=True, region="global", organization_id="org_2", member_id="member_3", api_key="test-secret")
        self.profile.write_text(json.dumps(dict(obj, **kw)))
        self.profile.chmod(0o600)

    def event(self, **kw):
        return dict(dict(source="IDE", eventId="sensitive-event", timestamp=self.stamp,
                         credits=0.1, originalCredits=40, userEmail="nobody@example.org"), **kw)

    def refresh(self, *pages):
        def request(url, **kwargs):
            parsed = urlsplit(url)
            self.assertEqual(parsed.scheme, "https")
            self.assertEqual(parsed.netloc, "api.qoder.com")
            self.assertEqual(parsed.path, "/v1/organizations/org_2/members/member_3/usage-events")
            q = parse_qs(parsed.query)
            self.assertEqual(q["sources"], ["IDE"])
            self.assertLess(int(q["endDate"][0]) - int(q["startDate"][0]), 7 * 86400000)
            self.assertEqual(kwargs["headers"], {"Authorization": "Bearer test-secret"})
            self.assertLessEqual(kwargs["timeout"], 4)
            self.assertEqual(kwargs["max_bytes"], 524288)
            return next(it)
        it = iter([*pages, {"usages": []}])
        with mock.patch.object(u, "_provider_json_request", side_effect=request) as web:
            self.assertTrue(u._qoder_ide_refresh())
        return [parse_qs(urlsplit(c.args[0]).query) for c in web.call_args_list]

    def test_no_authorization_no_network_or_prompt(self):
        with mock.patch.object(u, "_provider_json_request") as web, \
                mock.patch.object(u.subprocess, "Popen") as popen:
            self.assertIsNone(u._qoder_ide_billing(local_only=True))
            self.config.write_text("{}")
            self.assertFalse(u._qoder_ide_refresh())
            self.assertIsNone(u._qoder_ide_billing())
            self.config.write_text('{"qoder_ide_enabled":true}')
            for invalid in (dict(enabled=False), dict(member_id="../other"), dict(region=None),
                            dict(region=[]), dict(region="https://api.qoder.com.cn"), dict(region="auto"),
                            dict(api_key="a\r\nX-Foo: new"), dict(endpoint="https://invalid.local"),
                            dict(organization_id="a?x=1"), dict(member_id=True)):
                self.provision(**invalid)
                self.assertIsNone(u._qoder_billing_profile())
            if os.name != "nt":
                self.provision()
                self.profile.chmod(0o644)
                self.assertIsNone(u._qoder_ide_billing())
                target = self.profile.rename(self.profile.with_suffix(".target"))
                target.chmod(0o600)
                self.profile.symlink_to(target)
                self.assertIsNone(u._qoder_billing_profile())
            self.profile.unlink()
            self.assertIsNone(u._qoder_ide_billing())
            popen.assert_not_called()
            web.assert_not_called()

    def test_edited_windows_profile_uses_same_timestamp_for_path_and_handle(self):
        attrs = dict(st_dev=1, st_ino=2, st_mtime_ns=30, st_birthtime_ns=10,
                     st_ctime_ns=10, st_mode=0o100600, st_size=134, st_nlink=1)
        with mock.patch.object(u, "_IS_WINDOWS", True):
            stamp = u._qoder_profile_stamp(SimpleNamespace(**attrs))
            self.assertIsNotNone(stamp)
            attrs["st_ctime_ns"] = 31
            self.assertEqual(u._qoder_profile_stamp(SimpleNamespace(**attrs)), stamp)
            for key in ("st_dev", "st_ino", "st_mtime_ns", "st_birthtime_ns", "st_size"):
                changed = SimpleNamespace(**{**attrs, key: attrs[key] + 1})
                self.assertNotEqual(u._qoder_profile_stamp(changed), stamp, key)

    def test_changed_profile_during_read_never_sends_a_request(self):
        with mock.patch.object(u, "_qoder_profile_stamp", side_effect=[[1], [1], [1], [2]]), \
                mock.patch.object(u, "_provider_json_request") as web:
            self.assertFalse(u._qoder_ide_refresh())
            web.assert_not_called()

    def test_explicit_region_is_required_and_never_falls_back_or_shares_data(self):
        self.refresh(dict(usages=[self.event()]))
        spec = json.loads(self.profile.read_text())
        spec.pop("region")
        self.profile.write_text(json.dumps(spec))
        with mock.patch.object(u, "_provider_json_request") as web:
            self.assertFalse(u._qoder_ide_refresh())
            web.assert_not_called()
        self.provision(region="cn")
        with mock.patch.object(u, "_provider_json_request", side_effect=TimeoutError) as web, \
                self.assertRaises(TimeoutError):
            u._qoder_ide_refresh()
        web.assert_called_once()
        self.assertEqual(urlsplit(web.call_args.args[0]).netloc, "api.qoder.com.cn")
        self.assertEqual(u._qoder_ide_billing(True)["ranges"], {})
        with mock.patch.object(u, "_provider_json_request", side_effect=[
                {"usages": [self.event(credits=7)]}, {"usages": []}]) as web:
            self.assertTrue(u._qoder_ide_refresh())
        self.assertEqual({urlsplit(c.args[0]).netloc for c in web.call_args_list}, {"api.qoder.com.cn"})
        self.assertEqual(u._qoder_ide_billing(True)["ranges"]["today"]["credits"], 7)
        self.assertEqual(len(list(self.cache.glob("?" * 64 + ".json"))), 2)

    def test_nonblocking_single_background_attempt_without_other_credentials(self):
        with mock.patch.object(u.subprocess, "Popen") as popen, \
                mock.patch.dict(os.environ, {"ZED_TOKEN": "do-not-copy", "PYTHONPATH": "ignored",
                                              "HTTPS_PROXY": "https://proxy.invalid"}), \
                mock.patch.object(u, "_qoder_billing_profile", side_effect=AssertionError):
            self.assertIsNone(u._qoder_ide_billing())
            self.assertIsNone(u._qoder_ide_billing())
            popen.assert_called_once()
            self.assertEqual(popen.call_args.args[0][-1], "--refresh-qoder-ide")
            self.assertNotIn("test-secret", str(popen.call_args))
            for key in ("ZED_TOKEN", "PYTHONPATH", "HTTPS_PROXY"):
                self.assertNotIn(key, popen.call_args.kwargs["env"])
            self.clock.return_value += u._QODER_IDE_INTERVAL
            self.assertIsNone(u._qoder_ide_billing())
            self.assertEqual(popen.call_count, 2)

    def test_real_credits_deduped_across_pages_and_refreshes_with_corrections(self):
        old = self.event(credits=5, finishAt="2026-11-01T10:20:00Z")
        revised = self.event(finishAt="2026-11-01T10:21:00Z")
        second = self.event(eventId="different", credits=0.2)
        yesterday = self.event(eventId="free", timestamp=int((self.now - timedelta(days=1)).timestamp() * 1000), credits=0)
        queries = self.refresh(dict(usages=[old, second, yesterday], nextToken="a+=&"),
                               dict(usages=[revised, second, self.event(source="CLI"), self.event(source="QoderWork")]))
        self.assertEqual(queries[1]["nextToken"], ["a+=&"])
        self.assertEqual(int(queries[-1]["endDate"][0]) + 1, int(queries[0]["startDate"][0]))
        bill = u._qoder_ide_billing(local_only=True)
        self.assertEqual(bill["ranges"]["today"], {"credits": 0.3, "partial": False})
        self.assertEqual(bill["ranges"]["yesterday"]["credits"], 0)
        self.assertEqual(bill["ranges"]["all"], {"credits": 0.3, "partial": True})
        self.assertFalse(bill["stale"])
        self.refresh(dict(usages=[second, revised, yesterday]))
        self.assertEqual(u._qoder_ide_billing(True)["ranges"]["all"]["credits"], 0.3)
        payload = {"qoder": {"ranges": {"today": {"in": 44}}, "billing": bill}}
        self.assertEqual(u._sync_safe_usage_payload(payload)["qoder"], {"ranges": {"today": {"in": 44}}})
        self.assertIn("billing", payload["qoder"])
        raw = "".join(p.read_text() for p in self.cache.glob("*.json")) + json.dumps(bill)
        for value in ("test-secret", "sensitive-event", "member_3", "org_2", "example.org", "originalCredits"):
            self.assertNotIn(value, raw)

    def test_incomplete_refresh_never_replaces_bill_or_mixes_members(self):
        self.refresh(dict(usages=[self.event()]))
        self.clock.return_value += 3600
        for bad in (dict(usages=[]), dict(usages=[self.event(credits=None)]),
                    dict(usages=[self.event(credits=True)]), dict(usages=[self.event(credits=-1)]),
                    dict(usages=[self.event(credits=float("nan"))]), dict(usages=[self.event(timestamp=100)]),
                    dict(usages=[self.event(memberId="other")]), dict(usages=[self.event(eventId="")]),
                    dict(usages=[self.event(), self.event(credits=12)]),
                    dict(usages=[self.event(credits=2)], nextToken="same"), dict(error="denied")):
            with mock.patch.object(u, "_provider_json_request", return_value=bad) as web, \
                    self.assertRaises(ValueError):
                u._qoder_ide_refresh()
            self.assertLessEqual(web.call_count, 2)
        with mock.patch.object(u, "_provider_json_request", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            u._qoder_ide_refresh()
        cached = u._qoder_ide_billing(local_only=True)
        self.assertEqual(cached["ranges"]["today"]["credits"], 0.1)
        self.assertTrue(cached["stale"])
        self.provision(member_id="another-member")
        self.assertIsNone(u._qoder_ide_billing(True))
        with mock.patch.object(u, "_provider_json_request", side_effect=TimeoutError), self.assertRaises(TimeoutError):
            u._qoder_ide_refresh()
        self.assertEqual(u._qoder_ide_billing(True)["ranges"], {})
        self.config.write_text('{"qoder_ide_enabled":false}')
        self.assertIsNone(u._qoder_ide_billing(True))

    def test_empty_is_not_a_reported_zero_and_today_rolls_over(self):
        self.refresh(dict(usages=[]))
        self.assertEqual(u._qoder_ide_billing(True)["ranges"], {})
        self.refresh(dict(usages=[self.event()]))
        bounds = {k: v + timedelta(days=1) for k, v in u.range_bounds().items()}
        with mock.patch.object(u, "range_bounds", return_value=bounds):
            ranges = u._qoder_ide_billing(True)["ranges"]
            self.assertNotIn("today", ranges)
            self.assertEqual(ranges["yesterday"]["credits"], 0.1)

    def test_absent_day_is_not_a_confirmed_zero_in_a_longer_range(self):
        bounds = u.range_bounds()
        days = {(bounds["last_week"] + timedelta(days=i)).date().isoformat(): 0 for i in range(7)}
        keys = sorted(days)
        days[keys[0]] = 3
        state = {"days": days, "as_of": self.stamp // 1000}
        observed = u._qoder_ide_bills(state, bounds, state["as_of"])["ranges"]
        self.assertEqual(observed["last_week"], {"credits": 3, "partial": False})
        days[keys[-1]] = None
        observed = u._qoder_ide_bills(state, bounds, state["as_of"])["ranges"]
        self.assertEqual(observed["last_week"], {"credits": 3, "partial": True})

    def test_busy_backfill_narrows_next_window_without_publishing_a_page_prefix(self):
        closed = self.event(eventId="past", credits=5,
                            timestamp=int((self.now - timedelta(days=2)).timestamp() * 1000))
        for span in (6, 3):
            queries = self.refresh({"usages": [self.event()]}, *[
                {"usages": [closed], "nextToken": str(i)} for i in range(4)])
            self.assertEqual(len(queries), 5)
            first = datetime.fromtimestamp(int(queries[1]["startDate"][0]) / 1000).date()
            self.assertEqual(first, self.now.date() - timedelta(days=span + 1))
            self.assertEqual(u._qoder_ide_billing(True)["ranges"]["all"]["credits"], 0.1)
        queries = self.refresh({"usages": [self.event()]}, {"usages": [closed]})
        first = datetime.fromtimestamp(int(queries[1]["startDate"][0]) / 1000).date()
        self.assertEqual(first, self.now.date() - timedelta(days=2))
        self.assertEqual(u._qoder_ide_billing(True)["ranges"]["all"]["credits"], 5.1)

    def test_desktop_json_preserves_tokens_and_excludes_member_bills_from_sync(self):
        self.refresh(dict(usages=[self.event()]))
        usage = {"qoder": {"ranges": {"today": {"in": 17, "out": 2}}}}
        with mock.patch.object(u, "compute", return_value=usage), \
                mock.patch.object(u, "_pricing_metadata", return_value={}), \
                mock.patch.object(u.sys, "argv", ["usage.30s.py", "--json", "--local-only"]), \
                mock.patch.object(u, "_write_configured_sync_snapshot") as sync, \
                mock.patch.object(u.subprocess, "Popen") as popen, \
                mock.patch.object(u.sys, "stdout", new_callable=io.StringIO) as output:
            u.main_json()
            popen.assert_not_called()
            local = json.loads(output.getvalue())["qoder"]
            self.assertEqual(local["ranges"]["today"], {"in": 17, "out": 2})
            self.assertEqual(local["billing"]["ranges"]["today"]["credits"], 0.1)
            self.assertNotIn("billing", u._sync_safe_usage_payload(sync.call_args.args[0])["qoder"])

    def test_damaged_or_oversize_cache_cannot_block_usage(self):
        self.refresh(dict(usages=[self.event()]))
        file = next(self.cache.glob("?" * 64 + ".json"))
        for invalid in ("[" * 600000, '{"days":null}', '{"days":{},"as_of":true}',
                        '{"days":{"bad":0.5},"as_of":10}', '{"days":{"2026-10-01":-1},"as_of":10}'):
            file.write_text(invalid)
            self.assertEqual(u._qoder_ide_billing(True)["ranges"], {})
            self.refresh(dict(usages=[self.event()]))
            self.assertEqual(u._qoder_ide_billing(True)["ranges"]["today"]["credits"], 0.1)

    def test_capped_pagination_and_opt_out_during_request(self):
        with mock.patch.object(u, "_provider_json_request", side_effect=[
                {"usages": [self.event()], "nextToken": str(i)} for i in range(10)]) as web, \
                self.assertRaises(ValueError):
            u._qoder_ide_refresh()
        self.assertEqual(web.call_count, 8)
        def disable(*args, **kw):
            self.config.write_text("{}")
            return {"usages": [self.event()], "nextToken": "more"}
        with mock.patch.object(u, "_provider_json_request", side_effect=disable) as web, self.assertRaises(ValueError):
            u._qoder_ide_refresh()
        web.assert_called_once()
        self.assertIsNone(u._qoder_ide_billing(True))
