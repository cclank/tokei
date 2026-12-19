"""扫描缓存按工具分片存。

以前整份 16 MB 的缓存在活跃使用时每 30 秒重写一次（每小时约 2 GB 写盘），
哪怕只有 Claude 那一小块变了。现在每个工具一个分片、文件名带内容哈希，
没变的分片不重写；清单是唯一的提交点。Claude、Codex 这种十几 MB 的工具缓存
再按会话拆桶，活跃时只重写正在变的那一两个桶。
"""
import json
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class ScanCacheShardTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "scan_cache.json"
        self.patch = mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(self.path))
        self.patch.start()

    def tearDown(self):
        self.patch.stop()
        self.tmp.cleanup()

    def save(self, cache):
        cache = dict(cache, _dirty=True)
        cache.setdefault("v", USAGE._SCAN_CACHE_VERSION)
        USAGE._save_scan_cache(cache)

    def shard_dir(self):
        return Path(USAGE._scan_shard_dir())

    def shard_files(self):
        return sorted(p.name for p in self.shard_dir().iterdir()
                      if p.name != USAGE._SCAN_SHARD_MANIFEST)

    def test_manifest_cannot_read_outside_cache_or_prune_unrelated_files(self):
        self.save({"claude": {"one": 1}, "codex": {"two": 2}})
        folder = self.shard_dir()
        manifest = folder / USAGE._SCAN_SHARD_MANIFEST
        data = json.loads(manifest.read_bytes())
        outside = self.path.parent / data["shards"]["claude"]
        outside.write_text('{"outside":true}')
        for name in ("../" + outside.name, str(outside)):
            data["shards"]["claude"] = name
            manifest.write_text(json.dumps(data))
            result, damaged = USAGE._read_scan_cache_file()
            self.assertTrue(damaged)
            self.assertNotIn("claude", result)
            self.assertEqual(result["codex"], {"two": 2})
        if os.name != "nt":
            linked = folder / "claude.0000000000000000.json"
            linked.symlink_to(outside)
            with self.assertRaises(ValueError):
                USAGE._read_scan_shards(folder, "claude", linked.name)
        unrelated = folder / "notes.json"
        unrelated.write_text("keep")
        os.utime(unrelated, (1, 1))
        self.save({"claude": {"one": 3}})
        self.assertEqual(unrelated.read_text(), "keep")

    def test_an_unchanged_tool_is_not_rewritten(self):
        self.save({"claude": {"a": 1}, "codex": {"big": "x" * 1000}})
        codex = next(self.shard_dir().glob("codex.*.json"))
        before = codex.stat().st_mtime_ns
        time.sleep(0.02)

        self.save({"claude": {"a": 2}, "codex": {"big": "x" * 1000}})

        self.assertTrue(codex.exists(), "Codex 没变，分片原样保留")
        self.assertEqual(codex.stat().st_mtime_ns, before, "没变的分片不能重写")
        stored, dirty = USAGE._read_scan_cache_file()
        self.assertEqual(stored["claude"], {"a": 2})
        self.assertFalse(dirty)

    def test_the_manifest_is_the_only_commit_point(self):
        """分片写好、清单还没换就被杀掉时，读到的仍是上一份完整的缓存。"""
        self.save({"codex": {"cost": 1}, "_pricing_effective": {"m": 1}})
        real_write = os.replace

        def crash_on_manifest(src, dst):
            if dst.endswith(USAGE._SCAN_SHARD_MANIFEST):
                raise OSError("killed")
            return real_write(src, dst)

        with mock.patch.object(USAGE.os, "replace", side_effect=crash_on_manifest):
            self.save({"codex": {"cost": 2}, "_pricing_effective": {"m": 2}})

        stored, _ = USAGE._read_scan_cache_file()
        self.assertEqual(stored["codex"], {"cost": 1})
        self.assertEqual(stored["_pricing_effective"], {"m": 1}, "不能出现一半新一半旧")

    def test_superseded_shards_are_removed_only_after_the_grace_period(self):
        self.save({"claude": {"a": 1}})
        old = next(self.shard_dir().glob("claude.*.json"))
        self.save({"claude": {"a": 2}})
        self.assertTrue(old.exists(), "读的人可能还拿着上一份清单")

        stale = time.time() - USAGE._SCAN_SHARD_GRACE - 10
        os.utime(old, (stale, stale))
        self.save({"claude": {"a": 3}})
        self.assertFalse(old.exists())
        self.assertEqual(len(list(self.shard_dir().glob("claude.*.json"))), 2)

    def test_a_legacy_single_file_is_read_and_then_migrated(self):
        self.path.write_text(json.dumps({"v": USAGE._SCAN_CACHE_VERSION,
                                         "claude": {"legacy": True}}), encoding="utf-8")
        cache = USAGE._load_scan_cache()
        self.assertEqual(cache["claude"], {"legacy": True})
        self.assertTrue(cache["_dirty"], "从单文件读来的要写成分片")

        USAGE._save_scan_cache(cache)
        self.assertFalse(self.path.exists(), "迁完删掉旧单文件")
        self.assertEqual(USAGE._read_scan_cache_file()[0]["claude"], {"legacy": True})

    def test_a_newer_legacy_file_wins_over_an_older_manifest(self):
        """回退到旧版又升回来：旧版写下的单文件更新，以它为准。"""
        self.save({"claude": {"from": "shards"}})
        manifest = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
        past = time.time() - 60
        os.utime(manifest, (past, past))
        self.path.write_text(json.dumps({"v": USAGE._SCAN_CACHE_VERSION,
                                         "claude": {"from": "legacy"}}), encoding="utf-8")
        self.assertEqual(USAGE._read_scan_cache_file()[0]["claude"], {"from": "legacy"})

    def test_a_missing_shard_costs_only_that_tool(self):
        self.save({"claude": {"a": 1}, "codex": {"b": 2}})
        next(self.shard_dir().glob("codex.*.json")).unlink()

        cache = USAGE._load_scan_cache()
        self.assertEqual(cache["claude"], {"a": 1})
        self.assertNotIn("codex", cache, "缺的那片下一轮重扫")
        self.assertTrue(cache["_dirty"])

    def big_tool(self, count=200):
        # 故意打乱插入顺序：读回来要和写进去一样，不能变成按桶或按键排序
        return {f"/sessions/{(i * 37) % count:04d}.jsonl": {"sig": i, "events": ["x" * 50]}
                for i in range(count)}

    def test_a_big_tool_is_bucketed_and_only_the_changed_bucket_is_rewritten(self):
        codex = self.big_tool()
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1024):
            self.save({"codex": codex, "claude": {"a": 1}})
            buckets = {p.name: p.stat().st_mtime_ns for p in self.shard_dir().glob("codex.b*.json")}
            self.assertGreater(len(buckets), 1, "大的工具缓存拆成多个桶")
            time.sleep(0.02)

            changed = dict(codex)
            changed["/sessions/0005.jsonl"] = {"sig": "new", "events": ["y" * 50]}
            self.save({"codex": changed, "claude": {"a": 1}})

        after = {p.name: p.stat().st_mtime_ns for p in self.shard_dir().glob("codex.b*.json")}
        self.assertEqual(len(set(after) - set(buckets)), 1, "只有那个会话所在的桶写了新文件")
        for name, mtime in buckets.items():
            self.assertEqual(after[name], mtime, "没变的桶不能重写")
        stored, dirty = USAGE._read_scan_cache_file()
        self.assertFalse(dirty)
        self.assertEqual(stored["codex"], changed)
        self.assertEqual(list(stored["codex"]), list(changed), "条目顺序和拆桶前一样")

    def test_a_missing_bucket_costs_only_that_tool(self):
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1024):
            self.save({"codex": self.big_tool(), "claude": {"a": 1}})
        next(self.shard_dir().glob("codex.b*.json")).unlink()

        cache = USAGE._load_scan_cache()
        self.assertEqual(cache["claude"], {"a": 1})
        self.assertNotIn("codex", cache, "缺了一个桶就整个工具重扫，不能只剩一部分会话")
        self.assertTrue(cache["_dirty"])

    def test_selected_shards_preserve_bucket_order_and_ignore_unrelated_damage(self):
        data = self.big_tool()
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1024):
            self.save({"codex": data, "grok": {"a": 1}, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT})
        next(self.shard_dir().glob("grok.*.json")).write_text("{")
        view = USAGE._read_scan_view({"codex", "missing"})
        self.assertEqual(view, {"codex": data})
        self.assertEqual(list(view["codex"]), list(data))
        self.assertEqual(USAGE._read_scan_view({"missing"}), {})
        self.assertIsNone(USAGE._read_scan_view({"grok"}))
        next(self.shard_dir().glob("codex.b*.json")).unlink()
        self.assertIsNone(USAGE._read_scan_view({"codex"}))

    def test_bucketed_day_summary_keeps_order_and_falls_back_as_a_unit(self):
        data = {path: dict(entry, proj=path, days={}) for path, entry in self.big_tool().items()}
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1024):
            self.save({"claude": data, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT})
        manifest = json.loads((self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST).read_bytes())
        names = manifest["day_summaries"]["claude"]
        self.assertIsInstance(names, list)
        result = USAGE._read_scan_view(day_summaries=True)["claude"]
        self.assertEqual(list(result), list(data))
        self.assertEqual(result, {path: {"proj": path, "days": {}} for path in data})
        (self.shard_dir() / names[0]).unlink()
        self.assertEqual(USAGE._read_scan_view(day_summaries=True)["claude"], data)

    def test_idle_claude_reuses_days_without_replacing_canonical_events(self):
        from test_claude_dedup import assistant
        root = Path(self.tmp.name, "projects")
        root.mkdir()
        log = root / "one.jsonl"
        log.write_text(json.dumps(assistant("m1", 110)) + "\n")
        bounds = USAGE.range_bounds()
        with mock.patch.object(USAGE, "CLAUDE_DIR", str(root)), \
             mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            cache = {"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
            expected = USAGE.scan_claude(bounds, cache)
            self.save(cache)
            canonical = USAGE._load_scan_cache()["claude"]
            with mock.patch.object(USAGE, "_read_scan_shards", wraps=USAGE._read_scan_shards) as read:
                idle = USAGE._load_scan_cache(scan_summary=True)
                self.assertEqual(USAGE.scan_claude(bounds, idle), expected)
                self.assertNotIn("claude", [call.args[1] for call in read.call_args_list])
            idle["codex"] = {"other": {"changed": True}}
            self.save(idle)
            self.assertEqual(USAGE._load_scan_cache()["claude"], canonical)
            for change in ("append", "add", "remove", "zone"):
                with self.subTest(change=change):
                    cache = USAGE._load_scan_cache(scan_summary=True)
                    self.assertIsInstance(cache["claude"], USAGE._ClaudeScanSummary)
                    other = root / "two.jsonl"
                    if change == "append":
                        with log.open("a") as f:
                            f.write(json.dumps(assistant("m2", 21)) + "\n")
                    elif change == "add":
                        other.write_text(json.dumps(assistant("m3", 17)) + "\n")
                    elif change == "remove":
                        other.unlink()
                    else:
                        cache["_claude_quota_ref"][1]["zone"] = ["previous zone"]
                    result = USAGE.scan_claude(bounds, cache)
                    self.assertNotIsInstance(cache["claude"], USAGE._ClaudeScanSummary)
                    self.assertEqual(len(cache["claude"][str(log)]["events"]), 2)
                    self.assertEqual(result, USAGE.scan_claude(bounds, USAGE._load_scan_cache()))
                    self.save(cache)

            manifest_path = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
            manifest = json.loads(manifest_path.read_bytes())
            for kind in ("old manifest", "metadata", "summary", "raw"):
                with self.subTest(kind=kind):
                    if kind == "old manifest":
                        manifest[USAGE._CLAUDE_QUOTA_VIEW].pop("scan")
                        manifest_path.write_text(json.dumps(manifest))
                    elif kind == "metadata":
                        (self.shard_dir() / manifest[USAGE._CLAUDE_QUOTA_VIEW]["scan"]).write_text("{}")
                    else:
                        group = "day_summaries" if kind == "summary" else "shards"
                        (self.shard_dir() / manifest[group]["claude"]).write_text("{}")
                    cache = USAGE._load_scan_cache(scan_summary=True)
                    self.assertNotIsInstance(cache.get("claude"), USAGE._ClaudeScanSummary)
                    self.assertTrue(cache["_dirty"])
                    USAGE.scan_claude(bounds, cache)
                    self.save(cache)
                    self.assertEqual(len(USAGE._load_scan_cache()["claude"][str(log)]["events"]), 2)
                    self.assertIsInstance(USAGE._load_scan_cache(scan_summary=True)["claude"], USAGE._ClaudeScanSummary)
                    manifest = json.loads(manifest_path.read_bytes())

    def test_dashboard_does_not_open_scanner_metadata(self):
        fields = {"proj": "/work", "days": {}, "day_hours": {}}
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            self.save({"claude": {"one": dict(fields, sig="ok", perf_v=USAGE._CLAUDE_PERF_VERSION)},
                       "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT,
                       "_claude_quota_view": {}, "_claude_quota_ref": (None, {"zone": USAGE._claude_view_zone()})})
        manifest = json.loads((self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST).read_bytes())
        (self.shard_dir() / manifest[USAGE._CLAUDE_QUOTA_VIEW]["scan"]).unlink()
        with mock.patch.object(USAGE, "_read_scan_shards", wraps=USAGE._read_scan_shards) as read:
            self.assertEqual(USAGE._read_scan_view(("claude",), day_summaries=True), {"claude": {"one": fields}})
        self.assertEqual([call.args[1] for call in read.call_args_list], ["summary-claude"])
        self.assertTrue(USAGE._load_scan_cache(scan_summary=True)["_dirty"])

    def test_active_claude_keeps_only_proven_unchanged_buckets(self):
        from test_claude_dedup import assistant
        root = Path(self.tmp.name, "projects")
        root.mkdir()
        logs = [root / f"session-{i}.jsonl" for i in range(48)]
        for i, path in enumerate(logs):
            path.write_text(json.dumps(assistant(f"m{i}", i + 1)) + "\n")
        with mock.patch.object(USAGE, "CLAUDE_DIR", str(root)), \
             mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            cache = {"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
            bounds = USAGE.range_bounds()
            USAGE.scan_claude(bounds, cache)
            self.save(cache)
            manifest = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
            for index, record in enumerate((assistant("independent", 200), assistant("m42", 500))):
                with logs[0].open("a") as f:
                    f.write(json.dumps(record) + "\n")
                raw = USAGE._load_scan_cache()
                expected = USAGE.scan_claude(bounds, raw)
                cache = USAGE._load_scan_cache(scan_summary=True)
                committed = manifest.read_bytes()
                with mock.patch.object(USAGE, "_read_scan_shard", wraps=USAGE._read_scan_shard) as read, \
                     mock.patch.object(USAGE, "_write_scan_file", wraps=USAGE._write_scan_file) as write, \
                     mock.patch.object(USAGE, "_claude_parse_file", wraps=USAGE._claude_parse_file) as parse:
                    self.assertEqual(USAGE.scan_claude(bounds, cache), expected)
                    self.assertEqual(parse.call_count, 1)
                    self.assertEqual(manifest.read_bytes(), committed)
                    reads = [c.args[2] for c in read.call_args_list if c.args[1] == "claude"]
                    if index == 0:
                        self.assertEqual(len(reads), 1)
                    else:
                        self.assertGreater(len(reads), 1)
                    self.save(cache)
                    written = [c for c in write.call_args_list if Path(c.args[0]).name.startswith("claude.b")]
                    self.assertTrue(1 <= len(written) <= 2)
                self.assertEqual(USAGE._quota_claude_events(cache), USAGE._quota_claude_events(raw))
                self.assertEqual(USAGE._load_scan_cache()["claude"], raw["claude"])
                view = USAGE._read_scan_view(("claude",), quota_events=True)
                self.assertEqual(USAGE._quota_claude_events(view), USAGE._quota_claude_events(raw))

    def test_claude_partial_refresh_survives_interrupted_commit_and_rebuilds_old_indexes(self):
        from test_claude_dedup import assistant
        root = Path(self.tmp.name, "projects")
        root.mkdir()
        files = [root / f"s{i}.jsonl" for i in range(32)]
        for i, path in enumerate(files):
            path.write_text(json.dumps(assistant(f"m{i}", i + 10)) + "\n")
        manifest = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
        with mock.patch.object(USAGE, "CLAUDE_DIR", str(root)), \
             mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            bounds = USAGE.range_bounds()
            cache = {"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
            USAGE.scan_claude(bounds, cache)
            self.save(cache)
            for case in ("interrupted", "legacy", "damaged", "retry"):
                with self.subTest(case=case):
                    m = json.loads(manifest.read_bytes())
                    info = m[USAGE._CLAUDE_QUOTA_VIEW]
                    if case == "legacy":
                        del info["links"]
                        manifest.write_text(json.dumps(m))
                    if case == "damaged":
                        name = info["links"][0] if isinstance(info["links"], list) else info["links"]
                        (self.shard_dir() / name).write_text("{}")
                    committed = manifest.read_bytes()
                    # Replace two files. Include an empty log and a smaller, rewritten session.
                    files[0].write_text("" if case == "interrupted" else json.dumps(assistant(case, 3)) + "\n")
                    with files[-1].open("a") as f:
                        f.write(json.dumps(assistant("other-" + case, 19)) + "\n")
                    raw = USAGE._load_scan_cache()
                    expected = USAGE.scan_claude(bounds, raw)
                    cache = USAGE._load_scan_cache(scan_summary=True)
                    self.assertEqual(USAGE.scan_claude(bounds, cache), expected)
                    partial = isinstance(cache["claude"], USAGE._ClaudeScanSummary)
                    self.assertEqual(partial, case in ("interrupted", "retry"))
                    if case == "interrupted":
                        replace = os.replace
                        def interrupt(src, dst):
                            if Path(dst) == manifest:
                                raise OSError("interrupted manifest")
                            replace(src, dst)
                        with mock.patch.object(USAGE.os, "replace", side_effect=interrupt):
                            self.save(cache)
                        self.assertEqual(manifest.read_bytes(), committed)
                        cache = USAGE._load_scan_cache(scan_summary=True)
                        self.assertEqual(USAGE.scan_claude(bounds, cache), expected)
                    self.save(cache)
                    self.assertEqual(USAGE._load_scan_cache()["claude"], raw["claude"])
                    view = USAGE._read_scan_view(("claude",), quota_events=True)
                    self.assertEqual(USAGE._quota_claude_events(view), USAGE._quota_claude_events(raw))

    def test_partial_refresh_keeps_verification_stamp_of_unread_shards(self):
        from test_claude_dedup import assistant
        import zlib
        root = Path(self.tmp.name, "projects")
        root.mkdir()
        paths = [root / f"s{i}.jsonl" for i in range(32)]
        for i, path in enumerate(paths):
            path.write_text(json.dumps(assistant(f"m{i}", 10)) + "\n")
        with mock.patch.object(USAGE, "CLAUDE_DIR", str(root)), \
             mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            bounds = USAGE.range_bounds()
            cache = {"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
            USAGE.scan_claude(bounds, cache)
            self.save(cache)
            with paths[0].open("a") as f:
                f.write(json.dumps(assistant("extra", 30)) + "\n")
            raw = USAGE._load_scan_cache()
            expected = USAGE.scan_claude(bounds, raw)
            cache = USAGE._load_scan_cache(scan_summary=True)
            bucket = zlib.crc32(str(paths[0]).encode()) % USAGE._SCAN_SHARD_BUCKETS
            victim = next(name for name in cache["claude"].source if not name.startswith(f"claude.b{bucket:03d}."))
            (self.shard_dir() / victim).write_text("{}")
            self.assertEqual(USAGE.scan_claude(bounds, cache), expected)
            self.assertIsInstance(cache["claude"], USAGE._ClaudeScanSummary)
            self.save(cache)
            repaired = USAGE._load_scan_cache(scan_summary=True)
            self.assertNotIsInstance(repaired.get("claude"), USAGE._ClaudeScanSummary)
            self.assertEqual(USAGE.scan_claude(bounds, repaired), expected)
            self.save(repaired)
            self.assertEqual(USAGE._load_scan_cache()["claude"], raw["claude"])

    def test_changed_claude_sources_crossing_cost_state_and_subagent_boundaries(self):
        from test_claude_dedup import assistant
        from test_claude_side_usage import cost_state, HAIKU
        root = Path(self.tmp.name, "projects")
        root.mkdir()
        paths = [root / f"s{i}.jsonl" for i in range(32)]
        child = root / "s2" / "subagents" / "agent.jsonl"
        child.parent.mkdir(parents=True)
        paths.append(child)
        for i, path in enumerate(paths):
            path.write_text(json.dumps(assistant(f"m{i}", 6)) + "\n")
        with paths[0].open("a") as f:
            f.write(cost_state("s0", {HAIKU: {"in": 40}}, start_time=10001) + "\n")
        with mock.patch.object(USAGE, "CLAUDE_DIR", str(root)), \
             mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            bounds = USAGE.range_bounds()
            cache = {"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
            USAGE.scan_claude(bounds, cache)
            self.save(cache)
            cases = [(paths[1], cost_state("s1", {HAIKU: {"in": 50}}, start_time=10001), False),
                     (paths[2], cost_state("s2", {HAIKU: {"in": 60}}, start_time=20002), False),
                     (paths[3], json.dumps(assistant("independent", 20)), True),
                     (child, json.dumps(assistant("subagent", 7)), False)]
            for path, line, independent in cases:
                with self.subTest(path=path):
                    with path.open("a") as f:
                        f.write(line + "\n")
                    raw = USAGE._load_scan_cache()
                    expected = USAGE.scan_claude(bounds, raw)
                    cache = USAGE._load_scan_cache(scan_summary=True)
                    self.assertEqual(USAGE.scan_claude(bounds, cache), expected)
                    self.assertEqual(isinstance(cache["claude"], USAGE._ClaudeScanSummary), independent)
                    self.save(cache)
                    self.assertEqual(USAGE._load_scan_cache()["claude"], raw["claude"])
                    self.assertEqual(USAGE._quota_claude_events(cache), USAGE._quota_claude_events(raw))

    def test_one_changed_day_only_writes_its_summary_bucket(self):
        data = {key: {"days": {"2026-01-01": {"in": i}}, "events": "x" * 3000}
                for i, key in enumerate(self.big_tool())}
        path = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1024):
            self.save({"claude": data})
            old = set(json.loads(path.read_bytes())["day_summaries"]["claude"])
            next(iter(data.values()))["days"]["2026-01-01"]["in"] = 999
            self.save({"claude": data})
        new = set(json.loads(path.read_bytes())["day_summaries"]["claude"])
        self.assertTrue(1 < len(old) <= 16)
        self.assertEqual(len(new - old), 1)

    def test_summary_write_failure_can_still_commit_canonical_data(self):
        replace = os.replace
        def fail_summary(src, dst):
            if Path(dst).name.startswith("summary-"):
                raise OSError("out of space")
            return replace(src, dst)
        with mock.patch.object(USAGE.os, "replace", side_effect=fail_summary), \
             mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            self.save({"claude": {"a": {"proj": "/x", "events": [1]}},
                       "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT})
        self.assertEqual(USAGE._read_scan_view(day_summaries=True)["claude"]["a"]["proj"], "/x")

    def test_older_single_bucket_reference_still_reads_in_insertion_order(self):
        directory = self.shard_dir()
        directory.mkdir()
        data = json.dumps({"items": [[1, "second", 2], [0, "first", 1]]}).encode()
        name = USAGE._scan_shard_name("claude.b012", data)
        (directory / name).write_bytes(data)
        self.assertEqual(list(USAGE._read_scan_shards(str(directory), "claude", name).items()),
                         [("first", 1), ("second", 2)])

    def test_selected_shards_require_current_schema_pricing_and_freshness(self):
        stamp = 1800000000
        self.save({"codex": {}, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT})
        path = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
        os.utime(path, (stamp, stamp))
        for age, valid in ((-2, False), (-1, True), (0, True), (60, True), (61, False)):
            with self.subTest(age=age), mock.patch.object(USAGE._time, "time", return_value=stamp + age):
                self.assertEqual(USAGE._read_scan_view(["codex"], max_age=60), {"codex": {}} if valid else None)
        manifest = json.loads(path.read_bytes())
        for key, value in (("v", 1), ("_pricing_fingerprint", "old")):
            previous = manifest["meta"][key]
            manifest["meta"][key] = value
            path.write_text(json.dumps(manifest))
            self.assertIsNone(USAGE._read_scan_view(["codex"]))
            manifest["meta"][key] = previous
        path.write_text(json.dumps(manifest))
        self.path.write_text("{}")
        os.utime(path, (stamp, stamp))
        os.utime(self.path, (stamp + 1, stamp + 1))
        self.assertIsNone(USAGE._read_scan_view(["codex"]))

    def test_day_summary_is_atomic_optional_and_separate_from_scanner_events(self):
        fields = {"proj": "/work", "day_hours": {"2026-03-08": [1]}, "days": {"2026-03-08": {"in": 100}}}
        full = {"a": dict(fields, events=[1, 2, 3])}
        cache = {"claude": full, "gemini": {"raw": 1}, "_gemini_dashboard_days": {"2026-03-08": {}},
                 "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT}
        with mock.patch.object(USAGE, "_SCAN_SHARD_BUCKET_BYTES", 1):
            self.save(cache)
        path = self.shard_dir() / USAGE._SCAN_SHARD_MANIFEST
        manifest = json.loads(path.read_bytes())
        view = USAGE._read_scan_view(day_summaries=True)
        self.assertEqual(view["claude"], {"a": fields})
        self.assertNotIn("gemini", view)
        self.assertIn("_gemini_dashboard_days", view)
        self.assertEqual(USAGE._read_scan_view(("claude", "gemini")), {"claude": full, "gemini": {"raw": 1}})
        # A damaged summary (including syntactically valid JSON) or an older manifest
        # must transparently read the original tool shard.
        (self.shard_dir() / manifest["day_summaries"]["claude"]).write_text("{}")
        self.assertEqual(USAGE._read_scan_view(day_summaries=True)["claude"], full)
        del manifest["day_summaries"]
        path.write_text(json.dumps(manifest))
        self.assertEqual(USAGE._read_scan_view(day_summaries=True)["claude"], full)

    def test_resetting_the_cache_clears_both_formats(self):
        self.save({"claude": {"a": 1}})
        self.path.write_text("{}", encoding="utf-8")
        USAGE._remove_scan_cache_files()
        self.assertFalse(self.path.exists())
        self.assertFalse(self.shard_dir().exists())


if __name__ == "__main__":
    unittest.main()
