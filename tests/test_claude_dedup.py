import json
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

from test_codex_limits import USAGE


def assistant(message_id, input_tokens, output_tokens=0, request_id=None, event_id=None,
              sidechain=False, timestamp=None):
    record = {
        "type": "assistant",
        "timestamp": (timestamp or datetime.now().astimezone()).isoformat(),
        "uuid": event_id,
        "requestId": request_id,
        "isSidechain": sidechain,
        "cwd": "/tmp/claude-project",
        "message": {
            "id": message_id,
            "model": "claude-sonnet-4.6",
            "usage": {"input_tokens": input_tokens, "output_tokens": output_tokens},
        },
    }
    return record


class ClaudeDedupTests(unittest.TestCase):
    def scan(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, records in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("\n".join(json.dumps(record) for record in records) + "\n", encoding="utf-8")
            old_dir = USAGE.CLAUDE_DIR
            USAGE.CLAUDE_DIR = tmp
            try:
                cache = {"v": USAGE._SCAN_CACHE_VERSION}
                result = USAGE.scan_claude(USAGE.range_bounds(), cache)
            finally:
                USAGE.CLAUDE_DIR = old_dir
        return result, cache

    def test_content_blocks_count_once_and_largest_snapshot_wins(self):
        records = [
            assistant("msg-1", 100, 10, event_id="event-thinking"),
            assistant("msg-1", 100, 10, event_id="event-text"),
            assistant("msg-1", 140, 20, event_id="event-tool"),
        ]
        result, cache = self.scan({"project/session.jsonl": records})

        usage = result["ranges"]["all"]
        self.assertEqual(usage["in"], 140)
        self.assertEqual(usage["out"], 20)
        self.assertEqual(len(usage["sessions"]), 1)
        events = next(iter(cache["claude"].values()))["events"]
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]["event_id"], "event-tool")

    def test_distinct_request_ids_remain_distinct(self):
        records = [
            assistant("msg-shared", 100, request_id="request-1"),
            assistant("msg-shared", 80, request_id="request-2"),
        ]
        result, _ = self.scan({"project/session.jsonl": records})
        self.assertEqual(result["ranges"]["all"]["in"], 180)

    def test_parent_entry_replaces_sidechain_replay_across_files(self):
        timestamp = datetime.now().astimezone()
        files = {
            "project/sidechain.jsonl": [
                assistant("msg-parent", 500, request_id="side", sidechain=True, timestamp=timestamp),
            ],
            "project/parent.jsonl": [
                assistant("msg-parent", 120, request_id="parent", sidechain=False, timestamp=timestamp),
            ],
        }
        result, cache = self.scan(files)

        self.assertEqual(result["ranges"]["all"]["in"], 120)
        populated = [entry for entry in cache["claude"].values() if entry.get("days")]
        self.assertEqual(len(populated), 1)
        self.assertTrue(populated[0]["proj"].endswith("claude-project"))

    def test_uuid_dedupes_records_without_message_id(self):
        records = [
            assistant(None, 60, event_id="same-event"),
            assistant(None, 60, event_id="same-event"),
        ]
        result, _ = self.scan({"project/session.jsonl": records})
        self.assertEqual(result["ranges"]["all"]["in"], 60)


if __name__ == "__main__":
    unittest.main()


class ClaudeIncrementalParseTests(unittest.TestCase):
    """活跃的长会话只从上次的切点（最后一条用户消息）往后重新解析。"""

    def user(self, text, parent=None):
        # 真实日志的键序：parentUuid、isSidechain、promptId、type 打头
        return {"parentUuid": parent, "isSidechain": False, "promptId": "p", "type": "user",
                "message": {"role": "user", "content": text},
                "uuid": f"u-{text}", "timestamp": datetime.now().astimezone().isoformat()}

    def turn(self, index):
        return [self.user(f"q{index}"),
                assistant(f"msg-{index}", 100 + index, 20, request_id=f"req-{index}",
                          event_id=f"a-{index}")]

    def write(self, path, records, mode="w"):
        with open(path, mode, encoding="utf-8") as handle:
            for record in records:
                handle.write(json.dumps(record, separators=(",", ":")) + "\n")

    def scan(self, root, cache):
        old_dir = USAGE.CLAUDE_DIR
        USAGE.CLAUDE_DIR = str(root)
        try:
            return USAGE.scan_claude(USAGE.range_bounds(), cache)
        finally:
            USAGE.CLAUDE_DIR = old_dir

    def test_scan_and_quota_use_one_local_zone_per_batch(self):
        import os
        from unittest import mock
        with mock.patch.dict(os.environ):
            os.environ.pop("TZ", None)
            if USAGE._claude_local_zone() is None:
                self.skipTest("system time zone file unavailable")

        class Timestamp(datetime):
            implicit_zones = 0

            def astimezone(self, tz=None):
                if tz is None:
                    Timestamp.implicit_zones += 1
                return super().astimezone(tz)

        stamps = [Timestamp.fromisoformat(s) for s in (
            "2026-01-02T00:30:00+00:00", "2026-07-01T23:30:00+00:00",
            "2026-11-01T05:30:00+00:00", "2026-11-01T06:30:00+00:00")]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ):
            os.environ.pop("TZ", None)
            path = Path(tmp) / "session.jsonl"
            self.write(path, [assistant(str(i), 10, timestamp=t) for i, t in enumerate(stamps)])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            self.scan(tmp, cache)
            expected = USAGE._quota_claude_events(cache)
            original_hours = cache["claude"][str(path)]["day_hours"]
            with mock.patch.object(USAGE, "parse_ts", side_effect=Timestamp.fromisoformat), \
                 mock.patch.object(USAGE, "_claude_local_zone", wraps=USAGE._claude_local_zone) as zone:
                self.scan(tmp, cache)
                zone.assert_called_once_with()
                zone.reset_mock()
                self.assertEqual(USAGE._quota_claude_events(cache), expected)
                zone.assert_called_once_with()
            self.assertEqual(cache["claude"][str(path)]["day_hours"], original_hours)
            self.assertEqual(Timestamp.implicit_zones, 0)

    def test_truncated_localtime_file_falls_back(self):
        import io
        import os
        from unittest import mock
        with mock.patch.dict(os.environ), mock.patch("builtins.open", return_value=io.BytesIO(b"TZif2")):
            os.environ.pop("TZ", None)
            self.assertIsNone(USAGE._claude_local_zone())

    def test_local_zone_respects_dst_and_system_fallback(self):
        import os
        from unittest import mock
        try:
            from zoneinfo import ZoneInfo
            zone = ZoneInfo("America/New_York")
        except (ImportError, KeyError):
            self.skipTest("zoneinfo unavailable")

        stamps = [datetime.fromisoformat(s) for s in (
            "2026-01-02T04:30:00+00:00", "2026-07-02T04:30:00+00:00",
            "2026-11-01T05:30:00+00:00", "2026-11-01T06:30:00+00:00")]
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "session.jsonl"
            self.write(path, [assistant(str(i), 10, timestamp=t) for i, t in enumerate(stamps)])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            with mock.patch.object(USAGE, "_claude_local_zone", return_value=zone):
                self.scan(tmp, cache)
                events = USAGE._quota_claude_events(cache)
            self.assertEqual([e[:2] for e in events],
                             [(int(t.timestamp()), t.astimezone(zone).date().isoformat()) for t in stamps])
            hours = cache["claude"][str(path)]["day_hours"]
            self.assertEqual(hours["2026-01-01"][23], 10)
            self.assertEqual(hours["2026-07-02"][0], 10)
            self.assertEqual(hours["2026-11-01"][1], 20)
        with mock.patch.dict(os.environ, TZ="UTC"):
            self.assertIsNone(USAGE._claude_local_zone())
        with mock.patch.dict(os.environ), mock.patch("builtins.open", side_effect=OSError):
            os.environ.pop("TZ", None)
            self.assertIsNone(USAGE._claude_local_zone())

    def test_appended_turns_match_a_full_parse_without_rereading_the_old_ones(self):
        from unittest import mock
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "project" / "session.jsonl"
            path.parent.mkdir()
            self.write(path, [record for i in range(5) for record in self.turn(i)])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            self.scan(tmp, cache)

            self.write(path, [record for i in range(5, 7) for record in self.turn(i)], mode="a")
            parsed = []
            real = USAGE._claude_usage
            with mock.patch.object(USAGE, "_claude_usage",
                                   side_effect=lambda line, **kw: parsed.append(line) or real(line, **kw)):
                incremental = self.scan(tmp, cache)
            full = self.scan(tmp, {"v": USAGE._SCAN_CACHE_VERSION})

        self.assertEqual(len(parsed), 3, "只重读切点（第 5 轮的提问）之后的回复")
        self.assertEqual(incremental["ranges"]["all"]["in"], full["ranges"]["all"]["in"])
        self.assertEqual(incremental["ranges"]["all"]["in"], sum(100 + i for i in range(7)))

    def test_a_rewritten_file_is_parsed_from_the_start(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "project" / "session.jsonl"
            path.parent.mkdir()
            self.write(path, [record for i in range(3) for record in self.turn(i)])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            self.scan(tmp, cache)

            # 同样的行数，但内容整个换了：切点指纹对不上，必须从头解析
            rewritten = [record for i in range(3) for record in self.turn(i + 10)]
            rewritten.append(self.user("tail"))
            self.write(path, rewritten)
            result = self.scan(tmp, cache)

        self.assertEqual(result["ranges"]["all"]["in"], sum(110 + i for i in range(3)))
