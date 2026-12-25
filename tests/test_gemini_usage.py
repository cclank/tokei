import json
import os
import random
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from copy import deepcopy
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


def isolate_ledger(testcase):
    USAGE._LEDGER_CACHE.update({"data": None, "dirty": False})
    patcher = mock.patch.object(
        USAGE, "_load_ledger_from_disk",
        return_value={"v": USAGE._LEDGER_VERSION, "tools": {}})
    patcher.start()
    testcase.addCleanup(patcher.stop)
    tmp = tempfile.TemporaryDirectory()
    testcase.addCleanup(tmp.cleanup)
    usage_patcher = mock.patch.object(
        USAGE, "_ANTIGRAVITY_QUOTA_USAGE_FILE", str(Path(tmp.name) / "antigravity_quota_usage.json"))
    usage_patcher.start()
    testcase.addCleanup(usage_patcher.stop)


def gemini_message(message_id, input_tokens, timestamp, model="gemini-3.5-flash"):
    return {
        "id": message_id,
        "timestamp": timestamp,
        "type": "gemini",
        "model": model,
        "tokens": {"input": input_tokens, "output": 10, "cached": 5, "thoughts": 2},
    }


class GeminiUsageTests(unittest.TestCase):
    def setUp(self):
        isolate_ledger(self)
        self.old_dir = USAGE.GEMINI_DIR
        self.old_dirs = USAGE.GEMINI_DIRS

    def tearDown(self):
        USAGE.GEMINI_DIR = self.old_dir
        USAGE.GEMINI_DIRS = self.old_dirs

    def test_warm_session_summary_survives_json_cache_roundtrip_and_rebuilds_only_changed_file(self):
        with tempfile.TemporaryDirectory() as root:
            USAGE.GEMINI_DIR, USAGE.GEMINI_DIRS = root, [root]
            now = datetime.now().astimezone().isoformat()
            paths = [Path(root) / f"session-{i}.json" for i in (1, 2)]

            def write(path, amount):
                path.write_text(json.dumps({"sessionId": path.stem, "messages": [
                    gemini_message(path.stem, amount, now)]}))

            for path in paths:
                write(path, 100)
            cache = {}
            bounds = USAGE.range_bounds()
            first = USAGE.scan_gemini(bounds, cache)
            cache = json.loads(json.dumps(cache))
            with mock.patch.object(USAGE, "_gemini_session_days", wraps=USAGE._gemini_session_days) as rebuild:
                self.assertEqual(USAGE.scan_gemini(bounds, cache), first)
                rebuild.assert_not_called()
                write(paths[1], 2000)
                updated = USAGE.scan_gemini(bounds, cache)
                self.assertEqual(updated["ranges"]["all"]["in"], 2100)
                self.assertEqual(rebuild.call_count, 1)
                with mock.patch.object(USAGE, "_local_timezone_name", return_value="changed"):
                    USAGE.scan_gemini(bounds, cache)
                self.assertEqual(rebuild.call_count, 3)

    def test_packed_cli_events_survive_repricing_and_recover_from_damage(self):
        with tempfile.TemporaryDirectory() as root:
            USAGE.GEMINI_DIR, USAGE.GEMINI_DIRS = root, [root]
            path = Path(root) / "session-large.json"
            now = datetime.now().astimezone().isoformat()
            path.write_text(json.dumps({"sessionId": "large", "messages": [
                gemini_message(str(i), 100 + i, now) for i in range(80)]}))
            cache = {}
            bounds = USAGE.range_bounds()
            first = USAGE.scan_gemini(bounds, cache)
            cache = json.loads(json.dumps(cache))
            entry = cache["gemini"][str(path.resolve())]
            self.assertNotIn("events", entry)
            price = {"in": 100, "out": 50, "cache_read": 0}
            with mock.patch.object(USAGE, "gemini_price", return_value=price), \
                 mock.patch.object(USAGE, "_load_gemini_usage_file", side_effect=AssertionError("reopened log")):
                repriced = USAGE.scan_gemini(bounds, cache)
            self.assertEqual(first["ranges"]["all"]["in"], repriced["ranges"]["all"]["in"])
            self.assertNotEqual(first["ranges"]["all"]["cost"], repriced["ranges"]["all"]["cost"])
            entry["packed_events"] = "damaged"
            with mock.patch.object(USAGE, "_load_gemini_usage_file", wraps=USAGE._load_gemini_usage_file) as read:
                recovered = USAGE.scan_gemini(bounds, cache)
                read.assert_called_once_with(str(path.resolve()))
            self.assertEqual(first, recovered)

    def test_named_profile_totals_exclude_ambiguous_session_and_sync_labels(self):
        with tempfile.TemporaryDirectory() as root:
            paths = {name: Path(root, name) for name in ("personal", "work")}
            for path in paths.values():
                path.mkdir()
            now = datetime.now().astimezone().isoformat()
            for folder, sid, amount in [("personal", "a", 100), ("work", "b", 200),
                                        ("personal", "shared", 50), ("work", "shared", 50)]:
                (paths[folder] / f"session-{sid}.json").write_text(json.dumps({
                    "sessionId": sid, "messages": [gemini_message(sid, amount, now)]}))
            config = {"gemini_usage_profiles": {name: str(path) for name, path in paths.items()}}
            with mock.patch.object(USAGE, "_tokei_config", return_value=config):
                result = USAGE.scan_gemini(USAGE.range_bounds(), {})
            amounts = {row["label"]: row["tokens"]["today"] for row in result["profiles"]}
            self.assertEqual(amounts, {"personal": 112, "work": 212, None: 62})
            self.assertEqual(sum(amounts.values()), USAGE._gemini_token_total(result["ranges"]["today"]))
            synced = USAGE._sync_safe_usage_payload({"gemini": result})
            self.assertNotIn("profiles", synced["gemini"])
            self.assertIn("profiles", result)

    def test_orchestrator_roles_use_official_gemini_4_prices_offline(self):
        aliases = {
            "gemini-pro-orchestrator-g1-pro": ("google/gemini-4-argon", (4, 20, 0.2)),
            "gemini-pro-orchestrator-argon": ("google/gemini-4-argon", (4, 20, 0.2)),
            "gemini-pro-orchestrator": ("google/gemini-4-carbon", (4, 20, 0.2)),
            "gemini-pro-orchestrator-neon": ("google/gemini-4-neon", (3, 15, 0.15)),
            "gemini-flash-worker-agy": ("google/gemini-4-hydrogen", (1.5, 7.5, 0.075)),
        }
        with mock.patch.object(USAGE, "_PRICING_DB", {}):
            for alias, (model, rates) in aliases.items():
                for prefix in ("", "google/"):
                    with self.subTest(alias=alias, prefix=prefix):
                        raw = prefix + alias
                        self.assertEqual(USAGE._resolve_id(raw), model)
                        price = USAGE.gemini_price(raw)
                        self.assertEqual(tuple(price[k] for k in ("in", "out", "cache_read")), rates)
                        self.assertEqual(USAGE._resolve_id(USAGE.nice_model(raw)), model)

    def test_experiment_alias_uses_known_family_only_and_respects_exact_prices(self):
        cases = {
            "gemini-4-neon-control": "google/gemini-4-neon",
            "Google/Gemini-4-Neon-A": "google/gemini-4-neon",
            "gemini-4-neon-tiered-high-trial": "google/gemini-4-neon",
            "gemini-4-carbon-trial": "google/gemini-4-carbon",
            "gemini-4-argon-e": "google/gemini-4-argon",
            "gemini-4-helium": "google/gemini-helium",
            "gemini-helium-control": "google/gemini-helium",
        }
        with mock.patch.object(USAGE, "_PRICING_DB", {}):
            for raw, canonical in cases.items():
                self.assertEqual(USAGE._pricing_id(raw), canonical)
                self.assertEqual(USAGE.gemini_price(raw), USAGE.gemini_price(canonical))
        for other in ("gemini-4-neon-preview", "other/gemini-4-neon-a",
                      "gemini-4-neon-batch", "gemini-4-other-e", "gemini-4-neon-aa"):
            self.assertIsNone(USAGE._override_alias(other))
        with mock.patch.dict(USAGE._OV_MODELS, {"google/gemini-4-neon-a": {"in": 17}}):
            self.assertEqual(USAGE.gemini_price("gemini-4-neon-a")["in"], 17)
        with mock.patch.dict(USAGE._OV_ALIASES, {"gemini-4-neon-a": "google/gemini-4-argon"}):
            self.assertEqual(USAGE._pricing_id("gemini-4-neon-a"), "google/gemini-4-argon")

    def test_experiment_alias_reprices_archives_without_inventing_checkpoint_usage(self):
        raw = "gemini-4-neon-control"
        usage = {"in": 403_166_233, "cached": 362_272_561, "out": 1_896_233,
                 "thoughts": 1_625_773, "cost": 147.37944615}
        day = {**usage, "_role_pricing_version": 2, "models": {raw: usage.copy()}}
        day["_sources"] = {"deleted": deepcopy(day)}
        USAGE._load_ledger()["tools"]["gemini"] = {"2026-12-25": day}
        USAGE._reprice_antigravity_ledger()
        for record in (day, day["_sources"]["deleted"]):
            self.assertAlmostEqual(record["cost"], 229.85199015)
            self.assertEqual(USAGE._gemini_token_total(record), 406_688_239)
            self.assertAlmostEqual(record["models"][raw]["cost"], record["cost"])


    def test_current_models_keep_correct_prices_in_ui_and_sync_snapshot(self):
        samples = (
            ("gemini-4-neon-control", "Gemini 4 Neon", "google/gemini-4-neon", (3, 15, 0.15)),
            ("gemini-4-helium", "Gemini Helium", "google/gemini-helium", (1.5, 7.5, 0.075)),
            ("gemini-4-neon-xhigh", "Gemini 4 Neon", "google/gemini-4-neon", (3, 15, 0.15)),
            ("gemini-pro-orchestrator-neon", "Gemini Pro Orchestrator Neon", "google/gemini-4-neon", (3, 15, 0.15)),
            ("gemini-4-carbon-medium", "Gemini 4 Carbon", "google/gemini-4-carbon", (4, 20, 0.2)),
            ("gemini-4-hydrogen-tiered-high", "Gemini 4 Hydrogen", "google/gemini-4-hydrogen", (1.5, 7.5, 0.075)),
            ("claude-opus-5-5-high", "Opus 5.5", "anthropic/claude-opus-5.5", (4, 20, 0.2)),
            ("claude-opus-5-5-medium", "Opus 5.5", "anthropic/claude-opus-5.5", (4, 20, 0.2)),
            ("claude-sonnet-5-5-medium", "Sonnet 5.5", "anthropic/claude-sonnet-5.5", (2, 10, 0.1)),
        )
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            chats = home / ".gemini/tmp/fixture/chats"
            chats.mkdir(parents=True)
            sync = home / "sync"
            state = home / ".tokei"
            sync.mkdir()
            state.mkdir()
            (state / "config.json").write_text(json.dumps({
                "sync_dir": str(sync), "device_id": "fixture", "auto_pricing_enabled": False,
            }), encoding="utf-8")
            messages = []
            now = datetime.now().astimezone().isoformat()
            for index, (raw, _, _, _) in enumerate(samples):
                message = gemini_message(str(index), 1_000, now, model=raw)
                message["tokens"].update(output=20, cached=200, thoughts=10)
                messages.append(message)
            (chats / "session-usage.json").write_text(json.dumps({
                "sessionId": "fixture-usage", "messages": messages,
            }), encoding="utf-8")
            env = {key: value for key, value in os.environ.items()
                   if key.upper() in {"PATH", "WINDIR", "SYSTEMROOT", "COMSPEC", "TEMP", "TMP", "TMPDIR"}}
            env.update(HOME=tmp, USERPROFILE=tmp, TOKEI_WINDOWS_STATE_DIR=str(state),
                       APPDATA=str(home / "AppData/Roaming"), LOCALAPPDATA=str(home / "AppData/Local"),
                       TOKEI_AUTO_PRICING="0", PYTHONUTF8="1")
            payload = json.loads(subprocess.check_output(
                [sys.executable, USAGE.__file__, "--json", "--local-only"], env=env, timeout=30))
            snapshot = json.loads((sync / "fixture.json").read_text(encoding="utf-8"))

        self.assertEqual(payload["gemini"], snapshot["gemini"])
        self.assertNotIn("antigravity", snapshot)
        result = payload["gemini"]["ranges"]["all"]
        self.assertEqual(len(result["models"]), 7)
        rows = {row["name"]: row for row in result["models"]}
        expected_total = 0.0
        for _, name, identity, rates in samples:
            row = rows[name]
            inp, out, cache_read = rates
            self.assertEqual(row["model_id"], identity)
            self.assertEqual((row["pin"], row["pout"], row["pcr"]), rates)
            cost = (800 * inp + 30 * out + 200 * cache_read) / 1e6
            expected_total += cost
            self.assertAlmostEqual(row["cost"], cost * (2 if name in ("Opus 5.5", "Gemini 4 Neon") else 1))
        self.assertEqual(rows["Opus 5.5"]["in"], 1_600)
        self.assertAlmostEqual(result["cost"], expected_total)

    def test_role_prices_recompute_unchanged_logs_without_changing_tokens(self):
        models = {
            "gemini-pro-orchestrator-g1-pro": (5_773_214, 2_538_442, 17_810, 16_348, 14.1299364),
            "gemini-flash-worker-agy": (11_527_793, 11_185_955, 57_358, 21_453, 1.942786125),
        }
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session-roles.json"
            now = datetime.now().astimezone().replace(microsecond=0).isoformat()
            messages = []
            for model, (inp, cached, out, thoughts, _) in models.items():
                event = gemini_message(model, inp, now, model=model)
                event["tokens"].update(cached=cached, output=out, thoughts=thoughts)
                messages.append(event)
            path.write_text(json.dumps({"sessionId": "roles", "messages": messages}))
            USAGE.GEMINI_DIR = tmp
            USAGE.GEMINI_DIRS = [tmp]
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            with mock.patch.object(USAGE, "_OV_ALIASES", {}), \
                    mock.patch.object(USAGE, "_GEMINI_PARSE_VERSION", 3):
                old = USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]
            with mock.patch.object(USAGE, "_load_gemini_usage_file", side_effect=AssertionError("pricing reparsed token logs")):
                updated = USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]
            self.assertAlmostEqual(old["cost"], 10.28707765)
            self.assertAlmostEqual(updated["cost"], 16.072722525)
            for field in ("in", "out", "cached", "thoughts", "sessions"):
                self.assertEqual(updated[field], old[field])
            for model, (inp, cached, _, _, cost) in models.items():
                self.assertAlmostEqual(updated["models"][model]["cost"], cost)
                self.assertAlmostEqual(updated["models"][model]["cached"] / inp, cached / inp)
            with mock.patch.object(USAGE, "_load_gemini_usage_file", side_effect=AssertionError("warm files reparsed")):
                again = USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]
            self.assertEqual(again, updated)

    def test_role_repricing_preserves_archived_days_and_other_models(self):
        old_day = (datetime.now().astimezone().date() - timedelta(days=10)).isoformat()
        model = "gemini-pro-orchestrator-g1-pro"
        usage = {"in": 5_773_214, "cached": 2_538_442, "out": 17_810,
                 "thoughts": 16_348, "cost": 7.3871284}
        other = {"in": 100, "out": 20, "cached": 50, "thoughts": 10, "cost": 3.0}
        day = {**usage, "models": {model: usage.copy(), "gemini-3.1-pro-preview": other},
               "cost": usage["cost"] + other["cost"], "_ledger_version": 3,
               "hours": [5_807_372] + [0] * 23, "perf": {"n": 32, "o": 16_501, "g": 328.78}}
        ledger = USAGE._load_ledger()
        ledger["tools"]["gemini"] = {old_day: day}
        before = deepcopy(day)
        with mock.patch.object(USAGE, "_gemini_session_files", return_value=[]):
            USAGE.scan_gemini(USAGE.range_bounds(), {})
        self.assertEqual(set(ledger["tools"]["gemini"]), {old_day})
        self.assertAlmostEqual(day["cost"], 17.1299364)
        self.assertAlmostEqual(day["models"][model]["cost"], 14.1299364)
        self.assertEqual(day["models"]["gemini-3.1-pro-preview"], before["models"]["gemini-3.1-pro-preview"])
        for field in ("in", "out", "cached", "thoughts", "hours", "perf"):
            self.assertEqual(day[field], before[field])
        self.assertEqual(day["_ledger_version"], before["_ledger_version"])
        self.assertEqual(day["_role_pricing_version"], USAGE._ANTIGRAVITY_ROLE_PRICING_VERSION)
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(tmp) / "ledger.json")):
            USAGE.ledger_flush()
            saved = json.loads(Path(USAGE._LEDGER_FILE).read_text())
            self.assertAlmostEqual(saved["tools"]["gemini"][old_day]["cost"], 17.1299364)
        USAGE._reprice_antigravity_ledger()
        self.assertFalse(USAGE._LEDGER_CACHE["dirty"])

    def test_role_price_migration_does_not_replace_a_partially_deleted_day(self):
        now = datetime.now().astimezone().replace(microsecond=0)
        model = "gemini-pro-orchestrator-g1-pro"
        usage = {"in": 1000, "out": 30, "cached": 800, "thoughts": 10,
                 "cost": 0.00104}
        day = {**usage, "models": {model: usage.copy()}, "_ledger_version": 3}
        USAGE._load_ledger()["tools"]["gemini"] = {now.date().isoformat(): day}
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session-partial.json"
            message = gemini_message("remaining", 100, now.isoformat(), model=model)
            path.write_text(json.dumps({"sessionId": "partial", "messages": [message]}))
            USAGE.GEMINI_DIR = tmp
            USAGE.GEMINI_DIRS = [tmp]
            usage = USAGE.scan_gemini(USAGE.range_bounds(), {})["ranges"]["all"]
        self.assertEqual((usage["in"], usage["cached"], usage["out"], usage["thoughts"]),
                         (1000, 800, 30, 10))
        self.assertAlmostEqual(usage["cost"], 0.00176)
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(tmp) / "ledger.json")):
            USAGE.ledger_flush()
        USAGE._reprice_antigravity_ledger()
        self.assertFalse(USAGE._LEDGER_CACHE["dirty"], "migration must settle after one write")

    def test_role_repricing_survives_flush_after_session_files_are_removed(self):
        today = datetime.now().astimezone().date().isoformat()
        model = "gemini-pro-orchestrator-g1-pro"
        usage = {"in": 1000, "out": 30, "cached": 800, "thoughts": 10, "cost": 0.00104}
        day = {**usage, "models": {model: usage.copy()}, "_ledger_version": 3}
        USAGE._load_ledger()["tools"]["gemini"] = {
            today: {**deepcopy(day), "_sources": {"retained-session": day}}
        }
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(tmp) / "ledger.json")), \
                mock.patch.object(USAGE, "_gemini_session_files", return_value=[]):
            result = USAGE.scan_gemini(USAGE.range_bounds(), {})
            self.assertAlmostEqual(result["ranges"]["all"]["cost"], 0.00176)
            USAGE.ledger_flush()
            stored = json.loads(Path(USAGE._LEDGER_FILE).read_text())["tools"]["gemini"][today]
            self.assertAlmostEqual(stored["cost"], 0.00176)
            self.assertEqual(stored["in"], 1000)

    def test_jsonl_updates_nested_subagents_and_migration_dedup(self):
        with tempfile.TemporaryDirectory() as tmp:
            chats = Path(tmp) / "project" / "chats"
            nested = chats / "parent-session"
            nested.mkdir(parents=True)
            now = datetime.now().astimezone().replace(microsecond=0).isoformat()

            legacy = {
                "sessionId": "main-session",
                "projectHash": "project",
                "lastUpdated": now,
                "messages": [gemini_message("legacy-msg", 500, now)],
            }
            (chats / "session-old.json").write_text(json.dumps(legacy), encoding="utf-8")

            main_records = [
                {"sessionId": "main-session", "projectHash": "project", "lastUpdated": now},
                gemini_message("main-msg", 50, now),
                gemini_message("main-msg", 150, now),
            ]
            (chats / "session-new.jsonl").write_text(
                "\n".join(json.dumps(item) for item in main_records) + "\n", encoding="utf-8")

            sub_records = [
                {"sessionId": "sub-session", "projectHash": "project", "kind": "subagent"},
                gemini_message("sub-msg", 1000, now),
            ]
            (nested / "sub-session.jsonl").write_text(
                "\n".join(json.dumps(item) for item in sub_records) + "\n", encoding="utf-8")

            USAGE.GEMINI_DIR = tmp
            USAGE.GEMINI_DIRS = [tmp]
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            result = USAGE.scan_gemini(USAGE.range_bounds(), cache)
            with mock.patch.object(
                USAGE, "_load_gemini_usage_file",
                side_effect=AssertionError("unchanged Gemini files were reparsed"),
            ):
                cached = USAGE.scan_gemini(USAGE.range_bounds(), cache)

        usage = result["ranges"]["all"]
        self.assertEqual(usage["in"], 1150)
        self.assertEqual(usage["out"], 20)
        self.assertEqual(usage["cached"], 10)
        self.assertEqual(usage["thoughts"], 4)
        self.assertEqual(usage["sessions"], {"main-session", "sub-session"})
        self.assertEqual(cached["ranges"]["all"]["in"], 1150)
        self.assertEqual(len(cache["gemini"]), 3)
        self.assertTrue(cache["_dirty"])

    def test_rewind_and_checkpoint_follow_gemini_journal_semantics(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session.jsonl"
            now = datetime.now().astimezone().replace(microsecond=0).isoformat()
            records = [
                {"sessionId": "session", "projectHash": "project"},
                gemini_message("one", 10, now),
                gemini_message("two", 20, now),
                {"$rewindTo": "two"},
                {"$set": {"messages": [gemini_message("three", 30, now)]}},
                gemini_message("three", 40, now),
            ]
            path.write_text("\n".join(json.dumps(item) for item in records) + "\n", encoding="utf-8")

            parsed = USAGE._load_gemini_usage_file(str(path))

        self.assertEqual(len(parsed["events"]), 1)
        self.assertEqual(parsed["events"][0]["id"], "three")
        self.assertEqual(parsed["events"][0]["tokens"]["input"], 40)
        self.assertNotIn("timing", parsed["events"][0])

    def test_rewind_uses_non_usage_ids_and_preserves_overwrite_order(self):
        stamp = "2026-10-25T01:00:00Z"
        rows = [
            {"sessionId": "before", "lastUpdated": stamp},
            gemini_message("keep", 10, stamp), {"id": "user", "type": "user"},
            gemini_message("drop", 30, stamp), gemini_message("keep", 20, stamp),
            {"$rewindTo": "user"}, {"$set": {"sessionId": "after"}},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, "log.jsonl")
            path.write_text("\n".join(map(json.dumps, rows)), encoding="utf-8")
            result = USAGE._load_gemini_usage_file(str(path))
            self.assertEqual((result["sid"], result["updated"]), ("after", stamp))
            self.assertEqual([(e["id"], e["tokens"]["input"]) for e in result["events"]], [("keep", 20)])
            with path.open("a", encoding="utf-8") as file:
                file.write('\n{"$rewindTo":"absent"}')
            self.assertEqual(USAGE._load_gemini_usage_file(str(path))["events"], [])

    def test_antigravity_sqlite_protobuf_parsing_and_scan(self):
        def encode_varint(val):
            res = bytearray()
            while True:
                b = val & 0x7F
                val >>= 7
                if val:
                    res.append(b | 0x80)
                else:
                    res.append(b)
                    break
            return bytes(res)

        def encode_proto_field(field_num, wire_type, val):
            key = (field_num << 3) | wire_type
            if wire_type == 0:
                return encode_varint(key) + encode_varint(val)
            elif wire_type == 2:
                if isinstance(val, str):
                    val = val.encode("utf-8")
                return encode_varint(key) + encode_varint(len(val)) + val
            raise NotImplementedError

        def duration(seconds, nanos):
            return encode_proto_field(1, 0, seconds) + encode_proto_field(2, 0, nanos)

        def make_gen_step(model, inp, out, cached, thoughts, ts_sec, with_response=False):
            # 实测字段 3 是含思考的总输出（= 9 思考 + 10 回复）；新版还带 10
            tok_sub = (encode_proto_field(2, 0, inp) +
                       encode_proto_field(3, 0, out + thoughts) +
                       encode_proto_field(5, 0, cached) +
                       encode_proto_field(9, 0, thoughts))
            if with_response:
                tok_sub += encode_proto_field(10, 0, out)
            time_sub = encode_proto_field(4, 2, encode_proto_field(1, 0, ts_sec))
            sub1 = (encode_proto_field(19, 2, model) +
                    encode_proto_field(4, 2, tok_sub) +
                    encode_proto_field(9, 2, time_sub) +
                    # 首字 2.5 秒、流式 0.5 秒
                    encode_proto_field(11, 2, duration(2, 500_000_000)) +
                    encode_proto_field(12, 2, duration(0, 500_000_000)))
            return encode_proto_field(1, 2, sub1)

        import sqlite3
        with tempfile.TemporaryDirectory() as tmp:
            conv_dir = Path(tmp) / "antigravity-cli" / "conversations"
            conv_dir.mkdir(parents=True)
            db_path = conv_dir / "session-12345.db"

            now_sec = int(datetime.now().astimezone().timestamp())
            step0 = make_gen_step("gemini-3.7-flash", inp=200, out=50, cached=800, thoughts=20, ts_sec=now_sec)
            step1 = make_gen_step("gemini-3.7-flash", inp=500, out=100, cached=1200, thoughts=40,
                                  ts_sec=now_sec + 10, with_response=True)

            conn = sqlite3.connect(str(db_path))
            conn.execute("CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER)")
            conn.execute("INSERT INTO gen_metadata (idx, data, size) VALUES (0, ?, ?)", (step0, len(step0)))
            conn.execute("INSERT INTO gen_metadata (idx, data, size) VALUES (1, ?, ?)", (step1, len(step1)))
            conn.commit()
            conn.close()

            # Test _load_antigravity_db directly
            parsed = USAGE._load_antigravity_db(str(db_path))
            self.assertIsNotNone(parsed)
            self.assertEqual(parsed["sid"], "session-12345")
            self.assertEqual(len(parsed["events"]), 2)
            self.assertEqual(parsed["events"][0]["tokens"]["input"], 1000)  # 200 + 800 cached
            self.assertEqual(parsed["events"][0]["tokens"]["cached"], 800)
            self.assertEqual(parsed["events"][0]["tokens"]["output"], 50, "输出不含思考，思考单独计")
            self.assertEqual(parsed["events"][0]["tokens"]["thoughts"], 20)
            self.assertEqual(parsed["events"][1]["tokens"]["output"], 100)
            self.assertEqual(parsed["events"][0]["timing"], [2.5, 0.5])
            self.assertEqual(parsed["events"][1]["tokens"]["input"], 1700)  # 500 + 1200 cached

            # Test full scan_gemini integration and cache
            USAGE.GEMINI_DIR = str(conv_dir)
            USAGE.GEMINI_DIRS = [str(conv_dir)]
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            result = USAGE.scan_gemini(USAGE.range_bounds(), cache)
            with mock.patch.object(
                USAGE, "_load_antigravity_db",
                side_effect=AssertionError("unchanged Antigravity DB was reparsed"),
            ):
                cached_res = USAGE.scan_gemini(USAGE.range_bounds(), cache)

            usage = result["ranges"]["all"]
            self.assertEqual(usage["in"], 2700)  # total prompt tokens = 1000 + 1700
            self.assertEqual(usage["cached"], 2000)  # 800 + 1200
            self.assertEqual(usage["out"], 150)  # 50 + 100
            self.assertEqual(usage["thoughts"], 60)  # 20 + 40
            perf = USAGE._perf_summary(usage.get("perf"))
            self.assertEqual(perf["tps"], 210.0, "回复 + 思考 token / 流式时长：210 / 1 秒")
            self.assertEqual(usage["sessions"], {"session-12345"})
            self.assertEqual(cached_res["ranges"]["all"]["in"], 2700)
            self.assertTrue(cache["_dirty"])


class AntigravityRobustnessTests(unittest.TestCase):
    """Antigravity 的 .db 是二进制 + 逆向字段号,坏数据必须挡在账本之外。"""

    @staticmethod
    def _varint(val):
        out = bytearray()
        while True:
            b = val & 0x7F
            val >>= 7
            if val:
                out.append(b | 0x80)
            else:
                out.append(b)
                break
        return bytes(out)

    @classmethod
    def _field(cls, num, wire, val):
        key = cls._varint((num << 3) | wire)
        if wire == 0:
            return key + cls._varint(val)
        if isinstance(val, str):
            val = val.encode("utf-8")
        return key + cls._varint(len(val)) + val

    @classmethod
    def _step(cls, ts_sec, inp=100, out=10, cached=900, thoughts=5, model="gemini-3-pro"):
        tokens = (cls._field(2, 0, inp) + cls._field(3, 0, out)
                  + cls._field(5, 0, cached) + cls._field(9, 0, thoughts))
        return cls._field(1, 2, cls._field(19, 2, model)
                          + cls._field(4, 2, tokens)
                          + cls._field(9, 2, cls._field(4, 2, cls._field(1, 0, ts_sec))))

    def _write_db(self, blobs, dirname="conv", *, path=None, cascade_id=None):
        if path is None:
            root = Path(tempfile.mkdtemp())
            self.addCleanup(lambda: shutil.rmtree(root, True))
            path = root / dirname / "conv.db"
        path.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(str(path))
        conn.execute("CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB)")
        if cascade_id is not None:
            conn.execute("CREATE TABLE trajectory_meta (cascade_id TEXT)")
            conn.execute("INSERT INTO trajectory_meta VALUES (?)", (cascade_id,))
        for idx, blob in enumerate(blobs):
            conn.execute("INSERT INTO gen_metadata VALUES (?, ?)", (idx, blob))
        conn.commit()
        conn.close()
        return str(path)

    def test_stream_rate_keeps_thinking_time_and_uses_the_same_requests_for_both_sums(self):
        isolate_ledger(self)
        f = self._field
        stamp = int(datetime.now().astimezone().timestamp())

        def duration(nanoseconds):
            seconds, nanos = divmod(nanoseconds, 1_000_000_000)
            return f(1, 0, seconds) + f(2, 0, nanos)

        samples = (
            ("gemini-4-neon", 3066, 500, 5_940_400_000, 56_983_100_000),
            ("gemini-4-hydrogen", 100, 50, 15_000_000_000, 1_000_000_000),
        )
        blobs = []
        for idx, (model, reply, thoughts, wait, stream) in enumerate(samples):
            tokens = f(3, 0, reply + thoughts) + f(9, 0, thoughts) + f(10, 0, reply)
            record = (f(19, 2, model) + f(4, 2, tokens)
                      + f(9, 2, f(4, 2, f(1, 0, stamp)))
                      + f(11, 2, duration(wait)) + f(12, 2, duration(stream)))
            blobs.append(f(1, 2, record) + f(2, 2, self._varint(idx)))

        path = self._write_db(blobs)
        # The first stream contains 27.8069 s of thinking after its first token.
        # A recorded thinking boundary must not shorten the provider's stream clock.
        clock = stamp * 1_000_000_000
        metadata = (f(1, 2, duration(clock)) + f(6, 2, duration(clock + 5_940_400_000))
                    + f(7, 2, duration(clock + 62_923_500_000)))
        payload = f(20, 2, f(1, 2, "reply") + f(11, 2, duration(33_747_300_000)))
        with sqlite3.connect(path) as db:
            db.execute("CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, "
                       "metadata BLOB, step_payload BLOB)")
            db.execute("INSERT INTO steps VALUES (0, 15, ?, ?)", (metadata, payload))
        db.close()

        cache = {}
        with mock.patch.object(USAGE, "_gemini_session_files", return_value=[path]):
            usage = USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]
            perf = USAGE._perf_summary(usage["perf"], name=USAGE.nice_model)
            self.assertEqual((usage["out"], usage["thoughts"]), (3166, 550))
            self.assertEqual((perf["n"], perf["o"], perf["g"], perf["tps"]), (2, 3716, 57.983, 64.1))
            self.assertEqual(perf["models"][USAGE.nice_model("gemini-4-neon")]["tps"], 62.6)
            self.assertEqual(perf["tn"], 2)
            self.assertEqual(cache["gemini"][path]["events"][0]["timing"], [5.9404, 56.9831])

            # A local preview cached a text-only duration under the same file signature.
            entry = cache["gemini"][path]
            entry["events"][0]["timing"][1] = 29.1764
            entry["reply_timing_v"] = 1
            rebuilt = USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]
            self.assertEqual(cache["gemini"][path]["events"][0]["timing"], [5.9404, 56.9831])
            self.assertEqual(rebuilt, usage)
            with mock.patch.object(USAGE, "_load_antigravity_db", side_effect=AssertionError("warm reread")):
                self.assertEqual(USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"], usage)
        with mock.patch.object(USAGE, "_gemini_session_files", return_value=[]):
            kept = USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]
        self.assertEqual(kept["perf"], usage["perf"])
        self.assertEqual(kept["out"], 3166)

    def test_thinking_only_step_counts_toward_stream_rate_without_changing_tokens(self):
        isolate_ledger(self)
        f = self._field
        stamp = int(datetime.now().astimezone().timestamp())

        def duration(nanoseconds):
            seconds, nanos = divmod(nanoseconds, 1_000_000_000)
            return f(1, 0, seconds) + f(2, 0, nanos)

        def step(model, reply, thoughts, stream):
            tokens = f(3, 0, reply + thoughts) + f(9, 0, thoughts) + f(10, 0, reply)
            record = (f(19, 2, model) + f(4, 2, tokens)
                      + f(9, 2, f(4, 2, f(1, 0, stamp)))
                      + f(11, 2, duration(1_000_000_000)) + f(12, 2, duration(stream)))
            return f(1, 2, record)

        # 回复不足 _PERF_MIN_OUTPUT 的纯思考步骤：按回复计会被整条丢掉，按回复 + 思考计才进样本。
        # A thinking-only step is below _PERF_MIN_OUTPUT on replies alone and must still count.
        path = self._write_db([
            step("gemini-4-neon", 0, 1500, 10_000_000_000),
            step("gemini-4-hydrogen", 100, 0, 2_000_000_000),
        ])

        with mock.patch.object(USAGE, "_gemini_session_files", return_value=[path]):
            usage = USAGE.scan_gemini(USAGE.range_bounds(), {})["ranges"]["all"]
        perf = USAGE._perf_summary(usage["perf"], name=USAGE.nice_model)

        self.assertEqual((usage["out"], usage["thoughts"]), (100, 1500))
        self.assertEqual((perf["n"], perf["o"], perf["g"], perf["tps"]), (2, 1600, 12.0, 133.3))
        self.assertEqual(perf["models"][USAGE.nice_model("gemini-4-neon")]["tps"], 150.0)

    def test_profile_discovery_rejects_broad_roots_and_external_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp).resolve()
            logs = home / "logs"
            logs.mkdir()
            outside = home / "private"
            outside.mkdir()
            (outside / "session-1.json").touch()
            if os.name != "nt":
                (logs / "link").symlink_to(outside, target_is_directory=True)
                (logs / "external.db").symlink_to(outside / "session-1.json")
            config = {"gemini_usage_profiles": {"root": home.anchor, "home": str(home),
                       "unc": "//external/share", "relative": "..", "work": str(logs)}}
            with mock.patch.object(USAGE, "HOME", str(home)), \
                 mock.patch.object(USAGE, "_tokei_config", return_value=config), \
                 mock.patch.object(USAGE, "_gemini_app_databases", return_value=[]), \
                 mock.patch.object(USAGE, "_path_candidates", return_value=[str(logs)]):
                self.assertEqual(USAGE._gemini_profile_roots(), {"work": os.path.normcase(str(logs))})
                self.assertEqual(USAGE._gemini_session_files(), [])

    def test_gemini_tree_matches_chats_context_hidden_files_overlapping_roots_and_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp, "sessions[1]")
            wanted = ["top.db", "a/nested/session-log.jsonl", "a/chats/sub/child.jsonl", "b/session-你好.json"]
            ignored = [".hidden/session-x.json", "a/.hidden.db", "a/nested/child.jsonl", "session-x.txt",
                       "a/nested/chats/unrelated.jsonl", "a/chats/sub/conversation_summaries.db"]
            for name in wanted + ignored:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.touch()
            shared = Path(tmp, "shared")
            shared.mkdir()
            anon = shared / "anon.jsonl"
            anon.touch()
            try:
                (root / "b/chats").symlink_to(shared, target_is_directory=True)
                (shared / "cycle").symlink_to(shared, target_is_directory=True)
            except OSError as error:
                self.skipTest(f"Symbolic links unavailable: {error}")
            with mock.patch.object(USAGE, "GEMINI_DIR", str(root)), mock.patch.object(USAGE, "GEMINI_DIRS", []), \
                 mock.patch.dict(os.environ, {"TOKEI_GEMINI_DIR": ""}), \
                 mock.patch.object(USAGE, "_gemini_app_databases", return_value=[]):
                paths = USAGE._gemini_session_files([str(root / "a/chats"), str(shared)])
            self.assertEqual(paths, sorted([str((root / name).resolve()) for name in wanted] + [str(anon.resolve())]))

    def test_t3_profiles_merge_with_native_sessions_and_keep_archived_usage(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            native = home / ".gemini" / "antigravity" / "conversations"
            profiles = home / ".t3" / "userdata" / "providers" / "antigravity"
            first = profiles / "first" / "antigravity-acp" / "conversations"
            second = profiles / "second" / "antigravity-acp" / "conversations"
            stamp = int(datetime.now().astimezone().timestamp())
            for directory, name, sid, tokens in (
                (first, "same.db", "t3-first", 1000),
                (second, "same.db", "t3-second", 2000),
                (native, "app.db", "app", 100),
            ):
                self._write_db([self._step(stamp, inp=tokens, cached=0)],
                               path=directory / name, cascade_id=sid)
            shutil.copy2(first / "same.db", native / "renamed-copy.db")
            with mock.patch.object(USAGE, "HOME", str(home)), \
                    mock.patch.object(USAGE, "GEMINI_DIR", str(native)), \
                    mock.patch.object(USAGE, "GEMINI_DIRS", [str(native)]), \
                    mock.patch.object(USAGE, "_LEDGER_FILE", str(home / "ledger.json")), \
                    mock.patch.object(USAGE, "_LEDGER_TODAY_FLUSH_INTERVAL", 0), \
                    mock.patch.object(USAGE, "_ANTIGRAVITY_QUOTA_USAGE_FILE", str(home / "cycles.json")), \
                    mock.patch.dict(os.environ, {"T3CODE_HOME": "", "TOKEI_GEMINI_DIR": str(first)}):
                cache = {}
                bounds = USAGE.range_bounds()
                self.assertEqual(len(USAGE._gemini_session_files()), 4)
                usage = USAGE.scan_gemini(bounds, cache)["ranges"]["all"]
                self.assertEqual(usage["in"], 3100)
                self.assertEqual(usage["sessions"], {"t3-first", "t3-second", "app"})
                events = USAGE._remember_antigravity_quota_usage(cache["gemini"])
                self.assertEqual(sorted(row[2] for row in events.values()), [100, 1000, 2000])
                USAGE.ledger_flush()
                (first / "same.db").unlink()
                (second / "same.db").unlink()
                (native / "renamed-copy.db").unlink()
                (native / "app.db").unlink()
                # A new independent session must add to the retained T3 sessions.
                self._write_db([self._step(stamp, inp=60, cached=0)],
                               path=native / "new.db", cascade_id="app-next")
                USAGE._LEDGER_CACHE["data"] = None
                usage = USAGE.scan_gemini(bounds, {})["ranges"]["all"]
                self.assertEqual(usage["in"], 3160)
                self.assertEqual(usage["sessions"], {"app-next"})

    def test_legacy_orca_profiles_and_malformed_step_indices(self):
        stamp = int(datetime.now().astimezone().timestamp())
        with tempfile.TemporaryDirectory() as tmp:
            sessions = Path(tmp) / "orca" / "agy-sessions"
            ids = set()
            for profile in ("personal", "work"):
                path = self._write_db([self._step(stamp)], path=sessions / profile / "conversations" / "same.db")
                db = sqlite3.connect(path)
                try:
                    db.execute("CREATE TABLE steps (idx, metadata)")
                    db.execute("INSERT INTO steps VALUES (?, ?)", ("oops", self._field(1, 2, self._field(1, 0, stamp))))
                    db.execute("INSERT INTO gen_metadata VALUES (2, 'invalid')")
                    db.execute("INSERT INTO gen_metadata VALUES (3, zeroblob(4194305))")
                    db.commit()
                finally:
                    db.close()
                parsed = USAGE._load_antigravity_db(path)
                self.assertEqual(len(parsed["events"]), 1)
                self.assertNotIn(profile, parsed["sid"])
                ids.add(parsed["sid"])
            self.assertEqual(len(ids), 2)

    def test_orca_sessions_reach_today_once_alongside_native_copies(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            native = home / ".gemini" / "antigravity-cli" / "conversations"
            native.mkdir(parents=True)
            roaming = home / "AppData" / "Roaming"
            config = home / ".config"
            app_data = home / "Library" / "Application Support"
            if os.name == "nt":
                app_data = roaming
            elif sys.platform.startswith("linux"):
                app_data = config
            orca = app_data / "orca" / "agy-sessions"
            with mock.patch.object(USAGE, "HOME", str(home)), \
                    mock.patch.object(USAGE, "APPDATA", str(roaming)), \
                    mock.patch.object(USAGE, "GEMINI_DIR", str(native)), \
                    mock.patch.object(USAGE, "GEMINI_DIRS", []), \
                    mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(config), "TOKEI_GEMINI_DIR": ""}), \
                    mock.patch.object(USAGE, "_LEDGER_FILE", str(home / "ledger.json")), \
                    mock.patch.object(USAGE, "_ANTIGRAVITY_QUOTA_USAGE_FILE", str(home / "cycles.json")):
                cache = {}
                bounds = USAGE.range_bounds()
                stamp = int(bounds["today"].timestamp())
                self.assertEqual(USAGE.scan_gemini(bounds, cache)["ranges"]["today"]["in"], 0)
                first = orca / "first" / "conversations" / "session.db"
                self._write_db([self._step(stamp, inp=140, cached=0)], path=first, cascade_id="first")
                shutil.copy2(first, native / "renamed.db")
                second = orca / "second" / "conversations" / "session.db"
                self._write_db([self._step(stamp, inp=230, cached=0)], path=second, cascade_id="second")
                self._write_db([self._step(stamp)], path=orca / "second" / "unrelated.db")
                for _ in range(2):
                    today = USAGE.scan_gemini(bounds, cache)["ranges"]["today"]
                    self.assertEqual(today["in"], 370)
                    self.assertEqual(today["sessions"], {"first", "second"})

    def test_t3_home_override_is_discovered_on_the_next_scan(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            directory = home / "T3 data [测试]" / "userdata" / "providers" / "antigravity" \
                / "profile" / "antigravity-acp" / "conversations"
            with mock.patch.object(USAGE, "HOME", str(home)), \
                    mock.patch.object(USAGE, "GEMINI_DIR", str(home / ".gemini")), \
                    mock.patch.object(USAGE, "GEMINI_DIRS", []), \
                    mock.patch.dict(os.environ, {"T3CODE_HOME": str(home / "T3 data [测试]"),
                                                 "TOKEI_GEMINI_DIR": ""}):
                self.assertEqual(USAGE._gemini_session_files(), [])
                directory.mkdir(parents=True)
                db = directory / "profile.db"
                db.touch()
                (directory / "conversation_summaries.db").touch()
                (directory / "session-unrelated.jsonl").touch()
                (directory / "nested").mkdir()
                (directory / "nested" / "unrelated.db").touch()
                self.assertEqual(USAGE._gemini_session_files(), [str(db.resolve())])

    def test_t3_discovery_does_not_follow_links_outside_the_provider(self):
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            profiles = home / ".t3" / "userdata" / "providers" / "antigravity"
            conversations = profiles / "profile" / "antigravity-acp" / "conversations"
            conversations.mkdir(parents=True)
            real_db = conversations / "profile.db"
            real_db.touch()
            other_profile = home / "unrelated-profile"
            other_conversations = other_profile / "antigravity-acp" / "conversations"
            other_conversations.mkdir(parents=True)
            other_db = other_conversations / "unrelated.db"
            other_db.touch()
            try:
                (profiles / "linked-profile").symlink_to(other_profile, target_is_directory=True)
                (conversations / "linked.db").symlink_to(other_db)
            except OSError as error:
                self.skipTest(f"Symbolic links unavailable: {error}")
            with mock.patch.object(USAGE, "HOME", str(home)), \
                    mock.patch.object(USAGE, "GEMINI_DIR", str(home / ".gemini")), \
                    mock.patch.object(USAGE, "GEMINI_DIRS", []), \
                    mock.patch.dict(os.environ, {"T3CODE_HOME": "", "TOKEI_GEMINI_DIR": ""}):
                self.assertEqual(USAGE._gemini_session_files(), [str(real_db.resolve())])

    def test_current_antigravity_rows_use_referenced_step_timestamp(self):
        now_sec = int(datetime.now().astimezone().timestamp())
        tokens = (self._field(2, 0, 200) + self._field(3, 0, 50)
                  + self._field(5, 0, 800) + self._field(9, 0, 20))
        generation = self._field(19, 2, "gemini-3.7-flash") + self._field(4, 2, tokens)
        # Current Antigravity rows omit the old embedded timestamp. Field 2 is a
        # packed list of referenced step indexes; the step metadata owns the time.
        row = self._field(2, 2, self._varint(4) + self._varint(5)) \
            + self._field(1, 2, generation)
        step_metadata = self._field(1, 2, self._field(1, 0, now_sec))

        root = Path(tempfile.mkdtemp())
        self.addCleanup(lambda: shutil.rmtree(root, True))
        path = root / "current.db"
        conn = sqlite3.connect(path)
        conn.execute("CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER)")
        conn.execute("CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB)")
        conn.execute("INSERT INTO gen_metadata VALUES (0, ?, ?)", (row, len(row)))
        conn.execute("INSERT INTO steps VALUES (4, ?)", (step_metadata,))
        conn.execute("INSERT INTO steps VALUES (5, ?)", (step_metadata,))
        conn.commit()
        conn.close()

        parsed = USAGE._load_antigravity_db(str(path))

        self.assertIsNotNone(parsed)
        self.assertEqual(len(parsed["events"]), 1)
        event = parsed["events"][0]
        self.assertEqual(event["model"], "gemini-3.7-flash")
        self.assertEqual(event["tokens"]["input"], 1000)
        self.assertEqual(event["tokens"]["cached"], 800)
        self.assertEqual(event["timestamp"], datetime.fromtimestamp(
            now_sec, USAGE.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))

    def test_oversized_varint_is_rejected_instead_of_hanging(self):
        # 不封顶时 val 会长成百万位大整数,O(n²) 能把 30 秒一轮的采集器拖死。
        with self.assertRaises(ValueError):
            USAGE._decode_proto_varint(b"\xff" * 200_000, 0)

    def test_random_bytes_never_become_usage_events(self):
        random.seed(7)
        for _ in range(200):
            blob = bytes(random.getrandbits(8) for _ in range(64))
            self.assertIsNone(USAGE._antigravity_gen_step(blob))

    def test_one_bad_row_does_not_discard_the_whole_database(self):
        path = self._write_db([self._step(1780000000), self._step(10 ** 18)])
        parsed = USAGE._load_antigravity_db(path)
        self.assertIsNotNone(parsed)
        self.assertEqual(len(parsed["events"]), 1)

    def test_question_mark_in_path_cannot_override_read_only_mode(self):
        # f"file:{path}?mode=ro" 会被路径里的 ? 截断,mode 可被改成 rwc。
        # Windows 文件名不允许 ?，但同样需要转义 #、% 和空格。
        dirname = "proj # % mode=rwc&x=" if USAGE._IS_WINDOWS else "proj?mode=rwc&x="
        path = self._write_db([self._step(1780000000)], dirname=dirname)
        parsed = USAGE._load_antigravity_db(path)
        self.assertIsNotNone(parsed)
        self.assertEqual(len(parsed["events"]), 1)

    def test_db_cache_signature_covers_the_wal_file(self):
        path = self._write_db([self._step(1780000000)])
        conn = sqlite3.connect(path)
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("INSERT INTO gen_metadata VALUES (1, ?)", (self._step(1780000100),))
        conn.commit()

        isolate_ledger(self)
        old_dir, old_dirs = USAGE.GEMINI_DIR, USAGE.GEMINI_DIRS
        self.addCleanup(lambda: setattr(USAGE, "GEMINI_DIR", old_dir))
        self.addCleanup(lambda: setattr(USAGE, "GEMINI_DIRS", old_dirs))
        USAGE.GEMINI_DIR = os.path.dirname(path)
        USAGE.GEMINI_DIRS = [os.path.dirname(path)]
        cache = {"v": USAGE._SCAN_CACHE_VERSION}
        USAGE.scan_gemini(USAGE.range_bounds(), cache)
        conn.close()

        signature = cache["gemini"][os.path.realpath(path)]["sig"]
        # 新数据可能整段落在 -wal 里,签名不含它就等于「文件永远没变」→ 用量冻住。
        self.assertIn("-wal", signature)

    def _step_with_response(self, ts_sec, *, inp=100, out=10, cached=900, thoughts=5,
                            model="gemini-4-hydrogen", response_id=None, timing_ns=None):
        f = self._field
        tokens = (f(2, 0, inp) + f(3, 0, out + thoughts)
                  + f(5, 0, cached) + f(9, 0, thoughts) + f(10, 0, out))
        if response_id is not None:
            tokens += f(7, 2, response_id)
        record = (f(19, 2, model) + f(4, 2, tokens)
                  + f(9, 2, f(4, 2, f(1, 0, ts_sec))))
        if timing_ns is not None:
            def duration(nanoseconds):
                seconds, nanos = divmod(nanoseconds, 1_000_000_000)
                return f(1, 0, seconds) + f(2, 0, nanos)
            record += f(11, 2, duration(timing_ns[0])) + f(12, 2, duration(timing_ns[1]))
        return f(1, 2, record)

    def _model_usage(self, enum, identity, amounts=(100, 900, 10, 5), id_field=7):
        f = self._field
        inp, cached, reply, thinking = amounts
        return (f(1, 0, enum) + f(2, 0, inp) + f(5, 0, cached)
                + f(3, 0, reply + thinking) + f(9, 0, thinking) + f(10, 0, reply)
                + (f(id_field, 2, identity) if identity else b""))

    def _generation(self, stamp, enum, model, usage):
        f = self._field
        return f(1, 2, f(3, 0, enum) + f(19, 2, model) + f(4, 2, usage)
                 + f(9, 2, f(4, 2, f(1, 0, stamp))) + f(11, 2, f(1, 0, 1)) + f(12, 2, f(1, 0, 500)))

    def _add_steps(self, path, rows):
        conn = sqlite3.connect(path)
        try:
            conn.execute("CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, metadata BLOB, payload BLOB)")
            conn.executemany("INSERT INTO steps VALUES (?,?,?,?)", (
                (index, kind, metadata, b"private-fixture-payload")
                for index, (kind, metadata) in enumerate(rows)))
            conn.commit()
        finally:
            conn.close()

    def test_checkpoint_issue_200_totals_cache_upgrade_and_retention(self):
        isolate_ledger(self)
        f = self._field
        stamp = int(datetime.now().timestamp())
        model = "gemini-4-neon-control"

        def split(total, n):
            for i in range(n):
                yield [value // n + (i < value % n) for value in total]

        # Aggregate counts from #200, spread over bounded synthetic calls.
        base = (40_893_672, 362_272_561, 1_896_233, 1_625_773)
        missed = (4_427_416, 19_503_762, 380_395, 97_194)
        main = [self._generation(stamp, 1535, model, self._model_usage(1535, f"gen-{i}", amounts))
                for i, amounts in enumerate(split(base, 8))]
        path = self._write_db(main)
        when = f(1, 2, f(1, 0, stamp))
        steps = [(23, when + f(9, 2, self._model_usage(1535, f"private-fixture-{i}", amounts)))
                 for i, amounts in enumerate(split(missed, 42))]
        self._add_steps(path, steps)
        cache = {}
        bounds = USAGE.range_bounds()
        with mock.patch.object(USAGE, "_gemini_session_files", return_value=[path]):
            # Upgrade an old warm DB and a retained source with the same signature.
            old = USAGE._load_antigravity_db(path)
            old["events"] = old["events"][:8]
            old.pop("checkpoint_usage_checked", None)
            old.update(sig=USAGE._sqlite_signature(path), mtime=os.stat(path).st_mtime_ns,
                       v=USAGE._GEMINI_PARSE_VERSION)
            cache["gemini"] = {path: old}
            USAGE._remember_antigravity_quota_usage(cache["gemini"], scan_cache=cache)
            current = USAGE.scan_gemini(bounds, cache)["ranges"]["all"]
            self.assertEqual((current["in"] - current["cached"], current["cached"],
                              current["out"], current["thoughts"]), tuple(map(sum, zip(base, missed))))
            self.assertEqual(USAGE._gemini_token_total(current), 431_097_006)
            self.assertAlmostEqual(current["cost"], 253.22363745)
            self.assertEqual(USAGE._perf_summary(current["perf"])["n"], 8)
            self.assertNotIn("private-fixture", json.dumps(cache))
            retained = USAGE._remember_antigravity_quota_usage(cache["gemini"])
            self.assertEqual(len(retained), 50)
            with mock.patch.object(USAGE, "_load_antigravity_db", side_effect=AssertionError("warm DB read")):
                self.assertEqual(USAGE.scan_gemini(bounds, cache)["ranges"]["all"], current)
        with mock.patch.object(USAGE, "_gemini_session_files", return_value=[]):
            archived = USAGE.scan_gemini(bounds, cache)["ranges"]["all"]
            self.assertEqual(USAGE._gemini_token_total(archived), 431_097_006)
            self.assertAlmostEqual(archived["cost"], current["cost"])

    def test_checkpoint_retries_and_alias_ids_deduplicate_without_reading_other_step_types(self):
        f = self._field
        stamp = int(datetime.now().timestamp())
        when = f(8, 2, f(1, 0, stamp))
        gen = self._model_usage(0, "message") + f(11, 2, "response")
        path = self._write_db([self._generation(stamp, 1535, "gemini-4-neon-a", gen)])
        main = self._model_usage(1535, "unique", id_field=11)
        retry = self._model_usage(1535, "retry", id_field=12)
        self._add_steps(path, [
            (15, when + f(9, 2, self._model_usage(1535, "unrelated"))),
            (23, when + f(9, 2, self._model_usage(1535, "response"))),
            (23, when + f(9, 2, main) + f(28, 2, f(2, 2, main)) + f(28, 2, f(2, 2, retry))),
            (23, when + f(9, 2, retry)),
            (23, when + f(28, 2, f(2, 2, self._model_usage(1535, "only-in-retry")))),
            (23, f(9, 2, self._model_usage(1535, "no-time"))),
            (23, when + f(9, 2, self._model_usage(1535, "invalid", (100_000_001, 0, 0, 0)))),
        ])
        parsed = USAGE._load_antigravity_db(path)
        self.assertEqual(len(parsed["events"]), 4)
        self.assertEqual(len({event["response_key"] for event in parsed["events"]}), 4)
        self.assertEqual(sum(bool(e["timing"]) for e in parsed["events"]), 1)
        for event in parsed["events"]:
            self.assertEqual(USAGE._pricing_id(event["model"]), "google/gemini-4-neon")
            self.assertEqual(event["tokens"], {"input": 1000, "cached": 900, "output": 10, "thoughts": 5})

    def test_checkpoint_ambiguous_model_counts_tokens_without_guessing_price(self):
        f = self._field
        stamp = int(datetime.now().timestamp())
        path = self._write_db([
            self._generation(stamp, 5, name, self._model_usage(5, name))
            for name in ("gemini-4-neon", "claude-opus-5-5")])
        when = f(1, 2, f(1, 0, stamp))
        self._add_steps(path, [(23, when + f(9, 2, self._model_usage(enum, key)))
                               for enum, key in [(5, "conflicting"), (6, "absent")]])
        parsed = USAGE._load_antigravity_db(path)
        missing = [e for e in parsed["events"] if e["model"] == "unknown"]
        self.assertEqual(len(missing), 2)
        day, = USAGE._gemini_session_days(missing, USAGE.gemini_price).values()
        self.assertEqual(USAGE._gemini_token_total(day), 2030)
        self.assertEqual(day["cost"], 0)

    def test_checkpoint_forks_stay_unassigned_and_only_new_usage_enters_the_week(self):
        isolate_ledger(self)
        f = self._field
        now = int(datetime.now().timestamp())
        reset = now + 7 * 86400 - 3600
        key = "antigravity-gemini-weekly"
        quota = {"antigravity": {"available": True, "windows": [
            {"id": key, "used_pct": 2, "reset": reset, "usage_known": True}]}}
        anchors = {}
        USAGE._record_quota_anchor(anchors, key, reset, 2, now)
        cache = {}
        with tempfile.TemporaryDirectory() as tmp:
            roots = {label: str(Path(tmp, label)) for label in ("a", "b")}
            for i, root in enumerate(roots.values()):
                gen = self._generation(now - 7200, 9, "gemini-4-neon-a", self._model_usage(9, f"gen{i}"))
                path = self._write_db([gen], path=Path(root, "fork.db"), cascade_id=f"fork-{i}")
                self._add_steps(path, [(23, f(1, 2, f(1, 0, now - 1))
                                        + f(9, 2, self._model_usage(9, "shared", id_field=11 + i)))])
            with mock.patch.object(USAGE, "_tokei_config", return_value={"gemini_usage_profiles": roots}), \
                    mock.patch.object(USAGE, "_gemini_app_databases", return_value=[]):
                scanned = USAGE.scan_gemini(USAGE.range_bounds(), cache)
            by_profile = {p["label"]: p["tokens"]["all"] for p in scanned["profiles"]}
            self.assertEqual(by_profile, {"a": 1015, "b": 1015, None: 1015})
            cycle, = USAGE._quota_antigravity_cycles(quota, cache, anchors, now)
            self.assertEqual(cycle["tokens"], 1015)
            self.assertAlmostEqual(cycle["cost"], 0.0007)
            self.assertTrue(cycle["projection_available"])
            quota["antigravity"]["mixed_since"] = now
            quota["antigravity"]["accounts"] = [{"account_id": "a"}, {"account_id": "b"}]
            self.assertEqual(USAGE._quota_antigravity_cycles(quota, cache, anchors, now), [])

    def test_checkpoint_no_id_fallback_does_not_duplicate_retry_or_shift_old_event_ids(self):
        f = self._field
        stamp = int(datetime.now().timestamp())
        empty = self._generation(stamp, 8, "gemini-4-neon", self._model_usage(8, None, (0, 0, 0, 0)))
        path = self._write_db([empty + self._generation(
            stamp, 8, "gemini-4-neon", self._model_usage(8, None))])
        usage = self._model_usage(8, None)
        self._add_steps(path, [(23, f(1, 2, f(1, 0, stamp)) + f(9, 2, usage) + f(28, 2, f(2, 2, usage)))])
        parsed = USAGE._load_antigravity_db(path)
        live = [e for e in parsed["events"] if e["tokens"]["input"]]
        self.assertEqual(len(live), 2)
        self.assertEqual(live[0]["id"], "conv.db:0:1")
        self.assertNotIn("response_key", live[1])


    def test_checkpoint_large_generator_skips_unused_blob_and_bounded_malformed_row(self):
        stamp = int(datetime.now().timestamp())
        large = self._field(30, 2, b"x" * (9 * 1024 * 1024))
        path = self._write_db([large + self._step(stamp), b"\x08\x00" * 100_000])
        event, = USAGE._load_antigravity_db(path)["events"]
        self.assertEqual(event["tokens"]["input"], 1000)
        self.assertLess(len(json.dumps(event)), 512)


    def test_forked_antigravity_dbs_deduplicate_by_response_id_across_deletes_and_profiles(self):
        import hashlib
        isolate_ledger(self)
        now = datetime.now().astimezone().replace(microsecond=0)
        stamp = int(now.timestamp())
        timing = (1_000_000_000, 1_000_000_000)
        shared0 = self._step_with_response(stamp, inp=100, cached=0, out=100, thoughts=0,
                                           response_id="resp-shared-0", timing_ns=timing)
        shared1 = self._step_with_response(stamp + 1, inp=200, cached=100, out=100, thoughts=0,
                                           response_id="resp-shared-1", timing_ns=timing)
        parent_tail = self._step_with_response(stamp + 2, inp=50, cached=0, out=100, thoughts=0,
                                               response_id="resp-parent-2", timing_ns=timing)
        child1_tail = self._step_with_response(stamp + 3, inp=70, cached=0, out=100, thoughts=0,
                                               response_id="resp-child1-2", timing_ns=timing)
        child2_tail = self._step_with_response(stamp + 4, inp=80, cached=0, out=100, thoughts=0,
                                               response_id="resp-child2-2", timing_ns=timing)
        child3_tail = self._step_with_response(stamp + 5, inp=90, cached=0, out=100, thoughts=0,
                                               response_id="resp-child3-2", timing_ns=timing)
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            profile_a = home / "profile-a"
            profile_b = home / "profile-b"
            parent_db = self._write_db([shared0, shared1, parent_tail],
                                       path=profile_a / "parent.db", cascade_id="parent")
            self._write_db([shared0, shared1, child1_tail],
                           path=profile_b / "child1.db", cascade_id="child-1")
            self._write_db([shared0, shared1, child2_tail],
                           path=profile_b / "child2.db", cascade_id="child-2")
            config = {"gemini_usage_profiles": {"a": str(profile_a), "b": str(profile_b)}}
            with mock.patch.object(USAGE, "_LEDGER_FILE", str(home / "ledger.json")), \
                    mock.patch.object(USAGE, "_LEDGER_TODAY_FLUSH_INTERVAL", 0), \
                    mock.patch.object(USAGE, "_ANTIGRAVITY_QUOTA_USAGE_FILE", str(home / "ag.json")), \
                    mock.patch.object(USAGE, "_tokei_config", return_value=config), \
                    mock.patch.object(USAGE, "GEMINI_DIR", str(home)), \
                    mock.patch.object(USAGE, "GEMINI_DIRS", [str(profile_a), str(profile_b)]), \
                    mock.patch.object(USAGE, "_gemini_app_databases", return_value=[]):
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                bounds = USAGE.range_bounds()
                first = USAGE.scan_gemini(bounds, cache)
                today = first["ranges"]["today"]
                # Input includes cached: 100 + 300 + 50 + 70 + 80 = 600; 5 unique outputs of 100 = 500
                self.assertEqual((today["in"], today["cached"], today["out"], today["thoughts"]),
                                 (600, 100, 500, 0))
                self.assertEqual(USAGE._perf_summary(today["perf"])["n"], 5)
                profile_tokens = {row["label"]: row["tokens"]["today"] for row in first["profiles"]}
                # Shared events appear in both profiles so they stay unassigned (200 + 400 = 600).
                self.assertEqual(profile_tokens, {"a": 150, "b": 350, None: 600})
                USAGE.ledger_flush()

                self.assertNotIn("resp-shared-0", json.dumps(cache))
                # Warm refresh must not touch individual responses or reread the retained store.
                with mock.patch.object(USAGE, "_antigravity_live_summary", side_effect=AssertionError("rescanned events")), \
                        mock.patch.object(USAGE, "_load_antigravity_db", side_effect=AssertionError("reparsed DB")), \
                        mock.patch.object(USAGE.json, "load", side_effect=AssertionError("reread retained store")):
                    warm = USAGE.scan_gemini(bounds, cache)
                self.assertEqual(warm["ranges"]["today"]["in"], 600)
                self.assertEqual(USAGE._perf_summary(warm["ranges"]["today"]["perf"])["n"], 5)

                self.assertEqual(warm["profiles"], first["profiles"])
                config["gemini_usage_profiles"] = {"alpha": str(profile_a), "beta": str(profile_b)}
                switched = USAGE.scan_gemini(bounds, cache)
                self.assertEqual({r["label"]: r["tokens"]["today"] for r in switched["profiles"]},
                                 {"alpha": 150, "beta": 350, None: 600})

                # Deleting parent DB and adding another fork must neither double count nor lose parent_tail.
                Path(parent_db).unlink()
                self._write_db([shared0, shared1, child3_tail],
                               path=profile_b / "child3.db", cascade_id="child-3")
                USAGE._LEDGER_CACHE["data"] = None
                after = USAGE.scan_gemini(bounds, {})
                today_after = after["ranges"]["today"]
                self.assertEqual((today_after["in"], today_after["cached"], today_after["out"]),
                                 (690, 100, 600))
                # Only the reserved Antigravity source should exist, never per-cascade sources.
                ledger_day = USAGE._load_ledger()["tools"]["gemini"][now.date().isoformat()]
                self.assertEqual(set(ledger_day["_sources"]), {USAGE._ANTIGRAVITY_LEDGER_SOURCE_ID})
                self.assertNotIn(hashlib.sha256(b"child-1").hexdigest(), ledger_day["_sources"])

    def test_migration_keeps_uncovered_days_and_does_not_replace_partial_reads(self):
        isolate_ledger(self)
        source = "1" * 64
        day = {"in": 173}
        stored = USAGE._load_ledger()["tools"]["gemini"] = {
            key: {"in": 173, "_sources": {source: day}}
            for key in ("2026-01-04", "2026-01-05")}
        for failed, amount in ((True, 201), (False, 99)):
            new = {"2026-01-05": {"in": amount}}
            USAGE._antigravity_migrate_days({source[:32]}, new, failed)
            self.assertFalse(new)
            self.assertEqual(stored["2026-01-05"]["in"], 173)
        USAGE._antigravity_migrate_days({source[:32]}, {"2026-01-05": day}, False)
        self.assertEqual(stored["2026-01-04"]["in"], 173)

    def test_older_db_events_still_count_in_all_time_after_retention_cutoff(self):
        isolate_ledger(self)
        stamp = int(datetime.now().timestamp()) - 380 * 86400
        with tempfile.TemporaryDirectory() as temp:
            row = self._step_with_response(stamp, cached=0, response_id="shared")
            for sid in ("one", "two"):
                self._write_db([row], path=Path(temp) / (sid + ".db"), cascade_id=sid)
            with mock.patch.object(USAGE, "_gemini_session_files",
                                   return_value=[str(p) for p in Path(temp).glob("*.db")]):
                result = USAGE.scan_gemini(USAGE.range_bounds(), {})
                self.assertEqual(sum(d["in"] for d in result["days"].values()), 100)
                self.assertFalse(USAGE._remember_antigravity_quota_usage({}))

    def test_upgrade_migrates_v1_quota_store_and_strips_old_per_sid_ledger_sources(self):
        import hashlib
        isolate_ledger(self)
        now = datetime.now().astimezone().replace(microsecond=0)
        stamp = int(now.timestamp())
        dk = now.date().isoformat()
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            db_dir = home / "db"
            cli_dir = home / "cli"
            cli_dir.mkdir()
            shared = self._step_with_response(stamp, inp=100, cached=0, out=10, thoughts=0,
                                              response_id="resp-shared")
            child_new = self._step_with_response(stamp + 1, inp=50, cached=0, out=5, thoughts=0,
                                                 response_id="resp-child")
            self._write_db([shared], path=db_dir / "parent.db", cascade_id="parent")
            self._write_db([shared, child_new], path=db_dir / "child.db", cascade_id="child")
            (cli_dir / "session-cli.json").write_text(json.dumps({
                "sessionId": "cli-1",
                "messages": [gemini_message("m1", 25, now.isoformat())],
            }))

            def sid_hash(sid):
                return hashlib.sha256(sid.encode()).hexdigest()

            def old_id(sid, idx):
                # Exact key used by the released v1 event store.
                return sid_hash(f"{sid}:{sid}.db:{idx}:0")[:32]

            v1_store = {
                "version": 1,
                "sources": {
                    sid_hash("parent")[:32]: {"sig": "p", "updated": "", "mtime": 1},
                    sid_hash("child")[:32]: {"sig": "c", "updated": "", "mtime": 2},
                    sid_hash("other")[:32]: {"sig": "o", "updated": "", "mtime": 3},
                    sid_hash("deleted-only")[:32]: {"sig": "do", "updated": "", "mtime": 4},
                },
                "events": {
                    old_id("parent", 0): [stamp, "gemini-4-hydrogen", 100, 10, 0, 0],
                    old_id("child", 0): [stamp, "gemini-4-hydrogen", 100, 10, 0, 0],
                    old_id("child", 1): [stamp + 1, "gemini-4-hydrogen", 50, 5, 0, 0],
                    old_id("deleted-only", 0): [stamp + 2, "gemini-4-hydrogen", 300, 20, 0, 0],
                },
            }
            store_path = home / "antigravity_quota_usage.json"
            store_path.write_text(json.dumps(v1_store))

            old_db_day = {"in": 100, "out": 10, "cached": 0, "thoughts": 0, "cost": 1.0,
                          "_ledger_version": 3, "_role_pricing_version": 2}
            cli_day = {"in": 25, "out": 10, "cached": 5, "thoughts": 2, "cost": 0.01,
                       "_ledger_version": 3, "_role_pricing_version": 2}
            zero_legacy = {"in": 0, "out": 0, "cached": 0, "thoughts": 0, "cost": 1e-12,
                           "_ledger_version": 3, "_role_pricing_version": 2}
            ledger_path = home / "ledger.json"
            initial_ledger = {
                "v": USAGE._LEDGER_VERSION,
                "tools": {
                    "gemini": {
                        dk: {
                            "in": 325, "out": 40, "cached": 5, "thoughts": 2, "cost": 3.01,
                            "_ledger_version": 3, "_role_pricing_version": 2,
                            "_sources": {
                                sid_hash("parent"): dict(old_db_day),
                                sid_hash("child"): dict(old_db_day),
                                sid_hash("deleted-only"): dict(old_db_day),
                                sid_hash("cli-1"): dict(cli_day),
                                "legacy": zero_legacy,
                            },
                        }
                    }
                },
            }
            ledger_path.write_text(json.dumps(initial_ledger))
            USAGE._LEDGER_CACHE.update({"data": None, "dirty": False})

            with mock.patch.object(USAGE, "_LEDGER_FILE", str(ledger_path)), \
                    mock.patch.object(USAGE, "_LEDGER_TODAY_FLUSH_INTERVAL", 0), \
                    mock.patch.object(USAGE, "_load_ledger_from_disk", wraps=USAGE._load_ledger_from_disk), \
                    mock.patch.object(USAGE, "_ANTIGRAVITY_QUOTA_USAGE_FILE", str(store_path)), \
                    mock.patch.object(USAGE, "GEMINI_DIR", str(home)), \
                    mock.patch.object(USAGE, "GEMINI_DIRS", [str(db_dir), str(cli_dir)]), \
                    mock.patch.object(USAGE, "_gemini_app_databases", return_value=[]):
                # Read from real temp ledger.json instead of isolate_ledger's stub.
                with mock.patch.object(USAGE, "_load_ledger_from_disk",
                                       side_effect=lambda: json.loads(ledger_path.read_text())):
                    result = USAGE.scan_gemini(USAGE.range_bounds(), {"v": USAGE._SCAN_CACHE_VERSION})
                    USAGE.ledger_flush()

            saved_store = json.loads(store_path.read_text())
            self.assertEqual(saved_store["version"], USAGE._ANTIGRAVITY_QUOTA_USAGE_VERSION)
            # Only 3 unique DB events survive: shared (100), child_new (50), deleted-only (300).
            self.assertEqual(sorted(row[2] for row in saved_store["events"].values()), [50, 100, 300])
            # Total today = 450 DB + 25 CLI = 475 input, 35 DB + 10 CLI = 45 output.
            today = result["ranges"]["today"]
            self.assertEqual((today["in"], today["out"], today["cached"], today["thoughts"]),
                             (475, 45, 5, 2))
            flushed_ledger = json.loads(ledger_path.read_text())
            self.assertEqual(flushed_ledger["gemini_antigravity_dedup_schema"],
                             USAGE._ANTIGRAVITY_DEDUP_LEDGER_SCHEMA)
            sources = flushed_ledger["tools"]["gemini"][dk]["_sources"]
            self.assertEqual(set(sources), {USAGE._ANTIGRAVITY_LEDGER_SOURCE_ID, sid_hash("cli-1")})
            self.assertEqual(flushed_ledger["tools"]["gemini"][dk]["in"], 475)


if __name__ == "__main__":
    unittest.main()
