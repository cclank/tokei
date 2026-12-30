"""Offline regressions for Claude replay selection and cumulative session usage."""
import json
import random
import tempfile
import unittest
from datetime import timedelta
from itertools import permutations
from pathlib import Path
from unittest.mock import patch

from test_claude_side_usage import HAIKU, OPUS, assistant, cost_state
from test_codex_limits import USAGE


class ClaudeWorkflowAccountingTests(unittest.TestCase):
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
        self.now = self.bounds["today"].replace(hour=12)

    def write(self, name, *rows, append=False):
        path = self.project / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a" if append else "w", encoding="utf-8") as out:
            out.write("\n".join(rows) + "\n")
        return path

    def scan(self):
        cache = USAGE._load_scan_cache(scan_summary=True)
        ranges = USAGE.scan_claude(self.bounds, cache)["ranges"]
        quota = sorted(row[2] for row in USAGE._quota_claude_events(cache))
        USAGE._save_scan_cache(cache)
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
        return ranges, quota

    def test_nested_agents_stay_on_request_day_and_only_the_remainder_is_inferred(self):
        earlier = self.now - timedelta(days=1)
        for i, subdir in enumerate(("workflows/wf-1", "workflows/wf-1/steps/s1",
                                    "agent-parent/subagents")):
            self.write(f"s{i}.jsonl", assistant(f"main-{i}", self.now, inp=10),
                       cost_state(f"s{i}", {OPUS: {"in": 130}}))
            child = json.loads(assistant(f"agent-{i}", earlier, inp=100))
            child["isSidechain"] = True
            self.write(f"s{i}/subagents/{subdir}/agent-{i}.jsonl", json.dumps(child))
        for _ in range(2):
            ranges, quota = self.scan()
            self.assertEqual(ranges["yesterday"]["in"], 300)
            self.assertEqual(ranges["today"]["in"], 90)
            self.assertEqual(ranges["all"]["in"], 390)
            self.assertEqual(quota, sorted([10, 20, 100] * 3))
            self.assertAlmostEqual(ranges["all"]["cost"], USAGE._claude_event_cost(
                {"model": OPUS, "in": 390}))

    def test_upgrade_recomputes_unchanged_workflow_and_keeps_archived_source(self):
        self.write("s.jsonl", assistant("main", self.now, inp=10), cost_state("s", {OPUS: {"in": 130}}))
        self.write("s/subagents/workflows/w/agent-1.jsonl", assistant("child", self.now, inp=100))
        archived = self.write("archived.jsonl", assistant("other", self.now, inp=7))
        # Reproduce the v1.0.68 day and quota shards, including a deleted source.
        with patch.multiple(USAGE, _CLAUDE_ACCOUNTING_VERSION=5, _claude_subagent_parent=lambda _: None):
            self.assertEqual(self.scan()[0]["all"]["in"], 237)
            archived.unlink()
            self.assertEqual(self.scan()[0]["all"]["in"], 237)
        with patch.object(USAGE, "_claude_read_entry", side_effect=AssertionError("unexpected reparse")):
            for _ in range(2):
                ranges, quota = self.scan()
                self.assertEqual(ranges["all"]["in"], 137)
                self.assertEqual(quota, [10, 20, 100])

    def test_late_and_removed_workflow_keeps_one_charge_on_the_original_day(self):
        self.write("s.jsonl", assistant("main", self.now, inp=10), cost_state("s", {OPUS: {"in": 130}}))
        self.assertEqual(self.scan()[0]["all"]["in"], 130)
        for cycle in range(2):
            path = self.write("s/subagents/workflows/w/agent-a.jsonl",
                              assistant("child", self.now - timedelta(days=1), inp=100))
            for action in ("present", "removed", "cold"):
                with self.subTest(cycle=cycle, action=action):
                    if action == "removed":
                        path.unlink()
                    if action == "cold":
                        USAGE._remove_scan_cache_files()
                    ranges, quota = self.scan()
                    self.assertEqual((ranges["yesterday"]["in"], ranges["today"]["in"],
                                      ranges["all"]["in"]), (100, 30, 130))
                    self.assertEqual(sum(quota), 130)
                    self.assertAlmostEqual(ranges["all"]["cost"],
                                           USAGE._claude_event_cost({"model": OPUS, "in": 130}))
                    for summary in (False, True):
                        cache = USAGE._load_scan_cache(scan_summary=summary)
                        review = USAGE.build_wrapped("all", refresh=False, _cache=cache)
                        self.assertEqual(review["total_tokens"], 130)
                        daily = USAGE.build_daily_costs("all", refresh=False, _cache=cache)["daily"]
                        self.assertEqual({d["date"]: d["tokens"] for d in daily},
                                         {self.now.date().isoformat(): 30,
                                          (self.now - timedelta(days=1)).date().isoformat(): 100})
        self.write("s.jsonl", assistant("later", self.now + timedelta(seconds=1), inp=15),
                   cost_state("s", {OPUS: {"in": 160}}), append=True)
        ranges, quota = self.scan()
        self.assertEqual((ranges["today"]["in"], ranges["all"]["in"], sum(quota)), (60, 160, 160))
        ledger = Path(USAGE._LEDGER_FILE).read_text(encoding="utf-8")
        self.assertNotIn("agent-a.jsonl", ledger)
        self.assertNotIn("workflows/w", ledger)
        days = json.loads(ledger)["tools"]["claude"]
        self.assertNotIn("_claude_settled", json.dumps(USAGE._claude_sync_days(days)))
        self.assertIn("_claude_settled", json.dumps(days))

    def test_exactly_covered_child_does_not_reappear_in_parent_after_cleanup(self):
        self.write("s.jsonl", assistant("main", self.now, inp=10), cost_state(
            "s", {OPUS: {"in": 10}, HAIKU: {"in": 80, "cw": 25, "cw1": 25, "ws": 1}}))
        child = self.write("s/subagents/agent-a.jsonl", assistant(
            "sub", self.now, model=HAIKU, inp=80, cw=25, cw5=0, cw1=25, searches=1))
        before = self.scan()[0]["all"]
        child.unlink()
        after = self.scan()[0]["all"]
        self.assertEqual((after["in"], after["cw"]), (90, 25))
        self.assertEqual(after["models"][HAIKU]["ws"], 1)
        self.assertAlmostEqual(after["cost"], before["cost"])

    def test_missing_model_keeps_baseline_and_intervening_messages(self):
        self.write("s.jsonl", assistant("main", self.now, inp=100),
                   cost_state("s", {OPUS: {"in": 100}, HAIKU: {"in": 50}}),
                   assistant("child", self.now, model=HAIKU, inp=30, cr=100, searches=1),
                   cost_state("s", {OPUS: {"in": 120}}))
        first, _ = self.scan()
        self.assertEqual(first["all"]["models"][OPUS]["in"], 120)
        self.write("s.jsonl", assistant("next", self.now, inp=10),
                   cost_state("s", {OPUS: {"in": 130}, HAIKU: {"in": 80, "cr": 105, "ws": 1}}),
                   append=True)
        for _ in range(2):
            ranges, quota = self.scan()
            haiku = ranges["all"]["models"][HAIKU]
            self.assertEqual((haiku["in"], haiku["cr"], haiku["ws"]), (80, 105, 1))
            self.assertEqual(ranges["all"]["models"][OPUS]["in"], 130)
            self.assertEqual(quota, [5, 10, 20, 50, 100, 130])

    def test_model_first_reported_late_and_unrelated_background_usage(self):
        self.write("s.jsonl", assistant("main", self.now, inp=100),
                   cost_state("s", {HAIKU: {"in": 100}}),
                   assistant("next", self.now, inp=10),
                   cost_state("s", {HAIKU: {"in": 100}, "anthropic/claude-opus-5.5[1m]": {"in": 110}}))
        ranges, quota = self.scan()
        self.assertEqual(ranges["all"]["models"][HAIKU]["in"], 100)
        self.assertEqual(ranges["all"]["models"][OPUS]["in"], 110)
        self.assertEqual(quota, [10, 100, 100])

    def test_background_only_model_can_return_with_a_known_alias(self):
        self.write("s.jsonl", assistant("first", self.now, inp=10),
                   cost_state("s", {OPUS: {"in": 10}, HAIKU: {"in": 50}}),
                   cost_state("s", {OPUS: {"in": 20}}),
                   cost_state("s", {OPUS: {"in": 20}, "anthropic/claude-haiku-5.5[1m]": {"in": 60}}))
        ranges, quota = self.scan()
        self.assertEqual(ranges["all"]["models"][HAIKU]["in"], 60)
        self.assertEqual(quota, [10, 10, 10, 50])

    def test_pending_gateway_deductions_follow_the_reported_group(self):
        group = "group/pool"
        routed = json.loads(assistant("routed", self.now, model=group, inp=100))
        routed["message"]["responseModel"] = OPUS
        self.write("s.jsonl", json.dumps(routed),
                   cost_state("s", {HAIKU: {"in": 10}}),
                   assistant("next", self.now, model=HAIKU, inp=5),
                   cost_state("s", {group: {"in": 100}, HAIKU: {"in": 15}}))
        ranges, quota = self.scan()
        self.assertEqual(ranges["all"]["in"], 115)
        self.assertEqual(quota, [5, 10, 100])

    def test_omitted_model_preserves_real_background_increment_and_write_tiers(self):
        self.write("s.jsonl", assistant("first", self.now, model=HAIKU, cw=20, cw5=20, cw1=0),
                   cost_state("s", {HAIKU: {"cw": 20, "cw5": 20}}),
                   assistant("intervening", self.now, model=HAIKU, cw=50, cw5=0, cw1=50),
                   cost_state("s", {OPUS: {"in": 10}}),
                   assistant("next", self.now, inp=10),
                   cost_state("s", {HAIKU: {"cw": 100, "cw5": 50, "cw1": 50}, OPUS: {"in": 20}}))
        ranges, quota = self.scan()
        self.assertEqual(quota, [10, 10, 20, 30, 50])
        self.assertAlmostEqual(ranges["all"]["models"][HAIKU]["cost"],
                               USAGE._claude_event_cost({"model": HAIKU, "cw": 100, "cw5": 50, "cw1": 50}))

    def test_real_reset_discards_pending_usage_from_previous_run(self):
        self.write("s.jsonl", assistant("main", self.now, inp=100),
                   assistant("old", self.now, model=HAIKU, inp=40),
                   cost_state("s", {OPUS: {"in": 100}}),
                   assistant("new", self.now, inp=5),
                   cost_state("s", {OPUS: {"in": 5}, HAIKU: {"in": 50}}))
        self.assertEqual(self.scan()[0]["all"]["models"][HAIKU]["in"], 90)


class ClaudeReplayTests(unittest.TestCase):
    def test_replay_cannot_replace_an_unrelated_primary_request_in_any_order(self):
        rows = [("agent", {"mid": "m", "request_id": "r1", "in": 20, "sidechain": True}),
                ("a", {"mid": "m", "request_id": "r2", "in": 50}),
                ("b", {"mid": "m", "request_id": "r1", "in": 60})]
        for order in permutations(rows):
            with self.subTest(order=[path for path, _ in order]):
                winners = USAGE._dedupe_claude_events(order)
                self.assertEqual(sorted((e["request_id"], e["in"]) for _, e in winners),
                                 [("r1", 60), ("r2", 50)])

    def test_idless_desktop_mirror_does_not_add_a_third_request(self):
        rows = [("a", {"mid": "m", "request_id": "r1", "in": 50}),
                ("b", {"mid": "m", "request_id": "r2", "in": 70}),
                ("mirror", {"mid": "m", "desktop": True, "in": 50})]
        for order in permutations(rows):
            winners = USAGE._dedupe_claude_events(order)
            self.assertEqual(sorted((s, e["in"]) for s, e in winners), [("a", 50), ("b", 70)])

    def test_equal_copies_have_a_stable_source_in_either_scan_order(self):
        event = {"mid": "m", "request_id": "r", "in": 100, "line": 1}
        rows = [("a", event), ("b", dict(event))]
        self.assertEqual(USAGE._dedupe_claude_events(rows),
                         USAGE._dedupe_claude_events(reversed(rows)))

    def test_seeded_replays_and_streamed_blocks_keep_distinct_requests(self):
        rng = random.Random(193)
        rows = []
        expected = []
        for mid in range(12):
            for rid in range(3):
                amount = rng.randint(5, 100)
                event = {"mid": str(mid), "request_id": str(rid), "in": amount}
                rows.extend([("main", event), ("main", {**event, "in": amount - 1}),
                             ("agent", dict(event, sidechain=True))])
                expected.append((str(mid), str(rid), amount))
        for _ in range(30):
            rng.shuffle(rows)
            winners = USAGE._dedupe_claude_events(iter(rows))
            self.assertEqual(sorted((e["mid"], e["request_id"], e["in"]) for _, e in winners),
                             sorted(expected))
