"""Synthetic, offline Claude Desktop coverage across transcripts, Chromium and the ledger."""
import datetime
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

from test_claude_dedup import assistant
from test_codex_limits import USAGE
from test_doubaowork import KEY, database, stored, vint


def text_key(s):
    return vint(len(s)) + s.encode("utf-16-be")


DB = (b"\0\0\0\0\xc9" + text_key("https_claude.ai_0") + text_key("claude-conversation-store"), b"\x04")
STORE = (b"\0\x04\0\0\x32\x02\0", "trees".encode("utf-16-be"))


def conversation(messages, *, uuid="private-conversation", product="code"):
    return {"conversationUuid": uuid, "accountUuid": "private-account", "orgUuid": "private-org",
            "product": product, "tree": {"chat_messages" if product == "chat" else "messages": messages}}


def write(path, *rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")


class ClaudeDesktopTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name).resolve()
        self.cli = root / "cli"
        self.desktop = root / "Claude"
        self.cowork = self.desktop / "local-agent-mode-sessions/a/o/local_s/.claude/projects/proj"
        self.code = self.desktop / "claude-code-sessions/a/o/agent/s/.claude/transcripts"
        self.db = self.desktop / "IndexedDB/https_claude.ai_0.indexeddb.leveldb"
        patch = mock.patch.multiple(USAGE, CLAUDE_DIR=str(self.cli), CLAUDE_DESKTOP_DIRS=[str(self.desktop)],
                                    _SCAN_CACHE_FILE=str(root / "scan_cache.json"),
                                    _LEDGER_FILE=str(root / "ledger.json"),
                                    _LEDGER_CACHE={"data": None, "dirty": False, "urgent": False},
                                    _SCAN_SHARD_BUCKET_BYTES=1, _SCAN_SHARD_BUCKET_MIN_ENTRIES=1)
        patch.start()
        self.addCleanup(patch.stop)
        self.cache = {"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}

    def scan(self, total, live=None):
        result = USAGE.scan_claude(USAGE.range_bounds(), self.cache)
        for k in ("today", "all"):
            r = result["ranges"][k]
            self.assertEqual(sum(r[x] for x in ("in", "out", "cr", "cw")), total)
        self.assertEqual(sum(row[2] for row in USAGE._quota_claude_events(self.cache)),
                         total if live is None else live)
        return result

    def reopen(self):
        USAGE._save_scan_cache(dict(self.cache, _dirty=True))
        self.cache = USAGE._load_scan_cache(scan_summary=True)

    def test_cli_cowork_and_subagent_use_exactly_one_completed_response(self):
        write(self.cli / "primary.jsonl", assistant("one", 100, 20, request_id="req"))
        mirror = self.cowork / "primary.jsonl"
        write(mirror, assistant("one", 100, 20), assistant("one", 100, 32))
        write(self.cowork / "primary/subagents/agent-t.jsonl", assistant("two", 7, 11, sidechain=True))
        write(self.code / "other.jsonl", assistant("three", 10, 20))
        write(self.code / "audit.jsonl", assistant("audit", 999))
        write(self.code.parent.parent / "unrelated.jsonl", assistant("unrelated", 999))
        self.assertTrue(self.scan(180)["desktop_recorded_only"])
        self.reopen()
        with mock.patch.object(USAGE, "_claude_desktop_transcript", side_effect=AssertionError):
            self.scan(180)
        (self.cli / "primary.jsonl").unlink()
        self.scan(180)
        mirror.unlink()
        self.scan(180, 48)

    def test_independent_requests_with_same_message_and_distinct_ids_survive(self):
        write(self.cli / "chat.jsonl", assistant("same", 100, request_id="first"),
              assistant("same", 13, request_id="second"))
        write(self.code / "chat.jsonl", assistant("same", 100, request_id="first"))
        self.scan(113)

    def test_differently_named_mirror_keeps_the_original_source_after_cleanup(self):
        cli = self.cli / "primary.jsonl"
        write(cli, assistant("one", 25, request_id="req"))
        write(self.code / "copy.jsonl", assistant("one", 25))
        self.scan(25)
        self.reopen()
        cli.unlink()
        self.scan(25)
        self.cold_start()
        self.scan(25)

    def test_late_transcript_does_not_duplicate_retained_cache_totals(self):
        database(self.db, [DB, STORE, (KEY, stored(conversation([assistant("one", 18)])))])
        self.scan(18)
        self.reopen()
        write(self.cli / "later.jsonl", assistant("one", 18, request_id="req"), assistant("two", 7))
        self.scan(25)
        database(self.db, [DB, STORE, (KEY, None)])
        self.scan(25)
        self.cold_start()
        self.scan(25)

    def cold_start(self):
        USAGE._LEDGER_CACHE["urgent"] = True
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE["data"] = None
        self.cache = {}

    def test_unsafe_paths_and_records_without_dated_positive_counters_are_excluded(self):
        outside = self.desktop / "other"
        write(outside / "outside.jsonl", assistant("private", 800))
        write(self.code / "regular.jsonl", assistant("ok", 5),
              dict(assistant("missing", 4), timestamp=None), assistant("bad", -7),
              {"type": "user", "message": {"usage": {"input_tokens": 50}}},
              dict(assistant("summary", 999), type="result"),
              dict(assistant("synthetic", 999), message={"model": "<synthetic>", "usage": {"output_tokens": 999}}),
              assistant("malformed", "203"), {"type": "assistant", "message": None})
        try:
            (self.code / "loop").symlink_to(outside, target_is_directory=True)
            (self.code / "linked.jsonl").symlink_to(outside / "outside.jsonl")
        except OSError:
            pass
        self.scan(5)
        self.assertEqual(len(self.cache["claude"]), 1)

    def test_streamed_cache_reply_dedupes_against_transcript_then_survives_log_removal(self):
        write(self.cli / "main.jsonl", assistant("one", 100, 10, request_id="r"))
        items = [dict(assistant("one", 100, 3), session_id="main"),
                 dict(assistant("one", 100, 12), session_id="main"),
                 {"type": "result", "session_id": "main", "modelUsage": {"model": {"inputTokens": 700}}}]
        database(self.db, [DB, STORE, (KEY, stored(conversation(items), compressed=True))])
        self.scan(112)
        self.reopen()
        with mock.patch.object(USAGE, "_indexeddb_latest", side_effect=AssertionError):
            self.scan(112)
        (self.cli / "main.jsonl").unlink()
        self.scan(112)
        database(self.db, [DB, STORE, (KEY, None)])
        self.scan(112, 0)

    def test_chat_does_not_store_prompts_account_or_content_or_infer_missing_usage(self):
        chat = {"sender": "assistant", "uuid": "a", "model": "claude-future",
                "created_at": datetime.datetime.now().astimezone().isoformat(),
                "text": "private-prompt", "usage": {"input_tokens": 1, "output_tokens": 5,
                "cache_read_input_tokens": 100, "cache_creation_input_tokens": 7,
                "thinking_tokens": 4}}
        rows = [dict(chat, sender="human", uuid="user"), chat, dict(chat, uuid="b", usage=None),
                dict(chat, uuid="c", created_at=None)]
        database(self.db, [DB, STORE, (KEY, stored(conversation(rows, product="chat")))])
        self.scan(113)
        for state in (self.cache, USAGE._load_ledger()):
            self.assertNotIn("private-", json.dumps(state))
        self.reopen()
        (self.db / "CURRENT").write_text("MANIFEST-999999\n")
        self.scan(113)

    def test_wrong_database_store_obsolete_versions_and_tombstones_are_ignored(self):
        value = stored(conversation([assistant("cached", 44)]))
        tombstone = stored(dict(conversation([]), tombstone=True))
        write(self.cli / "main.jsonl", assistant("cli", 9))
        for rows in ([STORE, (KEY, value)], [DB, (KEY, value)],
                     [DB, STORE, (KEY, value), (KEY, None)],
                     [DB, STORE, (KEY, value), (KEY + b"y", tombstone)],
                     [DB, STORE, (KEY.replace(b"\x02", b"\x03"), value)]):
            database(self.db, rows)
            self.scan(9)

    def test_new_and_updated_cache_records_and_transcript_tail_match_cold_scan(self):
        path = self.code / "s.jsonl"
        write(path, assistant("first", 40))
        write(self.cowork / "x.jsonl", assistant("other", 20))
        for n in (5, 10, 100):
            database(self.db, [DB, STORE, (KEY, stored(conversation([assistant("cached", n)])))])
            self.scan(60 + n)
            self.reopen()
        write(path, assistant("first", 40), assistant("second", 80))
        self.scan(240)
        self.cache = {}
        self.scan(240)
