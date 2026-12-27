import json
import sqlite3
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class ZCodeMagpieTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.db = self.root / "zcode.sqlite"
        self.gateway = self.root / "usage.jsonl"
        self.cache = {"v": USAGE._SCAN_CACHE_VERSION}
        self.started = int(datetime.now().astimezone().replace(microsecond=0).timestamp() * 1000)
        self.completed = self.started + 2000
        connection = sqlite3.connect(self.db)
        connection.execute("""
            CREATE TABLE model_usage (
                id TEXT PRIMARY KEY, session_id TEXT, model_id TEXT,
                input_tokens INTEGER, output_tokens INTEGER, reasoning_tokens INTEGER,
                cache_creation_input_tokens INTEGER, cache_read_input_tokens INTEGER,
                started_at INTEGER, completed_at INTEGER
            )
        """)
        connection.execute(
            "INSERT INTO model_usage VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            ("req-1", "sess_abc", "group/smart-split", 100, 20, 0, 0, 30,
             self.started, self.completed),
        )
        connection.commit()
        connection.close()
        for attribute, value in (
            ("ZCODE_DB", str(self.db)),
            ("_SCAN_CACHE_FILE", str(self.root / "scan-cache.json")),
            ("_LEDGER_FILE", str(self.root / "ledger.json")),
            ("_MAGPIE_USAGE_FILE", str(self.gateway)),
        ):
            patcher = mock.patch.object(USAGE, attribute, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def gateway_record(self, model="grok-4.7", session="abc", group="group/smart-split",
                       out=20, cache_read=30, at=None):
        return {"agent": "zcode", "req": group, "served": model, "model": model + "@500k",
                "native_session": session, "session": session,
                "t": datetime.fromtimestamp((at or self.started) / 1000).astimezone().isoformat(),
                "in": 100, "out": out, "cache_read": cache_read, "status": 200}

    def write_gateway(self, *records, append=False):
        with open(self.gateway, "a" if append else "w", encoding="utf-8") as handle:
            for record in records:
                handle.write(json.dumps(record) + "\n")

    def scan(self, cache=None, key="all"):
        return USAGE.scan_zcode(USAGE.range_bounds(),
                                self.cache if cache is None else cache)["ranges"][key]

    def expected_cost(self, model, inp, out, cr, cw=0):
        price = USAGE._raw_price(USAGE._pricing_id(model))
        return (inp * price["in"] + out * price["out"]
                + cr * price["cache_read"] + cw * price["cache_write"]) / 1_000_000

    def test_route_row_matched_to_gateway_model_and_priced(self):
        self.write_gateway(self.gateway_record(model="grok-4.7"))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"x-ai/grok-4.7"})
        # fresh_input = input 100 - cache_read 30, 输出 20，全部按真实模型计价
        self.assertAlmostEqual(result["cost"], self.expected_cost("x-ai/grok-4.7", 70, 20, 30),
                               places=12)
        self.assertEqual((result["in"], result["out"], result["cr"], result["cw"], result["reason"]),
                         (70, 20, 30, 0, 0))
        entry = next(iter(self.cache["zcode"].values()))
        self.assertEqual(entry["routes"], [])
        self.assertTrue(entry.get("route_log_sig"))
        with mock.patch.object(USAGE, "_scan_zcode_database",
                               side_effect=AssertionError("ZCode database was rescanned")):
            self.assertEqual(self.scan(), result)

    def test_ambiguous_or_mismatched_gateway_records_do_not_guess(self):
        cases = [
            [self.gateway_record(model="grok-4.7"), self.gateway_record(model="glm-5.2")],
            [self.gateway_record(model="grok-4.7", out=21)],
            [self.gateway_record(model="grok-4.7", cache_read=31)],
        ]
        for records in cases:
            with self.subTest(records=records):
                self.gateway.unlink(missing_ok=True)
                self.write_gateway(*records)
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                result = self.scan(cache)
                self.assertEqual(set(result["models"]), {"group/smart-split"})
                self.assertEqual(result["cost"], 0.0)
                entry = next(iter(cache["zcode"].values()))
                self.assertEqual(len(entry["routes"]), 1)
                with mock.patch.object(USAGE, "_magpie_scan_records",
                                       side_effect=AssertionError("unchanged gateway must not be re-read")):
                    self.assertEqual(self.scan(cache), result)

    def test_session_and_time_window_are_required(self):
        outside = self.started - 2 * USAGE._ZCODE_ROUTE_WINDOW_MS
        cases = [
            [self.gateway_record(model="grok-4.7", session="other")],
            [self.gateway_record(model="grok-4.7", at=outside)],
        ]
        for records in cases:
            with self.subTest(records=records):
                self.write_gateway(*records)
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                result = self.scan(cache)
                self.assertEqual(set(result["models"]), {"group/smart-split"})
                self.assertEqual(result["cost"], 0.0)

    def test_late_gateway_record_resolves_cached_zcode_without_db_rescan_on_warm_scans(self):
        self.write_gateway(self.gateway_record(model="glm-5.2", session="other"))
        first = self.scan()
        self.assertEqual(set(first["models"]), {"group/smart-split"})
        self.assertEqual(first["cost"], 0.0)
        with mock.patch.object(USAGE, "_scan_zcode_database",
                               side_effect=AssertionError("ZCode database was rescanned")):
            self.assertEqual(self.scan(), first)
        self.write_gateway(self.gateway_record(model="grok-4.7"), append=True)
        second = self.scan()
        self.assertEqual(set(second["models"]), {"x-ai/grok-4.7"})
        self.assertAlmostEqual(second["cost"], self.expected_cost("x-ai/grok-4.7", 70, 20, 30),
                               places=12)
        self.assertEqual((second["in"], second["out"], second["cr"]), (70, 20, 30))
        with mock.patch.object(USAGE, "_scan_zcode_database",
                               side_effect=AssertionError("ZCode database was rescanned")):
            self.assertEqual(self.scan(), second)
        USAGE._LEDGER_CACHE["urgent"] = True  # 绕过仅今天变化时的 10 分钟落盘节流
        USAGE.ledger_flush()
        ledger = json.loads((self.root / "ledger.json").read_text(encoding="utf-8"))
        day = next(iter(ledger["tools"]["zcode"].values()))
        self.assertEqual(set(day["models"]), {"x-ai/grok-4.7"})
        self.assertEqual((day["in"], day["out"], day["cr"]), (70, 20, 30))


if __name__ == "__main__":
    unittest.main()
