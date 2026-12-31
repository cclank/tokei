import json
import tempfile
import unittest
from datetime import timedelta
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


def compact(record):
    return json.dumps(record, separators=(",", ":"))


def user(uuid, when):
    return compact({"parentUuid": None, "isSidechain": False, "type": "user",
                    "message": {"role": "user", "content": "hi"},
                    "uuid": uuid, "timestamp": when.isoformat()})


def assistant(message_id, when, model="group/smart-split", response_model=None,
              inp=0, out=0, cr=0, cw=0):
    message = {"id": message_id, "model": model,
               "usage": {"input_tokens": inp, "output_tokens": out,
                         "cache_read_input_tokens": cr,
                         "cache_creation_input_tokens": cw}}
    if response_model is not None:
        message["responseModel"] = response_model
    return compact({"parentUuid": None, "isSidechain": False, "type": "assistant",
                    "timestamp": when.isoformat(), "requestId": "req-" + message_id,
                    "cwd": "/tmp/claude-project", "message": message})


class ClaudeMagpieTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.projects = self.root / "projects"
        self.projects.mkdir()
        self.gateway = self.root / "usage.jsonl"
        self.cache = {"v": USAGE._SCAN_CACHE_VERSION,
                      "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
        self.bounds = USAGE.range_bounds()
        self.now = self.bounds["today"].replace(hour=12)
        for attribute, value in (
            ("CLAUDE_DIR", str(self.projects)),
            ("CLAUDE_DESKTOP_DIRS", []),
            ("_SCAN_CACHE_FILE", str(self.root / "scan-cache.json")),
            ("_LEDGER_FILE", str(self.root / "ledger.json")),
            ("_MAGPIE_USAGE_FILE", str(self.gateway)),
        ):
            patcher = mock.patch.object(USAGE, attribute, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def write_session(self, session, lines, append=False):
        folder = self.projects / "project"
        folder.mkdir(exist_ok=True)
        path = folder / f"{session}.jsonl"
        with open(path, "a" if append else "w", encoding="utf-8") as handle:
            handle.write("\n".join(lines) + "\n")
        return path

    def gateway_record(self, response_id, model="glm-5.2", session="s1",
                       group="group/smart-split", when=None):
        return {"agent": "claude", "req": group, "response_id": response_id,
                "native_session": session, "session": session,
                "served": model, "model": model,
                "t": (when or self.now).isoformat()}

    def write_gateway(self, *records, append=False):
        with open(self.gateway, "a" if append else "w", encoding="utf-8") as handle:
            for record in records:
                handle.write(json.dumps(record) + "\n")

    def scan(self, cache=None, key="all"):
        return USAGE.scan_claude(self.bounds, self.cache if cache is None else cache)["ranges"][key]

    def expected_cost(self, model, inp, out, cr, cw):
        price = USAGE.price_for(model)
        return (inp * price["in"] + out * price["out"]
                + cr * price["cache_read"] + cw * price["write5m"]) / 1_000_000

    def test_direct_response_model_wins_without_gateway_lookup(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_direct", self.now, model="group/smart-split",
                      response_model="glm-5.2", inp=100, out=20, cr=300, cw=40),
        ])
        with mock.patch.object(USAGE, "_magpie_route_groups",
                               side_effect=AssertionError("gateway must not be read")):
            result = self.scan()
        self.assertEqual(set(result["models"]), {"z-ai/glm-5.2"})
        self.assertAlmostEqual(result["cost"], self.expected_cost("z-ai/glm-5.2", 100, 20, 300, 40),
                               places=12)

    def test_gateway_backfill_prices_real_model_and_keeps_response_id_out_of_ledger(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_route_1", self.now, model="group/smart-split",
                      inp=1000, out=50, cr=2000, cw=100),
        ])
        self.write_gateway(self.gateway_record("msg_route_1", model="glm-5.2"))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"z-ai/glm-5.2"})
        self.assertEqual((result["in"], result["out"], result["cr"], result["cw"]),
                         (1000, 50, 2000, 100))
        self.assertAlmostEqual(result["cost"], self.expected_cost("z-ai/glm-5.2", 1000, 50, 2000, 100),
                               places=12)
        USAGE.ledger_flush()
        self.assertNotIn("msg_route_1", (self.root / "ledger.json").read_text(encoding="utf-8"))

    def test_unresolved_route_group_costs_zero_and_avoids_fallback_price(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_glm_free", self.now, model="group/glm-free",
                      inp=1000, out=100, cr=5000, cw=0),
        ])
        result = self.scan()
        self.assertEqual(set(result["models"]), {"group/glm-free"})
        self.assertEqual(result["models"]["group/glm-free"]["cost"], 0.0)
        self.assertEqual(result["cost"], 0.0)
        self.assertEqual(USAGE.nice_model("group/glm-free"), "路由模型未识别")
        self.assertIsNone(USAGE._pricing_id("group/glm-free"))
        self.assertIsNone(USAGE._resolve_id("group/free-pool"))
        self.assertEqual(USAGE.price_for("group/glm-free"),
                         {"in": 0.0, "out": 0.0, "cache_read": 0.0, "write5m": 0.0, "write1h": 0.0})
        self.assertEqual(USAGE._claude_event_cost(
            {"model": "group/glm-free", "in": 1000, "out": 100, "cr": 5000, "cw": 0}), 0.0)

    def test_late_gateway_record_replaces_model_without_double_counting_ledger(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_late", self.now, model="group/smart-split",
                      inp=1000, out=50, cr=2000, cw=0),
        ])
        first = self.scan()
        self.assertEqual(set(first["models"]), {"group/smart-split"})
        self.assertEqual(first["cost"], 0.0)
        USAGE.ledger_flush()
        USAGE._LEDGER_CACHE["data"] = None
        USAGE._LEDGER_CACHE["dirty"] = False
        self.write_gateway(self.gateway_record("msg_late", model="kimi-k3"))
        second = self.scan()
        self.assertEqual(set(second["models"]), {"moonshotai/kimi-k3"})
        self.assertEqual((second["in"], second["out"], second["cr"], second["cw"]),
                         (1000, 50, 2000, 0))
        self.assertAlmostEqual(second["cost"],
                               self.expected_cost("moonshotai/kimi-k3", 1000, 50, 2000, 0),
                               places=12)
        USAGE._LEDGER_CACHE["urgent"] = True  # 绕过仅今天变化时的 10 分钟落盘节流
        USAGE.ledger_flush()
        ledger = json.loads((self.root / "ledger.json").read_text(encoding="utf-8"))
        day = next(iter(ledger["tools"]["claude"].values()))
        self.assertEqual(set(day["models"]), {"moonshotai/kimi-k3"})
        self.assertEqual((day["in"], day["out"], day["cr"]), (1000, 50, 2000))
        self.assertAlmostEqual(day["cost"], second["cost"], places=12)

    def test_failed_lookup_records_signature_and_retries_only_after_gateway_changes(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_pending", self.now, model="group/smart-split",
                      inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_other", session="s-other"))
        first = self.scan()
        self.assertEqual(set(first["models"]), {"group/smart-split"})
        self.assertEqual(first["cost"], 0.0)
        with mock.patch.object(USAGE, "_magpie_route_groups",
                               side_effect=AssertionError("unchanged gateway must not be re-read")):
            self.assertEqual(self.scan(), first)
        self.write_gateway(self.gateway_record("msg_pending", model="glm-5.2"), append=True)
        second = self.scan()
        self.assertEqual(set(second["models"]), {"z-ai/glm-5.2"})
        self.assertAlmostEqual(second["cost"], self.expected_cost("z-ai/glm-5.2", 100, 20, 30, 0),
                               places=12)

    def test_session_mismatch_stays_unresolved(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_a", self.now, model="group/smart-split", inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_a", model="glm-5.2", session="s-other"))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"group/smart-split"})
        self.assertEqual(result["cost"], 0.0)

    def test_conflicting_answers_for_same_session_stay_unresolved(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_a", self.now, model="group/smart-split", inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_a", model="glm-5.2", session="s1"),
                           self.gateway_record("msg_a", model="kimi-k3", session="s1"))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"group/smart-split"})
        self.assertEqual(result["cost"], 0.0)

    def test_sessionless_record_is_ambiguous_across_sessions(self):
        for session in ("s1", "s2"):
            self.write_session(session, [
                user("u-" + session, self.now),
                assistant("msg_shared", self.now, model="group/smart-split",
                          inp=100, out=20, cr=30, cw=0),
            ])
        self.write_gateway(self.gateway_record("msg_shared", model="glm-5.2", session=None))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"group/smart-split"})
        self.assertEqual(result["cost"], 0.0)

    def test_sessionless_gateway_record_resolves_only_when_unambiguous(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_unique", self.now, model="group/smart-split",
                      inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_unique", model="glm-5.2", session=None))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"z-ai/glm-5.2"})

    def test_symlink_gateway_is_ignored(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_link", self.now, model="group/smart-split",
                      inp=100, out=20, cr=30, cw=0),
        ])
        target = self.root / "real-usage.jsonl"
        target.write_text(json.dumps(self.gateway_record("msg_link", model="glm-5.2")) + "\n",
                          encoding="utf-8")
        self.gateway.symlink_to(target)
        result = self.scan()
        self.assertEqual(set(result["models"]), {"group/smart-split"})
        self.assertIsNone(USAGE._magpie_file_signature())

    def test_summary_only_cache_backfills_from_canonical_shards_when_gateway_changes(self):
        log = self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_shard", self.now, model="group/smart-split",
                      inp=100, out=20, cr=300, cw=0),
        ])
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            first = self.scan()
            self.assertEqual(set(first["models"]), {"group/smart-split"})
            USAGE._save_scan_cache(self.cache)
            summary_cache = USAGE._load_scan_cache(scan_summary=True)
            self.assertIsInstance(summary_cache["claude"], USAGE._ClaudeScanSummary)
            self.write_gateway(self.gateway_record("msg_shard", model="glm-5.2"))
            second = USAGE.scan_claude(self.bounds, summary_cache)["ranges"]["all"]
            self.assertNotIsInstance(summary_cache["claude"], USAGE._ClaudeScanSummary)
            self.assertEqual(set(second["models"]), {"z-ai/glm-5.2"})
            self.assertAlmostEqual(second["cost"], self.expected_cost("z-ai/glm-5.2", 100, 20, 300, 0),
                                   places=12)
            USAGE._save_scan_cache(summary_cache)
            reloaded = USAGE._load_scan_cache()
            events = reloaded["claude"][str(log)]["events"]
            self.assertEqual({event["model"] for event in events}, {"z-ai/glm-5.2"})
            third = USAGE.scan_claude(self.bounds, reloaded)["ranges"]["all"]
            self.assertEqual(third, second)

    def test_incremental_append_keeps_resolved_event_and_attributes_new_route(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_first", self.now, model="group/smart-split",
                      inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_first", model="glm-5.2"))
        self.assertEqual(set(self.scan()["models"]), {"z-ai/glm-5.2"})
        self.write_session("s1", [
            user("u2", self.now + timedelta(seconds=10)),
            assistant("msg_second", self.now + timedelta(seconds=10), model="group/smart-split",
                      inp=200, out=40, cr=60, cw=0),
        ], append=True)
        # 网关尚未写入第二条路由：旧事件保留已确认的 glm-5.2，新事件暂记路由组。
        self.write_gateway(self.gateway_record("msg_first", model="glm-5.2"))
        partial = self.scan()
        self.assertEqual(set(partial["models"]), {"z-ai/glm-5.2", "group/smart-split"})
        self.write_gateway(self.gateway_record("msg_second", model="kimi-k3"), append=True)
        resolved = self.scan()
        self.assertEqual(set(resolved["models"]), {"z-ai/glm-5.2", "moonshotai/kimi-k3"})
        self.assertEqual((resolved["in"], resolved["out"], resolved["cr"]), (300, 60, 90))

    def test_cost_state_deducts_resolved_route_without_double_counting(self):
        cost_state = compact({
            "type": "cost-state", "startTime": 1700000000000,
            "modelUsage": {"group/free-pool": {
                "inputTokens": 1000, "outputTokens": 200,
                "cacheReadInputTokens": 3000, "cacheCreationInputTokens": 0,
            }},
        })
        self.write_session("s1", [
            user("11111111-1111-1111-1111-111111111111", self.now),
            assistant("msg_cs", self.now, model="group/free-pool", inp=1000, out=200, cr=3000, cw=0),
            cost_state,
        ])
        self.write_gateway(self.gateway_record("msg_cs", model="glm-5.2", group="group/free-pool"))
        result = self.scan()
        self.assertEqual(set(result["models"]), {"z-ai/glm-5.2"})
        self.assertEqual((result["in"], result["out"], result["cr"], result["cw"]),
                         (1000, 200, 3000, 0))

    def test_same_turn_append_after_gateway_rotation_preserves_confirmed_model(self):
        self.write_session("s1", [
            user("11111111-1111-1111-1111-111111111111", self.now),
            assistant("msg_1", self.now, model="group/smart-split", inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_1", model="glm-5.2"))
        first = self.scan()
        self.assertEqual(set(first["models"]), {"z-ai/glm-5.2"})
        # 网关日志轮转后不再包含 msg_1；同一轮对话追加第二条 assistant（cut 仍在 line 1）
        self.write_gateway(self.gateway_record("msg_2", model="kimi-k3"))
        self.write_session("s1", [
            assistant("msg_2", self.now + timedelta(seconds=5), model="group/smart-split",
                      inp=200, out=40, cr=60, cw=0),
        ], append=True)
        second = self.scan()
        self.assertEqual(set(second["models"]), {"z-ai/glm-5.2", "moonshotai/kimi-k3"})
        self.assertEqual((second["in"], second["out"], second["cr"]), (300, 60, 90))

    def test_unrelated_gateway_append_keeps_summary_cache_and_skips_reaggregation(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_wait", self.now, model="group/smart-split", inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway({"req": "group/other", "response_id": "x1", "served": "glm-5.2"})
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            first = self.scan()
            self.assertEqual(set(first["models"]), {"group/smart-split"})
            USAGE._save_scan_cache(self.cache)
            summary_cache = USAGE._load_scan_cache(scan_summary=True)
            self.assertIsInstance(summary_cache["claude"], USAGE._ClaudeScanSummary)
            # 无关记录追加（同时省略 agent 字段验证通用查表不依赖 agent 键）
            self.write_gateway({"req": "group/other", "response_id": "x2", "served": "glm-5.2"}, append=True)
            with mock.patch.object(USAGE, "_aggregate_claude_events",
                                   side_effect=AssertionError("zero-match backfill must not re-aggregate")):
                again = USAGE.scan_claude(self.bounds, summary_cache)["ranges"]["all"]
            self.assertEqual(again, first)
            self.assertIsInstance(summary_cache["claude"], USAGE._ClaudeScanSummary)
            USAGE._save_scan_cache(summary_cache)
            # 冷重载后网关未变，不应再次打开网关
            reloaded = USAGE._load_scan_cache(scan_summary=True)
            with mock.patch.object(USAGE, "_magpie_route_groups",
                                   side_effect=AssertionError("persisted summary signature must skip gateway")):
                self.assertEqual(USAGE.scan_claude(self.bounds, reloaded)["ranges"]["all"], first)
            # 真正匹配记录追加（省略 agent 字段）后成功增量回填
            self.write_gateway({"req": "group/smart-split", "response_id": "msg_wait",
                                "session": "s1", "served": "glm-5.2"}, append=True)
            resolved = USAGE.scan_claude(self.bounds, reloaded)["ranges"]["all"]
            self.assertEqual(set(resolved["models"]), {"z-ai/glm-5.2"})

    def test_missing_gateway_or_open_oserror_does_not_fail_scan(self):
        self.assertIsNone(USAGE._magpie_route_groups({"group/smart-split"}, {"deadbeef"}))
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_err", self.now, model="group/smart-split", inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_err", model="glm-5.2"))
        real_open = USAGE.os.open

        def fail_gateway_open(path, *args, **kwargs):
            if path == str(self.gateway):
                raise FileNotFoundError("rotated away")
            return real_open(path, *args, **kwargs)

        with mock.patch.object(USAGE.os, "open", side_effect=fail_gateway_open):
            result = self.scan()
        self.assertEqual(set(result["models"]), {"group/smart-split"})
        self.assertEqual(result["cost"], 0.0)

    def test_legacy_perf_v6_cache_with_route_group_rereads_response_model_and_clears_fallback_cost(self):
        log = self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_old", self.now, model="group/free-pool", response_model="glm-5.2",
                      inp=1000, out=100, cr=0, cw=0),
        ])
        st = log.stat()
        old_cache = {
            "v": USAGE._SCAN_CACHE_VERSION,
            "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT,
            "claude": {str(log): {
                "sig": f"{st.st_mtime}:{st.st_size}", "perf_v": 6, "proj": "/tmp/claude-project",
                "costs": [],
                "events": [{"in": 1000, "out": 100, "cr": 0, "cw": 0, "cw5": None, "cw1": None,
                            "ws": 0, "cost": 0.0075, "model": "group/free-pool",
                            "cwd": "/tmp/claude-project", "mid": "msg_old", "request_id": "req-1",
                            "event_id": "e1", "sidechain": False, "timestamp": self.now.isoformat(),
                            "line": 2}],
            }},
        }
        result = self.scan(old_cache)
        self.assertEqual(set(result["models"]), {"z-ai/glm-5.2"})
        self.assertAlmostEqual(result["cost"], self.expected_cost("z-ai/glm-5.2", 1000, 100, 0, 0),
                               places=12)

    def test_sessionless_record_checks_all_sessions_and_handles_virtual_paths_and_desktop_response_model(self):
        self.write_session("s1", [
            user("u1", self.now),
            assistant("msg_dup", self.now, model="group/smart-split", inp=100, out=20, cr=30, cw=0),
        ])
        self.write_gateway(self.gateway_record("msg_dup", model="glm-5.2", session="s1"))
        self.assertEqual(set(self.scan()["models"]), {"z-ai/glm-5.2"})
        # s1 已完成回填不在 candidates 中；新增共享同 mid 但不同 requestId 的 s2，且网关为无 session 记录
        s2_line = json.loads(assistant("msg_dup", self.now, model="group/smart-split",
                                       inp=100, out=20, cr=30, cw=0))
        s2_line["requestId"] = "req-other-session"
        s2_path = self.write_session("s2", [user("u2", self.now), compact(s2_line)])
        self.write_gateway(self.gateway_record("msg_dup", model="kimi-k3", session=None))
        result = self.scan()
        self.assertEqual(self.cache["claude"][str(s2_path)]["events"][0]["model"], "group/smart-split")
        self.assertEqual(set(result["models"]), {"z-ai/glm-5.2", "group/smart-split"})
        # 非 .jsonl 虚拟路径不被截断
        self.assertEqual(USAGE._claude_session_id("/app/IndexedDB/db/trees/conv-abc-123"), "conv-abc-123")
        # Claude Desktop 事件透传 responseModel
        desktop_event = USAGE._claude_desktop_event({
            "type": "assistant", "timestamp": self.now.isoformat(),
            "message": {"id": "msg_desk", "model": "group/smart-split", "responseModel": "glm-5.2",
                        "usage": {"input_tokens": 100, "output_tokens": 20,
                                  "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}},
        })
        self.assertEqual(desktop_event["model"], "z-ai/glm-5.2")
        self.assertEqual(desktop_event["route_group"], "group/smart-split")


if __name__ == "__main__":
    unittest.main()
