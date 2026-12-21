import json
import tempfile
import unittest
from datetime import date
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
