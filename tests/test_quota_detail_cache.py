import json
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


class QuotaDetailCacheTests(unittest.TestCase):
    def test_recent_snapshot_avoids_collection_and_preserves_quota_fields(self):
        payload = {tool: {} for tool, _ in USAGE._QUOTA_TOOLS}
        payload['codex'] = {'pw': 42, 'rw': 2000000000, 'q_updated': 1900000000}
        cache = {'_dirty': False, 'codex': {}}
        with tempfile.TemporaryDirectory() as home:
            path = Path(home, '.tokei', 'last_usage.json')
            path.parent.mkdir()
            path.write_text(json.dumps(payload))
            with mock.patch.object(USAGE, 'HOME', home), \
                 mock.patch.object(USAGE, '_read_scan_view', return_value=cache) as load, \
                 mock.patch.object(USAGE, 'compute') as collect:
                actual, actual_cache = USAGE._quota_detail_inputs()

        self.assertEqual(actual, payload)
        self.assertIs(actual_cache, cache)
        load.assert_called_once_with(('claude', 'codex', 'gemini'), quota_events=True)
        collect.assert_not_called()

    def test_multi_account_detail_does_not_load_unattributable_gemini_events(self):
        payload = {"antigravity": {"accounts": [{"account_id": "a"}, {"account_id": "b"}]}}
        with mock.patch.object(USAGE, "_recent_quota_detail_payload", return_value=payload), \
             mock.patch.object(USAGE, "_read_scan_view", return_value={}) as read:
            self.assertEqual(USAGE._quota_detail_inputs(), (payload, {}))
        read.assert_called_once_with(("claude", "codex"), quota_events=True)

    def test_missing_stale_future_corrupt_and_invalid_snapshots_collect(self):
        valid = json.dumps({tool: {} for tool, _ in USAGE._QUOTA_TOOLS})
        cases = [(None, 0), (valid, -61), (valid, 120), ('{', 0), ('[]', 0), ('{}', 0)]
        for content, offset in cases:
            with self.subTest(content=content, offset=offset), tempfile.TemporaryDirectory() as home:
                path = Path(home, '.tokei', 'last_usage.json')
                path.parent.mkdir()
                if content is not None:
                    path.write_text(content)
                    stamp = time.time() + offset
                    os.utime(path, (stamp, stamp))
                with mock.patch.object(USAGE, 'HOME', home), mock.patch.object(USAGE, 'compute', return_value={'fresh': True}) as collect:
                    self.assertEqual(USAGE._quota_detail_payload(), {'fresh': True})
                    collect.assert_called_once_with()

    def test_snapshot_age_tolerates_only_small_file_clock_skew(self):
        payload = {tool: {} for tool, _ in USAGE._QUOTA_TOOLS}
        now = 1_800_000_000
        for age, accepted in ((0, True), (-0.5, True), (-1, True),
                              (-1.01, False), (60, True), (60.01, False)):
            with self.subTest(age=age), tempfile.TemporaryDirectory() as home:
                path = Path(home, '.tokei', 'last_usage.json')
                path.parent.mkdir()
                path.write_text(json.dumps(payload))
                os.utime(path, (now - age, now - age))
                with mock.patch.object(USAGE, 'HOME', home), \
                        mock.patch.object(USAGE, 'datetime', wraps=USAGE.datetime) as clock:
                    clock.now.return_value = USAGE.datetime.fromtimestamp(now)
                    actual = USAGE._recent_quota_detail_payload()
                self.assertEqual(actual, payload if accepted else None)

    def test_dirty_event_cache_forces_collection_and_reloads_cache(self):
        payload = {tool: {} for tool, _ in USAGE._QUOTA_TOOLS}
        refreshed_cache = {'_dirty': False, 'codex': {'fresh': True}}
        with tempfile.TemporaryDirectory() as home:
            path = Path(home, '.tokei', 'last_usage.json')
            path.parent.mkdir()
            path.write_text(json.dumps(payload))
            with mock.patch.object(USAGE, 'HOME', home), \
                 mock.patch.object(USAGE, '_read_scan_view', side_effect=[
                     None, refreshed_cache,
                 ]) as load, \
                 mock.patch.object(USAGE, 'compute', return_value=payload) as collect:
                actual, cache = USAGE._quota_detail_inputs()

        self.assertEqual(actual, payload)
        self.assertIs(cache, refreshed_cache)
        collect.assert_called_once_with()
        self.assertEqual(load.call_count, 2)

    def test_shared_cache_preserves_deduplication_and_codex_token_units(self):
        ts = "2026-07-10T00:00:00+00:00"
        cache = {
            'claude': {'session': {'events': [
                {'mid': 'm', 'timestamp': ts, 'in': 100, 'out': 10, 'cr': 20},
                {'mid': 'm', 'timestamp': ts, 'in': 100, 'out': 10, 'cr': 20},
            ]}},
            'codex': {
                'canonical': {'canonical': True, 'event_count': 2, 'drop_count': 1},
                'duplicate': {'canonical': False, 'event_count': 2},
            },
        }
        # idx6 includes cached input; idx7 must not be added a second time.
        row = [ts, '2026-07-10', 100, 80, 5, 0, 100, 80, 5]
        with mock.patch.object(USAGE, '_load_scan_cache', return_value=cache) as load, \
             mock.patch.object(USAGE, '_iter_codex_cached_events', return_value=[row]) as rows:
            expected_claude = USAGE._quota_claude_events()
            expected_codex = USAGE._quota_codex_events([(1, 2000000000)])
            load.reset_mock()
            rows.reset_mock()
            self.assertEqual(USAGE._quota_claude_events(cache), expected_claude)
            self.assertEqual(USAGE._quota_codex_events([(1, 2000000000)], cache), expected_codex)
            self.assertEqual([e[2] for e in expected_claude], [130])
            self.assertEqual([e[2] for e in expected_codex], [105])
            rows.assert_called_once_with('canonical', start_index=1)
            load.assert_not_called()

    def test_claude_quota_view_tracks_scans_and_falls_back_to_raw_events(self):
        from test_claude_dedup import assistant
        with tempfile.TemporaryDirectory() as tmp, \
             mock.patch.object(USAGE, "CLAUDE_DIR", tmp), \
             mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp, "cache.json"))):
            path = Path(tmp, "s.jsonl")
            replay = Path(tmp, "replay.jsonl")
            stamp = USAGE.datetime.fromisoformat("2026-07-10T10:00:00+00:00")
            def write(path, amount, side=False):
                path.write_text(json.dumps(assistant("same", amount, sidechain=side, timestamp=stamp)) + "\n")
            def scan_and_publish(cache):
                USAGE.scan_claude(USAGE.range_bounds(), cache)
                USAGE._save_scan_cache(cache)
            def check(amount, compact=True):
                view = USAGE._read_scan_view(("claude",), quota_events=True)
                self.assertEqual("_claude_quota_view" in view, compact)
                raw = USAGE._read_scan_view(("claude",))
                actual = USAGE._quota_claude_events(view)
                self.assertEqual(actual, USAGE._quota_claude_events(raw))
                self.assertEqual([row[2] for row in actual], [amount])

            write(path, 100)
            write(replay, 350, side=True)
            scan_and_publish({"v": USAGE._SCAN_CACHE_VERSION, "_pricing_fingerprint": USAGE._PRICING_FINGERPRINT})
            check(100)
            cache = USAGE._load_scan_cache()
            with mock.patch.object(USAGE, "_aggregate_claude_events", side_effect=AssertionError("unchanged logs")):
                cache["_dirty"] = True  # A different tool publishes a new manifest.
                scan_and_publish(cache)
            check(100)
            cache = USAGE._load_scan_cache()
            cache["_pricing_changed"] = True
            with mock.patch.object(USAGE, "_aggregate_claude_events", wraps=USAGE._aggregate_claude_events) as rebuild:
                USAGE.scan_claude(USAGE.range_bounds(), cache)
                rebuild.assert_called_once()
            with mock.patch.object(USAGE, "_claude_view_zone", return_value=["different zone"]):
                check(100, compact=False)
            path.unlink()
            scan_and_publish(USAGE._load_scan_cache())
            check(350)
            directory = Path(USAGE._scan_shard_dir())
            manifest = json.loads((directory / USAGE._SCAN_SHARD_MANIFEST).read_bytes())
            (directory / manifest[USAGE._CLAUDE_QUOTA_VIEW]["files"]).write_text("{}")
            check(350, compact=False)
            del manifest[USAGE._CLAUDE_QUOTA_VIEW]
            (directory / USAGE._SCAN_SHARD_MANIFEST).write_text(json.dumps(manifest))
            check(350, compact=False)
            write(path, 130)
            scan_and_publish(USAGE._load_scan_cache())
            check(130)
            cache = USAGE._load_scan_cache()
            cache["claude"][str(path)]["events"][0]["in"] = 180
            cache["_dirty"] = True
            USAGE._save_scan_cache(cache)
            check(180, compact=False)

    @unittest.skipUnless(hasattr(time, "tzset"), "requires a process local time zone")
    def test_compact_claude_days_match_event_timestamps_across_dst(self):
        stamps = ["2026-03-08T02:15:00", "2026-03-08T07:15:00Z", "2026-11-01T01:30:00-04:00",
                  "2026-11-01T01:30:00-05:00", "2026-11-02T02:30:00Z"]
        events = [{"timestamp": ts, "in": 1, "out": 0, "cr": 0, "cw": 0, "cost": 1} for ts in stamps]
        self.addCleanup(time.tzset)
        with mock.patch.dict(os.environ, {"TZ": "America/New_York"}):
            time.tzset()
            files = {"s": {"events": events}}
            raw = USAGE._quota_claude_events({"claude": files})
            view = USAGE._aggregate_claude_events(files)
            self.assertEqual(USAGE._quota_claude_events({"_claude_quota_view": view}), raw)
            self.assertEqual([row[1] for row in raw][-3:], ["2026-11-01"] * 3)
            self.assertEqual(raw[3][0] - raw[2][0], 3600)

    def test_incremental_claude_view_preserves_interleaved_replay_winners(self):
        stamp = "2026-07-10T12:00:00Z"
        def event(mid, amount):
            return {"mid": mid, "timestamp": stamp, "in": amount, "out": 0, "cr": 0, "cw": 0, "cost": 0.1}
        files = {
            "first": {"sig": "1", "events": [event("dup", 1), event("a", 2)]},
            "independent": {"sig": "2", "events": [event("b", 3)]},
            "last": {"sig": "3", "events": [event("dup", 4), event("c", 5)]},
        }
        def check(previous, amounts):
            view = USAGE._aggregate_claude_events(files, previous)
            projected = USAGE._quota_claude_events({"_claude_quota_view": view})
            self.assertEqual(projected, USAGE._quota_claude_events({"claude": files}))
            self.assertEqual([row[2] for row in projected], amounts)
            return view
        old = check(None, [4, 2, 3, 5])
        with mock.patch.object(USAGE, "_accumulate_claude_run", wraps=USAGE._accumulate_claude_run) as accumulate:
            check(old, [4, 2, 3, 5])
            self.assertNotIn("b", [e["mid"] for args in accumulate.call_args_list for e in args.args[0]])
        files["last"] = {"sig": "4", "events": [event("b", 7), event("c", 5)]}
        updated = check(old, [1, 2, 7, 5])
        self.assertEqual(files["independent"]["days"], {})
        del files["last"]
        check(updated, [1, 2, 3])
        self.assertEqual(sum(day["in"] for day in files["independent"]["days"].values()), 3)

    def test_codex_seeks_boundary_days_with_replays_and_interleaved_dates(self):
        def row(n, day):
            return [f"2026-07-{day:02d}T12:00:00Z", f"2026-07-{day:02d}", 0, 0, 0, 0, n, 0, 0, 0, 0.1, "模型"]
        records = [row(1, 1), row(2, 2), row(3, 3), row(4, 4), row(5, 2), row(6, 5), row(7, 6)]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp, "c.json"))):
            entry = {"drop_count": 2, "canonical": True, "event_count": len(records)}
            cache = {"codex": {"s": entry}}
            size = USAGE._codex_write_event_cache("s", records[:4], index_entry=entry)
            USAGE._codex_append_event_cache("s", records[4:], size, index_entry=entry)
            spans = [(0, 2000000000)]
            for days in ({"2026-07-02", "2026-07-03"}, {"2026-07-05"}, set()):
                expected = [r for r in USAGE._quota_codex_events(spans, cache) if r[1] in days]
                with mock.patch.object(USAGE.json, "loads", wraps=json.loads) as decode:
                    actual = USAGE._quota_codex_events(spans, cache, days=days)
                self.assertEqual(actual, expected)
                if days == {"2026-07-05"}:
                    self.assertEqual(decode.call_count, 1)
            index = entry["quota_index"]
            bounds = index.pop("bounds")
            index.pop("count")
            self.assertTrue(USAGE._codex_upgrade_day_bounds("s", index))
            self.assertEqual(index["bounds"], bounds)
            path = Path(USAGE._codex_event_cache_path("s"))
            with path.open("r+b") as handle:
                handle.truncate(size)
            self.assertFalse(USAGE._codex_upgrade_day_bounds("s", index))
            self.assertEqual(list(USAGE._codex_quota_rows("s", entry, {"2026-07-05"})), records[2:4])
            # A stale index cannot skip rewrites, even when the replacement has different dates.
            USAGE._codex_write_event_cache("s", [row(9, 6)] * 3)
            self.assertEqual([r[2] for r in USAGE._quota_codex_events(spans, cache, days={"2026-07-06"})], [9])

    def test_month_long_session_only_decodes_the_two_requested_boundary_days(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp, "c.json"))):
            entry = {}
            rows = [[f"2026-03-{day:02d}T12:00:00Z", f"2026-03-{day:02d}", event]
                    for day in range(1, 31) for event in range(128)]
            USAGE._codex_write_event_cache("session", rows, index_entry=entry)
            days = {"2026-03-08", "2026-03-15"}
            def read(current):
                with mock.patch.object(USAGE.json, "loads", wraps=json.loads) as decode:
                    result = [r for r in USAGE._codex_quota_rows("session", current, days) if r[1] in days]
                    return result, decode.call_count
            index = entry["quota_index"]
            legacy = {"quota_index": {"days": index["days"], "file": index["file"]}}
            expected, before = read(legacy)
            actual, after = read(entry)
            self.assertEqual(actual, expected)
            self.assertEqual((before, after), (3840, 256))

    def test_legacy_day_bounds_resume_across_refreshes_and_a_verified_append(self):
        rows = [[f"2026-01-0{n}T12:00:00Z", f"2026-01-0{n}", n] for n in range(1, 5)]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp, "c.json"))):
            entry = {}
            size = USAGE._codex_write_event_cache("s", rows[:3], index_entry=entry)
            index = entry["quota_index"]
            index.pop("bounds")
            index.pop("count")
            self.assertTrue(USAGE._codex_upgrade_day_bounds("s", index, byte_budget=1))
            self.assertEqual(index["building"]["count"], 1)
            self.assertNotIn("bounds", index)
            USAGE._codex_append_event_cache("s", rows[3:], size, index_entry=entry)
            index = entry["quota_index"]
            self.assertEqual(index["building"]["count"], 1)
            for _ in range(3):
                self.assertTrue(USAGE._codex_upgrade_day_bounds("s", index, byte_budget=1))
            self.assertNotIn("building", index)
            self.assertEqual(index["count"], 4)
            self.assertEqual(list(USAGE._codex_quota_rows("s", entry, {rows[-1][1]})), rows[-1:])

    def test_codex_day_index_requires_matching_event_file_and_survives_appends(self):
        def row(day):
            return [day + "T12:00:00Z", day, 100, 80, 5, 0, 100, 80, 5, 0, 0.5, "gpt-5"]
        first, second = "2026-07-10", "2026-07-11"
        entry = {"canonical": True, "event_count": 1}
        cache = {"codex": {"session": entry}}
        def events(day):
            return USAGE._quota_codex_events([(0, 2000000000)], cache, days={day})
        with tempfile.TemporaryDirectory() as tmp, \
             mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp, "cache.json"))):
            size = USAGE._codex_write_event_cache("session", iter([row(first)]), index_entry=entry)
            with mock.patch.object(USAGE, "_iter_codex_cached_events", side_effect=AssertionError("interior day")):
                self.assertEqual(events(second), [])
            self.assertEqual(events(first)[0][2], 105)
            size = USAGE._codex_append_event_cache("session", iter([row(second)]), size, index_entry=entry)
            self.assertEqual(entry["quota_index"]["days"], [first, second])
            self.assertEqual(events(second)[0][2], 105)
            third = "2026-07-12"
            # Same byte length, different inode. A reader may still hold the older manifest.
            self.assertEqual(USAGE._codex_write_event_cache("session", [row(first), row(third)]), size)
            self.assertEqual(events(third)[0][2], 105)
            USAGE._codex_append_event_cache("session", iter([row(second)]), size, index_entry=entry)
            self.assertNotIn("quota_index", entry)
            self.assertEqual(events(third)[0][2], 105)

    def test_detail_loads_event_cache_once_for_both_providers(self):
        now = int(time.time())
        cache = {'claude': {}, 'codex': {}}
        anchors = {tool: [{'reset': now + 3600, 'max_used': 20}] for tool in ('claude', 'codex')}
        with mock.patch.object(USAGE, '_quota_detail_inputs', return_value=({}, cache)) as inputs, \
             mock.patch.object(USAGE, '_quota_device_ledgers', return_value=([], [])), \
             mock.patch.object(USAGE, '_quota_cycle_specs', return_value=(['claude', 'codex'], ['grok'], anchors)):
            result = USAGE.build_quota_detail()
            self.assertEqual(len(result['cycles']), 2)
            self.assertEqual({c['tool'] for c in result['cycles']}, {'claude', 'codex'})
            inputs.assert_called_once_with()

    def test_adjacent_windows_share_events_and_whole_days_skip_event_files(self):
        day = "2026-07-10"
        start, end = USAGE._quota_local_day_range(day)
        noon = start + 12 * 3600
        tools = {"claude": {day: {"in": 40, "cost": 4}},
                 "codex": {day: {"in": 9, "cost": 1}},
                 "grok": {day: {"in": 20, "cost": 2}}}
        devices = [(USAGE._QUOTA_SELF_DEVICE, tools, None, USAGE._quota_daily_from_tools(tools))]
        rows = [(start, day, 10, None), (noon, day, 30, 3)]
        windows = {"claude": [(start, noon), (noon, end)], "codex": [(start, end)], "grok": [(noon, end)]}
        def cycles(_anchors, tool, _history, _now):
            return [(lo, hi, 40, False, "week") for lo, hi in windows[tool]]
        with mock.patch.object(USAGE, "_quota_detail_inputs", return_value=({}, {})), \
             mock.patch.object(USAGE, "_quota_device_ledgers", return_value=(devices, [])), \
             mock.patch.object(USAGE, "_quota_cycle_specs", return_value=(list(windows), [], {})), \
             mock.patch.object(USAGE, "_quota_anchor_cycles", side_effect=cycles), \
             mock.patch.object(USAGE, "_quota_claude_events", return_value=rows) as claude, \
             mock.patch.object(USAGE, "_quota_codex_events") as codex:
            output = USAGE.build_quota_detail()["cycles"]
        claude.assert_called_once_with({}, days={day})
        codex.assert_not_called()
        self.assertEqual(len(output), 4)
        for item in output:
            tool = item["tool"]
            expected = USAGE._quota_window_tokens(devices, tool, dict(USAGE._QUOTA_TOOLS)[tool],
                item["start"], item["end"], rows if tool == "claude" else None)
            self.assertEqual(tuple(item[k] for k in ("tokens", "devices", "approx", "cost")), expected)
        self.assertEqual([c["tokens"] for c in output[:2]], [10, 30])

    def test_view_load_waits_for_the_main_refresh(self):
        root = Path(__file__).resolve().parents[1] / 'Tokei' / 'Sources' / 'Tokei'
        main = (root / 'main.swift').read_text()
        panel = (root / 'PanelView.swift').read_text()
        history = (root / 'QuotaHistoryView.swift').read_text()
        repository = (root / 'QuotaDetail.swift').read_text()

        self.assertIn('func loadQuotaDetail()', main)
        self.assertIn('QuotaDetailRepository.shared.load(force: true)', main)
        self.assertIn('onLoad: store.loadQuotaDetail', panel)
        self.assertIn('.onAppear(perform: measuring ? nil : onLoad)', history)
        self.assertIn('.onChange(of: store.usage?.antigravity.updated)', panel)
        self.assertIn('guard !measuring, store.popoverVisible else { return }', panel)
        self.assertNotIn('.onAppear { detail.load() }', history)
        self.assertIn('private var forcedReloadPending = false', repository)
        self.assertIn('forcedReloadPending = forcedReloadPending || force', repository)
        self.assertIn('if self.forcedReloadPending', repository)


if __name__ == '__main__':
    unittest.main()
