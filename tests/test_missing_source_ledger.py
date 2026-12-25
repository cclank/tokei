"""An absent log root must not make a retained day disappear from yearly counters."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE as U


class MissingSourceLedgerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        missing = str(self.root / "gone")
        self.bounds = U.range_bounds()
        self.day = self.bounds["today"].date().isoformat()
        self.cache = {"v": U._SCAN_CACHE_VERSION}
        self.store = {"tools": {}, "v": U._LEDGER_VERSION}
        self.file = self.root / "ledger.json"
        self.config = self.root / "config.json"
        patch = mock.patch.multiple(
            U, _USER_DIR=str(self.root), _LEDGER_FILE=str(self.file),
            _LEDGER_CACHE={"data": None, "dirty": False, "urgent": False},
            CLAUDE_DIR=missing, DEEPSEEK_HARNESS_DIR=missing, DEEPSEEK_HARNESS_RAW_DIR=missing,
            ZCODE_DB=missing, QWEN_CODE_USAGE=missing, _qwen_token_usage_files=lambda: [],
            _hermes_db_paths=lambda: [], _pi_session_dirs=lambda: [],
            _opencode_db_paths=lambda: [], _opencode_json_dirs=lambda: [],
            _devin_cli_db_path=lambda: None, _minimax_db_path=lambda: None,
            _mimocode_db_paths=lambda: [], _qoder_ide_db_path=lambda: None,
        )
        patch.start()
        self.addCleanup(patch.stop)

    def seed(self, **rows):
        self.store["tools"] = {tool: {self.day: row} for tool, row in rows.items()}
        self.file.write_text(json.dumps(self.store), encoding="utf-8")
        U._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)

    def test_archived_only_year_agrees_with_daily_sum_and_receipt(self):
        # Four sources on one date. No current files or session IDs are required.
        self.seed(qwencode={"in": 190, "cr": 20},
                  pi={"in": 100, "out": 20, "cr": 30, "cw": 4, "reason": 5},
                  zcode={"in": 60, "out": 15, "cr": 30, "cw": 10, "reason": 5},
                  mimocode={"in": 40, "out": 8, "cr": 10, "cw": 5, "reason": 2})
        for _ in range(2):
            total = 0
            for tool in self.store["tools"]:
                sample = getattr(U, "scan_" + tool)(self.bounds, self.cache)["ranges"]
                total += U.token_total(sample["year"])
                self.assertEqual(U.token_total(sample["yesterday"]), 0)
                self.assertFalse(sample["today"]["sessions"])
            daily = U.build_daily_costs("1d", refresh=False, _cache=self.cache)
            wrapped = U.build_wrapped("1d", refresh=False, _cache=self.cache)
            self.assertEqual((total, sum(d["tokens"] for d in daily["daily"]),
                              wrapped["total_tokens"]), (554, 554, 554))
            U._LEDGER_CACHE["data"] = None

    def test_database_removal_preserves_session_ids_models_and_cost_once(self):
        for tool in ("opencode", "zcode", "mimocode", "devin", "minimax"):
            with self.subTest(tool=tool):
                row = {"in": 100, "out": 40, "cost": 1.25, "sessions": ["one"],
                       "models": {"example": {"in": 100, "out": 40, "cost": 1.25}}}
                self.seed(**{tool: row})
                self.cache[tool] = {"stale": {"days": {self.day: row}}}
                for _ in range(2):
                    ranges = getattr(U, "scan_" + tool)(self.bounds, self.cache)["ranges"]
                    self.assertEqual(self.cache[tool], {})
                    for key in ("today", "year", "all"):
                        bucket = ranges[key]
                        self.assertEqual(U.token_total(bucket), 140)
                        self.assertEqual(bucket["cost"], 1.25)
                        self.assertEqual(bucket["models"]["example"]["out"], 40)
                        self.assertEqual(bucket["sessions"], {"one"})
                    self.assertEqual(U.token_total(ranges["yesterday"]), 0)

    def test_missing_directories_preserve_usage_without_inventing_a_live_session(self):
        self.seed(claude={"in": 100, "out": 3, "cr": 8, "cw": 2, "cost": 1.5},
                  deepseek_harness={"in": 8, "out": 5, "cost_cny": 0.4},
                  hermes={"in": 20, "out": 10, "sessions": 1})
        for _ in range(2):
            claude = U.scan_claude(self.bounds, self.cache)
            self.assertEqual(U.token_total(claude["ranges"]["year"]), 113)
            self.assertEqual(claude["ranges"]["all"]["cost"], 1.5)
            self.assertFalse(claude["ranges"]["today"]["sessions"])
            self.assertEqual(claude["cur"]["name"], "-")
            ds = U.scan_deepseek_harness(self.bounds, self.cache)["ranges"]["today"]
            self.assertEqual(U.token_total(ds), 13)
            self.assertEqual(ds["cost_cny"], 0.4)
            hermes = U.scan_hermes(self.bounds, self.cache)["ranges"]["today"]
            self.assertEqual((U.token_total(hermes), hermes["sessions"]), (30, 1))

    def test_missing_claude_root_then_restored_file_is_not_counted_twice(self):
        from test_claude_side_usage import assistant

        log = Path(U.CLAUDE_DIR) / "project" / "one.jsonl"
        row = assistant("one", self.bounds["today"].replace(hour=12), inp=40, out=5) + "\n"
        for _ in range(2):
            log.parent.mkdir(parents=True)
            log.write_text(row, encoding="utf-8")
            live = U.scan_claude(self.bounds, self.cache)
            self.assertEqual(U.token_total(live["ranges"]["year"]), 45)
            self.assertEqual(len(live["ranges"]["today"]["sessions"]), 1)
            log.unlink()
            log.parent.rmdir()
            log.parent.parent.rmdir()
            kept = U.scan_claude(self.bounds, self.cache)
            self.assertEqual(U.token_total(kept["ranges"]["year"]), 45)
            self.assertFalse(kept["ranges"]["today"]["sessions"])
            self.assertFalse(self.cache.get("_claude_quota_view"))
            self.cache.pop("_dirty", None)
            U.scan_claude(self.bounds, self.cache)
            self.assertFalse(self.cache.get("_dirty"))

    def test_qoder_ide_recovery_requires_explicit_enablement(self):
        self.seed(qoder_ide={"in": 1000, "out": 100, "cached": 400,
                             "session_ids": ["one"], "calls": 1})
        with mock.patch.object(U, "_load_ledger", side_effect=AssertionError("disabled")):
            self.assertEqual(U.scan_qoder_ide(self.bounds, self.cache), U._empty_qoder_ide())
        self.config.write_text('{"qoder_ide_enabled":true}', encoding="utf-8")
        year = U.scan_qoder_ide(self.bounds, self.cache)["ranges"]["year"]
        self.assertEqual((year["in"], year["out"], year["cached"], year["sessions"]),
                         (1000, 100, 400, 1))
        self.config.write_text('{"qoder_ide_enabled":false}', encoding="utf-8")
        self.assertEqual(U.scan_qoder_ide(self.bounds, self.cache), U._empty_qoder_ide())
