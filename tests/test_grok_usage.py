import contextlib
import io
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock
from urllib.parse import quote

try:
    from .test_codex_limits import USAGE
except ImportError:
    from test_codex_limits import USAGE


def write_json(path, payload):
    path.write_text(json.dumps(payload), encoding="utf-8")


def write_jsonl(path, records, mode="w"):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open(mode, encoding="utf-8") as file:
        for record in records:
            file.write(json.dumps(record) + "\n")


def usage_line(sid, timestamp, loop, prompt, cached, completion, reasoning):
    return {
        "ts": timestamp,
        "msg": "shell.turn.inference_done",
        "sid": sid,
        "ctx": {
            "loop_index": loop,
            "prompt_tokens": prompt,
            "cached_prompt_tokens": cached,
            "completion_tokens": completion,
            "reasoning_tokens": reasoning,
        },
    }


class GrokUsageTests(unittest.TestCase):
    def setUp(self):
        self.old_home = USAGE.GROK_HOME
        self.old_dir = USAGE.GROK_DIR
        self.old_log = USAGE.GROK_LOG
        self.old_cache = USAGE._SCAN_CACHE_FILE

    def tearDown(self):
        USAGE.GROK_HOME = self.old_home
        USAGE.GROK_DIR = self.old_dir
        USAGE.GROK_LOG = self.old_log
        USAGE._SCAN_CACHE_FILE = self.old_cache

    def configure(self, root):
        USAGE.GROK_HOME = str(root)
        USAGE.GROK_DIR = str(root / "sessions")
        USAGE.GROK_LOG = str(root / "logs" / "unified.jsonl")
        USAGE._SCAN_CACHE_FILE = str(root / "scan-cache.json")

    def create_session(self, root, sid, project, timestamp, with_signals=True):
        session = root / "sessions" / quote(project, safe="") / sid
        session.mkdir(parents=True)
        write_json(session / "summary.json", {
            "info": {"id": sid},
            "created_at": timestamp,
            "updated_at": timestamp,
            "current_model_id": "grok-4.5",
        })
        if with_signals:
            write_json(session / "signals.json", {
                "turnCount": 3,
                "toolCallCount": 2,
                "sessionDurationSeconds": 60,
                "contextTokensUsed": 1000,
                "contextWindowTokens": 10000,
                "latencySampleCount": 2,
                "avgTimeToFirstTokenMs": 500,
                "avgResponseTimeMs": 1500,
            })
        write_jsonl(session / "events.jsonl", [
            {"type": "turn_started"},
            {"type": "turn_ended", "outcome": "completed"},
            {"type": "turn_ended", "outcome": "cancelled"},
            {"type": "turn_ended", "outcome": "error"},
        ])
        (session / "updates.jsonl").write_text("", encoding="utf-8")
        return session

    def test_real_usage_is_split_deduplicated_incremental_and_old_records_are_ignored(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            now = datetime.now().astimezone().replace(microsecond=0).isoformat()
            sid = "019f-test-session"
            self.create_session(root, sid, "/tmp/grok-project", now)
            log = root / "logs" / "unified.jsonl"
            old_format = {"ts": now, "msg": "shell.turn.inference_done", "sid": sid,
                          "ctx": {"loop_index": 0, "model_elapsed_ms": 100}}
            first = usage_line(sid, now, 1, 1000, 800, 100, 30)
            second = usage_line(sid, now, 2, 500, 100, 50, 10)
            write_jsonl(log, [old_format, first, first, second])

            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            result = USAGE.scan_grok(USAGE.range_bounds(), cache)
            with mock.patch.object(
                USAGE, "_grok_usage_record",
                side_effect=AssertionError("unchanged Grok log was reparsed"),
            ):
                cached_result = USAGE.scan_grok(USAGE.range_bounds(), cache)

            later = (datetime.now().astimezone() + timedelta(seconds=1)).replace(microsecond=0).isoformat()
            write_jsonl(log, [usage_line(sid, later, 3, 200, 150, 20, 5)], mode="a")
            appended = USAGE.scan_grok(USAGE.range_bounds(), cache)

        usage = result["ranges"]["all"]
        self.assertEqual(usage["in"], 600)
        self.assertEqual(usage["cr"], 900)
        self.assertEqual(usage["out"], 110)
        self.assertEqual(usage["reason"], 40)
        self.assertAlmostEqual(usage["cost"], 0.00237, places=8)
        self.assertAlmostEqual(usage["models"]["grok-4.5"]["cost"], 0.00237, places=8)
        self.assertEqual(usage["usage_calls"], 2)
        self.assertEqual(usage["errors"], 1)
        self.assertEqual(usage["cancellations"], 1)
        self.assertEqual(cached_result["ranges"]["all"]["usage_calls"], 2)
        self.assertEqual(appended["ranges"]["all"]["usage_calls"], 3)
        self.assertEqual(len(cache["grok_usage"]["records"]), 3)

    def test_same_inode_rewrite_invalidates_incremental_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            now = datetime.now().astimezone().replace(microsecond=0).isoformat()
            sid = "019f-rewrite-session"
            self.create_session(root, sid, "/tmp/rewrite", now, with_signals=False)
            log = root / "logs" / "unified.jsonl"
            write_jsonl(log, [usage_line(sid, now, 1, 1000, 800, 100, 30)])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            first = USAGE.scan_grok(USAGE.range_bounds(), cache)

            before = log.stat()
            write_jsonl(log, [usage_line(sid, now, 1, 2000, 700, 200, 40)])
            self.assertEqual(log.stat().st_size, before.st_size)
            # Windows 两次快速写入可能拿到相同 mtime，确定性覆盖该情况。
            os.utime(log, ns=(before.st_atime_ns, before.st_mtime_ns))
            second = USAGE.scan_grok(USAGE.range_bounds(), cache)

        self.assertEqual(first["ranges"]["all"]["in"], 200)
        self.assertEqual(second["ranges"]["all"]["in"], 1300)
        self.assertEqual(second["ranges"]["all"]["cr"], 700)
        self.assertEqual(second["ranges"]["all"]["usage_calls"], 1)

    def test_daily_wrapped_and_projects_use_real_usage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            now = datetime.now().astimezone().replace(microsecond=0)
            timestamp = now.isoformat()
            day_key = now.date().isoformat()
            sid = "019f-project-session"
            project = "/tmp/grok-build-project"
            self.create_session(root, sid, project, timestamp, with_signals=False)
            write_jsonl(root / "logs" / "unified.jsonl", [
                usage_line(sid, timestamp, 1, 1000, 800, 100, 30),
            ])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            result = USAGE.scan_grok(USAGE.range_bounds(), cache)
            USAGE._cache_dashboard_days(cache, USAGE._GROK_DAYS_CACHE_KEY, result["days"])
            USAGE._save_scan_cache(cache)

            daily = USAGE.build_daily_costs("all", refresh=False)
            wrapped = USAGE.build_wrapped("all", refresh=False)
            output = io.StringIO()
            with mock.patch.object(USAGE, "_scan_usage", return_value=cache), \
                    mock.patch.object(USAGE, "_detect_local_servers", return_value={}), contextlib.redirect_stdout(output):
                USAGE.projects()
            projects = json.loads(output.getvalue())

        row = next(item for item in daily["daily"] if item["date"] == day_key)
        self.assertEqual((row["g_in"], row["g_cr"], row["g_out"], row["g_reason"]),
                         (200, 800, 70, 30))
        self.assertEqual(row["tokens"], 1100)
        self.assertEqual(wrapped["total_tokens"], 1100)
        self.assertEqual(wrapped["hours"][now.hour], 1100)
        project_row = next(item for item in projects if item["path"] == project)
        self.assertEqual(project_row["sessions"], 1)
        self.assertEqual(project_row["tokens"], 1100)
        self.assertEqual(project_row["top_model"], "Grok 4.5 (Grok Build)")

    def test_cost_flows_to_card_dashboard_wrapped_and_project(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            now = datetime.now().astimezone().replace(microsecond=0)
            timestamp = now.isoformat()
            day_key = now.date().isoformat()
            sid = "019f-cost-session"
            project = "/tmp/grok-cost-project"
            self.create_session(root, sid, project, timestamp, with_signals=False)
            write_jsonl(root / "logs" / "unified.jsonl", [
                usage_line(sid, timestamp, 1, 2_000_000, 1_000_000, 200_000, 50_000),
            ])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            result = USAGE.scan_grok(USAGE.range_bounds(), cache)
            USAGE._cache_dashboard_days(cache, USAGE._GROK_DAYS_CACHE_KEY, result["days"])
            USAGE._save_scan_cache(cache)

            daily = USAGE.build_daily_costs("all", refresh=False)
            wrapped = USAGE.build_wrapped("all", refresh=False)
            output = io.StringIO()
            with mock.patch.object(USAGE, "_scan_usage", return_value=cache), \
                    mock.patch.object(USAGE, "_detect_local_servers", return_value={}), contextlib.redirect_stdout(output):
                USAGE.projects()
            projects = json.loads(output.getvalue())

        expected = 3.5
        usage = result["ranges"]["all"]
        self.assertAlmostEqual(usage["cost"], expected, places=6)
        self.assertAlmostEqual(usage["models"]["grok-4.5"]["cost"], expected, places=6)
        row = next(item for item in daily["daily"] if item["date"] == day_key)
        self.assertEqual(row["grok"], expected)
        self.assertEqual(row["total"], expected)
        model = next(item for item in daily["models"] if item["tool"] == "grok")
        self.assertEqual(model["cost"], expected)
        self.assertAlmostEqual(wrapped["total_cost"], expected, places=6)
        project_row = next(item for item in projects if item["path"] == project)
        self.assertAlmostEqual(project_row["cost"], expected, places=6)

    def test_grok_46_uses_high_context_price_at_200k_prompt_tokens(self):
        below_threshold = {"in": 149_999, "cr": 50_000, "out": 10_000, "reason": 0}
        at_threshold = {"in": 150_000, "cr": 50_000, "out": 10_000, "reason": 0}

        self.assertAlmostEqual(
            USAGE._grok_usage_cost(below_threshold, "grok-4.6"),
            0.384998,
            places=8,
        )
        self.assertAlmostEqual(
            USAGE._grok_usage_cost(at_threshold, "grok-4.6"),
            0.77,
            places=8,
        )

    def test_usage_is_classified_by_inference_timestamp(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            now = datetime.now().astimezone().replace(microsecond=0)
            yesterday = now - timedelta(days=1)
            sid = "019f-cross-day-session"
            self.create_session(root, sid, "/tmp/cross-day", now.isoformat(), with_signals=False)
            write_jsonl(root / "logs" / "unified.jsonl", [
                usage_line(sid, yesterday.isoformat(), 1, 2000, 1000, 200, 50),
                usage_line(sid, now.isoformat(), 2, 1000, 800, 100, 30),
            ])
            result = USAGE.scan_grok(USAGE.range_bounds(), {"v": USAGE._SCAN_CACHE_VERSION})

        today = result["ranges"]["today"]
        previous = result["ranges"]["yesterday"]
        self.assertEqual(today["in"] + today["cr"] + today["out"] + today["reason"], 1100)
        self.assertEqual(previous["in"] + previous["cr"] + previous["out"] + previous["reason"], 2200)

    def test_grok_agent_host_persisted_turn_recovers_card_and_dashboard_usage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            now = datetime.now().astimezone()
            project = str(Path(tmp) / "project")
            sid = "agent-host-session"
            state = root / "agent-host" / "sessions" / sid
            state.mkdir(parents=True)
            write_json(state / "meta.json", {"workspacePaths": [project]})
            counts = {"inputTokens": 1000, "outputTokens": 200,
                      "cachedReadTokens": 700, "cacheCreationTokens": 50,
                      "reasoningTokens": 80, "modelCalls": 4}
            snapshot = {"sessionId": sid, "session": counts, "turns": [{
                "turnId": "completed-turn", "endedAt": now.isoformat(), **counts,
                "costUsdTicks": 2_400_000_000,
                "modelUsage": {"grok-4.7": counts},
            }]}
            write_json(state / "usage.json", snapshot)
            duplicate = root / "agent-host-daemon" / "sessions" / sid
            duplicate.mkdir(parents=True)
            write_json(duplicate / "usage.json", snapshot)
            # The same logical file can exist in both stores during a migration.
            result = USAGE.scan_grok(USAGE.range_bounds(), {})
            live = result["ranges"]["today"]
            self.assertEqual(tuple(live[key] for key in ("in", "out", "cr", "cw", "reason")),
                             (250, 120, 700, 50, 80))
            self.assertEqual((live["usage_calls"], live["turns"]), (4, 1))
            self.assertEqual(USAGE._format_token_models(live["models"])[0]["requests"], 4)
            self.assertNotIn("perf", live)
            self.assertAlmostEqual(live["cost"], 0.24)
            day = result["days"][now.date().isoformat()]
            self.assertEqual(day["tokens"], 1200)
            self.assertEqual(day["models"]["grok-4.7"]["cw"], 50)
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            USAGE._cache_dashboard_days(cache, USAGE._GROK_DAYS_CACHE_KEY, result["days"])
            USAGE._save_scan_cache(cache)
            daily = next(r for r in USAGE.build_daily_costs("all", refresh=False)["daily"]
                         if r["date"] == now.date().isoformat())
            self.assertEqual((daily["tokens"], daily["g_cw"]), (1200, 50))
            (state / "usage.json").unlink()
            (duplicate / "usage.json").unlink()
            retained = USAGE.scan_grok(USAGE.range_bounds(), {})["ranges"]["today"]
            self.assertEqual(retained["cw"], 50)
            self.assertEqual(retained["usage_calls"], 4)
            self.assertEqual(USAGE._format_token_models(retained["models"])[0]["requests"], 4)

    def test_saved_turn_speed_pairs_generation_phases_without_tool_or_wait_time(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            start = datetime.now().astimezone().replace(microsecond=0) - timedelta(minutes=3)
            sid = "phase-timing-session"
            folder = root / "agent-host" / "sessions" / sid
            folder.mkdir(parents=True)
            snapshot_path = folder / "usage.json"
            log = root / "logs" / "unified.jsonl"
            cache = {}

            def stamp(seconds):
                return (start + timedelta(seconds=seconds)).isoformat()

            def phase(seconds, before, after, elapsed_ms, pid=17):
                return {"ts": stamp(seconds), "sid": sid, "pid": pid, "msg": "turn.phase_transition",
                        "ctx": {"from": before, "to": after, "phase_elapsed_ms": elapsed_ms}}

            def finished(at):
                return {"ts": stamp(at), "sid": sid, "pid": 17, "msg": "turn.complete",
                        "ctx": {"elapsed_ms": 30500, "ok": True}}

            counts = {"inputTokens": 1200, "outputTokens": 400,
                      "reasoningTokens": 250, "modelCalls": 2}
            turn = {"turnId": "one", "endedAt": stamp(30), **counts,
                    "modelUsage": {"grok-4.7": counts}}
            write_json(snapshot_path, {"sessionId": sid, "turns": [turn]})
            phases = [
                phase(2, "waiting_model", "thinking", 2000),
                phase(3, "thinking", "responding", 1000),
                phase(4, "responding", "tool_running", 1000),
                phase(10, "waiting_model", "thinking", 7000, pid=18),
                phase(24, "tool_running", "waiting_model", 20000),
                phase(27, "waiting_model", "thinking", 3000),
                phase(28, "thinking", "responding", 1000),
            ]
            write_jsonl(log, phases)
            unfinished = USAGE.scan_grok(USAGE.range_bounds(), cache)["ranges"]["all"]
            self.assertEqual((unfinished["out"], unfinished["reason"]), (150, 250))
            self.assertNotIn("perf", unfinished)

            write_jsonl(log, [finished(30.5), finished(30.5)], mode="a")
            result = USAGE.scan_grok(USAGE.range_bounds(), cache)["ranges"]["all"]
            perf = USAGE._perf_summary(result["perf"])
            self.assertEqual(result["usage_calls"], 2)
            self.assertEqual((perf["o"], perf["g"], perf["n"], perf["tps"]), (400, 5, 2, 80))
            self.assertEqual((perf["estimated"], perf["en"], perf["tn"]), (2, 0, 0))
            self.assertEqual(perf["models"]["Grok 4.7"]["tps"], 80)

            log.unlink()
            retained = USAGE.scan_grok(USAGE.range_bounds(), cache)["ranges"]["all"]
            self.assertEqual(USAGE._perf_summary(retained["perf"]), perf)
            # A cold cache has no phase log left. The ledger may restore
            # timing only for the identical call count and token breakdown.
            rebuilt = USAGE.scan_grok(USAGE.range_bounds(), {})["ranges"]["all"]
            self.assertEqual(USAGE._perf_summary(rebuilt["perf"]), perf)

            # The same timeline is unusable if one request is not accounted for.
            wrong_counts = dict(counts, modelCalls=3)
            unmatched = dict(turn, **wrong_counts, modelUsage={"grok-4.7": wrong_counts})
            write_json(snapshot_path, {"sessionId": sid, "turns": [unmatched]})
            result = USAGE.scan_grok(USAGE.range_bounds(), cache)["ranges"]["all"]
            self.assertEqual(result["usage_calls"], 3)
            self.assertNotIn("perf", result)

    def test_saved_timing_rejects_different_model_breakdown_and_partial_history(self):
        old = {"calls": 3, "models": {"m": {"in": 40, "out": 60}}, "perf": {"m": {"n": 3}}}
        fresh = {"calls": 3, "models": {"m": {"in": 40, "out": 60, "requests": 3}}}
        self.assertTrue(USAGE._grok_can_keep_timing(old, fresh))
        self.assertFalse(USAGE._grok_can_keep_timing(old, dict(fresh, calls=2)))
        self.assertFalse(USAGE._grok_can_keep_timing(old, dict(fresh, models={"n": fresh["models"]["m"]})))
        self.assertFalse(USAGE._grok_can_keep_timing(old, dict(fresh, perf={"m": {"n": 1}})))
        fresh["models"]["m"].update({"in": 50, "out": 50})
        self.assertFalse(USAGE._grok_can_keep_timing(old, fresh))

    def test_grok_phase_duration_must_agree_with_adjacent_events(self):
        self.assertIsNone(USAGE._grok_complete_timing([
            (2, "waiting_model", "thinking", 2.0),
            (3, "thinking", "responding", 16.0),
        ], 4, 4000))

    def test_saved_turns_fill_missing_calls_without_recounting_legacy_turns(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / ".grok"
            self.configure(root)
            midnight = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0)
            sid = "upgraded-session"
            log = root / "logs" / "unified.jsonl"
            write_jsonl(log, [
                usage_line(sid, (midnight - timedelta(seconds=15)).isoformat(), 1, 1000, 500, 100, 20),
                usage_line(sid, (midnight + timedelta(seconds=1)).isoformat(), 1, 600, 300, 50, 10),
            ])
            state = root / "agent-host" / "sessions" / sid
            state.mkdir(parents=True)
            write_json(state / "usage.json", {"sessionId": sid, "turns": [
                {"turnId": "covered", "endedAt": midnight.isoformat(), "inputTokens": 1000,
                 "outputTokens": 100, "cachedReadTokens": 500, "modelCalls": 1},
                {"turnId": "partial", "endedAt": (midnight + timedelta(seconds=2)).isoformat(),
                 "inputTokens": 1500, "outputTokens": 150, "cachedReadTokens": 700, "modelCalls": 2},
            ]})
            stats = USAGE.scan_grok(USAGE.range_bounds(), {})["ranges"]
            self.assertEqual(stats["yesterday"]["usage_calls"], 1)
            self.assertEqual(stats["today"]["usage_calls"], 2)
            self.assertEqual(stats["today"]["in"] + stats["today"]["cr"], 1500)
            self.assertEqual(stats["all"]["usage_calls"], 3)


if __name__ == "__main__":
    unittest.main()
