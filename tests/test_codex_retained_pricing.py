"""A repricing pass changes money, never the retained high-water usage."""
import copy
import json
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE as U
from test_codex_service_tiers import MODEL, PAGE


class RetainedCodexPricingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.file = Path(temp.name) / "ledger.json"
        self.dk = (date.today() - timedelta(days=U._LEDGER_SOURCES_RETAIN_DAYS + 10)).isoformat()
        catalog = U._parse_openai_prices(PAGE)
        overrides, _ = U._merge_pricing_overrides({}, official=catalog)
        patch = mock.patch.multiple(
            U, _OFFICIAL_PRICING_DB=catalog, _OV_MODELS=overrides, _OVERRIDES={},
            _LEDGER_FILE=str(self.file), _LEDGER_CACHE={"data": None, "dirty": False, "urgent": False})
        patch.start()
        self.addCleanup(patch.stop)

    def day(self, *rows):
        days = {}
        for index, (model, speed, inp, cached, out, reason) in enumerate(rows):
            ts = f"{self.dk}T{index + 1:02}:00:00"
            U._codex_add_event(days, [ts, self.dk, 0, 0, 0, 0, inp, cached, out,
                                     reason, 0, model, None, None, None, speed])
        day, _ = U._codex_split_day(days[self.dk])
        day.update(_ledger_version=7, _accounting_version=7)
        return day

    def pair(self):
        live = self.day((MODEL, "fast", 300_000, 90_000, 8000, 3000))
        # Two ordinary requests left only a combined balance, larger than the long threshold.
        kept = self.day((MODEL, "fast", 300_000, 90_000, 8000, 3000),
                        (MODEL, None, 250_000, 100_000, 3000, 1300),
                        (MODEL, None, 250_000, 100_000, 3000, 1300))
        kept.pop("tier_usage")
        kept["cost"] = 72.0
        kept["models"][MODEL]["cost"] = 51.0
        return kept, live

    def assert_unchanged_usage(self, before, after):
        def usage(day):
            result = copy.deepcopy(day)
            result.pop("cost")
            result.pop("tier_usage", None)
            for v in result["models"].values():
                v.pop("cost")
            return result
        self.assertEqual(usage(before), usage(after))
        self.assertAlmostEqual(after["cost"], sum(v["cost"] for v in after["models"].values()))
        for row in U._format_codex_models(after):
            self.assertAlmostEqual(row["cost"], sum(v["cost"] for v in row["service_tiers"]))

    def write(self, day):
        ledger = {"v": U._LEDGER_VERSION, "tools": {
            "codex": {self.dk: day}, "claude": {self.dk: {"in": 91, "cost": 1.5}}}}
        self.file.write_text(json.dumps(ledger))

    def reconcile(self, live, archive=False):
        return U.ledger_reconcile("codex", {}, {"file": {self.dk: live}},
                                  archive_days={self.dk} if archive else ())[self.dk]

    def test_per_request_price_and_short_balance_survive_flush(self):
        kept, live = self.pair()
        self.write(kept)
        actual = self.reconcile(live)
        covered = (210_000 * 32 + 90_000 * 1.6 + 8000 * 120) / 1e6
        missing = (300_000 * 8 + 200_000 * .4 + 6000 * 40) / 1e6
        self.assertAlmostEqual(actual["cost"], covered + missing)
        self.assert_unchanged_usage(kept, actual)
        fast, unassigned = U._format_codex_models(actual)[0]["service_tiers"]
        self.assertTrue(fast["long_context"])
        self.assertEqual((fast["requests"], unassigned["requests"]), (1, 0))
        self.assertAlmostEqual(unassigned["cost"], missing)
        U.ledger_flush()
        U._LEDGER_CACHE["data"] = None
        self.assertEqual(U._load_ledger()["tools"]["claude"][self.dk], {"in": 91, "cost": 1.5})
        self.assertEqual(self.reconcile(live), actual)
        self.assertFalse(U._LEDGER_CACHE["dirty"])
        self.assertEqual(U.ledger_reconcile("codex", {}, {})[self.dk], actual)

    def test_no_overwrite_after_concurrent_append(self):
        kept, live = self.pair()
        self.write(kept)
        self.reconcile(live)
        self.assertTrue(U._LEDGER_CACHE["dirty"])
        newer = self.day((MODEL, "default", 1_200_000, 170_000, 40_000, 3000))
        self.write(newer)
        U.ledger_flush()
        self.assertEqual(json.loads(self.file.read_text())["tools"]["codex"][self.dk], newer)

    def test_reconstructed_archive_never_moves_hours(self):
        _, live = self.pair()
        kept = copy.deepcopy(live)
        kept["hours"] = kept["hours"][1:] + kept["hours"][:1]
        kept["cost"] = kept["models"][MODEL]["cost"] = 0.01
        self.write(kept)
        actual = self.reconcile(live, archive=True)
        self.assertEqual(actual["cost"], live["cost"])
        self.assert_unchanged_usage(kept, actual)
        U.ledger_flush()
        self.assertEqual(json.loads(self.file.read_text())["tools"]["codex"][self.dk], actual)

    def test_future_rate_change_can_move_context_but_not_reduce_evidence(self):
        kept, live = self.pair()
        first = U._codex_reprice_retained(kept, live)
        smaller = self.day((MODEL, "fast", 280_000, 90_000, 8000, 3000))
        self.assertIs(U._codex_reprice_retained(first, smaller), first)
        missing_speed = self.day((MODEL, None, 300_000, 90_000, 8000, 3000))
        self.assertIs(U._codex_reprice_retained(first, missing_speed), first)
        prices = U._parse_openai_prices(PAGE.replace("272K", "400K"))
        with mock.patch.object(U, "_OFFICIAL_PRICING_DB", prices):
            current = self.day((MODEL, "fast", 300_000, 90_000, 8000, 3000))
            self.assertIn("fast", current["tier_usage"][MODEL])
            second = U._codex_reprice_retained(first, current)
            self.assert_unchanged_usage(first, second)
            self.assertAlmostEqual(second["cost"], first["cost"] + current["cost"] - live["cost"])
            self.assertIs(U._codex_reprice_retained(second, current), second)

    def test_partial_unknown_attribution_keeps_every_model_count(self):
        live = self.day((MODEL, "fast", 140_000, 40_000, 4000, 1200),
                        (MODEL, None, 40_000, 20_000, 2000, 800))
        kept = self.day((MODEL, None, 140_000, 40_000, 4000, 1200),
                        ("unknown", None, 50_000, 20_000, 2000, 800))
        kept.pop("tier_usage")
        actual = U._codex_reprice_retained(kept, live)
        rate = U._codex_rate("unknown", "unknown", long_context=False)[0]
        self.assertAlmostEqual(actual["cost"], live["cost"] + .01 * rate["in"])
        self.assert_unchanged_usage(kept, actual)
        self.assertEqual(actual["tier_usage"], live["tier_usage"])
        self.assertIs(U._codex_reprice_retained(actual, live), actual)

    def test_incompatible_or_insufficient_evidence_is_ignored(self):
        kept, live = self.pair()
        for edit in ({"_ledger_version": 8}, {"_accounting_version": 8}, {"cached": -1},
                     {"tier_usage": {}}, {"cost": float("inf")}, {"cost_cny": 7},
                     {"models": {MODEL: {}}}, {"tier_usage": {MODEL: {"fast": {}}}}):
            with self.subTest(edit=edit):
                self.assertIs(U._codex_reprice_retained(kept, dict(live, **edit)), kept)
        incompatible = self.day(("openai/gpt-6.3-astra", "fast", 300_000, 90_000, 8000, 3000))
        self.assertIs(U._codex_reprice_retained(kept, incompatible), kept)
        with mock.patch.object(U, "_codex_rate", return_value=({"in": -1, "out": 2, "cache_read": 1},)):
            self.assertIs(U._codex_reprice_retained(kept, live), kept)
