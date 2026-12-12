"""Codex tier selection, mixed prices and historical estimates (synthetic logs only)."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE as U

MODEL = "openai/gpt-6.2-astra"


def section(name, prices):
    rows = [
        f"### {name} pricing data", "",
        "| Model | Short context input | Short context output | Short context cached input | Long context input | Long context output | Long context cached input |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for model in ("gpt-6.2-astra", "gpt-6.3-astra", "gpt-9-test"):
        if model == "gpt-6.3-astra" and name == "Ultrafast":
            continue
        rows.append("| " + model + " | " + " | ".join(f"${v}" for v in prices) + " |")
    return "\n".join(rows)


PAGE = "\n\n".join([
    "Prices per 1M tokens.",
    section("Standard", [8, 40, .4, 16, 60, .8]),
    section("Fast", [16, 80, .8, 32, 120, 1.6]),
    section("Ultrafast", [24, 120, 1.2, 48, 180, 2.4]),
    "Short context: ≤272K input tokens. Long context: >272K input tokens.",
    section("Batch", [4, 20, .2, 8, 30, .4]),
])


class TierTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.path = root / "rollout-one.jsonl"
        self.prices = U._parse_openai_prices(PAGE)
        overrides, _ = U._merge_pricing_overrides({}, official=self.prices)
        patch = mock.patch.multiple(
            U, CODEX_DIR=str(root), CODEX_ARCHIVED_DIR=str(root / "archive"),
            _SCAN_CACHE_FILE=str(root / "cache.json"), _LEDGER_FILE=str(root / "ledger.json"),
            _OFFICIAL_PRICING_DB=self.prices, _OV_MODELS=overrides, _OVERRIDES={})
        patch.start()
        self.addCleanup(patch.stop)
        self.cache = {"v": U._SCAN_CACHE_VERSION}
        self.index = 0
        self.record("session_meta", id="one", model="gpt-6.2-astra")

    def record(self, kind, **data):
        self.index += 1
        with self.path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps({"timestamp": f"2026-12-12T01:00:{self.index:02d}Z",
                                     "type": kind, "payload": data}) + "\n")

    def settings(self, tier, owner="one"):
        snapshot = {"model": "gpt-6.2-astra"}
        if tier is not None:
            snapshot["service_tier"] = tier
        self.record("event_msg", type="thread_settings_applied", thread_id=owner,
                    thread_settings=snapshot)

    def response(self, number, **extra):
        usage = {"input_tokens": 100000, "cached_input_tokens": 50000,
                 "output_tokens": 10000, "reasoning_output_tokens": 400}
        total = {k: v * number for k, v in usage.items()}
        self.record("token_usage_record", thread_id="one", model="gpt-6.2-astra",
                    response_id=f"r{number}", usage=usage, thread_token_usage=total, **extra)
        self.record("event_msg", type="token_count",
                    info={"last_token_usage": usage, "total_token_usage": total})

    def scan(self):
        return U.scan_codex(U.range_bounds(), self.cache, local_only=True)["ranges"]["all"]

    def test_named_tables_do_not_replace_standard_or_leak_between_models(self):
        p = self.prices[MODEL]
        self.assertEqual((p["in"], p["out"], p["cache_read"]), (8, 40, .4))
        self.assertEqual(p["service_tiers"]["fast"]["out"], 80)
        self.assertEqual(p["service_tiers"]["ultrafast"]["long_context"]["out"], 180)
        self.assertEqual(set(self.prices["openai/gpt-6.3-astra"]["service_tiers"]), {"fast"})
        self.assertEqual(U._raw_price(MODEL)["in"], 8)

    def test_incremental_scan_keeps_selected_tier_and_mirrors_count_once(self):
        self.settings("priority")
        self.scan()
        self.response(1)
        self.scan()
        self.settings("default")
        self.response(2)
        self.settings("ultrafast")
        self.response(3)
        combined = self.scan()
        self.assertEqual((combined["in"], combined["cached"], combined["out"]), (300000, 150000, 30000))
        events = U._iter_codex_cached_events(str(self.path.resolve()))
        self.assertEqual([e[15] for e in events], ["fast", "standard", "ultrafast"])
        self.assertEqual(self.scan(), combined)
        self.cache = {"v": U._SCAN_CACHE_VERSION}
        self.assertEqual(self.scan(), combined)

    def test_copied_settings_and_missing_tiers(self):
        self.response(1)
        self.settings("fast")
        self.settings("ultrafast", "parent")
        self.response(2)
        self.settings(None)
        self.response(3)
        self.settings("not-a-tier")
        self.response(4)
        self.scan()
        events = U._iter_codex_cached_events(str(self.path.resolve()))
        self.assertEqual([e[15] for e in events], [None, "fast", "unknown", "unknown"])

    def test_response_override_is_local_to_one_response(self):
        self.settings("priority")
        self.response(1, service_tier="default")
        self.response(2)
        self.scan()
        events = U._iter_codex_cached_events(str(self.path.resolve()))
        self.assertEqual([e[15] for e in events], ["standard", "fast"])

    def test_resumed_page_inherits_only_preceding_same_thread_settings(self):
        self.settings("priority")
        self.response(1)
        self.path = self.path.with_name("rollout-next.jsonl")
        self.record("session_meta", id="one", model="gpt-6.2-astra",
                    history_base={"thread_id": "one", "end_ordinal_exclusive": 4})
        self.response(2)
        self.settings("default")
        self.response(3)
        result = self.scan()
        self.assertEqual(self.scan(), result)
        events = U._iter_codex_cached_events(str(self.path.resolve()))
        self.assertEqual([e[15] for e in events], ["fast", "standard"])

    def test_invalid_prices_and_contaminated_legacy_cache_are_not_used(self):
        path = self.path.with_name("official.json")
        price = {"source": U._OPENAI_PRICING_URL, "in": 8, "out": 40, "cache_read": .4}
        path.write_text(json.dumps({"models": {
            MODEL: dict(price, **{"in": 24, "out": 120, "cache_read": 1.2}),
            "openai/gpt-6.3-astra": dict(price, service_tiers={"fast": {"in": float("nan")}}),
            "openai/gpt-9-test": price,
        }}))
        with mock.patch.object(U, "OFFICIAL_PRICING_FILE", str(path)):
            loaded = U._load_official_pricing()
        self.assertNotIn(MODEL, loaded)
        self.assertEqual(loaded["openai/gpt-6.3-astra"]["service_tiers"], {})
        self.assertEqual(loaded["openai/gpt-9-test"], price)
