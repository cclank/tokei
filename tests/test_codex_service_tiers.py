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

    def test_current_explicit_threshold_and_duplicate_heading(self):
        modern = PAGE.replace("Short context: ≤272K input tokens.", "up to 272,000 input tokens, including cached input.")
        self.assertEqual(U._parse_openai_prices(modern), self.prices)
        with self.assertRaises(ValueError):
            U._parse_openai_prices(modern + "\n### Fast pricing data\n")

    def test_flat_prices_do_not_have_an_unpublished_surcharge(self):
        self.prices[MODEL].pop("long_context")
        self.prices[MODEL]["service_tiers"]["fast"].pop("long_context")
        for speed, expected in (("standard", 1.24), ("priority", 2.48)):
            self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 300000, 200000, 9000, speed), expected)
            price, high, fallback, _ = U._codex_rate(MODEL, U._codex_service_tier(speed), 300000)
            self.assertFalse(high)
            self.assertFalse(fallback)

    def test_named_tables_do_not_replace_standard_or_leak_between_models(self):
        p = self.prices[MODEL]
        self.assertEqual((p["in"], p["out"], p["cache_read"]), (8, 40, .4))
        self.assertEqual(p["service_tiers"]["fast"]["out"], 80)
        self.assertEqual(p["service_tiers"]["ultrafast"]["long_context"]["out"], 180)
        self.assertEqual(set(self.prices["openai/gpt-6.3-astra"]["service_tiers"]), {"fast"})
        self.assertEqual(U._raw_price(MODEL)["in"], 8)

    def test_context_uses_the_selected_table_per_request(self):
        self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 272000, 200000, 1000, "fast"),
                               .072 * 16 + .2 * .8 + .001 * 80)
        self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 272001, 200000, 1000, "fast"),
                               .072001 * 32 + .2 * 1.6 + .001 * 120)
        self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 300000, 200000, 1000, "ultrafast"),
                               .1 * 48 + .2 * 2.4 + .001 * 180)

    def test_long_context_note_follows_the_active_pricing_threshold(self):
        self.prices[MODEL]["service_tiers"]["fast"]["long_context"]["threshold"] = 400000
        self.settings("priority")
        for n in (400000, 400001):
            self.record("token_usage_record", thread_id="one", response_id=str(n),
                        model="gpt-6.2-astra", usage={"input_tokens": n})
        short, long = U._format_codex_models(self.scan())[0]["service_tiers"]
        self.assertNotIn("threshold", short)
        self.assertEqual((short["requests"], long["requests"], long["threshold"]), (1, 1, 400000))
        self.assertEqual((short["pin"], long["pin"]), (16, 32))

    def test_incremental_scan_keeps_selected_tier_and_mirrors_count_once(self):
        self.settings("priority")
        self.scan()
        self.response(1)
        first = self.scan()
        self.assertAlmostEqual(first["cost"], 1.64)
        row = U._format_codex_models(first)[0]
        self.assertEqual((row["pin"], row["pout"], row["pcr"]), (16, 80, .8))
        self.assertEqual(row["service_tiers"][0]["tier"], "fast")
        self.settings("default")
        self.response(2)
        self.settings("ultrafast")
        self.response(3)
        combined = self.scan()
        self.assertEqual((combined["in"], combined["cached"], combined["out"]), (300000, 150000, 30000))
        self.assertAlmostEqual(combined["cost"], 1.64 + .82 + 2.46)
        row = U._format_codex_models(combined)[0]
        self.assertEqual(row["pin"], 0, "A single price would misrepresent a mixed range")
        self.assertEqual({s["tier"]: s["requests"] for s in row["service_tiers"]},
                         {"standard": 1, "fast": 1, "ultrafast": 1})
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
        result = self.scan()
        self.assertAlmostEqual(result["cost"], .82 * 5)
        tiers = U._format_codex_models(result)[0]["service_tiers"]
        self.assertEqual({s["tier"]: s["requests"] for s in tiers}, {"unknown": 3, "fast": 1})

    def test_response_override_is_local_to_one_response(self):
        self.settings("priority")
        self.response(1, service_tier="default")
        self.response(2)
        self.assertAlmostEqual(self.scan()["cost"], .82 + 1.64)

    def test_price_refresh_reuses_tier_from_cache(self):
        self.settings("fast")
        self.response(1)
        self.scan()
        old = json.loads(json.dumps(U._effective_pricing_map()))
        self.prices[MODEL]["service_tiers"]["fast"]["out"] = 100
        self.assertNotEqual(old[MODEL], U._effective_pricing_map()[MODEL])
        self.cache.update(_pricing_changed=True, _pricing_changed_models=[MODEL])
        with mock.patch.object(U, "_iter_codex_usage_records", side_effect=AssertionError("cold scan")):
            result = self.scan()
        self.assertAlmostEqual(result["cost"], 1.84)
        self.assertEqual(U._format_codex_models(result)[0]["pout"], 100)

    def test_custom_price_and_reserve_do_not_inherit_fast_rates(self):
        custom = {"in": 3, "out": 15, "cache_read": .1}
        with mock.patch.object(U, "_OVERRIDES", {"models": {MODEL: custom}}), \
             mock.patch.dict(U._OV_MODELS, {MODEL: custom}):
            self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 100000, 0, 0, "fast"), .3)
        self.assertEqual(U._codex_estimated_cost("gpt-reserve", 100000, 0, 0, "fast"),
                         U._codex_estimated_cost("gpt-reserve", 100000, 0, 0))

    def test_legacy_only_tokens_and_partial_lines_survive_restarts(self):
        self.settings("priority")
        usage = {"input_tokens": 100000, "cached_input_tokens": 50000, "output_tokens": 10000}
        self.record("event_msg", type="token_count", info={"last_token_usage": usage})
        partial = self.path.read_bytes()[:-1]
        self.path.write_bytes(partial)
        self.assertEqual(self.scan()["in"], 0)
        U._save_scan_cache(self.cache)
        self.cache = U._load_scan_cache()
        with self.path.open("ab") as h:
            h.write(b"\n")
        result = self.scan()
        self.assertAlmostEqual(result["cost"], 1.64)
        U.ledger_flush()
        U._LEDGER_CACHE.update(data=None, dirty=False)
        self.path.unlink()
        self.assertEqual(U._format_codex_models(result), U._format_codex_models(self.scan()))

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
        self.assertAlmostEqual(result["cost"], 1.64 * 2 + .82)
        self.assertEqual(self.scan(), result)
        self.assertEqual({s["tier"]: s["requests"] for s in U._format_codex_models(result)[0]["service_tiers"]},
                         {"fast": 2, "standard": 1})

    def test_future_snapshots_do_not_rewrite_prior_usage(self):
        self.response(1)
        self.path = self.path.with_name("rollout-later.jsonl")
        self.record("session_meta", id="one", model="gpt-6.2-astra")
        self.settings("priority")
        self.response(2)
        result = self.scan()
        self.assertAlmostEqual(result["cost"], .82 + 1.64)
        self.assertEqual({s["tier"] for s in U._format_codex_models(result)[0]["service_tiers"]},
                         {"unknown", "fast"})

    def test_compressed_snapshot_and_parser_migration(self):
        from test_codex_zstd_rollout import _zstd_compress
        self.settings("fast")
        self.response(1)
        compressed = _zstd_compress(self.path.read_bytes())
        if compressed is None:
            self.skipTest("no zstd encoder available")
        self.path.unlink()
        self.path = self.path.with_suffix(".jsonl.zst")
        self.path.write_bytes(compressed)
        self.assertAlmostEqual(self.scan()["cost"], 1.64)
        entry = self.cache["codex"][str(self.path.resolve())]
        entry["parser_version"] = 9
        with mock.patch.object(U, "_iter_codex_usage_records", wraps=U._iter_codex_usage_records) as read:
            result = self.scan()
            self.assertTrue(read.called)
        self.assertAlmostEqual(result["cost"], 1.64)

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

    def test_unavailable_speed_does_not_borrow_another_models_rate(self):
        self.settings("ultrafast")
        self.record("token_usage_record", thread_id="one", response_id="r3",
                    model="gpt-6.3-astra", usage={"input_tokens": 100000})
        result = self.scan()
        self.assertAlmostEqual(result["cost"], .8)
        tier = U._format_codex_models(result)[0]["service_tiers"][0]
        self.assertTrue(tier["fallback"])
        self.assertEqual(tier["tier"], "ultrafast")

    def test_older_aggregate_cannot_leave_a_cost_without_tokens(self):
        self.settings("priority")
        self.response(1)
        self.scan()
        stored = U._load_ledger()["tools"]["codex"]
        day = next(iter(stored.values()))
        day.pop("_sources")
        day.pop("tier_usage")
        day["cost"] = day["models"][MODEL]["cost"] = 2.46
        recalculated = self.scan()
        self.assertAlmostEqual(recalculated["cost"], 1.64)
        self.assertAlmostEqual(recalculated["models"][MODEL]["cost"], 1.64)

    def test_cached_quota_cost_changes_with_the_tier_rate(self):
        self.settings("priority")
        self.response(1)
        self.scan()
        self.prices[MODEL]["service_tiers"]["fast"]["out"] = 100
        events = U._quota_codex_events([(0, 4000000000)], self.cache)
        self.assertEqual(len(events), 1)
        self.assertAlmostEqual(events[0][-1], 1.84)

    def test_old_session_has_unknown_speed_and_standard_estimate_even_when_config_is_fast(self):
        with mock.patch.object(U, "_codex_config", return_value={"service_tier": "priority"}):
            self.response(1)
            result = self.scan()
        self.assertAlmostEqual(result["cost"], .82)
        self.assertEqual(U._format_codex_models(result)[0]["service_tiers"][0]["tier"], "unknown")

    def test_missing_fast_long_rate_uses_existing_standard_long_estimate(self):
        del self.prices[MODEL]["service_tiers"]["fast"]["long_context"]
        self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 150000, 0, 10000, "priority"), 3.2)
        self.assertAlmostEqual(U._codex_estimated_cost(MODEL, 300000, 0, 10000, "priority"), 5.4)
        self.assertTrue(U._codex_rate(MODEL, "fast", 300000)[2])

    def test_legacy_first_mirror_uses_more_specific_response_speed_on_append(self):
        self.settings("priority")
        usage = {"input_tokens": 100000, "cached_input_tokens": 50000, "output_tokens": 10000}
        self.record("event_msg", type="token_count",
                    info={"last_token_usage": usage, "total_token_usage": usage})
        self.assertAlmostEqual(self.scan()["cost"], 1.64)
        self.record("token_usage_record", thread_id="one", service_tier="default",
                    response_id="r1", usage=usage, thread_token_usage=usage)
        result = self.scan()
        self.assertAlmostEqual(result["cost"], .82)
        self.assertEqual(U._format_codex_models(result)[0]["service_tiers"][0]["tier"], "standard")

    def test_archived_log_preserves_fast_long_and_short_subtotals(self):
        self.settings("priority")
        self.response(1)
        self.record("token_usage_record", thread_id="one", response_id="r2",
                    usage={"input_tokens": 300000, "cached_input_tokens": 295000, "output_tokens": 1000})
        archive = self.path.parent / "archive"
        archive.mkdir()
        self.path.rename(archive / self.path.name)
        result = self.scan()
        expected = 1.64 + .005 * 32 + .295 * 1.6 + .001 * 120
        self.assertAlmostEqual(result["cost"], expected)
        tier_rows = U._format_codex_models(result)[0]["service_tiers"]
        self.assertAlmostEqual(sum(t["cost"] for t in tier_rows), expected)
        self.assertEqual([(t["long_context"], t["pout"]) for t in tier_rows],
                         [(False, 80), (True, 120)])

    def test_older_sourceless_remainder_keeps_unknown_usage(self):
        self.settings("fast")
        self.response(1)
        self.scan()
        day = next(iter(U._load_ledger()["tools"]["codex"].values()))
        day.pop("_sources")
        day.pop("tier_usage")
        day["in"] += 1000
        day["models"][MODEL]["in"] += 1000
        day["cost"] += .008
        day["models"][MODEL]["cost"] += .008
        result = self.scan()
        self.assertEqual(result["in"], 101000)
        rows = U._format_codex_models(result)[0]["service_tiers"]
        self.assertEqual([r["tier"] for r in rows], ["fast", "unknown"])
        self.assertEqual(rows[1]["requests"], 0)
        self.assertAlmostEqual(rows[1]["cost"], .008)
