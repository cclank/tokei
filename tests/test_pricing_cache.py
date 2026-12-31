import contextlib
import io
import json
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


class PricingCacheTests(unittest.TestCase):
    def setUp(self):
        # These tests isolate the directory update; official-source tests live
        # in test_auto_pricing and use their own bounded public-page fixtures.
        patch = mock.patch.object(USAGE, "_update_openai_prices", return_value=None)
        patch.start()
        self.addCleanup(patch.stop)

    @staticmethod
    def response(prompt="0.000001"):
        return io.BytesIO(json.dumps({
            "data": [{
                "id": "test/model",
                "name": "Test Model",
                "canonical_slug": "test/model-2026",
                "owned_by": "test-owner",
                "pricing": {
                    "prompt": prompt,
                    "completion": "0.000002",
                    "input_cache_read": "0.0000005",
                    "input_cache_write": "0.0000008",
                },
            }],
        }).encode("utf-8"))

    def test_unchanged_price_update_keeps_token_scan_cache(self):
        existing_models = {
            "test/model": {
                "in": 1.0,
                "out": 2.0,
                "cache_read": 0.5,
                "cache_write": 0.8,
                "name": "Test Model",
                "canonical_slug": "test/model-2026",
                "owned_by": "test-owner",
            },
        }

        with tempfile.TemporaryDirectory() as tmp:
            pricing = Path(tmp) / "pricing.json"
            scan_cache = Path(tmp) / "scan-cache.json"
            pricing.write_text(json.dumps({"models": existing_models}), encoding="utf-8")
            scan_cache.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
                "sentinel": True,
            }), encoding="utf-8")

            with mock.patch("urllib.request.OpenerDirector.open", return_value=self.response()), \
                 mock.patch.object(USAGE, "PRICING_FILE", str(pricing)), \
                 mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)), \
                 contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(USAGE.update_prices(), 0)

            self.assertTrue(scan_cache.exists())
            self.assertTrue(json.loads(scan_cache.read_text(encoding="utf-8"))["sentinel"])
            saved = json.loads(pricing.read_text(encoding="utf-8"))["models"]["test/model"]
            self.assertEqual(saved["name"], "Test Model")
            self.assertEqual(saved["canonical_slug"], "test/model-2026")
            self.assertEqual(saved["owned_by"], "test-owner")

    def test_changed_price_update_preserves_token_scan_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            pricing = Path(tmp) / "pricing.json"
            scan_cache = Path(tmp) / "scan-cache.json"
            pricing.write_text(json.dumps({"models": {
                "test/model": {"in": 1.0, "out": 2.0, "cache_read": 0.5, "cache_write": 0.8},
            }}), encoding="utf-8")
            scan_cache.write_text(json.dumps({"v": USAGE._SCAN_CACHE_VERSION}), encoding="utf-8")

            with mock.patch("urllib.request.OpenerDirector.open", return_value=self.response("0.000003")), \
                 mock.patch.object(USAGE, "PRICING_FILE", str(pricing)), \
                 mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)), \
                 contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(USAGE.update_prices(), 0)

            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)):
                saved_cache, _ = USAGE._read_scan_cache_file()
            self.assertEqual(saved_cache["v"], USAGE._SCAN_CACHE_VERSION)
            self.assertIn("test/model", saved_cache["_pricing_changed_models"])
            self.assertTrue(saved_cache["_pricing_changed"])

    def test_price_update_retains_removed_models_for_historical_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            pricing = Path(tmp) / "pricing.json"
            scan_cache = Path(tmp) / "scan-cache.json"
            historical = {
                "in": 5.0,
                "out": 20.0,
                "cache_read": 0.5,
                "cache_write": 0.0,
            }
            pricing.write_text(json.dumps({"models": {
                "historical/model": historical,
            }}), encoding="utf-8")
            scan_cache.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
            }), encoding="utf-8")

            with mock.patch("urllib.request.OpenerDirector.open", return_value=self.response()), \
                 mock.patch.object(USAGE, "PRICING_FILE", str(pricing)), \
                 mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)), \
                 contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(USAGE.update_prices(), 0)

            saved = json.loads(pricing.read_text(encoding="utf-8"))
            self.assertEqual(saved["_meta"]["active_count"], 1)
            self.assertEqual(saved["_meta"]["retained_count"], 1)
            self.assertEqual(saved["_meta"]["count"], 2)
            self.assertEqual(saved["models"]["historical/model"], {
                **historical,
                "retired": True,
            })
            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)):
                changed = USAGE._read_scan_cache_file()[0].get("_pricing_changed_models", [])
            self.assertNotIn("historical/model", changed)

    def test_price_fingerprint_keeps_all_token_scan_caches(self):
        with tempfile.TemporaryDirectory() as tmp:
            scan_cache = Path(tmp) / "scan-cache.json"
            scan_cache.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
                "_pricing_fingerprint": "old",
                "claude": {"kept": True},
                "codex": {"kept": True},
                "gemini": {"rebuild": True},
            }), encoding="utf-8")

            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)):
                loaded = USAGE._load_scan_cache()

            self.assertEqual(loaded["claude"], {"kept": True})
            self.assertEqual(loaded["codex"], {"kept": True})
            self.assertEqual(loaded["gemini"], {"rebuild": True})
            self.assertTrue(loaded["_pricing_changed"])

    def test_cached_claude_and_codex_events_are_repriced_without_source_scan(self):
        claude_event = {
            "model": "qwen3.8-max-0902",
            "in": 1_000_000,
            "out": 1_000_000,
            "cr": 1_000_000,
            "cw": 1_000_000,
            "cw5": 1_000_000,
            "cw1": 0,
            "cost": 0.0,
        }
        self.assertTrue(USAGE._reprice_claude_events({
            "session": {"events": [claude_event]},
        }, {"qwen/qwen3.8-max"}))
        self.assertAlmostEqual(claude_event["cost"], 2.0 + 6.0 + 0.25 + 2.5)

        with tempfile.TemporaryDirectory() as tmp:
            scan_cache = Path(tmp) / "scan-cache.json"
            event = [
                "2026-09-04T08:00:00+00:00", "2026-09-04",
                None, None, None, None,
                100_000, 50_000, 20_000, 5_000, 0.0, "openai/gpt-5.6-sol",
            ]
            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)):
                size = USAGE._codex_write_event_cache("rollout.jsonl", [event])
                entry = {
                    "event_count": 1,
                    "event_cache_size": size,
                    "active_model": "openai/gpt-5.6-sol",
                    "drop_count": 0,
                    "canonical": True,
                    "days": {},
                    "deduped_days": {},
                }
                self.assertTrue(USAGE._reprice_codex_event_caches(
                    {"rollout.jsonl": entry},
                    {"openai/gpt-5.6-sol"},
                ))
                saved = next(USAGE._iter_codex_cached_events("rollout.jsonl"))

            expected = USAGE._codex_estimated_cost(
                "openai/gpt-5.6-sol", 100_000, 50_000, 20_000)
            self.assertEqual(saved[10], 0.0)
            self.assertAlmostEqual(entry["days"]["2026-09-04"]["cost"], expected)

    def test_uniform_codex_price_change_scales_days_without_reading_events(self):
        day = {
            "cost": 1.0,
            "models": {
                "openai/gpt-5.6-sol": {
                    "in": 100,
                    "out": 20,
                    "cr": 10,
                    "cw": 0,
                    "reason": 5,
                    "cost": 1.0,
                },
            },
        }
        entry = {
            "active_model": "openai/gpt-5.6-sol",
            "days": {"2026-09-04": day},
            "deduped_days": {"2026-09-04": day},
        }
        with mock.patch.object(
            USAGE,
            "_iter_codex_cached_events",
            side_effect=AssertionError("event cache should not be read"),
        ):
            changed = USAGE._reprice_codex_event_caches(
                {"rollout.jsonl": entry},
                {"openai/gpt-5.6-sol"},
                {"openai/gpt-5.6-sol": 2.0},
            )

        self.assertTrue(changed)
        self.assertEqual(day["cost"], 2.0)
        self.assertEqual(day["models"]["openai/gpt-5.6-sol"]["cost"], 2.0)

    def test_shipped_official_overrides_match_runtime_baseline(self):
        override_path = Path(__file__).resolve().parents[1] / "pricing_overrides.json"
        shipped = json.loads(override_path.read_text(encoding="utf-8"))

        for model, price in USAGE._BUILTIN_OVERRIDE_MODELS.items():
            self.assertEqual(shipped["models"][model], price)
        for alias, model in USAGE._BUILTIN_OVERRIDE_ALIASES.items():
            self.assertEqual(shipped["aliases"][alias], model)

    def test_codex_model_rows_show_the_price_their_cost_used(self):
        """卡片上的单价必须就是算成本用的那个价：没有公开价的按 gpt-5.5 估算，要标出参照。"""
        rows = {row["name"]: row for row in USAGE._format_token_models({
            "gpt-6.1-sol": {"in": 1_000_000, "cost": 2.0},
            "codex-auto-review": {"in": 1_000_000, "cost": 5.0},
        }, price_model=USAGE._codex_price_model)}

        sol = rows["GPT-6.1 Sol"]
        self.assertEqual((sol["pin"], sol["pout"], sol["pcr"]), (2.0, 10.0, 0.1))
        self.assertIsNone(sol["pref"], "官方价就是它自己的价")
        # 10 万 token：避开超过 27.2 万输入时的长上下文加价
        self.assertAlmostEqual(USAGE._codex_estimated_cost("gpt-6.1-sol", 100_000, 0, 0), 0.2)

        review = rows["Codex Auto Review"]
        self.assertEqual((review["pin"], review["pout"]), (5.0, 30.0))
        self.assertEqual(review["pref"], "GPT-5.5")
        self.assertAlmostEqual(USAGE._codex_estimated_cost("codex-auto-review", 100_000, 0, 0),
                               review["pin"] / 10)

    def test_terra_61_uses_its_official_price_with_old_or_missing_catalogs(self):
        """New installs and existing user price files must both recognize Terra 6.1."""
        official = {"in": 1.0, "out": 5.0, "cache_read": 0.05, "cache_write": 1.25}
        existing_models, _ = USAGE._merge_pricing_overrides({"models": {
            "openai/gpt-6.1-sol": {"in": 2.0, "out": 10.0, "cache_read": 0.1},
        }})
        for catalog in ({}, {"openai/gpt-6.1-terra": {
            "in": 2.0, "out": 12.0, "cache_read": 0.2, "cache_write": 2.5,
        }}):
            with mock.patch.object(USAGE, "_PRICING_DB", catalog), \
                 mock.patch.object(USAGE, "_OV_MODELS", existing_models), \
                 mock.patch.object(USAGE, "_CATALOG_INDEX", None):
                for model in ("gpt-6.1-terra", "openai/gpt-6.1-terra", "GPT-6.1 Terra"):
                    with self.subTest(catalog=catalog, model=model):
                        self.assertEqual(USAGE._pricing_id(model), "openai/gpt-6.1-terra")
                        self.assertEqual(USAGE._model_identity_id(model), "openai/gpt-6.1-terra")
                        self.assertEqual(USAGE._raw_price(model), official)
                        row = USAGE._format_token_models(
                            {model: {"in": 100_000, "cost": 0.1}},
                            price_model=USAGE._codex_price_model)[0]
                        self.assertEqual(row["name"], "GPT-6.1 Terra")
                        self.assertEqual((row["pin"], row["pout"], row["pcr"]), (1.0, 5.0, 0.05))
                        self.assertIsNone(row["pref"])

    def test_terra_61_costs_include_cached_input_and_long_context_boundary(self):
        # Official Standard API USD / 1M tokens, verified 2026-10-27:
        # <=272K: 1 / 5 / 0.05; >272K: 2 / 7.5 / 0.10.
        # Reasoning tokens are already included in output.
        for inp, cached, out, expected in (
            (100_000, 0, 0, 0.1),
            (100_000, 80_000, 10_000, 0.074),
            (272_000, 200_000, 10_000, 0.132),
            (272_001, 200_000, 10_000, 0.239002),
            (400_000, 300_000, 10_000, 0.305),
        ):
            with self.subTest(inp=inp, cached=cached, out=out):
                self.assertAlmostEqual(USAGE._codex_estimated_cost("gpt-6.1-terra", inp, cached, out), expected)

    def test_new_terra_price_reprices_warm_events_without_changing_tokens(self):
        previous = json.loads(json.dumps(USAGE._PRICING_EFFECTIVE))
        previous.pop("openai/gpt-6.1-terra", None)
        with tempfile.TemporaryDirectory() as tmp:
            scan_cache = Path(tmp) / "scan-cache.json"
            scan_cache.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
                "_pricing_fingerprint": "before-terra-61",
                "_pricing_effective": previous,
                "_pricing_aliases": USAGE._OV_ALIASES,
                "codex": {"kept": True},
            }), encoding="utf-8")
            # Two requests span the long-context threshold. The original rollout
            # is absent; repricing must use compact cached events and keep TTFT.
            events = [
                ["2026-10-27T08:00:00+00:00", "2026-10-27", None, None, None, None,
                 100_000, 80_000, 10_000, 4_000, 0.0, "gpt-6.1-terra", None, 100.0, 1.5],
                ["2026-10-27T08:05:00+00:00", "2026-10-27", None, None, None, None,
                 400_000, 300_000, 10_000, 3_000, 0.0, "openai/gpt-6.1-terra", None, 50.0, 2.0],
            ]
            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)):
                loaded = USAGE._load_scan_cache()
                self.assertEqual(loaded["codex"], {"kept": True})
                self.assertIn("openai/gpt-6.1-terra", loaded["_pricing_changed_models"])
                self.assertNotIn("openai/gpt-5.6-terra", loaded["_pricing_changed_models"])
                path = str(Path(tmp) / "removed-rollout.jsonl")
                size = USAGE._codex_write_event_cache(path, events)
                old_days = {}
                with mock.patch.object(USAGE, "_codex_estimated_cost", return_value=9.0):
                    for event in events:
                        USAGE._codex_add_event(old_days, event)
                entry = {"event_count": len(events), "event_cache_size": size,
                         "active_model": "gpt-6.1-terra", "drop_count": 0,
                         "canonical": True, "days": old_days, "deduped_days": old_days}
                self.assertTrue(USAGE._reprice_codex_event_caches(
                    {path: entry}, loaded["_pricing_changed_models"]))
                self.assertEqual(list(USAGE._iter_codex_cached_events(path)), events)
                day = entry["days"]["2026-10-27"]
                self.assertAlmostEqual(day["cost"], 0.379)
                for field in ("in", "cached", "out", "reason", "models", "hours", "model_hours", "perf"):
                    if field == "models":
                        for name, model in old_days["2026-10-27"]["models"].items():
                            self.assertEqual({k: v for k, v in day[field][name].items() if k != "cost"},
                                             {k: v for k, v in model.items() if k != "cost"})
                    else:
                        self.assertEqual(day[field], old_days["2026-10-27"][field])

    def test_unlisted_models_use_the_previous_version_of_their_line(self):
        """价目表里没有的沿用同一版本线上一个版本的价：先找同档位，再找基础款。"""
        catalog = {
            "minimax/minimax-m3": {"in": 0.3, "out": 1.2},
            "minimax/minimax-m2.7": {"in": 0.3, "out": 1.2},
            "minimax/minimax-01": {"in": 0.2, "out": 1.1},
            "openai/gpt-6-sol": {"in": 2.0, "out": 10.0},
            "openai/gpt-6.1-sol": {"in": 2.0, "out": 10.0},
            "openai/gpt-6-astra": {"in": 10.0, "out": 50.0},
            "deepseek/deepseek-v4-pro": {"in": 0.9, "out": 1.9},
            "deepseek/deepseek-v4.1-flash": {"in": 0.3, "out": 1.2},
            "tencent/hy4-preview": {"in": 0.834, "out": 2.501},
            "vendor-a/twin-2": {"in": 1.0, "out": 1.0},
            "vendor-b/twin-2": {"in": 2.0, "out": 2.0},
        }
        with mock.patch.object(USAGE, "_PRICING_DB", catalog), \
             mock.patch.object(USAGE, "_DEFAULT_PRICES", {}), \
             mock.patch.object(USAGE, "_OV_MODELS", {}), \
             mock.patch.object(USAGE, "_CATALOG_INDEX", None):
            cases = {
                "MiniMax-M3.1-Flash-Preview": "minimax/minimax-m3",   # 没有 flash 档，退到基础款
                "gpt-6.2-sol": "openai/gpt-6.1-sol",                  # 同档位里最近的上一版
                "deepseek-v4.2-flash": "deepseek/deepseek-v4.1-flash",  # 不再被家族兜底按 pro 算
                "Hy4-dev": "tencent/hy4-preview",                     # 同版本只有 preview 也认
                "twin-3": None,                                       # 两家都有，说不清是谁
                "codex-auto-review": None,                            # 没有版本号，不猜
            }
            for model, expected in cases.items():
                with self.subTest(model=model):
                    self.assertEqual(USAGE._pricing_id(model), expected)

            rows = USAGE._format_token_models({"MiniMax-M3.1-Flash-Preview": {"in": 1000, "cost": 0.1}})
            self.assertEqual((rows[0]["pin"], rows[0]["pout"]), (0.3, 1.2))
            self.assertEqual(rows[0]["pref"], "MiniMax M3", "借来的单价要标出参照")

    def test_deepseek_flash_gateway_aliases_keep_their_tier_and_reprice_warm_claude(self):
        base = "deepseek/deepseek-v4.1-flash"
        snapshot = base + "-1017"
        logged = "deepseek-v4-1-flash-1214"
        pro = "deepseek/deepseek-v4-pro"
        catalog = {
            base: {"in": 0.15, "out": 0.60},
            snapshot: {"in": 0.13, "out": 0.50},
            pro: {"in": 0.9, "out": 1.9},
            "volcengine/" + logged: {"in": 0.2, "out": 0.7},
        }
        with mock.patch.object(USAGE, "_PRICING_DB", catalog), \
             mock.patch.object(USAGE, "_DEFAULT_PRICES", {}), \
             mock.patch.object(USAGE, "_OV_MODELS", {}), \
             mock.patch.object(USAGE, "_CATALOG_INDEX", None):
            for model in (logged, "DeepSeek-V4.1-Flash-1214", "deepseek/" + logged,
                          "volcengine/deepseek-v4.1-flash-1214", "deepseek-v4-1-flash"):
                with self.subTest(model=model):
                    self.assertEqual(USAGE._pricing_id(model), base)
                    self.assertEqual(USAGE.price_for(model)["in"], 0.15)
            self.assertEqual(USAGE._pricing_id("deepseek-v4-1-flash-1017"), snapshot)
            self.assertEqual(USAGE.price_for("volcengine/" + logged)["in"], 0.2)
            self.assertEqual(USAGE._pricing_id("deepseek-v4-pro"), pro)
            row, = USAGE._format_token_models({logged: {"in": 1000}})
            self.assertEqual((row["pin"], row["pout"]), (0.15, 0.60))
            self.assertIn("flash", row["pref"].lower())

            effective = USAGE._effective_pricing_map()
            previous = {m: {k: v for k, v in price.items() if k != "flash_aliases"}
                        for m, price in effective.items()}
            with tempfile.TemporaryDirectory() as tmp, \
                 mock.patch.object(USAGE, "_PRICING_EFFECTIVE", effective), \
                 mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp) / "scan-cache.json")):
                Path(USAGE._SCAN_CACHE_FILE).write_text(json.dumps({
                    "v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": "before-185",
                    "_pricing_effective": previous, "_pricing_aliases": USAGE._OV_ALIASES,
                    "claude": {"warm": {"events": [
                        {"model": logged, "in": 1_000_000, "out": 100_000, "cost": 1.09}
                    ]}},
                }), encoding="utf-8")
                cache = USAGE._load_scan_cache()
            changed = cache["_pricing_changed_models"]
            self.assertIn(base, changed)
            self.assertNotIn(pro, changed)
            self.assertTrue(USAGE._reprice_claude_events(cache["claude"], changed))
            event, = cache["claude"]["warm"]["events"]
            self.assertAlmostEqual(event["cost"], 0.21)
            self.assertEqual((event["model"], event["in"], event["out"]), (logged, 1_000_000, 100_000))
            self.assertFalse(USAGE._reprice_claude_events(cache["claude"], changed))

    def test_missing_flash_catalog_never_falls_back_to_pro(self):
        with mock.patch.object(USAGE, "_PRICING_DB", {}), \
             mock.patch.object(USAGE, "_OV_MODELS", {}), \
             mock.patch.object(USAGE, "_CATALOG_INDEX", None):
            for model in ("deepseek-v4-1-flash-1214", "deepseek-v4.1-flash-1214"):
                self.assertIsNone(USAGE._pricing_id(model))
                self.assertIsNone(USAGE._resolve_id(model))
                self.assertEqual(USAGE._known_id_or_raw(model), model)

    def test_new_claude_generation_does_not_borrow_previous_generation_price(self):
        """OpenRouter 还没收录时，Haiku 5.5 用内置官方价，不会按 Haiku 4.5 计成 10 倍。"""
        with mock.patch.object(USAGE, "_PRICING_DB", {}), \
             mock.patch.object(USAGE, "_CATALOG_INDEX", None):
            for model in ("claude-haiku-5-5", "claude-haiku-5-5-20261007"):
                with self.subTest(model=model):
                    self.assertEqual(USAGE._resolve_id(model), "anthropic/claude-haiku-5.5")
            price = USAGE.price_for("claude-haiku-5-5")
            self.assertEqual(
                (price["in"], price["out"], price["cache_read"], price["write5m"], price["write1h"]),
                (0.1, 0.5, 0.01, 0.125, 0.2),
            )
            self.assertEqual(USAGE._resolve_id("claude-opus-5-5"), "anthropic/claude-opus-5.5")
            self.assertEqual(USAGE.price_for("claude-opus-5-5")["in"], 4.0)
            for model in ("claude-fable-5-2", "claude-fable-5-2-20261109"):
                with self.subTest(model=model):
                    self.assertEqual(USAGE._resolve_id(model), "anthropic/claude-fable-5.2")
                    self.assertEqual(USAGE.price_for(model), {
                        "in": 8.0, "out": 40.0, "cache_read": 0.20,
                        "write5m": 10.0, "write1h": 16.0,
                    })

    def test_fable_52_fast_mode_reprices_unchanged_transcripts_after_upgrade(self):
        def row(model, speed):
            return {
                "type": "assistant",
                "timestamp": datetime.now().astimezone().isoformat(),
                "message": {
                    "id": f"{model}-{speed}",
                    "model": model,
                    "usage": {
                        "speed": speed,
                        "input_tokens": 10_000, "output_tokens": 10_000,
                        "cache_read_input_tokens": 10_000, "cache_creation_input_tokens": 20_000,
                        "cache_creation": {
                            "ephemeral_5m_input_tokens": 10_000, "ephemeral_1h_input_tokens": 10_000,
                        },
                        "server_tool_use": {"web_search_requests": 1},
                    },
                },
            }

        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "CLAUDE_DIR", tmp):
            fable = Path(tmp) / "fable.jsonl"
            opus = Path(tmp) / "opus.jsonl"
            fable.write_text("".join(json.dumps(row("claude-fable-5-2", mode)) + "\n"
                                     for mode in ("standard", "fast")), encoding="utf-8")
            opus.write_text(json.dumps(row("claude-opus-5-5", "standard")) + "\n", encoding="utf-8")
            bounds = USAGE.range_bounds()
            cache = {}
            with mock.patch.object(USAGE, "_CLAUDE_PERF_VERSION", 5), \
                 mock.patch.object(USAGE, "_CLAUDE_FAST_PRICE_MULTIPLIERS", {}):
                before = USAGE.scan_claude(bounds, cache)["ranges"]["today"]
            for entry in cache["claude"].values():
                for event in entry["events"]:
                    event.pop("fast", None)

            with mock.patch.object(USAGE, "_claude_parse_file", wraps=USAGE._claude_parse_file) as parse:
                after = USAGE.scan_claude(bounds, cache)["ranges"]["today"]
            self.assertEqual([call.args[0] for call in parse.call_args_list], [str(fable)])

        old_fable = before["models"]["claude-fable-5-2"]
        new_fable = after["models"]["claude-fable-5-2"]
        self.assertAlmostEqual(old_fable["cost"], 0.752 * 2)
        self.assertAlmostEqual(new_fable["cost"], 0.752 + 1.494)
        self.assertEqual(after["models"]["claude-opus-5-5"], before["models"]["claude-opus-5-5"])
        for field in ("in", "out", "cr", "cw", "ws"):
            self.assertEqual(new_fable[field], old_fable[field])

    def test_haiku_55_long_prompts_bill_the_whole_request_at_the_higher_tier(self):
        """提示（输入 + 缓存读 + 缓存写）超过 100K 时，这次请求整体按 5 倍计。"""
        at_limit = {"model": "claude-haiku-5-5", "in": 0, "out": 1_000_000, "cr": 100_000, "cw": 0}
        self.assertAlmostEqual(USAGE._claude_event_cost(at_limit), 0.5 + 0.001)
        over = dict(at_limit, cr=100_001)
        self.assertAlmostEqual(USAGE._claude_event_cost(over), (0.5 + 100_001 * 0.01 / 1e6) * 5)
        opus = dict(at_limit, model="claude-opus-5-5", cr=500_000)
        self.assertAlmostEqual(USAGE._claude_event_cost(opus), 20.0 + 0.1)

    def test_long_prompt_rule_change_reprices_cached_haiku_events(self):
        """分档规则算进价格指纹：规则一变，缓存里的 Haiku 5.5 成本跟着重算。"""
        previous = json.loads(json.dumps(USAGE._PRICING_EFFECTIVE))
        previous["anthropic/claude-haiku-5.5"].pop("long_prompt")
        with tempfile.TemporaryDirectory() as tmp:
            scan_cache = Path(tmp) / "scan-cache.json"
            scan_cache.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
                "_pricing_fingerprint": "old",
                "_pricing_effective": previous,
                "_pricing_aliases": USAGE._OV_ALIASES,
            }), encoding="utf-8")
            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(scan_cache)):
                loaded = USAGE._load_scan_cache()

        self.assertIn("anthropic/claude-haiku-5.5", loaded["_pricing_changed_models"])
        self.assertNotIn("anthropic/claude-opus-5.5", loaded["_pricing_changed_models"])

    def test_codex_offline_defaults_and_installed_sol_rate_migration(self):
        model = "openai/gpt-5.6-sol"
        old = {"in": 4.0, "out": 20.0, "cache_read": 0.4, "cache_write": 5.0}
        with mock.patch.object(USAGE, "_OFFICIAL_PRICING_DB", {}):
            updated, _ = USAGE._merge_pricing_overrides({"models": {model: old}})
            self.assertEqual(updated[model], USAGE._DEFAULT_PRICES[model])
            custom, _ = USAGE._merge_pricing_overrides({"models": {model: dict(old, out=23.0)}})
            self.assertEqual(custom[model]["out"], 23.0)
            for mid in USAGE._CODEX_OFFLINE_FLAT:
                self.assertFalse(USAGE._codex_rate(mid, "standard", 272001)[1])
            for mid in USAGE._CODEX_OFFLINE_SHORT_FAST:
                self.assertEqual(USAGE._codex_rate(mid, "fast", 272001)[1:3], (True, True))

    def test_current_official_and_snapshot_prices_resolve_exactly(self):
        self.assertEqual(USAGE._resolve_id("gpt-5.6"), "openai/gpt-5.6-sol")
        self.assertEqual(USAGE._raw_price("gpt-5.6"), {
            "in": 5.0,
            "out": 30.0,
            "cache_read": 0.5,
            "cache_write": 6.25,
        })
        self.assertEqual(
            USAGE._resolve_id("qwen3.8-max-0902"),
            "qwen/qwen3.8-max",
        )
        self.assertEqual(
            USAGE._resolve_id("Qwen3.8-Max-0902"),
            "qwen/qwen3.8-max",
        )
        self.assertEqual(
            USAGE._resolve_id("qwen3.8-max-2026-09-02"),
            "qwen/qwen3.8-max",
        )
        self.assertEqual(
            USAGE._resolve_id("qwen3.8:27b"),
            "qwen/qwen3.8-27b",
        )

    def test_confirmed_aliases_replace_stale_generated_aliases(self):
        models, aliases = USAGE._merge_pricing_overrides({
            "models": {"openai/gpt-5.6-sol": {"in": 9.0}},
            "aliases": {"qwen3.8:27b": "qwen/qwen3.8:27b"},
        })

        self.assertEqual(models["openai/gpt-5.6-sol"]["in"], 9.0)
        self.assertEqual(aliases["qwen3.8:27b"], "qwen/qwen3.8-27b")


if __name__ == "__main__":
    unittest.main()
