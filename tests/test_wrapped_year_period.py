import contextlib
import io
import json
import sys
import tempfile
import unittest
from datetime import date
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


def _ledger(days):
    return {"tools": {"codex": {day: {"in": tokens, "out": 0} for day, tokens in days.items()}}}


class WrappedYearPeriodTests(unittest.TestCase):
    """A four-digit period is one calendar year, bounded on both sides."""

    def test_home_uses_retained_calendar_prices_with_no_io_or_account_recount(self):
        days = {
            "claude": {"2026-12-01": {"in": 20, "cost": 0.004}, "2026-12-03": {"in": 20, "cost": 0.004}},
            "codex": {"2026-12-01": {"in": 40, "cost": 10}},
            "codex_reserve": {"2026-12-01": {"in": 15, "cost": 3}},
            "grok": {"2026-12-02": {"out": 7, "cost": 5}},
            "cursor": {"2026-12-02": {"cost": 500}},
            "grok_bot": {"2026-12-02": {"cost": 900}},
            "opencode": {"2026-12-01": {"in": 20, "cost_cny": 13.3,
                                       "models": {"m": {"cost_cny": 13.3}}}},
            "deepseek_harness": {"2026-12-01": {"in": 15, "cost_cny": 2,
                                               "models": {"m": {"cost_cny": 2}}}},
            "gemini": {"2026-01-01": {"in": 42, "cost": 4.5}, "2027-01-01": {"in": 10, "cost": 99}},
        }
        ledger = {"tools": days}
        with mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
            fixed = USAGE.build_daily_costs("2026", refresh=False, _cache={}, _codex_days=({}, {}))
        with mock.patch.object(USAGE, "_load_ledger", side_effect=AssertionError("no extra read")):
            current = USAGE._annual_estimate(ledger, date(2026, 12, 31))
            self.assertEqual(current, {"year": 2026, "cost": 22.51, "cost_cny": 15.3})
            self.assertEqual(current["cost"], fixed["year_cost"])
            self.assertAlmostEqual(current["cost_cny"], sum(r["cost_cny"] for r in fixed["daily"]))
            self.assertEqual(USAGE._annual_estimate(ledger, date(2027, 1, 7)), current)
            self.assertIsNone(USAGE._annual_estimate(ledger, date(2027, 1, 8)))
            self.assertIsNone(USAGE._annual_estimate(ledger, date(2026, 11, 30)))
            self.assertEqual(USAGE._annual_estimate(ledger, date(2026, 12, 1))["cost"], 17.5)

    def test_home_ignores_malformed_and_missing_data_preserving_subcent_fees(self):
        ledger = {"tools": {"claude": {"2026-02-30": {"cost": 1}, "2026-01-06": {"cost": float("inf")},
                                         "2026-01-08": {"cost": True}, "2026-04-01": {"cost": -100},
                                         "2026-12-29": {"cost": 88}}, "minimax": None}}
        now = date(2026, 12, 24)
        self.assertIsNone(USAGE._annual_estimate(ledger, now))
        self.assertIsNone(USAGE._annual_estimate(None, now))
        ledger["tools"]["claude"]["2026-12-10"] = {"cost": 0.001}
        self.assertEqual(USAGE._annual_estimate(ledger, now)["cost"], 0.001)

    def test_complete_annual_models_match_card_prices_without_rewriting_history(self):
        model = "gemini-3.5-flash"
        usage = {"in": 1000000, "cached": 900000, "out": 120000, "thoughts": 30000, "cost": 40.0}
        row = {**usage, "models": {model: dict(usage)}}
        ledger = {"tools": {"gemini": {"2026-01-06": row},
                            "codex": {"2026-01-06": {"in": 100, "cost": 2.50}}}}
        before = json.dumps(ledger, sort_keys=True)
        price = USAGE.gemini_price(model)
        # Check the known token components with exact decimal price arithmetic.
        subtotal = Decimal("2.50") + sum(Decimal(weight) * Decimal(str(price[field]))
                                         for weight, field in (("0.1", "in"), ("0.9", "cache_read"), ("0.15", "out")))
        expected = float(subtotal.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))
        with mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
            summary = USAGE.build_daily_costs("2026", refresh=False, _cache={}, _codex_days=({}, {}))
            current = USAGE._annual_estimate(ledger, date(2026, 12, 24))
            previous = USAGE._annual_estimate(ledger, date(2027, 1, 1))
        self.assertEqual(current["cost"], expected)
        self.assertEqual(summary["year_cost"], expected)
        self.assertEqual(previous, current)
        self.assertEqual(before, json.dumps(ledger, sort_keys=True))

    def test_live_usage_before_ledger_flush_uses_same_prices_in_all_panels(self):
        # The scanner already holds the full current day. The disk ledger
        # can still have its previous version, or no entry for today.
        day = date.today().isoformat()
        model = "gemini-3.5-flash"
        def sample(n):
            fields = {"in": n, "cached": 0, "out": 0, "thoughts": 0, "cost": n / 1e5}
            return dict(fields, models={model: dict(fields)})

        cache = {USAGE._GEMINI_DAYS_CACHE_KEY: {day: sample(1000000)}}
        expected = USAGE.gemini_price(model)["in"]
        for retained in ({}, {day: sample(300000)}, {day: sample(1000000)}):
            with mock.patch.object(USAGE, "_load_ledger", return_value={"tools": {"gemini": retained}}), \
                 mock.patch.object(USAGE, "_load_dashboard_cache", return_value=cache), \
                 mock.patch.object(USAGE, "compute", side_effect=AssertionError("extra scan")):
                for period in ("1d", "7d", "30d", "365d", day[:4], "all"):
                    with self.subTest(period=period, retained=bool(retained)):
                        data = USAGE.build_dashboard(period, separate_cursor=True)
                        self.assertEqual(data["wrapped"]["total_tokens"], 1000000)
                        self.assertEqual(data["wrapped"]["total_cost"], expected)
                        self.assertEqual(data["models"][0]["cost"], expected)
                        self.assertNotIn("cost_unverified", data["models"][0])
        self.assertEqual(cache[USAGE._GEMINI_DAYS_CACHE_KEY][day], sample(1000000))

    def test_period_sum_reconciles_tools_independently_on_the_same_date(self):
        day = date.today().isoformat()
        cache = {"claude": {"session": {"days": {day: {"in": 40, "cost": 2}}}}}
        stored = {"tools": {"claude": {day: {"in": 5, "cost": 0.1}},
                             "pi": {day: {"in": 50, "cost": 3}}}}
        with mock.patch.object(USAGE, "_load_ledger", return_value=stored), \
             mock.patch.object(USAGE, "_load_dashboard_cache", return_value=cache):
            for period in ("1d", "7d", "30d", "365d", day[:4], "all"):
                with self.subTest(period=period):
                    data = USAGE.build_dashboard(period)
                    self.assertEqual(data["wrapped"]["total_tokens"], 90)
                    self.assertEqual(sum(v["tokens"] for v in data["daily"]), 90)
                    self.assertEqual(data["wrapped"]["total_cost"], 5)

            with tempfile.TemporaryDirectory() as root, \
                 mock.patch.object(USAGE, "_load_tokei_config", return_value={"sync_dir": root, "device_id": "test"}), \
                 mock.patch.object(USAGE, "_read_scan_view", return_value=cache):
                self.assertTrue(USAGE._write_configured_sync_snapshot({}))
                summary = json.loads(Path(root, "test.json").read_text())["_dashboard"]
                self.assertEqual(set(summary), {"daily", "wrapped"})
                self.assertEqual(set(summary["wrapped"]), {"1d", "7d", "30d", "365d", "all"})
                for digest in summary["wrapped"].values():
                    self.assertEqual((digest["total_tokens"], digest["total_cost"]), (90, 5))

    def test_annual_prices_keep_unattributed_or_currency_specific_records(self):
        usage = {"in": 200, "out": 300, "cr": 50, "cost": 7.0}
        row = {**usage, "models": {"gpt-5.5": dict(usage)}}
        for tool in ("grok", "deepseek_harness", "claude", "codex", "opencode", "pi"):
            self.assertEqual(USAGE._annual_tool_usd(tool, [row], 7.0), 7.0)
        # More tokens than the saved models, stale high-water cost, and equal
        # tokens with the wrong cached fraction must all keep the recorded bill.
        self.assertEqual(USAGE._annual_tool_usd("minimax", [row], 7.0, 600), 7.0)
        self.assertEqual(USAGE._annual_tool_usd("minimax", [row], 8.0), 8.0)
        for changes in ({"in": 150, "cr": 100}, {"models": {}}, {"cost_cny": 20},
                        {"models": {"x": None}}, {"models": {"x": {"cost": float("inf")}}}):
            self.assertEqual(USAGE._annual_tool_usd("minimax", [{**row, **changes}], 7.0), 7.0)
        # Authoritative Hermes prices are retained even with complete token counts.
        self.assertEqual(USAGE._annual_tool_usd("hermes", [row], 7.0), 7.0)

    def test_annual_only_native_currency_never_creates_usd(self):
        row = {"in": 10000, "cost": 0, "cost_cny": 29.5465462,
               "models": {"deepseek": {"in": 10000, "cost": 0, "cost_cny": 29.5465462}}}
        ledger = {"tools": {"deepseek_harness": {"2026-12-01": row}}}
        self.assertEqual(USAGE._annual_estimate(ledger, date(2026, 12, 24))["cost"], 0)
        with mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
            self.assertEqual(USAGE.build_daily_costs("2026", refresh=False, _cache={},
                                                    _codex_days=({}, {}))["year_cost"], 0)

    def test_home_estimate_is_local_only(self):
        price = {"year": 2026, "cost": 2.5, "cost_cny": 1}
        with mock.patch.object(USAGE, "compute", return_value={}), \
                mock.patch.object(USAGE, "_pricing_metadata", return_value={}), \
                mock.patch.object(USAGE, "_annual_estimate", return_value=price), \
                mock.patch.object(USAGE, "_write_configured_sync_snapshot") as sync, \
                mock.patch.object(USAGE, "_schedule_pricing_refresh") as pricing:
            out = io.StringIO()
            with mock.patch.object(sys, "argv", ["collector", "--json", "--no-sync-snapshot"]), contextlib.redirect_stdout(out):
                USAGE.main_json()
            self.assertEqual(json.loads(out.getvalue())["_annual_estimate"], price)
            self.assertNotIn("_annual_estimate", pricing.call_args.args[0])
            sync.assert_not_called()
            with mock.patch.object(sys, "argv", ["collector", "--json"]), contextlib.redirect_stdout(io.StringIO()):
                USAGE.main_json()
            self.assertNotIn("_annual_estimate", sync.call_args.args[0])

    def test_window_answers_both_period_filters(self):
        window = USAGE._period_cutoff("2026")
        self.assertEqual(window, "2026-01-01")
        for day, inside in (("2025-12-31", False), ("2026-01-01", True), ("2026-06-15", True),
                            ("2026-12-31", True), ("2027-01-01", False)):
            with self.subTest(day=day):
                # The two spellings the collector uses to filter days by period.
                self.assertEqual(not (window and day < window), inside)
                self.assertEqual(not window or day >= window, inside)

    def test_window_serialises_as_its_first_day(self):
        self.assertEqual(json.dumps({"first_day": USAGE._period_cutoff("2026")}),
                         '{"first_day": "2026-01-01"}')

    def test_relative_periods_keep_a_plain_lower_bound(self):
        for period in ("1d", "7d", "30d", "365d"):
            with self.subTest(period=period):
                self.assertIs(type(USAGE._period_cutoff(period)), str)
        self.assertIsNone(USAGE._period_cutoff("all"))
        self.assertIsNone(USAGE._period_cutoff("20266"))

    def test_wrapped_counts_only_days_inside_the_year(self):
        ledger = _ledger({"2025-12-31": 1_000, "2026-01-01": 10, "2026-12-31": 20, "2027-01-01": 5_000})
        with mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
            wrapped = USAGE.build_wrapped("2026", refresh=False, _cache={},
                                          _codex_days=({}, {}), _project_days={})
        self.assertEqual(wrapped["total_tokens"], 30)
        self.assertEqual(wrapped["active_days"], 2)
        self.assertEqual(wrapped["busiest"], {"date": "2026-12-31", "tokens": 20})
        self.assertEqual(wrapped["first_day"], "2026-01-01")
        self.assertEqual(wrapped["period"], "2026")

    def test_dashboard_rows_follow_the_same_window(self):
        days = {"2025-12-31": {"in": 100, "out": 1}, "2026-03-01": {"in": 7, "out": 1},
                "2027-01-01": {"in": 900, "out": 1}}
        cache = {"hermes": {"s": {"days": days}}}
        with mock.patch.object(USAGE, "_load_ledger", return_value={"tools": {}}):
            daily = USAGE.build_daily_costs("2026", refresh=False, _cache=cache, _codex_days=({}, {}))
        self.assertEqual([row["date"] for row in daily["daily"]], ["2026-03-01"])
        self.assertEqual(daily["daily"][0]["tokens"], 8)

    def dashboard(self, cache, tools):
        with mock.patch.object(USAGE, "_load_ledger", return_value={"tools": tools}), \
             mock.patch.object(USAGE, "_load_dashboard_cache", return_value=cache):
            return USAGE.build_dashboard("2026")

    def test_cursor_account_is_in_the_receipt_once_including_dates_and_models(self):
        model = "grok-4.7-xhigh-fast"
        usage = {"tokens": 110, "in": 8, "out": 2, "cr": 90, "cw": 10, "cost": 0.124}
        day = {**usage, "models": {model: usage}, "hours": [0, 110] + [0] * 22}
        cache = {USAGE._CURSOR_PROVIDER_DAYS_CACHE_KEY: {
            "2025-02-01": day, "2026-01-01": day, "2026-12-31": day, "2027-01-01": day},
            USAGE._ZAI_PROVIDER_DAYS_CACHE_KEY: {"2026-01-01": day}}
        tools = {"claude": {"2026-01-01": {"in": 30, "cost": 1.0}}}
        result = self.dashboard(cache, tools)
        self.assertEqual(result["wrapped_years"], [2027, 2026, 2025])
        self.assertEqual(result["story"]["previous_year"]["tokens"], 110)
        self.assertEqual(result["tool_tokens"], {"claude": 30, "cursor": 220})
        self.assertEqual(result["tool_months"]["cursor"], [110] + [0] * 10 + [110])
        self.assertEqual([r["tokens"] for r in result["daily"]], [140, 110])
        self.assertEqual([r["total"] for r in result["daily"]], [1.12, 0.12])
        self.assertEqual([r["tool"] for r in result["provider_models"]], ["zai"])
        self.assertEqual(len(result["models"]), 1)
        row = result["models"][0]
        self.assertEqual((row["tool"], row["tokens"], row["cr"], row["cw"]), ("cursor", 220, 180, 20))
        wrapped = result["wrapped"]
        self.assertEqual(wrapped["top_model"], {"name": "Grok 4.7 Xhigh Fast (Cursor)", "tokens": 220})
        self.assertEqual(wrapped["total_tokens"], 250)
        self.assertEqual(wrapped["total_cost"], 1.25)
        self.assertEqual(wrapped["active_days"], 2)
        self.assertEqual(wrapped["hours"], [0, 220] + [0] * 22)
        self.assertEqual(sum(wrapped["weekday"]), 250)
        self.assertEqual(wrapped["project_count"], 0)
        self.assertEqual(result, self.dashboard(cache, tools))
        with mock.patch.object(USAGE, "_load_ledger", return_value={"tools": tools}), \
                mock.patch.object(USAGE, "_load_dashboard_cache", return_value=cache):
            self.assertEqual(USAGE.build_dashboard("all")["wrapped_years"], [2027, 2026, 2025])
            self.assertEqual(USAGE.build_wrapped("2026", refresh=False, _cache=cache), wrapped)
            device = USAGE.build_dashboard("2026", separate_cursor=True)
            self.assertEqual(device["cursor_account_tokens"], 220)
            self.assertEqual(device["tool_tokens"], {"claude": 30})
            self.assertEqual(device["wrapped"]["total_tokens"], 30)
            self.assertEqual(device["wrapped"]["total_cost"], 1)
            self.assertEqual([d["tokens"] for d in device["daily"]], [30])
            self.assertNotIn("cursor", device["tool_months"])
            self.assertFalse(any(row["tool"] == "cursor" for row in device["models"]))
            self.assertEqual(device["wrapped"]["total_tokens"] + device["cursor_account_tokens"], 250)
            self.assertEqual(self.dashboard(cache, tools), result)

    def test_same_cursor_account_on_two_devices_never_enters_additive_snapshots(self):
        day = date.today().isoformat()
        year = day[:4]
        account = {day: {"tokens": 700, "in": 700, "cost": 3, "hours": [700] + [0] * 23,
                         "models": {"grok-4.7": {"tokens": 700, "in": 700, "cost": 3}}}}
        with tempfile.TemporaryDirectory() as directory:
            for device, local in (("mac", 10), ("laptop", 20)):
                cache = {USAGE._CURSOR_PROVIDER_DAYS_CACHE_KEY: account,
                         "claude": {"a": {"days": {day: {"in": local, "out": 0}}}}}
                config = {"sync_dir": directory, "device_id": device}
                with mock.patch.object(USAGE, "_load_tokei_config", return_value=config), \
                        mock.patch.object(USAGE, "_read_scan_view", return_value=cache), \
                        mock.patch.object(USAGE, "_load_ledger", return_value={"tools": {}}):
                    receipt = USAGE.build_dashboard(year)
                    self.assertEqual(receipt["wrapped"]["total_tokens"], local + 700)
                    self.assertTrue(USAGE._write_configured_sync_snapshot({"cursor": {"usage": account}}))
                snapshot = json.loads(Path(directory, device + ".json").read_text())
                self.assertNotIn("cursor", snapshot)
                dashboard = snapshot["_dashboard"]
                self.assertEqual(dashboard["daily"][0]["tokens"], local)
                for period, recap in dashboard["wrapped"].items():
                    self.assertEqual(recap["total_tokens"], local, period)
                    self.assertEqual(recap["total_cost"], 0, period)
                    self.assertEqual(sum(recap["hours"]), 0, period)
                self.assertNotIn("Grok 4.7", json.dumps(snapshot))

    def test_projects_rank_the_same_sources_as_project_trail(self):
        day = "2026-07-21"
        cache = {
            "claude": {"s": {"proj": "/work/small", "days": {day: {"in": 100, "out": 0}}}},
            "codex": {"s": {"proj": "/work/large", "days": {
                day: {"in": 9000, "cached": 6000, "out": 1000, "reason": 700, "cost": 15,
                      "models": {"gpt": {"in": 3000, "cr": 6000, "out": 1000, "reason": 700, "cost": 15}}},
                "2027-01-02": {"in": 3000, "out": 2}}}},
            "pi": {"s": {"proj": "/work/small", "days": {day: {"in": 40, "out": 10}}}},
            "devin": {"db": {"days": {day: {"in": 12, "out": 1,
                                             "projects": {"/work/third": {"tokens": 13}}}}}},
        }
        payload = self.dashboard(cache, {})
        wrapped = payload["wrapped"]
        self.assertEqual(wrapped["max_projs_day"], 3)
        self.assertEqual(wrapped["project_count"], 3)
        self.assertEqual(wrapped["project_tokens"], 10163)
        self.assertEqual([(p["name"], p["tokens"]) for p in wrapped["projects"]],
                         [("large", 10000), ("small", 150), ("third", 13)])
        self.assertEqual(wrapped["total_tokens"], sum(payload["tool_tokens"].values()))
        self.assertNotIn("/work/", json.dumps(wrapped))

    def test_retained_and_live_tools_on_same_day_do_not_mask_each_other(self):
        day = "2026-01-03"  # Saturday
        cache = {"claude": {"s": {"days": {day: {"in": 10, "cost": 1.5}}}},
                 "prime_agent": {"s": {"days": {day: {"in": 5, "cost": 0.5}}}}}
        ledger = {"hermes": {day: {"in": 900, "cost": 12, "projects": ["/private/archived"]}},
                  "prime_agent": {day: {"in": 5, "cost": 0.5}},
                  "copilot": {day: {"out": 13, "reason": 7,
                                     "models": {"gpt": {"out": 13, "reason": 7}}}},
                  "codex": {"2025-12-31": {"in": 333}, "2027-01-01": {"in": 333}}}
        payload = self.dashboard(cache, ledger)
        self.assertEqual(payload["tool_tokens"], {"claude": 10, "prime_agent": 5, "hermes": 900, "copilot": 20})
        self.assertEqual(payload["daily"][0]["tokens"], 935)
        self.assertEqual(payload["wrapped"]["total_tokens"], 935)
        self.assertEqual(payload["wrapped"]["total_cost"], 14)
        self.assertEqual(payload["wrapped"]["weekday"], [0, 0, 0, 0, 0, 935, 0])
        self.assertEqual(payload["wrapped"]["day_projects"], {day: ["archived"]})
        self.assertEqual(payload["wrapped"]["projects"], [])
        self.assertEqual([(m["tool"], m["tokens"]) for m in payload["models"]], [("copilot", 20)])

    def test_unattributed_codex_usage_does_not_invent_a_gpt_model(self):
        payload = self.dashboard({}, {"codex": {"2026-04-15": {"in": 900, "out": 100, "cost": 4}}})
        self.assertEqual(payload["tool_tokens"], {"codex": 1000})
        self.assertEqual(payload["models"], [])
        self.assertEqual(payload["wrapped"]["total_cost"], 4)

    def test_model_cost_conflict_keeps_exact_tokens_and_direct_total(self):
        for price, suspect in [(7, True), (2, True), (4, False)]:
            with self.subTest(price=price):
                day = {"in": 900, "cached": 200, "out": 100, "reason": 10, "cost": 4,
                       "models": {"gpt-5": {"in": 700, "cr": 200, "out": 100, "reason": 10, "cost": price}}}
                payload = self.dashboard({}, {"codex": {"2026-04-15": day}})
                self.assertEqual(payload["wrapped"]["total_tokens"], 1000)
                self.assertEqual(payload["wrapped"]["total_cost"], 4)
                self.assertEqual(payload["models"][0]["tokens"], 1000)
                self.assertIs(payload["models"][0].get("cost_unverified", False), suspect)
                self.assertEqual(day["models"]["gpt-5"]["cost"], price)

    def test_year_cache_rebuild_stays_local(self):
        with mock.patch.object(USAGE, "_read_scan_view", return_value=None), \
             mock.patch.object(USAGE, "_load_scan_cache", side_effect=[{"_dirty": True}, {}]), \
             mock.patch.object(USAGE, "_load_ledger", return_value={"tools": {}}), \
             mock.patch.object(USAGE, "compute") as compute:
            payload = USAGE.build_dashboard("2026")
        compute.assert_called_once_with(local_only=True)
        self.assertEqual(payload["wrapped"]["total_tokens"], 0)

    def test_story_context_reports_tool_months_and_last_year_like_for_like(self):
        ledger = {
            "claude": {"2025-02-28": {"in": 40}, "2025-03-01": {"in": 60}, "2025-12-31": {"in": 900},
                       "2026-01-05": {"in": 10}, "2026-03-02": {"in": 5}},
            "hermes": {"2026-03-09": {"in": 30}, "2026-12-31": {"in": 7}, "2024-06-01": {"in": 1}},
        }
        with mock.patch.object(USAGE, "_load_ledger", return_value={"tools": ledger}), \
             mock.patch.object(USAGE, "_load_dashboard_cache", return_value={}):
            payload = USAGE.build_dashboard("2026")
            # 29 February 2028 is compared with 28 February 2027, never with 1 March.
            leap = USAGE._wrapped_story_context(2028, {}, today=date(2028, 2, 29))
            dated = USAGE._wrapped_story_context(2026, {}, today=date(2026, 2, 28))
        self.assertEqual(payload["tool_months"], {"claude": [10, 0, 5] + [0] * 9,
                                                  "hermes": [0, 0, 30] + [0] * 8 + [7]})
        self.assertEqual(sum(map(sum, payload["tool_months"].values())), payload["wrapped"]["total_tokens"])
        self.assertEqual(payload["wrapped_years"], [2026, 2025, 2024])
        previous = payload["story"]["previous_year"]
        self.assertEqual((previous["year"], previous["tokens"], previous["active_days"], previous["first_day"]),
                         (2025, 1000, 3, "2025-02-28"))
        self.assertEqual(leap["previous_year"]["through"], "2027-02-28")
        self.assertEqual(dated["today"], "2026-02-28")
        self.assertEqual((dated["previous_year"]["tokens_to_date"], dated["previous_year"]["active_days_to_date"]),
                         (40, 1))

    def test_missing_history_is_reported_as_missing_not_as_zero_growth(self):
        with mock.patch.object(USAGE, "_load_ledger", return_value={"tools": {"pi": {"2026-05-01": {"in": 9}}}}), \
             mock.patch.object(USAGE, "_load_dashboard_cache", return_value={}):
            payload = USAGE.build_dashboard("2026")
            relative = USAGE.build_dashboard("30d")
        previous = payload["story"]["previous_year"]
        self.assertEqual((previous["tokens"], previous["active_days"], previous["first_day"]), (0, 0, ""))
        # Relative periods carry the year list for the dashboard entry, but no story context.
        self.assertEqual(relative["wrapped_years"], [2026])
        self.assertNotIn("story", relative)
        self.assertNotIn("tool_months", relative)

    def test_year_picker_uses_positive_live_and_retained_days_outside_the_period(self):
        cache = {
            "codex": {"s": {"days": {"2022-11-12": {"in": 3, "out": 2}}}},
            "claude": {"s": {"days": {"2023-03-01": {"in": 10}, "2026-10-01": {"in": 20}}}},
            "hermes": {"s": {"days": {"2020-05-01": {"in": 0}}}},
        }
        ledger = {"tools": {"pi": {"2018-01-01": {"cost": 1}, "2025-05-01": {"out": 42}}}}
        with mock.patch.object(USAGE, "_load_dashboard_cache", return_value=cache), \
             mock.patch.object(USAGE, "_load_ledger", return_value=ledger):
            for period in ["2026", "2022", "all", "30d"]:
                with self.subTest(period=period):
                    payload = USAGE.build_dashboard(period)
                    self.assertEqual(payload["wrapped_years"], [2026, 2025, 2023, 2022])
                    if period == "2026":
                        self.assertEqual(payload["wrapped"]["total_tokens"], 20)
                        self.assertEqual(payload["story"]["previous_year"]["tokens"], 42)

    def test_subcent_annual_charge_is_available_to_usd_formatter(self):
        payload = self.dashboard({}, {"claude": {"2026-03-09": {"in": 5, "cost": 0.001}}})
        self.assertEqual(payload["wrapped"]["total_cost"], 0.001)

    def test_home_and_year_costs_round_half_cents_like_the_receipt(self):
        for raw, expected in ((0.001, 0.001), (0.005, 0.01), (0.015, 0.02), (1.005, 1.01), (5.995, 6.0)):
            with self.subTest(raw=raw):
                tools = {"claude": {"2026-02-15": {"in": 5, "cost": raw}}}
                self.assertEqual(USAGE._annual_estimate({"tools": tools}, date(2026, 12, 24))["cost"], expected)
                self.assertEqual(self.dashboard({}, tools)["wrapped"]["total_cost"], expected)
                day = date.today().isoformat()
                ledger = {"tools": {"claude": {day: {"in": 5, "cost": raw}}}}
                with mock.patch.object(USAGE, "_load_ledger", return_value=ledger), \
                     mock.patch.object(USAGE, "_load_dashboard_cache", return_value={}):
                    self.assertEqual(USAGE.build_dashboard("365d")["wrapped"]["total_cost"], expected)

    def test_fixed_year_cny_amounts_and_empty_days(self):
        days = {key: {"in": amount, "cost_cny": amount,
                      "models": {"deepseek": {"in": amount, "cost_cny": amount}}}
                for key, amount in (("2025-12-31", 90), ("2026-01-01", 7), ("2027-01-01", 150))}
        cache = {"opencode": {"s": {"days": days}},
                 "claude": {"s": {"days": {"2026-10-01": {"in": 0, "out": 0}}}}}
        payload = self.dashboard(cache, {"opencode": days})
        self.assertEqual(payload["wrapped"]["cost_cny"], 7)
        self.assertEqual(payload["wrapped"]["total_cost"], 0)
        self.assertEqual(payload["wrapped"]["active_days"], 1)
        self.assertEqual(payload["models"][0]["cost_cny"], 7)
        self.assertEqual(payload["wrapped"]["total_tokens"], 7)


if __name__ == "__main__":
    unittest.main()
