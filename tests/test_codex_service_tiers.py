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

    def test_named_tables_do_not_replace_standard_or_leak_between_models(self):
        p = self.prices[MODEL]
        self.assertEqual((p["in"], p["out"], p["cache_read"]), (8, 40, .4))
        self.assertEqual(p["service_tiers"]["fast"]["out"], 80)
        self.assertEqual(p["service_tiers"]["ultrafast"]["long_context"]["out"], 180)
        self.assertEqual(set(self.prices["openai/gpt-6.3-astra"]["service_tiers"]), {"fast"})
        self.assertEqual(U._raw_price(MODEL)["in"], 8)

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
