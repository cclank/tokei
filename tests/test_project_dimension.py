import json
import unittest
from unittest import mock

from test_codex_limits import USAGE


class ProjectSourceRegistryTests(unittest.TestCase):
    """项目维度的统一数据源。

    项目足迹页与 Wrapped 的每日项目必须来自同一个流——历史上两边各写各的，
    结果 pi 只出现在项目足迹、WorkBuddy 的回顾页项目名还是会话时间戳目录。
    """

    def test_local_ports_match_the_deepest_project_at_a_directory_boundary(self):
        projects = {"/home", "/home/me", "/home/me/web", "/home/me/web/app", "/home/me/we"}
        ports = "p1\nn*:8000\np2\nn*:8001\np3\nn*:8000\np4\nn*:8002\np5\nn*:9000"
        paths = ("p1\nn/home/me/web/app/src\np2\nn/home/me/web\np3\nn/home/me/web/app"
                 "\np4\nn/home/me/web-other\np5\nn/home/me")
        with mock.patch.object(USAGE, "_IS_WINDOWS", False), \
             mock.patch.object(USAGE.os.path, "expanduser", return_value="/home/me"), \
             mock.patch("subprocess.check_output", side_effect=[ports, paths]) as lsof:
            self.assertEqual(USAGE._detect_local_servers(projects), {
                "/home/me/web/app": {8000}, "/home/me/web": {8001}, "/home": {8002},
            })
            self.assertEqual(lsof.call_count, 2)
            self.assertEqual(USAGE._detect_local_servers({"/home/me"}), {})
            self.assertEqual(USAGE._detect_local_servers(set()), {})
            self.assertEqual(lsof.call_count, 2)

    def test_project_rows_are_flushed_before_port_discovery(self):
        hit = {"path": "/项目", "tokens": 4, "cost": 0.5, "cost_cny": 0, "models": {},
               "tool": "codex", "day": "2026-01-01", "session": "a"}
        with mock.patch.object(USAGE, "_scan_usage", return_value={}), \
             mock.patch.object(USAGE, "_project_contributions", return_value=[hit]), \
             mock.patch("builtins.print") as output:
            def discover(paths):
                self.assertEqual(list(paths), [hit["path"]])
                self.assertEqual(output.call_count, 1)
                self.assertEqual(output.call_args.kwargs, {"flush": True})
                return {hit["path"]: {8010, 8000}}
            with mock.patch.object(USAGE, "_detect_local_servers", side_effect=discover):
                USAGE.projects(stream_ports=True)
            rows, ports = [json.loads(call.args[0]) for call in output.call_args_list]
            self.assertNotIn("ports", rows[0])
            rows[0]["ports"] = ports[hit["path"]]
            with mock.patch.object(USAGE, "_detect_local_servers", return_value={hit["path"]: {8010, 8000}}):
                USAGE.projects()
            self.assertEqual(json.loads(output.call_args.args[0]), rows)

    def test_only_automatic_loads_can_reuse_a_recent_project_scan(self):
        for prefer, view, scans in ((True, {}, 0), (True, None, 1), (False, None, 1)):
            with self.subTest(prefer=prefer, scans=scans), mock.patch.object(
                USAGE, "_read_scan_view", return_value=view
            ) as read, mock.patch.object(USAGE, "_scan_usage", return_value={}) as scan, mock.patch("builtins.print") as output:
                USAGE.projects(prefer_cache=prefer)
                if scans:
                    scan.assert_called_once_with(local_only=True, project_cache_only=True)
                else:
                    scan.assert_not_called()
                if prefer:
                    self.assertIn("deepseek_harness", read.call_args.args[0])
                    self.assertEqual(read.call_args.kwargs, {"max_age": 60, "day_summaries": True})
                else:
                    read.assert_not_called()
                output.assert_called_once_with("[]")

    def test_both_dimensions_read_the_same_source(self):
        source = USAGE.projects.__doc__ or ""
        self.assertIn("_project_contributions", source,
                      "项目足迹必须走统一数据源")
        # Wrapped 的每日项目同样由它派生
        import inspect
        wrapped = inspect.getsource(USAGE.build_wrapped)
        self.assertIn("_project_day_names(cache)", wrapped,
                      "回顾页的每日项目必须与项目足迹同源")

    def test_registry_covers_every_shape_of_harness(self):
        entry_tools = {tool for tool, *_ in USAGE._PROJECT_SOURCES}
        day_tools = {tool for tool, _ in USAGE._PROJECT_DAY_SOURCES}
        record_tools = {tool for tool, *_ in USAGE._PROJECT_RECORD_SOURCES}
        # 一文件一会话 / 单库多项目 / 记录流，三种形状都要有代表
        self.assertTrue(entry_tools and day_tools and record_tools)
        self.assertEqual(entry_tools & day_tools, set(), "一个工具只能属于一种形状")
        self.assertEqual(entry_tools & record_tools, set())
        self.assertEqual(day_tools & record_tools, set())

    def test_每个_harness_都被某个维度覆盖(self):
        registered = ({tool for tool, *_ in USAGE._PROJECT_SOURCES}
                      | {tool for tool, _ in USAGE._PROJECT_DAY_SOURCES}
                      | {tool for tool, *_ in USAGE._PROJECT_RECORD_SOURCES})
        # 有项目路径可取的工具都应在册；没有 cwd 的工具（gemini/qwencode/zcode 等）
        # 不在此列，是因为它们的日志里根本不记工作目录。
        for tool in ("claude", "codex", "devin", "minimax", "hermes", "opencode",
                     "kimicode", "pi", "prime_agent", "workbuddy",
                     "workbuddy_ai", "deepseek_harness", "mimocode",
                     "musecode", "cmdcode", "copilot", "codebuddy"):
            self.assertIn(tool, registered, f"{tool} 应参与项目维度")


class ProjectAggregationTests(unittest.TestCase):
    def _cache(self):
        return {
            # 一文件一会话：会话数按条目算
            "claude": {
                "/a.jsonl": {"proj": "/work/alpha", "days": {
                    "2026-09-20": {"in": 10, "out": 5, "cr": 0, "cw": 0, "reason": 0,
                                   "cost": 1.0, "models": {"opus": {"in": 10, "out": 5}}}}},
                "/b.jsonl": {"proj": "/work/alpha", "days": {
                    "2026-09-21": {"in": 20, "out": 0, "cr": 0, "cw": 0, "reason": 0,
                                   "cost": 2.0, "models": {}}}},
            },
            # 单库多项目：项目挂在天上
            "devin": {
                "db:/x": {"days": {"2026-09-21": {"projects": {
                    "/work/beta": {"tokens": 100, "cost": 0.5,
                                   "models": {"swe-1": 100}, "sessions": ["s1"]}}}}},
            },
        }

    def test_entry_shape_counts_one_session_per_entry(self):
        hits = list(USAGE._project_contributions(self._cache()))
        alpha = [h for h in hits if h["path"] == "/work/alpha"]
        self.assertEqual(len({h["session"] for h in alpha}), 2, "两个文件=两次会话")
        self.assertEqual(sum(h["tokens"] for h in alpha), 35)
        self.assertEqual(sum(h["cost"] for h in alpha), 3.0)

    def test_day_shape_carries_project_level_usage(self):
        hits = [h for h in USAGE._project_contributions(self._cache())
                if h["path"] == "/work/beta"]
        self.assertEqual(len(hits), 1)
        self.assertEqual(hits[0]["tokens"], 100)
        self.assertEqual(hits[0]["tool"], "devin")
        self.assertIn("Swe 1 (Devin)", hits[0]["models"])

    def test_model_labels_always_name_their_tool(self):
        """Claude 曾是唯一不带后缀的，项目卡片上只显示裸模型名，看不出是哪个工具。"""
        for hit in USAGE._project_contributions(self._cache()):
            for name in hit["models"]:
                self.assertTrue(name.endswith(f"({hit['label']})"), name)

    def test_wrapped_day_names_use_the_same_projects(self):
        with mock.patch.object(USAGE, "nice_model", side_effect=AssertionError("unexpected model formatting")):
            names = USAGE._project_day_names(self._cache())
        self.assertEqual(names.get("2026-09-20"), {"alpha"})
        self.assertEqual(names.get("2026-09-21"), {"alpha", "beta"})

    def test_a_missing_or_placeholder_path_contributes_nothing(self):
        cache = {"claude": {
            "/a": {"proj": "", "days": {"2026-09-21": {"in": 9}}},
            "/b": {"proj": "?", "days": {"2026-09-21": {"in": 9}}},
            "/c": {"days": {"2026-09-21": {"in": 9}}},
        }}
        self.assertEqual(list(USAGE._project_contributions(cache)), [])


class CodexProjectBackfillTests(unittest.TestCase):
    """Codex 的 cwd 要按需回填：为一个字段重解析几千个会话文件不可接受。"""

    def test_backfill_is_capped_and_newest_first(self):
        import inspect
        source = inspect.getsource(USAGE.scan_codex)
        self.assertIn("_CODEX_PROJECT_BACKFILL_PER_SCAN", source, "必须有每轮上限")
        self.assertIn("pending.sort(reverse=True)", source, "必须最近活跃优先")
        self.assertLessEqual(USAGE._CODEX_PROJECT_BACKFILL_PER_SCAN, 400)

    def test_cwd_reader_only_touches_the_head_of_the_file(self):
        import inspect
        source = inspect.getsource(USAGE._codex_session_cwd)
        # 只认 session_meta 那一行：按 cwd 匹配会一路扫到后面的大事件行
        self.assertIn('"session_meta"', source)
        self.assertIn("max_lines", source)


if __name__ == "__main__":
    unittest.main()
