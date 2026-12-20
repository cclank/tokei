import json
import os
import sqlite3
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest import mock

if __package__:
    from .test_codex_limits import USAGE
else:
    from test_codex_limits import USAGE


class DevEcoCodeTests(unittest.TestCase):
    def create_deveco_db(self, path, created):
        connection = sqlite3.connect(path)
        connection.execute(
            "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT)"
        )
        connection.execute(
            "CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT)"
        )
        message = {
            "id": "msg-1", "sessionID": "de-session", "role": "assistant",
            "modelID": "Qwen3_VL_235B_A22B_Instruct", "time": {"created": created},
            "tokens": {"input": 40, "output": 8, "reasoning": 2,
                       "cache": {"read": 10, "write": 5}},
            # 内置华为通道免费：消息里记录的成本就是 0。
            "cost": 0,
        }
        connection.execute(
            "INSERT INTO session VALUES (?, ?)",
            ("de-session", str(Path(path).parent)),
        )
        connection.execute(
            "INSERT INTO message VALUES (?, ?, ?, ?)",
            ("msg-1", "de-session", created, json.dumps(message)),
        )
        connection.commit()
        connection.close()

    def test_zero_cost_is_distinct_from_absent_cost(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "deveco.db"
            self.create_deveco_db(db, int(datetime.now().timestamp() * 1000))
            days, _ = USAGE._scan_opencode_database(str(db), recorded_cost_only=True)
            self.assertTrue(next(iter(days.values()))["has_recorded_cost"])
            connection = sqlite3.connect(db)
            try:
                message = json.loads(connection.execute("SELECT data FROM message").fetchone()[0])
                del message["cost"]
                connection.execute("UPDATE message SET data = ?", (json.dumps(message),))
                connection.commit()
            finally:
                connection.close()
            days, _ = USAGE._scan_opencode_database(str(db), recorded_cost_only=True)
            self.assertFalse(next(iter(days.values())).get("has_recorded_cost", False))

    def test_paid_wal_cost_history_and_failed_refresh(self):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "deveco.db"
            created = int(datetime.now().timestamp() * 1000)
            self.create_deveco_db(db, created)
            cache = {"v": USAGE._SCAN_CACHE_VERSION}

            def scan():
                return USAGE.scan_deveco(USAGE.range_bounds(), cache)["ranges"]["all"]

            with mock.patch.object(USAGE, "DEVECO_DB", str(db)):
                connection = sqlite3.connect(db)
                try:
                    connection.execute("PRAGMA journal_mode=WAL")
                    self.assertEqual(USAGE.token_total(scan()), 65)
                    message = {"role": "assistant", "providerID": "deepseek",
                               "modelID": "deepseek-chat", "cost": 0.85,
                               "tokens": {"input": 14, "output": 1}}
                    connection.execute("INSERT INTO message VALUES (?, ?, ?, ?)",
                                       ("msg-2", "de-session", created, json.dumps(message)))
                    connection.commit()
                    with mock.patch.object(USAGE, "_deepseek_official_price",
                                           side_effect=AssertionError("wrong price source")):
                        current = scan()
                    self.assertEqual(USAGE.token_total(current), 80)
                    self.assertAlmostEqual(current["cost"], 0.85)
                    path = Path(tmp) / "scan.json"
                    path.write_text(json.dumps(cache))
                    with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(path)):
                        daily = USAGE.build_daily_costs("30d", refresh=False)["daily"][0]
                    self.assertEqual((daily["deveco"], daily["total"]), (0.85, 0.85))
                finally:
                    connection.close()
                with mock.patch.object(USAGE, "_sqlite_signature", return_value="locked"), \
                        mock.patch.object(USAGE, "_scan_opencode_database",
                                          side_effect=sqlite3.OperationalError("locked")) as reader:
                    self.assertEqual(USAGE.token_total(scan()), 80)
                    reader.assert_called_once()
                db.write_bytes(b"corrupt database")
                with mock.patch.object(USAGE, "_scan_opencode_database",
                                       side_effect=AssertionError("invalid SQLite file opened")):
                    self.assertEqual(USAGE.token_total(scan()), 80)
                db.unlink()
                history = scan()
                self.assertEqual(USAGE.token_total(history), 80)
                self.assertEqual(history["sessions"], {"de-session"})
                self.assertAlmostEqual(history["cost"], 0.85)
                self.assertTrue(history["has_recorded_cost"])

    def test_relative_paths_do_not_escape_or_alias_opencode(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            folder = base / "data[1]"
            folder.mkdir()
            other = base / "opencode.db"
            other.touch()
            with mock.patch.object(USAGE, "DEVECO_DB", ""), mock.patch.dict(
                    os.environ, TOKEI_DEVECO_DATA_DIR=str(folder), DEVECO_DB="../opencode.db"):
                self.assertEqual(USAGE._deveco_db_paths(), [])
                with mock.patch.object(USAGE, "OPENCODE_DB", str(other)):
                    os.environ["DEVECO_DB"] = str(other)
                    self.assertEqual(USAGE._deveco_db_paths(), [])
                os.environ["DEVECO_DB"] = ""
                channel = folder / "deveco-stable.db"
                channel.touch()
                if os.name != "nt":
                    (folder / "deveco.db").symlink_to(other)
                self.assertEqual(USAGE._deveco_db_paths(), [str(channel.resolve())])

    def test_sqlite_source_feeds_dashboard_without_estimating_cost(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            created = int(datetime.now().astimezone().replace(minute=0, second=0, microsecond=0).timestamp() * 1000)
            deveco_data = root / "deveco-home"
            deveco_data.mkdir(parents=True)
            deveco_db = deveco_data / "deveco-beta.db"
            self.create_deveco_db(deveco_db, created)

            old_db = USAGE.DEVECO_DB
            old_dir = os.environ.get("TOKEI_DEVECO_DATA_DIR")
            old_deveco_db_env = os.environ.get("DEVECO_DB")
            USAGE.DEVECO_DB = ""
            os.environ["TOKEI_DEVECO_DATA_DIR"] = str(deveco_data)
            os.environ.pop("DEVECO_DB", None)
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            try:
                deveco = USAGE.scan_deveco(USAGE.range_bounds(), cache)
                # 渠道库 deveco-beta.db 也能被发现。
                self.assertEqual(USAGE._deveco_db_paths(), [str(deveco_db.resolve())])
                with mock.patch.object(USAGE, "_scan_opencode_database",
                                       side_effect=AssertionError("DevEco database was rescanned")):
                    USAGE.scan_deveco(USAGE.range_bounds(), cache)
            finally:
                USAGE.DEVECO_DB = old_db
                if old_dir is None:
                    os.environ.pop("TOKEI_DEVECO_DATA_DIR", None)
                else:
                    os.environ["TOKEI_DEVECO_DATA_DIR"] = old_dir
                if old_deveco_db_env is not None:
                    os.environ["DEVECO_DB"] = old_deveco_db_env

            cache_path = root / "scan-cache.json"
            cache_path.write_text(json.dumps({
                "v": USAGE._SCAN_CACHE_VERSION,
                "deveco": cache["deveco"],
            }), encoding="utf-8")
            old_cache = USAGE._SCAN_CACHE_FILE
            USAGE._SCAN_CACHE_FILE = str(cache_path)
            try:
                daily = USAGE.build_daily_costs("30d", refresh=False)
                wrapped = USAGE.build_wrapped("30d", refresh=False)
            finally:
                USAGE._SCAN_CACHE_FILE = old_cache

        drange = deveco["ranges"]["all"]
        self.assertEqual(drange["in"], 40)
        self.assertEqual(drange["out"], 8)
        self.assertEqual(drange["reason"], 2)
        self.assertEqual(drange["cr"], 10)
        self.assertEqual(drange["cw"], 5)
        self.assertEqual(USAGE.token_total(drange), 65)
        self.assertEqual(drange["sessions"], {"de-session"})
        # 免费通道不估算成本：记录是 0 就展示 0，不按价格表捏造。
        self.assertEqual(drange["cost"], 0)
        self.assertTrue(drange["has_recorded_cost"])
        self.assertEqual(daily["daily"][0]["tokens"], 65)
        self.assertIn("deveco", daily["daily"][0])
        self.assertEqual({model["tool"] for model in daily["models"]}, {"deveco"})
        self.assertEqual(wrapped["total_tokens"], 65)


if __name__ == "__main__":
    unittest.main()
