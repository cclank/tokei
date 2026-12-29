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
            ([self.gateway_record(model="grok-4.7"), self.gateway_record(model="glm-5.2")], 0),
            ([self.gateway_record(model="grok-4.7", out=21)], 1),
            ([self.gateway_record(model="grok-4.7", cache_read=31)], 1),
        ]
        for records, expected_pending in cases:
            with self.subTest(records=records):
                self.gateway.unlink(missing_ok=True)
                self.write_gateway(*records)
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                result = self.scan(cache)
                self.assertEqual(set(result["models"]), {"group/smart-split"})
                self.assertEqual(result["cost"], 0.0)
                entry = next(iter(cache["zcode"].values()))
                self.assertEqual(len(entry["routes"]), expected_pending)
                with mock.patch.object(USAGE, "_magpie_scan_records",
                                       side_effect=AssertionError("unchanged gateway must not be re-read")):
                    self.assertEqual(self.scan(cache), result)
                if expected_pending == 0:
                    # 明确冲突的行不再因后续追加单条记录被翻案成唯一模型
                    self.write_gateway(self.gateway_record(model="grok-4.7"), append=True)
                    self.assertEqual(set(self.scan(cache)["models"]), {"group/smart-split"})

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

    def insert_row(self, row_id, model="group/smart-split", session="sess_abc",
                   inp=200, out=40, cr=60, offset_ms=5000):
        connection = sqlite3.connect(self.db)
        connection.execute(
            "INSERT INTO model_usage VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (row_id, session, model, inp, out, 0, 0, cr,
             self.started + offset_ms, self.completed + offset_ms),
        )
        connection.commit()
        connection.close()

    def test_staggered_gateway_records_keep_previously_resolved_rows(self):
        self.insert_row("req-2", inp=200, out=40, cr=60, offset_ms=4000)
        self.write_gateway(self.gateway_record(model="grok-4.7", out=20, cache_read=30))
        first = self.scan()
        self.assertEqual(set(first["models"]), {"x-ai/grok-4.7", "group/smart-split"})
        self.write_gateway(
            self.gateway_record(model="glm-5.2", out=40, cache_read=60, at=self.started + 4000),
            append=True,
        )
        second = self.scan()
        self.assertEqual(set(second["models"]), {"x-ai/grok-4.7", "z-ai/glm-5.2"})
        self.assertEqual((second["in"], second["out"], second["cr"]), (210, 60, 90))
        entry = next(iter(self.cache["zcode"].values()))
        self.assertEqual(entry["routes"], [])
        self.assertCountEqual(entry["resolved"].values(), ["x-ai/grok-4.7", "z-ai/glm-5.2"])
        self.assertNotIn("req-1", entry["resolved"])

    def test_overlapping_calls_cannot_share_one_gateway_answer(self):
        self.insert_row("req-2", out=20, cr=30, offset_ms=500)
        self.write_gateway(self.gateway_record())
        result = self.scan()
        self.assertEqual(set(result["models"]), {"group/smart-split"})
        self.assertEqual((result["in"], result["out"], result["cr"]), (240, 40, 60))
        self.assertEqual(result["cost"], 0)

    def test_recycled_row_id_cannot_inherit_model(self):
        self.write_gateway(self.gateway_record())
        self.assertEqual(set(self.scan()["models"]), {"x-ai/grok-4.7"})
        with sqlite3.connect(self.db) as db:
            db.execute("UPDATE model_usage SET session_id='sess_other_account'")
        db.close()
        self.assertEqual(set(self.scan()["models"]), {"group/smart-split"})

    def test_incomplete_or_unrelated_answers_do_not_identify_a_call(self):
        good = self.gateway_record()
        self.write_gateway(dict(good, agent="pi"), dict(good, req=[]),
                           dict(good, out=float("inf")), dict(good, session=[], native_session=None))
        self.assertEqual(set(self.scan()["models"]), {"group/smart-split"})

    def test_db_update_after_gateway_rotation_preserves_confirmed_rows(self):
        self.write_gateway(self.gateway_record(model="grok-4.7"))
        first = self.scan()
        self.assertEqual(set(first["models"]), {"x-ai/grok-4.7"})
        # 网关日志轮转清空 req-1，随后 ZCode 写入一条新记录触发 DB 重扫
        self.write_gateway(self.gateway_record(model="glm-5.2", out=40, cache_read=60, at=self.started + 4000))
        self.insert_row("req-2", inp=200, out=40, cr=60, offset_ms=4000)
        second = self.scan()
        self.assertEqual(set(second["models"]), {"x-ai/grok-4.7", "z-ai/glm-5.2"})

    def test_unresolved_family_named_group_stays_unrecognized_and_zero_cost_after_recalc(self):
        connection = sqlite3.connect(self.db)
        connection.execute("UPDATE model_usage SET model_id = ? WHERE id = ?",
                           ("group/auto-glm-5-4", "req-1"))
        connection.commit()
        connection.close()
        self.assertEqual(USAGE._known_id_or_raw("group/auto-glm-5-4"), "group/auto-glm-5-4")
        self.assertEqual(USAGE._known_id_or_raw("group/opus-mix"), "group/opus-mix")
        self.assertEqual(USAGE._known_id_or_raw("group/gemini-fast"), "group/gemini-fast")
        scanned = USAGE.scan_zcode(USAGE.range_bounds(), self.cache)
        all_range = scanned["ranges"]["all"]
        self.assertEqual(set(all_range["models"]), {"group/auto-glm-5-4"})
        self.assertEqual(all_range["cost"], 0.0)
        formatted = {"zcode": {"ranges": {
            k: {"models": USAGE._format_token_models(v["models"]), "cost": v["cost"]}
            for k, v in scanned["ranges"].items()
        }}}
        USAGE._recalc_costs(formatted)
        row = formatted["zcode"]["ranges"]["all"]["models"][0]
        self.assertEqual(row["model_id"], "group/auto-glm-5-4")
        self.assertEqual(row["name"], "路由模型未识别")
        self.assertEqual(row["cost"], 0.0)
        self.assertEqual(formatted["zcode"]["ranges"]["all"]["cost"], 0.0)

    def test_failed_gateway_records_are_ignored_and_open_oserror_does_not_fail(self):
        failed = self.gateway_record(model="glm-5.2")
        failed["status"] = 503
        failed["handed_on"] = True
        failed["err"] = "upstream unavailable"
        self.write_gateway(failed, self.gateway_record(model="grok-4.7"))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"x-ai/grok-4.7"})
        # 网关文件 open 失败时不中断 scan_zcode
        cache = {"v": USAGE._SCAN_CACHE_VERSION}
        real_open = USAGE.os.open

        def fail_gateway_open(path, *args, **kwargs):
            if path == str(self.gateway):
                raise FileNotFoundError("rotated away")
            return real_open(path, *args, **kwargs)

        with mock.patch.object(USAGE.os, "open", side_effect=fail_gateway_open):
            fallback = self.scan(cache)
        self.assertEqual(set(fallback["models"]), {"group/smart-split"})
        self.assertEqual(fallback["cost"], 0.0)


if __name__ == "__main__":
    unittest.main()
