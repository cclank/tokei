import copy
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class PiMagpieTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.sessions = self.root / "sessions"
        self.sessions.mkdir()
        self.session = self.sessions / "project" / "session.jsonl"
        self.gateway = self.root / "usage.jsonl"
        self.cache = {"v": USAGE._SCAN_CACHE_VERSION}
        self.started = datetime.now().astimezone().replace(microsecond=0)
        saved_ledger = dict(USAGE._LEDGER_CACHE)
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        self.addCleanup(lambda: (USAGE._LEDGER_CACHE.clear(),
                                 USAGE._LEDGER_CACHE.update(saved_ledger)))
        for attribute, value in (
            ("_pi_session_dirs", lambda: [str(self.sessions)]),
            ("_SCAN_CACHE_FILE", str(self.root / "cache" / "scan_cache.json")),
            ("_LEDGER_FILE", str(self.root / "ledger.json")),
            ("_LEDGER_TODAY_FLUSH_INTERVAL", 0),
            ("_MAGPIE_USAGE_FILE", str(self.gateway)),
        ):
            patcher = mock.patch.object(USAGE, attribute, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def message(self, *, model="group/wb-free", response_model=None,
                response_id=None, provider="magpie", inp=100, out=20, cr=30,
                cw=4, reason=5, cost=None, elapsed=0):
        timestamp = self.started + timedelta(seconds=elapsed)
        usage = {"input": inp, "output": out, "cacheRead": cr,
                 "cacheWrite": cw, "reasoning": reason}
        if cost is not None:
            usage["cost"] = {"total": cost}
        message = {"role": "assistant", "provider": provider, "model": model,
                   "usage": usage,
                   "timestamp": int(timestamp.timestamp() * 1000)}
        if response_model is not None:
            message["responseModel"] = response_model
        if response_id is not None:
            message["responseId"] = response_id
        return {"type": "message", "timestamp": timestamp.isoformat(),
                "message": message}

    def write_session(self, *messages, session_id="session", path=None):
        path = path or self.session
        path.parent.mkdir(parents=True, exist_ok=True)
        rows = [{"type": "session", "id": session_id, "cwd": "/fixture"}]
        rows.extend(messages)
        path.write_text("".join(json.dumps(row) + "\n" for row in rows),
                        encoding="utf-8")

    def gateway_record(self, response_id, served="kimi-k3.1-pro",
                       provider="moonshotai", req="group/wb-free",
                       session="session", model=None):
        record = {"agent": "pi", "req": req, "response_id": response_id,
                  "provider": provider, "model": served if model is None else model,
                  "served": served, "in": 100, "cache_read": 30, "out": 20,
                  "native_session": session, "session": session}
        return record

    def write_gateway(self, *records):
        self.gateway.write_text(
            "".join(json.dumps(row) + "\n" for row in records), encoding="utf-8")

    def scan(self, cache=None):
        return USAGE.scan_pi(USAGE.range_bounds(),
                             self.cache if cache is None else cache)["ranges"]["all"]

    def assert_tokens(self, result, count=1):
        self.assertEqual(
            tuple(result[key] for key in ("in", "out", "cr", "cw", "reason")),
            (100 * count, 20 * count, 30 * count, 4 * count, 5 * count))

    def expected_cost(self, model, inp=100, out=20, cr=30, cw=4):
        price = USAGE._raw_price(USAGE._pricing_id(model))
        return (inp / 1e6 * price["in"] + out / 1e6 * price["out"]
                + cr / 1e6 * price["cache_read"]
                + cw / 1e6 * price["cache_write"])

    def test_routes_group_to_gateway_pi_served_model_and_prices_it(self):
        self.write_session(self.message(response_id="route-1", cost=9.99))
        self.write_gateway(self.gateway_record("route-1"))
        result = self.scan()
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"moonshotai/kimi-k3.1-pro"})
        self.assertAlmostEqual(
            result["cost"], self.expected_cost("moonshotai/kimi-k3.1-pro"))
        self.assertEqual(result, self.scan())
        self.assertNotIn("route-1", json.dumps(self.cache, default=str))

    def test_bare_served_prefix_falls_back_when_provider_is_not_priced(self):
        self.write_session(
            self.message(model="group/wb-free", response_id="bare-priced"),
            self.message(model="group/wb-other", response_id="bare-fallback"),
        )
        self.write_gateway(
            self.gateway_record("bare-priced", served="kimi-k3.1-pro",
                                provider="moonshotai", req="group/wb-free"),
            self.gateway_record("bare-fallback", served="glm-5.3-flash",
                                provider="workbuddy-ai", req="group/wb-other"),
        )
        result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {
            "moonshotai/kimi-k3.1-pro", "glm-5.3-flash"})
        expected = (self.expected_cost("moonshotai/kimi-k3.1-pro")
                    + self.expected_cost("glm-5.3-flash"))
        self.assertAlmostEqual(result["cost"], expected)
        self.assertEqual(
            USAGE._model_merge_key("moonshotai/kimi-k3.1-pro"),
            USAGE._model_merge_key("kimi-k3.1-pro"))

    def test_bare_served_route_merges_with_direct_spelling(self):
        self.write_session(
            self.message(model="glm-5.3-flash", provider="openrouter",
                         response_id="direct", cost=0.11),
            self.message(model="group/wb-free", response_id="routed", cost=9.99),
        )
        self.write_gateway(self.gateway_record("routed", served="glm-5.3-flash",
                                               provider="z-ai"))
        result = self.scan()
        self.assert_tokens(result, 2)
        rows = USAGE._format_token_models(result["models"])
        glm = [row for row in rows if row["name"] == "Glm 5.3 Flash"]
        self.assertEqual(len(glm), 1)
        self.assertEqual((glm[0]["in"], glm[0]["out"]), (200, 40))
        self.assertAlmostEqual(
            glm[0]["cost"], 0.11 + self.expected_cost("glm-5.3-flash"))

    def test_direct_and_valid_response_model_keep_their_behavior(self):
        self.write_session(
            self.message(model="gpt-6.1-terra", provider="openai",
                         response_id="direct", cost=0.42),
            self.message(model="group/auto-glm", response_id="relay",
                         response_model="zcode/GLM-5.3-Flash", cost=0.33),
        )
        with mock.patch.object(USAGE, "_magpie_served_models",
                               side_effect=AssertionError("no gateway read needed")):
            result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {
            "openai/gpt-6.1-terra", "zcode/GLM-5.3-Flash"})
        self.assertAlmostEqual(result["cost"], 0.75)

    def test_missing_gateway_keeps_tokens_unidentified_with_zero_cost(self):
        self.write_session(self.message(response_id="route-1", cost=9.99))
        result = self.scan()
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"group/wb-free"})
        self.assertEqual(result["cost"], 0)
        self.assertEqual(USAGE.nice_model("group/wb-free"), "路由模型未识别")

    def test_session_mismatch_is_not_attributed(self):
        self.write_session(self.message(response_id="route-1", cost=9.99))
        self.write_gateway(self.gateway_record("route-1", session="other"))
        result = self.scan()
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"group/wb-free"})
        self.assertEqual(result["cost"], 0)

    def test_conflicting_answers_stay_unidentified(self):
        self.write_session(
            self.message(response_id="same-session", cost=9.99),
            self.message(response_id="no-session", cost=9.99),
        )
        self.write_gateway(
            self.gateway_record("same-session", served="kimi-k3.1-pro"),
            self.gateway_record("same-session", served="glm-5.3-flash",
                                provider="z-ai"),
            self.gateway_record("no-session", served="kimi-k3.1-pro",
                                session=None),
            self.gateway_record("no-session", served="glm-5.3-flash",
                                provider="z-ai", session=None),
        )
        result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {"group/wb-free"})
        self.assertEqual(result["cost"], 0)

    def test_same_session_priority_and_unique_sessionless_match(self):
        self.write_session(
            self.message(response_id="priority"),
            self.message(response_id="sessionless"),
        )
        self.write_gateway(
            self.gateway_record("priority", served="glm-5.3-flash",
                                provider="z-ai", session="other"),
            self.gateway_record("priority", served="kimi-k3.1-pro",
                                session="session"),
            self.gateway_record("sessionless", served="glm-5.3-flash",
                                provider="workbuddy-ai", session=None),
        )
        result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {
            "moonshotai/kimi-k3.1-pro", "glm-5.3-flash"})
        expected = (self.expected_cost("moonshotai/kimi-k3.1-pro")
                    + self.expected_cost("glm-5.3-flash"))
        self.assertAlmostEqual(result["cost"], expected)

    def test_sessionless_answer_rejected_when_two_sessions_share_id(self):
        first = self.sessions / "project" / "first.jsonl"
        second = self.sessions / "project" / "second.jsonl"
        self.write_session(self.message(response_id="shared"), session_id="one", path=first)
        self.write_session(self.message(response_id="shared"), session_id="two", path=second)
        self.write_gateway(self.gateway_record("shared", session=None))
        result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {"group/wb-free"})
        self.assertEqual(result["cost"], 0)

    def test_unknown_or_unpriced_models_are_not_attributed(self):
        self.write_session(
            self.message(response_id="placeholder"),
            self.message(response_id="unknown"),
            self.message(response_id="malformed"),
        )
        self.write_gateway(
            self.gateway_record("placeholder", served="auto"),
            self.gateway_record("unknown", served="sk-fixture-only"),
            self.gateway_record("malformed", served="invalid\nname"),
        )
        result = self.scan()
        self.assert_tokens(result, 3)
        self.assertEqual(set(result["models"]), {"group/wb-free"})
        self.assertEqual(result["cost"], 0)

    def test_late_gateway_record_backfills_incrementally_without_session_reparse(self):
        self.write_session(self.message(response_id="first"))
        self.write_gateway(*(self.gateway_record(str(i), session="other")
                             for i in range(200)))
        with mock.patch.object(USAGE, "_MAGPIE_MAX_LINE", 512):
            first = self.scan()
            self.assertEqual(set(first["models"]), {"group/wb-free"})
            with self.gateway.open("a", encoding="utf-8") as handle:
                handle.write(json.dumps(self.gateway_record(
                    "first", served="kimi-k3.1-pro")) + "\n")
            with mock.patch.object(USAGE, "_parse_pi_session_file",
                                   side_effect=AssertionError("session unchanged")), \
                    mock.patch.object(USAGE.json, "loads", wraps=json.loads) as loads:
                result = self.scan()
            parsed = [call for call in loads.call_args_list
                      if isinstance(call.args[0], bytes)
                      and b'"agent": "pi"' in call.args[0]]
            self.assertGreater(len(parsed), 0)
            self.assertLess(len(parsed), 12)
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"moonshotai/kimi-k3.1-pro"})
        self.assertAlmostEqual(
            result["cost"], self.expected_cost("moonshotai/kimi-k3.1-pro"))

    def test_new_session_append_preserves_previous_route_resolution(self):
        self.write_session(self.message(response_id="first"))
        self.write_gateway(self.gateway_record("first"))
        self.scan()
        self.write_session(self.message(response_id="first"),
                           self.message(response_id="second"))
        with self.gateway.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(self.gateway_record(
                "second", served="glm-5.3-flash", provider="z-ai")) + "\n")
        result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {
            "moonshotai/kimi-k3.1-pro", "z-ai/glm-5.3-flash"})
        self.assertEqual(result, self.scan())

    def test_gateway_rotation_preserves_confirmed_attribution(self):
        self.write_session(self.message(response_id="first"))
        self.write_gateway(self.gateway_record("first"))
        original = self.scan()
        self.assertEqual(set(original["models"]), {"moonshotai/kimi-k3.1-pro"})
        self.gateway.write_text(
            json.dumps(self.gateway_record("other", session="other")) + "\n",
            encoding="utf-8")
        self.assertEqual(original, self.scan())
        self.gateway.write_text("", encoding="utf-8")
        self.assertEqual(original, self.scan())
        self.gateway.unlink()
        self.assertEqual(original, self.scan())

        self.gateway.write_text("", encoding="utf-8")
        self.write_session(
            self.message(response_id="first"),
            self.message(model="gpt-6.1-terra", provider="openai",
                         response_id="direct", cost=0.42),
        )
        result = self.scan()
        self.assert_tokens(result, 2)
        self.assertEqual(set(result["models"]), {
            "moonshotai/kimi-k3.1-pro", "openai/gpt-6.1-terra"})
        self.assertAlmostEqual(
            result["cost"],
            self.expected_cost("moonshotai/kimi-k3.1-pro") + 0.42)

    def test_old_cache_group_backfills_without_recounting(self):
        self.write_session(self.message(response_id="first"))
        before = copy.deepcopy(self.scan())
        self.assertEqual(set(before["models"]), {"group/wb-free"})
        entry = self.cache["pi"][str(self.session)]
        for field in ("routing_v", "has_routes", "routes", "base_days", "route_pending"):
            entry.pop(field, None)
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        self.write_gateway(self.gateway_record("first"))
        result = self.scan()
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"moonshotai/kimi-k3.1-pro"})
        self.assertAlmostEqual(
            result["cost"], self.expected_cost("moonshotai/kimi-k3.1-pro"))
        self.assertEqual(result, self.scan())

    def test_cache_roundtrip_preserves_attribution_and_hides_response_id(self):
        self.write_session(self.message(response_id="private-response"))
        self.write_gateway(self.gateway_record("private-response"))
        first = self.scan()
        self.cache["_dirty"] = True
        USAGE._save_scan_cache(self.cache)
        for path in (self.root / "cache" / "scan_cache.d").rglob("*.json"):
            self.assertNotIn(b"private-response", path.read_bytes())
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        loaded = USAGE._load_scan_cache()
        with mock.patch.object(USAGE, "_parse_pi_session_file",
                               side_effect=AssertionError("cached session")):
            result = USAGE.scan_pi(USAGE.range_bounds(), loaded)["ranges"]["all"]
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"moonshotai/kimi-k3.1-pro"})
        self.assertAlmostEqual(
            result["cost"], self.expected_cost("moonshotai/kimi-k3.1-pro"))
        self.assertEqual(first["cost"], result["cost"])

    def test_mirrored_session_is_counted_once(self):
        self.write_session(self.message(response_id="mirror"))
        mirror = self.sessions / "project" / "mirror.jsonl"
        mirror.write_bytes(self.session.read_bytes())
        self.write_gateway(self.gateway_record("mirror"),
                           self.gateway_record("mirror"))
        result = self.scan()
        self.assert_tokens(result)
        self.assertEqual(set(result["models"]), {"moonshotai/kimi-k3.1-pro"})
        primary = USAGE._pi_primary_files(self.cache["pi"])
        self.assertEqual(len(primary), 1)
        self.assertEqual(result, self.scan())


if __name__ == "__main__":
    unittest.main()
