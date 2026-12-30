"""Offline regressions for equivalent Claude transcript copies and their ledger ownership.

Synthetic transcripts only. `shared` (100 tokens) stands for a request that a resumed or
forked session copied from another transcript. Every other request exists once.
"""
import copy
import json
import os
import random
import shutil
import tempfile
import time
import unittest
from datetime import datetime, timedelta, timezone
from itertools import permutations
from pathlib import Path
from unittest.mock import patch

from test_claude_side_usage import OPUS, assistant, cost_state, user
from test_codex_limits import USAGE

EVIDENCE = ("_claude_held", "_claude_ceded")


class ClaudeCopyOwnershipTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.project = root / "projects" / "project"
        paths = patch.multiple(USAGE, CLAUDE_DIR=str(self.project.parent), CLAUDE_DESKTOP_DIRS=[],
                               _LEDGER_FILE=str(root / "ledger.json"), _LEDGER_TODAY_FLUSH_INTERVAL=0,
                               _SCAN_CACHE_FILE=str(root / "cache.json"), _SCAN_SHARD_BUCKET_BYTES=1,
                               _SCAN_SHARD_BUCKET_MIN_ENTRIES=1)
        paths.start()
        self.addCleanup(paths.stop)
        self.bounds = USAGE.range_bounds()
        noon = self.bounds["today"].replace(hour=12)
        self.day = noon.date().isoformat()
        # Claude Code writes UTC timestamps. The instant must not depend on the scanner's zone.
        self.now = noon.astimezone(timezone.utc)

    def write(self, name, *rows, append=False):
        path = self.project / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a" if append else "w", encoding="utf-8") as out:
            out.write("\n".join(rows) + "\n")
        return path

    def scan(self, flush=True, cold=False):
        """One collector run: (ledger total, live quota total). The process then exits."""
        if cold:
            USAGE._remove_scan_cache_files()
        cache = USAGE._load_scan_cache(scan_summary=True)
        ranges = USAGE.scan_claude(self.bounds, cache)["ranges"]
        quota = sum(row[2] for row in USAGE._quota_claude_events(cache))
        USAGE._save_scan_cache(cache)
        if flush:
            USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        return ranges["all"]["in"], quota

    def reset(self):
        USAGE._remove_scan_cache_files()
        Path(USAGE._LEDGER_FILE).unlink(missing_ok=True)
        shutil.rmtree(self.project, ignore_errors=True)

    def request(self, name, inp=100, minutes=0):
        return assistant(name, self.now + timedelta(minutes=minutes), inp=inp)

    def copy_of_shared(self, name, inp=50):
        """A later transcript: the copied request, then one request of its own."""
        return self.write(name, self.request("shared"), self.request("own-" + name, inp, minutes=1))

    def ledger(self):
        return json.loads(Path(USAGE._LEDGER_FILE).read_text(encoding="utf-8"))

    def credited(self, name):
        """Tokens the ledger holds for one transcript today, or None without a record."""
        digest = USAGE.hashlib.sha256(name.encode()).hexdigest()
        row = self.ledger()["tools"]["claude"][self.day]["_sources"].get(digest)
        return None if row is None else row.get("in", 0)

    def forget_evidence(self, *names):
        """Leave the ledger as a collector without ownership marks would have written it."""
        ledger = self.ledger()
        only = {USAGE.hashlib.sha256(name.encode()).hexdigest() for name in names}
        for day in ledger["tools"]["claude"].values():
            for source, row in day.get("_sources", {}).items():
                for field in EVIDENCE if not only or source in only else ():
                    row.pop(field, None)
        Path(USAGE._LEDGER_FILE).write_text(json.dumps(ledger), encoding="utf-8")

    # ---- F1 and F2 -----------------------------------------------------------------

    def test_later_copy_is_counted_once_in_both_path_orders(self):
        for original, later in (("b.jsonl", "a.jsonl"), ("a.jsonl", "b.jsonl")):
            with self.subTest(original=original):
                self.reset()
                self.write(original, self.request("shared"))
                self.assertEqual(self.scan(), (100, 100))
                self.copy_of_shared(later)
                # Warm scans, restarts and a rebuilt scan cache all agree.
                for cold in (False, False, True, False):
                    self.assertEqual(self.scan(cold=cold), (150, 150))
                # The owner is the smaller path. The other source keeps an explicit empty record.
                self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")),
                                 (150, 0) if later == "a.jsonl" else (100, 50))
                with patch.object(USAGE, "_save_ledger", side_effect=AssertionError("unexpected ledger write")):
                    self.assertEqual(self.scan(), (150, 150))

    def test_copy_parsed_in_another_timezone_is_counted_once(self):
        if not hasattr(time, "tzset"):
            self.skipTest("requires tzset")
        previous = os.environ.get("TZ")

        def restore():
            os.environ.pop("TZ", None) if previous is None else os.environ.update(TZ=previous)
            time.tzset()

        self.addCleanup(restore)
        # The ledger keeps a request on the day of the zone it was first scanned in, so
        # like any real request this one must lie in the past.
        self.now = (datetime.now(timezone.utc) - timedelta(hours=2)).replace(minute=10, second=0, microsecond=0)
        for original, later in (("a.jsonl", "b.jsonl"), ("b.jsonl", "a.jsonl")):
            for first, second in (("Asia/Tokyo", "America/Los_Angeles"),
                                  ("America/Los_Angeles", "Asia/Tokyo")):
                with self.subTest(original=original, first=first):
                    self.reset()
                    os.environ["TZ"] = first
                    time.tzset()
                    self.write(original, self.request("shared"))
                    self.assertEqual(self.scan(), (100, 100))
                    # The request stays in the day and hour of the zone it was first scanned in.
                    first_seen = datetime.fromtimestamp(self.now.timestamp())
                    hours = [0] * 24
                    hours[first_seen.hour] = 150
                    os.environ["TZ"] = second
                    time.tzset()
                    self.copy_of_shared(later)
                    for cold in (False, False, True):
                        self.assertEqual(self.scan(cold=cold), (150, 150))
                        days = self.ledger()["tools"]["claude"]
                        self.assertEqual(list(days), [first_seen.date().isoformat()])
                        (day,) = days.values()
                        self.assertEqual(day["hours"], hours)
                        self.assertEqual([sum(column) for column in zip(
                            *(row.get("hours") or [0] * 24 for row in day["_sources"].values()))], hours)

    def test_equal_copies_follow_the_path_whatever_zone_their_time_was_parsed_in(self):
        tokyo = {"mid": "m", "request_id": "r", "in": 100, "line": 1,
                 "timestamp": "2026-12-30T12:00:00+09:00"}
        utc = dict(tokyo, timestamp="2026-12-30T03:00:00+00:00")
        for first, second in ((tokyo, utc), (utc, tokyo)):
            rows = [("a", first), ("b", dict(second))]
            for order in (rows, rows[::-1]):
                self.assertEqual([path for path, _ in USAGE._dedupe_claude_events(order)], ["a"])
        # An earlier record of the same request still wins, also across zones.
        earlier = dict(utc, timestamp="2026-12-30T02:59:59+00:00")
        self.assertEqual([path for path, _ in USAGE._dedupe_claude_events([("a", tokyo), ("b", earlier)])], ["b"])

    # ---- Chains, appends and deferred writes ---------------------------------------

    def test_three_copies_arriving_in_any_order_are_counted_once(self):
        names = ("a.jsonl", "b.jsonl", "c.jsonl")
        for order in permutations(names):
            with self.subTest(order=order):
                self.reset()
                for count, name in enumerate(order, 1):
                    self.copy_of_shared(name, inp=25)
                    for _ in range(2):
                        self.assertEqual(self.scan(), (100 + 25 * count,) * 2)
                self.assertEqual(self.scan(cold=True), (175, 175))
                self.assertEqual([self.credited(name) for name in names], [125, 25, 25])
        self.reset()
        for name in names:
            self.copy_of_shared(name, inp=25)
        self.assertEqual(self.scan(), (175, 175))

    def test_holder_that_also_grew_hands_over_from_its_unchanged_prefix(self):
        self.write("b.jsonl", self.request("shared"), self.request("b-1", 20, minutes=1))
        self.assertEqual(self.scan(), (120, 120))
        self.write("b.jsonl", self.request("b-2", 30, minutes=2), append=True)
        self.copy_of_shared("a.jsonl")
        for _ in range(2):
            self.assertEqual(self.scan(), (200, 200))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 50))

    def test_handover_is_repeated_until_a_deferred_write_lands(self):
        self.write("b.jsonl", self.request("shared"))
        self.assertEqual(self.scan(), (100, 100))
        self.copy_of_shared("a.jsonl")
        before = self.ledger()
        for _ in range(3):  # Each run ends before the ledger is written.
            self.assertEqual(self.scan(flush=False), (150, 150))
            self.assertEqual(self.ledger(), before)
        self.assertEqual(self.scan(), (150, 150))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 0))

    def test_settled_scans_do_not_rewrite_the_ledger(self):
        self.write("c.jsonl", self.request("shared"), self.request("c-1", 20, minutes=1))
        self.scan()
        self.copy_of_shared("a.jsonl")
        self.copy_of_shared("b.jsonl", inp=25)
        totals = [self.scan() for _ in range(3)]
        self.assertEqual(totals, [(195, 195)] * 3)
        settled = Path(USAGE._LEDGER_FILE).read_text(encoding="utf-8")
        with patch.object(USAGE, "_save_ledger", side_effect=AssertionError("unexpected ledger write")):
            for cold in (False, True, False):
                self.assertEqual(self.scan(cold=cold), (195, 195))
        self.assertEqual(Path(USAGE._LEDGER_FILE).read_text(encoding="utf-8"), settled)

    def test_copied_request_and_child_settlement_are_both_kept(self):
        child = json.loads(assistant("child", self.now, inp=100))
        child["isSidechain"] = True
        for later in ("a.jsonl", "z.jsonl"):
            with self.subTest(copy=later):
                self.reset()
                self.write("s.jsonl", self.request("shared", 10), cost_state("s", {OPUS: {"in": 130}}))
                self.assertEqual(self.scan(), (130, 130))
                # The child explains 100 of the 120 inferred tokens. The copy takes only its request.
                self.write("s/subagents/agent-1.jsonl", json.dumps(child))
                self.write(later, self.request("shared", 10), self.request("own", 5, minutes=1))
                for cold in (False, False, True):
                    self.assertEqual(self.scan(cold=cold), (135, 135))
                self.assertEqual(self.credited("s.jsonl"), 20 if later == "a.jsonl" else 30)

    # ---- Unproven transfers reduce nothing ------------------------------------------

    def test_holder_without_a_mark_keeps_the_request_for_one_scan_then_hands_over(self):
        self.write("b.jsonl", self.request("shared"))
        self.write("a.jsonl", self.request("own-a.jsonl", 50, minutes=1))
        self.assertEqual(self.scan(), (150, 150))
        self.forget_evidence()
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (150, 150))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (50, 100))
        for cold in (False, True, False):
            self.assertEqual(self.scan(cold=cold), (150, 150))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 0))

    def test_upgrade_does_not_reduce_a_double_credit_it_cannot_explain(self):
        original = self.write("b.jsonl", self.request("shared"))
        self.assertEqual(self.scan(), (100, 100))
        hidden = original.rename(original.with_suffix(".hidden"))
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (250, 150))
        hidden.rename(original)
        self.forget_evidence()
        for cold in (True, False, False):
            self.assertEqual(self.scan(cold=cold), (250, 150))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 100))

    def test_double_credit_with_marks_is_explained_and_removed(self):
        original = self.write("b.jsonl", self.request("shared"))
        self.scan()
        hidden = original.rename(original.with_suffix(".hidden"))
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (250, 150))
        hidden.rename(original)
        for _ in range(2):
            self.assertEqual(self.scan(), (150, 150))
        # The same when the owner, which provably holds the request already, has grown meanwhile.
        self.reset()
        original = self.write("b.jsonl", self.request("shared"))
        self.scan()
        hidden = original.rename(original.with_suffix(".hidden"))
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (250, 150))
        hidden.rename(original)
        self.write("a.jsonl", self.request("fresh", 20, minutes=3), append=True)
        for cold in (False, False, True):
            self.assertEqual(self.scan(cold=cold), (170, 170))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (170, 0))

    def test_upgrade_chain_through_a_provisional_holder(self):
        cases = {"copy of the receiver's own request arrives later": ((), True, False),
                 "only the holder is unmarked": (("b.jsonl",), True, False),
                 "first upgraded write was deferred": ((), False, True),
                 "both copies precede the first upgraded scan": ((), False, False)}
        for case, (unmarked, write_first, deferred) in cases.items():
            with self.subTest(case=case):
                self.reset()
                self.write("a.jsonl", self.request("second", 50, minutes=1))
                self.write("b.jsonl", self.request("shared"))
                self.assertEqual(self.scan(), (150, 150))
                self.forget_evidence(*unmarked)
                self.write("a.jsonl", self.request("shared"), append=True)
                if write_first or deferred:
                    self.assertEqual(self.scan(flush=not deferred), (150, 150))
                self.write("0.jsonl", self.request("second", 50, minutes=1))
                for cold in (False, False, True, False):
                    self.assertEqual(self.scan(cold=cold), (150, 150))
                self.assertEqual([self.credited(name) for name in ("0.jsonl", "a.jsonl", "b.jsonl")],
                                 [50, 100, 0])

    def test_rewritten_or_truncated_holder_is_not_reduced(self):
        cases = {"rewritten": [self.request("shared"), self.request("other", 70, minutes=1)],
                 "truncated": [self.request("shared")]}
        for case, rows in cases.items():
            with self.subTest(case=case):
                self.reset()
                self.write("b.jsonl", self.request("shared"), self.request("other", 100, minutes=1))
                self.assertEqual(self.scan(), (200, 200))
                self.write("b.jsonl", *rows)
                self.copy_of_shared("a.jsonl")
                live = 150 + (70 if case == "rewritten" else 0)
                # 200 can no longer be reproduced, so it stays. The copy is counted again, as before.
                for cold in (False, False, True):
                    self.assertEqual(self.scan(cold=cold), (350, live))
                    self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 200))

    def test_two_unproven_holders_cannot_both_keep_one_request(self):
        for name in ("b.jsonl", "c.jsonl"):
            self.copy_of_shared(name, inp=25)
            other = self.project / ("c.jsonl" if name == "b.jsonl" else "b.jsonl")
            hidden = other.rename(other.with_suffix(".hidden")) if other.exists() else None
            self.scan()
            if hidden:
                hidden.rename(other)
        self.forget_evidence()
        self.assertEqual((self.credited("b.jsonl"), self.credited("c.jsonl")), (125, 125))
        self.copy_of_shared("a.jsonl", inp=40)
        for cold in (True, False, False):
            # The existing double credit stays, the new owner adds only its own request.
            self.assertEqual(self.scan(cold=cold), (290, 190))
        # The holder with the larger path is tried first, so it is the one that hands over.
        self.assertEqual([self.credited(name) for name in ("a.jsonl", "b.jsonl", "c.jsonl")],
                         [140, 125, 25])

    # ---- Review round 2: nothing but a proven copy may leave a source ---------------

    def test_rewritten_holder_keeps_usage_that_left_its_transcript(self):
        self.write("b.jsonl", self.request("gone"))
        self.assertEqual(self.scan(), (100, 100))
        # Same size, another request. The stored mark no longer matches: change nothing.
        self.write("b.jsonl", self.request("shared"))
        self.copy_of_shared("a.jsonl")
        for cold in (False, False, True, False):
            self.assertEqual(self.scan(cold=cold), (250, 150))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 100))

    def test_larger_rewrite_does_not_pay_for_a_request_that_shrank(self):
        self.write("b.jsonl", self.request("shared"), self.request("other", 100, minutes=1))
        self.assertEqual(self.scan(), (200, 200))
        self.write("b.jsonl", self.request("shared", 150), self.request("other", 70, minutes=1))
        self.write("a.jsonl", self.request("shared", 150))
        for cold in (False, False, True, False):
            self.assertEqual(self.scan(cold=cold), (350, 220))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 200))

    def test_holder_that_ceded_before_hands_over_another_request(self):
        self.write("b.jsonl", self.request("shared"))
        self.write("c.jsonl", self.request("shared"), self.request("second", 50, minutes=1))
        self.assertEqual(self.scan(), (150, 150))
        self.write("a.jsonl", self.request("second", 50, minutes=1))
        for cold in (False, False, True, False):
            self.assertEqual(self.scan(cold=cold), (150, 150))
        self.assertEqual([self.credited(name) for name in ("a.jsonl", "b.jsonl", "c.jsonl")], [50, 100, 0])

    def test_holder_hands_different_requests_to_two_later_owners(self):
        self.write("b.jsonl", self.request("shared"), self.request("second", 20, minutes=1))
        self.assertEqual(self.scan(), (120, 120))
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (170, 170))
        self.write("aa.jsonl", self.request("second", 20, minutes=1), self.request("third", 30, minutes=2))
        for cold in (False, False, True, False):
            self.assertEqual(self.scan(cold=cold), (200, 200))
        self.assertEqual([self.credited(name) for name in ("a.jsonl", "aa.jsonl", "b.jsonl")], [150, 50, 0])

    def test_appended_request_cannot_pay_for_a_lost_inferred_charge(self):
        self.write("b.jsonl", self.request("shared"), cost_state("b", {OPUS: {"in": 160}}))
        self.assertEqual(self.scan(), (160, 160))
        # The statement is gone and a new request arrived. Only the copy is explained.
        self.write("b.jsonl", self.request("shared"), self.request("new", 70, minutes=1))
        self.copy_of_shared("a.jsonl")
        for cold in (False, False, True, False):
            self.assertEqual(self.scan(cold=cold), (310, 220))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 160))

    def test_only_equal_primary_copies_with_both_ids_are_moved(self):
        def record(change, seconds=0):
            row = json.loads(assistant("shared", self.now + timedelta(seconds=seconds), inp=100))
            change(row)
            return json.dumps(row, separators=(",", ":"))

        cases = {
            "sidechain": lambda seconds: record(lambda row: row.update(isSidechain=True)),
            "no request ID": lambda seconds: record(lambda row: row.pop("requestId")),
            "another instant": lambda seconds: record(lambda row: None, seconds),
        }
        for case, row in cases.items():
            with self.subTest(case=case):
                self.reset()
                self.write("b.jsonl", row(0))
                self.assertEqual(self.scan(), (100, 100))
                self.write("a.jsonl", row(-1), self.request("own", 50, minutes=1))
                for cold in (False, False, True):
                    self.assertEqual(self.scan(cold=cold), (250, 150))
                    self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 100))
                self.assertNotIn("_claude_ceded", Path(USAGE._LEDGER_FILE).read_text(encoding="utf-8"))

    def test_desktop_and_incomplete_records_are_marked_but_never_ceded(self):
        stamp = self.now.isoformat()
        base = {"mid": "m", "request_id": "r", "in": 100, "out": 0, "cr": 0, "cw": 0, "cost": 0.0,
                "model": OPUS, "timestamp": stamp}
        copies = {"equal primary copy": (base, True), "desktop": (dict(base, desktop=True), False),
                  "sidechain": (dict(base, sidechain=True), False),
                  "no request ID": (dict(base, request_id=None), False),
                  "no message ID": (dict(base, mid=None, event_id="e"), False)}
        for case, (event, moves) in copies.items():
            with self.subTest(case=case):
                winner = dict(event)
                days = USAGE._claude_day_rows(
                    "b", {"events": [event]}, {USAGE._claude_event_dedup_key(event): ("a", winner)}, {})
                evidence = USAGE._claude_copy_evidence("b", days, {}, {}, {})
                (mark,) = evidence["held"].values()
                self.assertEqual((mark["n"], mark["m"], mark["out"]), (1, 0, "0-1"))
                self.assertEqual("ceded" in evidence, moves)

    def test_unlocked_flush_writes_neither_half_of_a_transfer(self):
        self.write("b.jsonl", self.request("shared"))
        self.scan()
        self.copy_of_shared("a.jsonl")
        self.write("c.jsonl", self.request("unrelated", 30, minutes=2))
        cache = USAGE._load_scan_cache(scan_summary=True)
        self.assertEqual(USAGE.scan_claude(self.bounds, cache)["ranges"]["all"]["in"], 180)
        USAGE._save_scan_cache(cache)
        # Another collector wrote an unrelated source while this one was scanning.
        disk = self.ledger()
        disk["tools"]["claude"][self.day]["_sources"]["concurrent"] = {
            "in": 7, "out": 0, "cr": 0, "cw": 0, "cost": 0.0, "models": {},
            "_accounting_version": USAGE._CLAUDE_ACCOUNTING_VERSION}
        Path(USAGE._LEDGER_FILE).write_text(json.dumps(disk), encoding="utf-8")
        with patch.object(USAGE, "_lock_file", side_effect=OSError("lock unavailable")):
            USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        sources = self.ledger()["tools"]["claude"][self.day]["_sources"]
        self.assertEqual(sources["concurrent"]["in"], 7)
        self.assertEqual([self.credited(name) for name in ("a.jsonl", "b.jsonl", "c.jsonl")], [None, 100, 30])
        # With the lock, the next run moves the request and keeps the concurrent source.
        self.assertEqual(self.scan(), (187, 180))
        self.assertEqual([self.credited(name) for name in ("a.jsonl", "b.jsonl", "c.jsonl")], [150, 0, 30])

    def test_seeded_histories_of_overlapping_copies_match_the_live_requests(self):
        rng = random.Random(205)
        names = ["a.jsonl", "aa.jsonl", "ab.jsonl", "b.jsonl", "ba.jsonl", "c.jsonl", "d.jsonl"]
        for history in range(40):
            self.reset()
            pool, files = {}, {}
            for step in range(6):
                name = rng.choice(names)
                held = files.setdefault(name, [])
                copies = [request for request in pool if request not in held]
                added = rng.sample(copies, rng.randint(0, min(3, len(copies))))
                for _ in range(rng.randint(0 if added else 1, 2)):
                    request = f"r{len(pool)}"
                    pool[request] = rng.randint(1, 9) * 10
                    added.append(request)
                rng.shuffle(added)
                held.extend(added)
                self.write(name, *(self.request(request, pool[request], minutes=int(request[1:]))
                                   for request in added), append=True)
                expected = sum(pool.values())
                mode = rng.choice(("warm", "warm", "cold", "deferred", "twice"))
                with self.subTest(history=history, step=step, mode=mode):
                    if mode == "deferred":
                        self.assertEqual(self.scan(flush=False), (expected, expected))
                    self.assertEqual(self.scan(cold=mode == "cold"), (expected, expected))
                    if mode == "twice":
                        self.assertEqual(self.scan(), (expected, expected))
                    owned = {name: 0 for name in files}
                    for request, tokens in pool.items():
                        owned[min(name for name in files if request in files[name])] += tokens
                    self.assertEqual({name: self.credited(name) or 0 for name in files}, owned)

    # ---- Review round 3: the receiving side, zero-token requests, repeated scans ---

    def test_incoming_copy_cannot_pay_for_usage_its_receiver_lost(self):
        self.write("b.jsonl", self.request("shared"))
        self.write("a.jsonl", self.request("gone", 120, minutes=1))
        self.assertEqual(self.scan(), (220, 220))
        # The receiver no longer shows what it held. Neither snapshot may change.
        self.copy_of_shared("a.jsonl")
        for cold in (False, False, True, False):
            self.assertEqual(self.scan(cold=cold), (220, 150))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (120, 100))
        # Its own requests still fall short of what it held (50 + 60 < 120).
        self.write("a.jsonl", self.request("more", 60, minutes=3), append=True)
        self.assertEqual(self.scan(), (220, 210))
        # Now they cover it without the copy, as for any transcript that grew. The copy can move.
        self.write("a.jsonl", self.request("even-more", 30, minutes=4), append=True)
        for cold in (False, True):
            self.assertEqual(self.scan(cold=cold), (240, 240))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (240, 0))

    def test_receiver_that_only_grew_still_takes_the_copy(self):
        self.write("b.jsonl", self.request("shared"))
        self.write("a.jsonl", self.request("own-1", 50, minutes=1))
        self.assertEqual(self.scan(), (150, 150))
        self.write("a.jsonl", self.request("own-2", 30, minutes=2), self.request("shared"), append=True)
        for cold in (False, False, True):
            self.assertEqual(self.scan(cold=cold), (180, 180))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (180, 0))

    def test_flush_keeps_both_snapshots_when_the_receiver_changed_on_disk(self):
        self.write("b.jsonl", self.request("shared"))
        self.scan()
        self.copy_of_shared("a.jsonl")
        cache = USAGE._load_scan_cache(scan_summary=True)
        self.assertEqual(USAGE.scan_claude(self.bounds, cache)["ranges"]["all"]["in"], 150)
        USAGE._save_scan_cache(cache)
        # Another collector stored unrelated usage for the receiver before this one wrote.
        disk = self.ledger()
        receiver = USAGE.hashlib.sha256(b"a.jsonl").hexdigest()
        disk["tools"]["claude"][self.day]["_sources"][receiver] = {
            "in": 130, "out": 0, "cr": 0, "cw": 0, "cost": 0.0, "models": {},
            "_accounting_version": USAGE._CLAUDE_ACCOUNTING_VERSION,
            "_claude_held": {"n": 1, "id": "f" * 32, "m": 130}}
        Path(USAGE._LEDGER_FILE).write_text(json.dumps(disk), encoding="utf-8")
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (130, 100))
        for cold in (False, True):
            self.assertEqual(self.scan(cold=cold), (230, 150))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (130, 100))

    def test_second_scan_in_one_process_keeps_the_pending_handover(self):
        self.write("c.jsonl", self.request("shared"), self.request("own-c", 20, minutes=1))
        self.scan()
        self.write("b.jsonl", self.request("shared"), self.request("own-b", 50, minutes=2))
        for _ in range(2):  # No write and no restart in between.
            cache = USAGE._load_scan_cache(scan_summary=True)
            self.assertEqual(USAGE.scan_claude(self.bounds, cache)["ranges"]["all"]["in"], 170)
            USAGE._save_scan_cache(cache)
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        self.assertEqual((self.credited("b.jsonl"), self.credited("c.jsonl")), (150, 20))
        self.assertEqual(self.scan(), (170, 170))

    def ledger_cost(self):
        return sum(day.get("cost", 0) for day in self.ledger()["tools"]["claude"].values())

    def test_zero_token_request_moves_with_the_rest_of_a_split(self):
        cases = {"search only": assistant("empty", self.now, searches=1),
                 "nothing at all": assistant("empty", self.now)}
        for case, empty in cases.items():
            with self.subTest(case=case):
                self.reset()
                self.write("c.jsonl", empty, self.request("shared", minutes=1))
                self.assertEqual(self.scan(), (100, 100))
                before = self.ledger_cost()
                self.write("a.jsonl", empty, self.request("own-a", 50, minutes=2))
                self.write("b.jsonl", self.request("shared", minutes=1))
                own = USAGE._claude_event_cost({"model": OPUS, "in": 50})
                for cold in (False, False, True):
                    self.assertEqual(self.scan(cold=cold), (150, 150))
                    self.assertAlmostEqual(self.ledger_cost(), before + own)
                self.assertEqual([self.credited(name) for name in ("a.jsonl", "b.jsonl", "c.jsonl")],
                                 [50, 100, 0])

    def test_zero_token_holder_is_emptied_so_its_search_is_charged_once(self):
        search = assistant("empty", self.now, searches=1)
        live = USAGE._CLAUDE_WEB_SEARCH_USD + USAGE._claude_event_cost({"model": OPUS, "in": 50})
        for legacy in (False, True):
            with self.subTest(legacy=legacy):
                self.reset()
                self.write("c.jsonl", search)
                self.assertEqual(self.scan(), (0, 0))
                self.assertAlmostEqual(self.ledger_cost(), USAGE._CLAUDE_WEB_SEARCH_USD)
                if legacy:  # A snapshot from before marks, which the transcript reproduces exactly.
                    self.forget_evidence()
                self.write("a.jsonl", search, self.request("own-a", 50, minutes=1))
                for cold in (False, False, True):
                    self.assertEqual(self.scan(cold=cold), (50, 50))
                    self.assertAlmostEqual(self.ledger_cost(), live)

    # ---- Final review pass -----------------------------------------------------------

    def test_receiver_with_only_inferred_usage_takes_an_appended_copy(self):
        self.write("a.jsonl", user("00000000-0000-4000-8000-000000000001", self.now),
                   cost_state("a", {OPUS: {"in": 20}}))
        self.write("b.jsonl", self.request("shared", minutes=1))
        self.assertEqual(self.scan(), (120, 120))
        self.write("a.jsonl", self.request("shared", minutes=1), self.request("own-a", 50, minutes=2),
                   append=True)
        for cold in (False, False, True):
            self.assertEqual(self.scan(cold=cold), (170, 170))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (170, 0))

    def test_owner_of_equal_copies_does_not_follow_route_resolution(self):
        group, served = "group/smart-split", "glm-5.2"
        unpriced = {"mid": "m", "request_id": "r", "in": 100, "out": 0, "cr": 0, "cw": 0, "cost": 0.0,
                    "model": group, "timestamp": self.now.isoformat()}
        priced = dict(unpriced, model=served, route_group=group, cost=1.5)
        for rows in ([("a", unpriced), ("b", priced)], [("b", priced), ("a", unpriced)],
                     [("a", priced), ("b", unpriced)], [("b", unpriced), ("a", priced)]):
            (owner, event), = USAGE._dedupe_claude_events(rows)
            self.assertEqual((owner, event["model"], event["cost"]), ("a", served, 1.5))
        # With no tokens both fees tie on the search alone. The resolved record is still the one to keep.
        search = dict(unpriced, **{"in": 0, "ws": 1, "cost": 0.01})
        resolved = dict(search, model=served, route_group=group)
        for rows in ([("a", search), ("b", resolved)], [("b", resolved), ("a", search)],
                     [("a", resolved), ("b", search)], [("b", search), ("a", resolved)]):
            (owner, event), = USAGE._dedupe_claude_events(rows)
            self.assertEqual((owner, event["model"]), ("a", served))
        # A different amount is another record of the request: the fuller one wins with its own path.
        (owner, event), = USAGE._dedupe_claude_events([("a", unpriced), ("b", dict(priced, **{"in": 101}))])
        self.assertEqual((owner, event["in"]), ("b", 101))

        gateway = self.project.parent.parent / "gateway.jsonl"
        routes = patch.object(USAGE, "_MAGPIE_USAGE_FILE", str(gateway))
        routes.start()
        self.addCleanup(routes.stop)
        routed = assistant("routed", self.now, model=group, inp=100)

        def answer(*sessions):
            gateway.write_text("".join(json.dumps(
                {"agent": "claude", "req": group, "response_id": "routed", "native_session": session,
                 "session": session, "served": served, "model": served, "t": self.now.isoformat()}) + "\n"
                for session in sessions), encoding="utf-8")

        self.write("a.jsonl", routed, self.request("own-a", 50, minutes=1))
        self.write("b.jsonl", routed)
        own = USAGE._claude_event_cost({"model": OPUS, "in": 50})
        live = own + USAGE._claude_event_cost({"model": served, "in": 100})
        self.assertGreater(live, own)
        # Only the larger path is resolved at first. The owner is still the smaller path, at that price.
        for sessions in (("b",), ("b", "a")):
            answer(*sessions)
            for cold in (True, False):
                with self.subTest(resolved=sessions, cold=cold):
                    self.assertEqual(self.scan(cold=cold), (150, 150))
                    self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl") or 0), (150, 0))
                    self.assertAlmostEqual(self.ledger_cost(), live)

    def test_malformed_stored_mark_fails_closed(self):
        changes = {"m as text": {"m": "100"}, "n as text": {"n": "1"}, "n as true": {"n": True},
                   "id as number": {"id": 123}, "out as number": {"out": 5}}
        holder = USAGE.hashlib.sha256(b"b.jsonl").hexdigest()
        for case, change in changes.items():
            with self.subTest(case=case):
                self.reset()
                self.write("b.jsonl", self.request("shared"))
                self.write("c.jsonl", self.request("other", 30, minutes=2))
                self.assertEqual(self.scan(), (130, 130))
                ledger = self.ledger()
                ledger["tools"]["claude"][self.day]["_sources"][holder]["_claude_held"].update(change)
                Path(USAGE._LEDGER_FILE).write_text(json.dumps(ledger), encoding="utf-8")
                self.copy_of_shared("a.jsonl")
                # A mark that cannot be read proves nothing: the scan completes and nothing moves.
                for cold in (False, True):
                    self.assertEqual(self.scan(cold=cold), (280, 180))
                    self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 100))

    def test_contradicted_mark_still_follows_the_ordinary_high_water_rule(self):
        self.write("b.jsonl", self.request("shared"), self.request("other", 100, minutes=1))
        self.assertEqual(self.scan(), (200, 200))
        # No handover from a changed request list, but a source that grew is stored as always.
        self.write("b.jsonl", self.request("shared"), self.request("other", 250, minutes=1))
        self.copy_of_shared("a.jsonl")
        for cold in (False, True):
            self.assertEqual(self.scan(cold=cold), (400, 400))
            self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 250))

    # ---- The merge guard, as reconciliation and the locked flush apply it ---------

    def sources(self, **rows):
        return {name: dict({"in": 0, "out": 0, "cr": 0, "cw": 0, "cost": 0.0, "models": {},
                            "_accounting_version": USAGE._CLAUDE_ACCOUNTING_VERSION}, **row)
                for name, row in rows.items()}

    def merged(self, kept, current):
        day = USAGE._ledger_merge_sources({"_sources": kept}, current, "claude")
        return {name: row["in"] for name, row in day["_sources"].items()}, day

    def test_merge_accepts_only_a_proven_and_complete_transfer(self):
        mark = {"n": 2, "id": "0" * 32, "m": 150}
        kept = self.sources(holder={"in": 150, "_claude_held": mark}, owner={"in": 40})
        proof = {"n": 2, "id": "0" * 32, "keep": 50, "to": {"owner": 100}}
        left = {"n": 2, "id": "0" * 32, "m": 50, "out": "0-1"}

        def offered(owner=140, **holder):
            row = dict({"in": 50, "_claude_held": left, "_claude_ceded": proof}, **holder)
            return self.sources(holder=row, **({} if owner is None else {"owner": {"in": owner}}))

        totals, day = self.merged(copy.deepcopy(kept), offered())
        self.assertEqual((totals, day["in"]), ({"holder": 50, "owner": 140}, 190))
        self.assertFalse(set(day) & {"_claude_settled", *EVIDENCE})

        refused = {
            "another mark": offered(_claude_ceded=dict(proof, id="1" * 32)),
            "another prefix length": offered(_claude_ceded=dict(proof, n=1)),
            "another credited set": offered(_claude_ceded=dict(proof, out="1-2")),
            "a held request is neither kept nor ceded": offered(_claude_ceded=dict(proof, keep=49)),
            "a gained request stands in for a held one": offered(
                **{"in": 49, "_claude_held": dict(left, m=49)}),
            "more ceded than held": offered(_claude_ceded=dict(proof, to={"owner": 101})),
            "side usage lost": offered(**{"in": 49}),
            "no mark on the new snapshot": offered(_claude_held=None),
            "recipient absent": offered(owner=None),
            "recipient lower than before": offered(owner=30),
            "recipient accepted only thanks to the copy": offered(owner=139),
            "recipient unchanged and without the copy": offered(owner=40),
            "another accounting version": offered(_accounting_version=7),
            "malformed amount": offered(_claude_ceded=dict(proof, to={"owner": 100.5})),
        }
        for reason, rows in refused.items():
            with self.subTest(reason=reason):
                # A refused proof leaves the holder as it was and holds its recipient back.
                self.assertEqual(self.merged(copy.deepcopy(kept), rows)[0], {"holder": 150, "owner": 40})
        # Without a proof the lower snapshot is refused as before, and the owner is stored as before.
        self.assertEqual(self.merged(copy.deepcopy(kept), offered(_claude_ceded=None))[0],
                         {"holder": 150, "owner": 140})
        unmarked = self.sources(holder={"in": 150}, owner={"in": 40})
        self.assertEqual(self.merged(unmarked, offered())[0], {"holder": 150, "owner": 40})
        # A recipient whose own retained mark already credits the copy does not receive it anew.
        # It may grow by other usage, and only this proven duplicate lowers the combined total.
        own = {"n": 2, "id": "e" * 32, "m": 140}
        doubled = self.sources(holder={"in": 150, "_claude_held": mark}, owner={"in": 140, "_claude_held": own})
        for case, had, owner, expected in (
                ("already held, unchanged", dict(own, t=100), 140, {"holder": 50, "owner": 140}),
                ("already held, grown", dict(own, t=100), 160, {"holder": 50, "owner": 160}),
                ("held under another mark", dict(own, id="d" * 32, t=100), 160, {"holder": 150, "owner": 140}),
                ("claims more than it cedes", dict(own, t=101), 160, {"holder": 150, "owner": 140}),
                ("nothing shown", None, 160, {"holder": 150, "owner": 140})):
            with self.subTest(case=case):
                rows = offered(owner=owner, _claude_ceded=dict(proof, **({"had": {"owner": had}} if had else {})))
                self.assertEqual(self.merged(copy.deepcopy(doubled), rows)[0], expected)
        # A recipient that is new to the ledger must be large enough to contain what it is given.
        fresh = self.sources(holder={"in": 150, "_claude_held": mark})
        self.assertEqual(self.merged(copy.deepcopy(fresh), offered(owner=40))[0], {"holder": 150})
        self.assertEqual(self.merged(copy.deepcopy(fresh), offered(owner=100))[0], {"holder": 50, "owner": 100})
        # The combined total never drops otherwise, and a request without tokens can be ceded too.
        self.assertEqual(self.merged(copy.deepcopy(kept), offered(owner=141))[0], {"holder": 50, "owner": 141})
        split = offered(_claude_ceded=dict(proof, to={"owner": 100, "other": 0}))
        split.update(self.sources(other={}))
        self.assertEqual(self.merged(copy.deepcopy(kept), split)[0], {"holder": 50, "owner": 140, "other": 0})
        # Without the ledger lock nothing moves, in either direction.
        day = USAGE._ledger_merge_sources({"_sources": copy.deepcopy(kept)}, offered(), "claude", locked=False)
        self.assertEqual({name: row["in"] for name, row in day["_sources"].items()},
                         {"holder": 150, "owner": 40})

    def test_merge_keeps_inferred_usage_apart_from_requests(self):
        mark = {"n": 1, "id": "0" * 32, "m": 100}
        proof = {"n": 1, "id": "0" * 32, "keep": 0, "to": {"owner": 100}}
        settled = {"checkpoint": {"in": 60, "out": 0, "cr": 0, "cw": 0, "ws": 0, "cost": 0.0, "credit": 0}}
        kept = self.sources(holder={"in": 160, "_claude_held": mark, "_claude_settled": settled})

        def offered(tokens, requests, credit=0):
            row = {"in": tokens, "_claude_held": {"n": 2, "id": "1" * 32, "m": requests, "out": "0-1"},
                   "_claude_ceded": proof, "_claude_settled": copy.deepcopy(settled)}
            row["_claude_settled"]["checkpoint"]["credit"] = credit
            return self.sources(holder=row, owner={"in": 150})

        cases = {
            "the inferred 60 is still there": (offered(60, 0), 60),
            "an appended request does not replace it": (offered(70, 70), 160),
            "part of it is gone": (offered(59, 0), 160),
            "a settled child explains all of it": (offered(0, 0, credit=60), 0),
            "a settled child explains less": (offered(0, 0, credit=59), 160),
            "appended request and partly settled": (offered(100, 70, credit=30), 100),
        }
        for case, (rows, expected) in cases.items():
            with self.subTest(case=case):
                totals = self.merged(copy.deepcopy(kept), rows)[0]
                self.assertEqual(totals, {"holder": expected, **({"owner": 150} if expected != 160 else {})})

    def test_merge_follows_a_chain_and_stops_all_of_it_when_one_link_fails(self):
        first, second = {"n": 1, "id": "a" * 32}, {"n": 2, "id": "b" * 32}
        kept = self.sources(c={"in": 100, "_claude_held": dict(first, m=100)},
                            b={"in": 160, "_claude_held": dict(second, m=160)})
        # b receives 100 from c and gives its own 160 to a: lower, so it needs its proof too.
        current = self.sources(
            c={"_claude_held": dict(first, m=0, out="0-1"),
               "_claude_ceded": dict(first, keep=0, to={"b": 100})},
            b={"in": 100, "_claude_held": {"n": 3, "id": "c" * 32, "m": 100, "out": "0-2"},
               "_claude_ceded": dict(second, keep=0, to={"a": 160})},
            a={"in": 160})
        self.assertEqual(self.merged(copy.deepcopy(kept), copy.deepcopy(current))[0],
                         {"c": 0, "b": 100, "a": 160})
        # A link that is too small to contain what it is given stops the chain as well.
        short = copy.deepcopy(current)
        short["b"]["in"] = short["b"]["_claude_held"]["m"] = 99
        self.assertEqual(self.merged(copy.deepcopy(kept), short)[0], {"c": 100, "b": 160})
        current["b"]["_claude_ceded"]["to"] = {"a": 159}
        self.assertEqual(self.merged(kept, current)[0], {"c": 100, "b": 160})

    def test_locked_flush_refuses_a_transfer_that_went_stale(self):
        self.write("b.jsonl", self.request("shared"))
        self.scan()
        before = self.ledger()["tools"]["claude"][self.day]["_sources"]
        (holder, stale_row), = before.items()
        # Another collector wrote a fuller snapshot of the holder after this run read the ledger.
        self.write("b.jsonl", self.request("b-1", 30, minutes=1), append=True)
        self.assertEqual(self.scan(), (130, 130))
        owner = USAGE.hashlib.sha256(b"a.jsonl").hexdigest()
        memory = USAGE._load_ledger()
        memory["tools"]["claude"][self.day]["_sources"] = {
            holder: {"_accounting_version": stale_row["_accounting_version"],
                     "_claude_held": dict(stale_row["_claude_held"], m=0, out="0-1"),
                     "_claude_ceded": {"n": 1, "id": stale_row["_claude_held"]["id"], "keep": 0,
                                       "to": {owner: 100}}},
            owner: dict(stale_row, **{"in": 150})}
        USAGE._ledger_mark_dirty()
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (None, 130))
        # The next run reads what is on disk and proves the transfer against it.
        self.copy_of_shared("a.jsonl")
        for _ in range(2):
            self.assertEqual(self.scan(), (180, 180))
        self.assertEqual((self.credited("a.jsonl"), self.credited("b.jsonl")), (150, 30))

    # ---- Privacy and compatibility -------------------------------------------------

    def test_evidence_is_local_compact_and_reveals_no_request(self):
        self.write("b.jsonl", self.request("shared"), self.request("b-1", 20, minutes=1))
        self.scan()
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (170, 170))
        text = Path(USAGE._LEDGER_FILE).read_text(encoding="utf-8")
        for secret in ("shared", "own-a", "b-1", "req-", "a.jsonl", "b.jsonl", str(self.project)):
            self.assertNotIn(secret, text)
        days = self.ledger()["tools"]["claude"]
        rows = list(days[self.day]["_sources"].values())
        for row in rows:
            self.assertLessEqual({"n", "id", "m"}, set(row["_claude_held"]))
            self.assertLessEqual(set(row["_claude_held"]), {"n", "id", "m", "out"})
            self.assertRegex(row["_claude_held"]["id"], r"^[0-9a-f]{32}$")
            self.assertRegex(row["_claude_held"].get("out", ""), r"^[0-9,-]*$")
        (proof,) = [row["_claude_ceded"] for row in rows if "_claude_ceded" in row]
        self.assertEqual(set(proof), {"n", "id", "keep", "to"})
        self.assertEqual(list(proof["to"].values()), [100])
        # The evidence is in no total, and in neither the synced ledger copy nor a synced row.
        self.assertFalse(set(days[self.day]) & set(EVIDENCE))
        exported = json.dumps([USAGE._claude_sync_days(days),
                               [USAGE._sync_ledger_row(row) for row in rows]])
        for field in EVIDENCE:
            self.assertIn(field, text)
            self.assertNotIn(field, exported)
        # A collector without this change sums source rows with this helper. It must not fail.
        USAGE._ledger_values(rows[0], rows[-1])

    def test_upgrade_marks_existing_sources_without_reparsing_or_changing_totals(self):
        self.write("b.jsonl", self.request("shared"), self.request("b-1", 20, minutes=1))
        self.write("c.jsonl", self.request("c-1", 30))
        # The cache and ledger of a collector without marks: the previous view, no evidence.
        with patch.multiple(USAGE, _CLAUDE_QUOTA_VIEW="quota-claude-v2",
                            _claude_copy_evidence=lambda *args: {},
                            _claude_copy_sources=lambda *args: None):
            self.assertEqual(self.scan(), (150, 150))
            self.assertEqual(self.scan(), (150, 150))
        before = self.ledger()["tools"]["claude"]
        self.assertNotIn("_claude_held", json.dumps(before))
        with patch.object(USAGE, "_claude_read_entry", side_effect=AssertionError("unexpected reparse")):
            for _ in range(2):
                self.assertEqual(self.scan(), (150, 150))
        after = self.ledger()["tools"]["claude"]
        for dk, day in after.items():
            for source, row in day["_sources"].items():
                self.assertIn("_claude_held", row)
                self.assertEqual({k: v for k, v in row.items() if k != "_claude_held"},
                                 before[dk]["_sources"][source])
        # The marked sources now hand a later copy over at once.
        self.copy_of_shared("a.jsonl")
        self.assertEqual(self.scan(), (200, 200))


if __name__ == "__main__":
    unittest.main()
