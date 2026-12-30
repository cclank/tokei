import hashlib
import json
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

from test_codex_limits import USAGE


def _ts(dt):
    return dt.astimezone().isoformat()


def _token_count_line(ts, last, total, rl=None):
    payload = {
        "type": "token_count",
        "info": {"last_token_usage": last, "total_token_usage": total},
    }
    if rl is not None:
        payload["rate_limits"] = rl
    return json.dumps({"timestamp": ts, "type": "event_msg", "payload": payload})


def _token_usage_record_line(ts, response_id, usage, total=None, thread_id=None):
    payload = {
        "response_id": response_id,
        "usage": usage,
        "thread_token_usage": total or usage,
    }
    if thread_id is not None:
        payload["thread_id"] = thread_id
    return json.dumps({"timestamp": ts, "type": "token_usage_record", "payload": payload})


def _session_meta_line(ts, session_id):
    return json.dumps({
        "timestamp": ts,
        "type": "session_meta",
        "payload": {"id": session_id, "cwd": "/tmp/reserve"},
    })


def _turn_context_line(ts, model):
    return json.dumps({
        "timestamp": ts,
        "type": "turn_context",
        "payload": {"model": model},
    })


def _usage(inp, cached, out, reason=0):
    return {"input_tokens": inp, "cached_input_tokens": cached,
            "cache_write_input_tokens": 0, "output_tokens": out,
            "reasoning_output_tokens": reason, "total_tokens": inp + out}


def _main_rl():
    return {"limit_id": "codex", "limit_name": None,
            "primary": {"used_percent": 50.0, "window_minutes": 10080,
                        "resets_at": 1790118835},
            "plan_type": "plus"}


def _reserve_rl():
    return {"limit_id": "base_model_inference", "limit_name": "gpt-reserve",
            "primary": {"used_percent": 10.0, "window_minutes": 10080,
                        "resets_at": 1790174743},
            "plan_type": "plus"}


def _write_rollout(path, lines):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


class CodexLunaReserveTests(unittest.TestCase):
    def _make_files(self, root):
        now = datetime.now(timezone.utc).replace(minute=0, second=0, microsecond=0)
        ts = _ts(now)
        main_file = Path(root) / "sessions" / "rollout-main.jsonl"
        _write_rollout(main_file, [
            _turn_context_line(ts, "gpt-5.6-luna"),
            _token_count_line(ts, _usage(20000, 15000, 500),
                              _usage(20000, 15000, 500), _main_rl()),
        ])
        reserve_file = Path(root) / "sessions" / "rollout-reserve.jsonl"
        _write_rollout(reserve_file, [
            _turn_context_line(ts, "gpt-reserve"),
            _token_count_line(ts, _usage(10000, 9000, 200),
                              _usage(10000, 9000, 200), _reserve_rl()),
        ])
        mixed_file = Path(root) / "sessions" / "rollout-mixed.jsonl"
        _write_rollout(mixed_file, [
            _turn_context_line(ts, "gpt-5.6-luna"),
            _token_count_line(ts, _usage(30000, 20000, 300),
                              _usage(30000, 20000, 300), _main_rl()),
            _token_count_line(ts, _usage(5000, 4500, 100),
                              _usage(35000, 24500, 400), _reserve_rl()),
        ])
        return now

    def _scan(self, root, cache=None, custom_provider=False):
        root = Path(root).resolve()
        if getattr(self, "_ledger_root", None) != root:
            USAGE._LEDGER_CACHE.update(data=None, dirty=False)
            self._ledger_root = root
        sessions = root / "sessions"
        archive = root / "archive"
        sessions.mkdir(parents=True, exist_ok=True)
        cache = cache if cache is not None else {"v": USAGE._SCAN_CACHE_VERSION}
        with mock.patch.object(USAGE, "CODEX_DIR", str(sessions)), \
             mock.patch.object(USAGE, "CODEX_ARCHIVED_DIR", str(archive)), \
             mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(root) / "scan-cache.json")), \
             mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(root) / "ledger.json")), \
             mock.patch.object(USAGE, "fetch_codex_live_limits", return_value=None), \
             mock.patch.object(USAGE, "_codex_is_custom_provider", return_value=custom_provider):
            result = USAGE.scan_codex(USAGE.range_bounds(), cache)
        return result, cache

    def _cached_events(self, root, path):
        with mock.patch.object(
                USAGE, "_SCAN_CACHE_FILE", str(Path(root) / "scan-cache.json")):
            return list(USAGE._iter_codex_cached_events(str(path.resolve())))

    def test_disappearing_session_retains_unflushed_usage_without_writing_every_scan(self):
        # Each refresh starts a fresh collector. A live append need not rewrite the
        # full ledger, but it must survive if the next refresh finds no log.
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(tmp) / "ledger.json")), \
                mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(Path(tmp) / "scan-cache.json")):
            ts = _ts(datetime.now().astimezone().replace(microsecond=0))
            path = Path(tmp) / "sessions" / "rollout-test.jsonl"
            rows = [_session_meta_line(ts, "test"), _turn_context_line(ts, "gpt-5.4"),
                    _token_count_line(ts, _usage(100, 80, 15, 5), _usage(100, 80, 15, 5))]
            _write_rollout(path, rows)
            ledger = Path(USAGE._LEDGER_FILE)

            def refresh(expected):
                USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
                result, cache = self._scan(tmp, USAGE._load_scan_cache())
                USAGE._save_scan_cache(cache)
                USAGE.ledger_flush()
                usage = result["ranges"]["all"]
                self.assertEqual((usage["in"], usage["cached"], usage["out"], usage["reason"]), expected)
                self.assertEqual(USAGE.build_wrapped("all", refresh=False, _cache=cache)["total_tokens"],
                                 expected[0] + expected[2])
                return usage

            refresh((100, 80, 15, 5))
            saved = ledger.read_bytes()
            latest = (300, 180, 65, 25)
            rows.append(_token_count_line(ts, _usage(200, 100, 50, 20), _usage(*latest)))
            _write_rollout(path, rows)
            observed = refresh(latest)
            self.assertEqual(ledger.read_bytes(), saved)
            archive = Path(tmp) / "archive" / path.name
            archive.parent.mkdir(exist_ok=True)
            path.rename(archive)
            refresh(latest)
            self.assertEqual(ledger.read_bytes(), saved)
            archive.unlink()
            retained = refresh(latest)
            self.assertEqual(retained["sessions"], set())
            self.assertEqual(retained["models"], observed["models"])
            self.assertEqual(retained["cost"], observed["cost"])
            self.assertNotEqual(ledger.read_bytes(), saved)
            refresh(latest)
            _write_rollout(path, rows)
            refresh(latest)

    def _refresh_pages(self, root, main, reserve=0, *, cold=False):
        with mock.patch.object(USAGE, "_LEDGER_FILE", str(root / "ledger.json")), \
                mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(root / "scan-cache.json")):
            USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
            if cold:
                USAGE._remove_scan_cache_files()
                USAGE._remove_codex_event_cache_dir()
            result, cache = self._scan(root, USAGE._load_scan_cache())
            USAGE._save_scan_cache(cache)
            USAGE.ledger_flush()
            for key, expected in (("ranges", main), ("reserve_ranges", reserve)):
                usage = result[key]["all"]
                self.assertEqual(usage["in"] + usage["out"], expected, key)
            self.assertEqual(USAGE.build_wrapped("all", refresh=False, _cache=cache)["total_tokens"],
                             main + reserve)

    def test_partial_session_survives_page_loss_and_respects_restored_responses(self):
        ts = _ts(datetime.now().astimezone().replace(microsecond=0))
        header = [_session_meta_line(ts, "pages"), _turn_context_line(ts, "gpt-5.4")]
        shared = _token_usage_record_line(ts, "shared", _usage(8, 3, 2))
        first = _token_usage_record_line(ts, "first", _usage(45, 30, 5))
        last = _token_usage_record_line(ts, "last", _usage(35, 20, 5))
        for action in ("delete", "truncate"):
            with self.subTest(action=action), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp).resolve()
                a = root / "sessions" / "rollout-a.jsonl"
                b = root / "sessions" / "rollout-b.jsonl"
                _write_rollout(a, header + [first, shared])
                _write_rollout(b, header + [shared, last])
                self._refresh_pages(root, 100)
                if action == "delete":
                    a.unlink()
                else:
                    a.write_bytes(b"")  # Even the session header is gone.
                self._refresh_pages(root, 100)
                extra = _token_usage_record_line(ts, "extra", _usage(5, 2, 2))
                _write_rollout(b, header + [shared, last, extra])
                self._refresh_pages(root, 107, cold=True)
                archive = root / "archive" / a.name
                _write_rollout(archive, header + [first, shared])
                self._refresh_pages(root, 107)
                archive.replace(a)
                self._refresh_pages(root, 107)
                # An authoritative correction must still be allowed to lower the total.
                corrected = _token_usage_record_line(ts, "first", _usage(15, 10, 5))
                _write_rollout(a, header + [corrected, shared])
                self._refresh_pages(root, 77)

    def test_legacy_page_disappearing_beside_a_continuation_does_not_shrink_history(self):
        # A session observed in two pages. Only the continuation has response IDs.
        # Exercise the original 44-day-old case as well as today's pending ledger.
        for age, action in ((44, "delete"), (0, "truncate"), (0, "delete"), (0, "header")):
            with self.subTest(age=age, action=action), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp).resolve()
                a, b = (root / "sessions" / f"rollout-{key}.jsonl" for key in "ab")
                ts = _ts(datetime.now().astimezone() - timedelta(days=age))
                header = json.loads(_session_meta_line(ts, "paged-legacy"))
                second = json.loads(_session_meta_line(ts, "paged-legacy"))
                second["payload"]["history_base"] = {"thread_id": "paged-legacy", "end_ordinal_exclusive": 20}
                model = _turn_context_line(ts, "gpt-5.4")
                first = _usage(55, 10, 5)
                original = [json.dumps(header), model, _token_count_line(ts, first, first)]
                more = [json.dumps(second), model, _token_usage_record_line(ts, "later", _usage(37, 5, 3),
                                                                          total=_usage(92, 15, 8))]
                _write_rollout(a, original)
                _write_rollout(b, more)
                self._refresh_pages(root, 100)
                if action == "delete":
                    a.unlink()
                elif action == "header":
                    _write_rollout(a, original[:2])
                else:
                    a.write_bytes(b"")
                self._refresh_pages(root, 100)
                _write_rollout(b, more + [_token_usage_record_line(ts, "extra", _usage(5, 2, 2))])
                self._refresh_pages(root, 107, cold=True)
                self._refresh_pages(root, 107)
                if age:
                    # Crossing the retention boundary must keep the day total.
                    with mock.patch.object(USAGE, "_LEDGER_SOURCES_RETAIN_DAYS", age - 1):
                        self._refresh_pages(root, 107)
                        self._refresh_pages(root, 107, cold=True)
                        self.assertFalse(USAGE._load_ledger().get("_codex_page_gaps"))
                _write_rollout(root / "archive" / a.name, original)
                self._refresh_pages(root, 107, cold=True)
                self.assertFalse(USAGE._load_ledger().get("_codex_page_gaps"))

    def test_legacy_gaps_retire_on_corrected_page_or_verified_mirror(self):
        for correction in (True, False):
            with self.subTest(correction=correction), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp).resolve()
                a, b = (root / "sessions" / f"rollout-{key}.jsonl" for key in "ab")
                ts = _ts(datetime.now().astimezone())
                first = _session_meta_line(ts, "proof")
                second = json.loads(first)
                second["payload"]["history_base"] = {"thread_id": "proof", "end_ordinal_exclusive": 12}
                main = _turn_context_line(ts, "gpt-5.4")
                a_usage = _usage(58, 12, 2)
                _write_rollout(a, [first, main, _token_count_line(ts, a_usage, a_usage)])
                tail = [json.dumps(second), main, _token_usage_record_line(ts, "live", _usage(36, 9, 4))]
                _write_rollout(b, tail)
                self._refresh_pages(root, 100)
                a.unlink()
                self._refresh_pages(root, 100)
                gaps = USAGE._load_ledger()["_codex_page_gaps"]
                self.assertNotIn("proof", json.dumps(gaps))
                with mock.patch.object(USAGE, "_iter_codex_cached_events", wraps=USAGE._iter_codex_cached_events) as read:
                    self._refresh_pages(root, 100)
                    read.assert_not_called()
                if correction:
                    changed = _usage(18, 7, 2)
                    _write_rollout(a, [first, main, _token_count_line(ts, changed, changed)])
                else:
                    _write_rollout(b, tail + [_token_usage_record_line(ts, "reissued", a_usage)])
                self._refresh_pages(root, 60 if correction else 100)
                self.assertFalse(USAGE._load_ledger().get("_codex_page_gaps"))

    def test_legacy_gaps_require_same_thread_page_and_complete_counters(self):
        base = {"thread_id": "a", "end_ordinal_exclusive": 2}
        self.assertEqual(USAGE._codex_page_ordinal({"session_id": "a", "history_base": base}), 2)
        for entry in ({"session_id": "a"}, {"session_id": "b", "history_base": base},
                      {"session_id": "a", "history_base": base, "forked_from_id": "parent"},
                      {"session_id": "a", "history_base": dict(base, end_ordinal_exclusive=True)}):
            self.assertIsNone(USAGE._codex_page_ordinal(entry))
        ts = _ts(datetime.now().astimezone())
        row = [ts, ts[:10], 100, 10, 10, 2, 100, 10, 10, 2, 0, "gpt-5.4", None, None, None, None, 2]
        row[12] = USAGE._codex_legacy_gap_key(row, 2)
        self.assertTrue(USAGE._codex_valid_gap(row, row[12], row[1], row[1]))
        for index, value in ((16, 0), (16, True), (2, 90), (2, None), (6, 42)):
            altered = list(row)
            altered[index] = value
            self.assertFalse(USAGE._codex_valid_gap(altered, row[12], row[1], row[1]))

    def test_unchanged_pages_skip_sidecars_until_append_rewrite_or_repricing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            ts = _ts(datetime.now().astimezone())
            first = _session_meta_line(ts, "group")
            more = json.loads(first)
            more["payload"]["history_base"] = {"thread_id": "group", "end_ordinal_exclusive": 21}
            a, b = (root / "sessions" / f"rollout-{key}.jsonl" for key in "ab")
            model = _turn_context_line(ts, "gpt-5.4")
            shared = _token_usage_record_line(ts, "shared", _usage(38, 8, 2))
            newer = _token_usage_record_line(ts, "new", _usage(9, 3, 1))
            _write_rollout(a, [first, model, _token_usage_record_line(ts, "a", _usage(57, 9, 3)), shared])
            _write_rollout(b, [json.dumps(more), model, shared, _token_usage_record_line(ts, "b", _usage(27, 1, 3))])
            self._refresh_pages(root, 130)
            with mock.patch.object(USAGE, "_iter_codex_cached_events", wraps=USAGE._iter_codex_cached_events) as read:
                self._refresh_pages(root, 130)
                read.assert_not_called()
                with b.open("a") as f:
                    f.write(newer + "\n")
                self._refresh_pages(root, 140)
                self.assertGreater(read.call_count, 0)
            # A new overlap must not count again, even in the earlier segment.
            with a.open("a") as f:
                f.write(newer + "\n")
            self._refresh_pages(root, 140)
            with mock.patch.object(USAGE, "_SCAN_CACHE_FILE", str(root / "scan-cache.json")), \
                    mock.patch.object(USAGE, "_LEDGER_FILE", str(root / "ledger.json")):
                cache = USAGE._load_scan_cache()
                cache.update(_pricing_changed=True, _pricing_changed_models=["gpt-5.4"])
                result, _ = self._scan(root, cache)
                usage = result["ranges"]["all"]
                self.assertEqual(usage["in"] + usage["out"], 140)
            _write_rollout(a, [first, model, _token_usage_record_line(ts, "a", _usage(47, 9, 3)), shared])
            self._refresh_pages(root, 130)
            self._refresh_pages(root, 130, cold=True)

    def test_unflushed_pages_disappear_in_sequence_without_losing_either_pool(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            self._refresh_pages(root, 0)
            saved = (root / "ledger.json").read_bytes()
            ts = _ts(datetime.now().astimezone().replace(microsecond=0))
            a = root / "sessions" / "rollout-a.jsonl"
            b = root / "sessions" / "rollout-b.jsonl"
            for path, key, n in ((a, "a", 60), (b, "b", 40)):
                _write_rollout(path, [
                    _session_meta_line(ts, "pending"),
                    _turn_context_line(ts, "gpt-5.4"),
                    _token_usage_record_line(ts, key, _usage(n - 5, 5, 5)),
                    _turn_context_line(ts, "gpt-reserve"),
                    _token_usage_record_line(ts, key + "-reserve", _usage(n, 10, 10)),
                ])
            self._refresh_pages(root, 100, 120)
            self.assertEqual((root / "ledger.json").read_bytes(), saved)
            a.unlink()
            self._refresh_pages(root, 100, 120)
            b.unlink()
            self._refresh_pages(root, 100, 120)
            self._refresh_pages(root, 100, 120, cold=True)

    def test_same_file_header_is_read_again_after_truncation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            ts = _ts(datetime.now().astimezone())
            a = root / "sessions" / "rollout-a.jsonl"
            header = [_session_meta_line(ts, "rewrite"), _turn_context_line(ts, "gpt-5.4")]
            first = _token_usage_record_line(ts, "first", _usage(55, 10, 5))
            second = _token_usage_record_line(ts, "second", _usage(35, 10, 5))
            _write_rollout(a, header + [first, second])
            self._refresh_pages(root, 100)
            a.write_bytes(b"")
            self._refresh_pages(root, 100)
            _write_rollout(a, header + [second, _token_usage_record_line(ts, "new", _usage(5, 0, 2))])
            self._refresh_pages(root, 107)

    def test_lost_pages_use_the_original_winner_and_never_sync_response_history(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            ts = _ts(datetime.now().astimezone())
            a, b, c = (root / "sessions" / f"rollout-{key}.jsonl" for key in "abc")
            header = [_session_meta_line(ts, "partial-session"), _turn_context_line(ts, "gpt-5.4")]

            def event(key, total):
                return _token_usage_record_line(ts, key, _usage(total - 2, 0, 2))

            _write_rollout(a, header + [event("common-response", 60), event("a", 30)])
            _write_rollout(b, header + [event("common-response", 222), event("b", 40)])
            _write_rollout(c, header + [event("c", 7)])
            self._refresh_pages(root, 137)
            a.unlink()
            b.unlink()
            self._refresh_pages(root, 137)
            ledger = USAGE._load_ledger()
            gaps = json.dumps(ledger["_codex_page_gaps"])
            for raw in ("partial-session", "common-response", "rollout-a.jsonl"):
                self.assertNotIn(raw, gaps)
            with mock.patch.object(USAGE, "compute", return_value={}), \
                    mock.patch.object(USAGE, "_load_quota_anchors", return_value={}), \
                    mock.patch.object(USAGE, "_write_configured_sync_snapshot", return_value=True) as writer:
                self.assertEqual(USAGE.write_sync_snapshot(), 0)
                self.assertNotIn("_codex_page_gaps", writer.call_args.args[0]["_ledger"])
            c.unlink()
            self._refresh_pages(root, 137)
            _write_rollout(a, header + [event("common-response", 60), event("a", 30), event("new", 8)])
            self._refresh_pages(root, 145, cold=True)

    def test_missing_response_is_not_added_to_an_unindexed_legacy_mirror(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            ts = _ts(datetime.now().astimezone())
            a, b = (root / "sessions" / f"rollout-{key}.jsonl" for key in "ab")
            header = [_session_meta_line(ts, "mirror"), _turn_context_line(ts, "gpt-5.4")]
            usage = _usage(55, 10, 5)
            _write_rollout(a, header + [_token_usage_record_line(ts, "first", usage)])
            # A filtered parent ID makes the number of indexed IDs equal the event count.
            _write_rollout(b, header + [
                _token_usage_record_line(ts, "parent", _usage(20, 8, 5), thread_id="other"),
                _token_usage_record_line(ts, "second", _usage(35, 10, 5)),
                _token_count_line(ts, usage, usage)])
            self._refresh_pages(root, 100)
            a.unlink()
            self._refresh_pages(root, 100)
            self._refresh_pages(root, 100, cold=True)

    def test_expiring_missing_response_preserves_day_total(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            ts = _ts(datetime.now().astimezone() - timedelta(days=1))
            a, b = (root / "sessions" / f"rollout-{key}.jsonl" for key in "ab")
            for path, key, n in ((a, "a", 60), (b, "b", 40)):
                _write_rollout(path, [_session_meta_line(ts, "expiry"), _turn_context_line(ts, "gpt-5.4"),
                                      _token_usage_record_line(ts, key, _usage(n - 5, 10, 5))])
            self._refresh_pages(root, 100)
            a.unlink()
            self._refresh_pages(root, 100)
            with mock.patch.object(USAGE, "_LEDGER_SOURCES_RETAIN_DAYS", 0):
                self._refresh_pages(root, 100)
                self._refresh_pages(root, 100, cold=True)
                self.assertNotIn("_codex_page_gaps", json.loads((root / "ledger.json").read_bytes()))

    def test_returning_response_can_change_pool_without_rebilling_the_old_one(self):
        ts = _ts(datetime.now().astimezone().replace(microsecond=0))
        for reserve_first in (True, False):
            with self.subTest(reserve_first=reserve_first), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp).resolve()
                a, b, other = (root / "sessions" / f"rollout-{key}.jsonl" for key in "abc")
                def write(path, sid, rid, reserve, total):
                    _write_rollout(path, [_session_meta_line(ts, sid),
                                          _turn_context_line(ts, "gpt-reserve" if reserve else "gpt-5.4"),
                                          _token_usage_record_line(ts, rid, _usage(total - 2, 1, 2))])
                def verify(main, reserve, cold=False):
                    if not reserve_first:
                        main, reserve = reserve, main
                    self._refresh_pages(root, main, reserve, cold=cold)
                write(a, "pages", "returning", reserve_first, 60)
                write(b, "pages", "live", not reserve_first, 40)
                write(other, "unrelated", "returning", reserve_first, 9)
                verify(40, 69)
                a.unlink()
                verify(40, 69)
                write(a, "pages", "returning", not reserve_first, 30)
                verify(70, 9, cold=True)
                verify(70, 9)

    def test_gap_proof_is_rejected_on_sync_recovery(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            backup = {"v": USAGE._LEDGER_VERSION, "tools": {"codex": {}},
                      "_codex_page_gaps": {"foreign": {"not": "from this machine"}}}
            (root / "local.json").write_text(json.dumps({"_ledger": backup}))
            cfg = {"device_id": "local", "sync_dir": str(root)}
            with mock.patch.object(USAGE, "_LEDGER_FILE", str(root / "restored.json")), \
                    mock.patch.object(USAGE, "_load_tokei_config", return_value=cfg):
                recovered = USAGE._load_ledger_from_disk()
                self.assertEqual(recovered["tools"], backup["tools"])
                self.assertNotIn("_codex_page_gaps", recovered)

    def test_bad_gap_rows_never_mutate_a_live_day(self):
        day = datetime.now().astimezone()
        dk = day.date().isoformat()
        rid = hashlib.sha256(b"response").hexdigest()
        row = [_ts(day), dk, None, None, None, None, 80, 20, 8, 0, 0.015, "gpt-5.4", rid, None, None, None]
        self.assertTrue(USAGE._codex_valid_gap(row, rid, dk, dk))
        for index, value in ((1, "2999-01-01"), (6, -1), (7, []), (8, True), (9, 2**100),
                             (11, {}), (12, "raw-id"), (13, float("nan")), (15, ["bad"])):
            changed = list(row)
            changed[index] = value
            self.assertFalse(USAGE._codex_valid_gap(changed, changed[12], dk, dk))

    def test_pending_main_and_reserve_are_not_merged_or_counted_twice(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(tmp) / "ledger.json")):
            ts = _ts(datetime.now().astimezone().replace(microsecond=0))
            path = Path(tmp) / "sessions" / "rollout-mixed.jsonl"
            rows = [_session_meta_line(ts, "two-pools"), _turn_context_line(ts, "gpt-5.4"),
                    _token_count_line(ts, _usage(100, 50, 10), _usage(100, 50, 10), _main_rl()),
                    _token_count_line(ts, _usage(200, 40, 20), _usage(300, 90, 30), _reserve_rl())]
            _, cache = self._scan(tmp)
            USAGE.ledger_flush()
            _write_rollout(path, rows)
            for action in ("scan", "delete", "reload", "restore"):
                if action == "delete":
                    path.unlink()
                if action == "restore":
                    _write_rollout(path, rows)
                USAGE._LEDGER_CACHE.update(data=None, dirty=False, urgent=False)
                result, cache = self._scan(tmp, cache)
                USAGE.ledger_flush()
                main = result["ranges"]["all"]
                reserve = result["reserve_ranges"]["all"]
                self.assertEqual((main["in"], main["out"]), (100, 10))
                self.assertEqual((reserve["in"], reserve["out"]), (200, 20))
                self.assertEqual(USAGE.build_wrapped("all", refresh=False, _cache=cache)["total_tokens"], 330)

    def test_pending_snapshot_does_not_override_an_archive_or_a_larger_saved_source(self):
        dk = datetime.now().date().isoformat()
        source = hashlib.sha256(b"same").hexdigest()
        deleted = {"gone": {"session_id": "same", "days": {dk: {"in": 100, "out": 5}}}}
        for active, kept in (({"same"}, {}), (set(), {"in": 1000}),
                             (set(), {"_sources": {source: {"in": 200}}}),
                             (set(), {"_sources": {"legacy": {"in": 500}}})):
            with self.subTest(active=active, kept=kept):
                main, reserve = {}, {}
                ledger = {"tools": {"codex": {dk: kept}}}
                with mock.patch.object(USAGE, "_load_ledger", return_value=ledger), \
                        mock.patch.object(USAGE, "_ledger_mark_dirty") as dirty:
                    USAGE._codex_recover_pending_day(deleted, dk, active, main, reserve)
                    self.assertEqual((main, reserve), ({}, {}))
                    dirty.assert_not_called()

    def test_reserve_split_from_main_usage(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_files(tmp)
            result, _ = self._scan(tmp)

        main = result["ranges"]["all"]
        self.assertEqual(main["in"], 50000)
        self.assertEqual(main["cached"], 35000)
        self.assertEqual(main["out"], 800)
        self.assertNotIn("gpt-reserve", main["models"])
        self.assertNotIn("GPT", {m for m in main["models"]})

        reserve = result["reserve_ranges"]["all"]
        self.assertEqual(reserve["in"], 15000)
        self.assertEqual(reserve["cached"], 13500)
        self.assertEqual(reserve["out"], 300)
        self.assertEqual(set(reserve["models"]), {"gpt-reserve"})

        quota = result["reserve_quota"]
        self.assertIsNotNone(quota)
        self.assertEqual(quota["used_percent"], 10.0)
        self.assertEqual(quota["resets_at"], 1790174743)

    def test_response_first_reserve_mirror_backfills_current_event(self):
        with tempfile.TemporaryDirectory() as tmp:
            now = datetime.now(timezone.utc).replace(microsecond=0)
            ts = _ts(now)
            usage = _usage(120, 80, 30, 10)
            path = Path(tmp) / "sessions" / "rollout-response-first.jsonl"
            _write_rollout(path, [
                _session_meta_line(ts, "response-first"),
                _turn_context_line(ts, "gpt-5.6-luna"),
                _token_usage_record_line(ts, "resp-1", usage, thread_id="response-first"),
                _token_count_line(ts, usage, usage, _reserve_rl()),
            ])
            result, cache = self._scan(tmp)

            day = cache["codex"][str(path.resolve())]["days"][now.astimezone().date().isoformat()]
            events = self._cached_events(tmp, path)

        self.assertEqual(result["ranges"]["all"]["in"], 0)
        self.assertEqual(result["ranges"]["all"]["out"], 0)
        self.assertEqual(result["reserve_ranges"]["all"]["in"], 120)
        self.assertEqual(set(day["models"]), {"gpt-reserve"})
        self.assertAlmostEqual(
            day["cost"], USAGE._codex_estimated_cost("gpt-reserve", 120, 80, 30))
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0][11], "gpt-reserve")
        self.assertEqual(events[0][12], hashlib.sha256(b"resp-1").hexdigest())
        self.assertAlmostEqual(
            events[0][10], USAGE._codex_estimated_cost("gpt-reserve", 120, 80, 30))

    def test_response_first_reserve_mirror_backfills_incremental_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            now = datetime.now(timezone.utc).replace(microsecond=0)
            ts = _ts(now)
            usage = _usage(120, 80, 30, 10)
            path = Path(tmp) / "sessions" / "rollout-incremental.jsonl"
            _write_rollout(path, [
                _session_meta_line(ts, "incremental"),
                _turn_context_line(ts, "gpt-5.6-luna"),
                _token_usage_record_line(ts, "resp-1", usage, thread_id="incremental"),
            ])
            cache = {"v": USAGE._SCAN_CACHE_VERSION}
            first, _ = self._scan(tmp, cache)
            self.assertEqual(first["ranges"]["all"]["in"], 120)

            with path.open("a", encoding="utf-8") as handle:
                handle.write(_token_count_line(ts, usage, usage, _reserve_rl()) + "\n")
            result, cache = self._scan(tmp, cache)
            events = self._cached_events(tmp, path)
            with mock.patch.object(USAGE, "_LEDGER_FILE", str(Path(tmp) / "ledger.json")):
                USAGE.ledger_flush()
                USAGE._LEDGER_CACHE.update(data=None, dirty=False)
                persisted = USAGE._load_ledger()["tools"]

        self.assertEqual(result["ranges"]["all"]["in"], 0)
        self.assertEqual(result["reserve_ranges"]["all"]["in"], 120)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0][11], "gpt-reserve")
        self.assertEqual(events[0][12], hashlib.sha256(b"resp-1").hexdigest())
        entry = cache["codex"][str(path.resolve())]
        self.assertEqual(set(next(iter(entry["days"].values()))["models"]), {"gpt-reserve"})
        day_key = now.astimezone().date().isoformat()
        self.assertEqual(persisted["codex"][day_key].get("in", 0), 0)
        self.assertEqual(persisted["codex_reserve"][day_key]["in"], 120)

    def test_legacy_first_reserve_mirror_is_counted_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            now = datetime.now(timezone.utc).replace(microsecond=0)
            ts = _ts(now)
            usage = _usage(120, 80, 30, 10)
            path = Path(tmp) / "sessions" / "rollout-legacy-first.jsonl"
            _write_rollout(path, [
                _session_meta_line(ts, "legacy-first"),
                _turn_context_line(ts, "gpt-5.6-luna"),
                _token_count_line(ts, usage, usage, _reserve_rl()),
                _token_usage_record_line(ts, "resp-1", usage, thread_id="legacy-first"),
                _token_usage_record_line(ts, "resp-1", usage, thread_id="legacy-first"),
            ])
            result, cache = self._scan(tmp)
            events = self._cached_events(tmp, path)

        self.assertEqual(result["ranges"]["all"]["in"], 0)
        self.assertEqual(result["reserve_ranges"]["all"]["in"], 120)
        self.assertEqual(result["reserve_ranges"]["all"]["out"], 30)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0][11], "gpt-reserve")
        self.assertEqual(events[0][12], hashlib.sha256(b"resp-1").hexdigest())
        entry = cache["codex"][str(path.resolve())]
        self.assertEqual(len(entry["response_ids"]), 1)

    def test_resumed_segments_link_response_to_reserve_mirror(self):
        with tempfile.TemporaryDirectory() as tmp:
            now = datetime.now(timezone.utc).replace(microsecond=0)
            ts = _ts(now)
            usage = _usage(120, 80, 30, 10)
            _write_rollout(Path(tmp) / "sessions" / "rollout-a.jsonl", [
                _session_meta_line(ts, "resumed"),
                _turn_context_line(ts, "gpt-5.6-luna"),
                _token_usage_record_line(ts, "resp-1", usage, thread_id="resumed"),
            ])
            _write_rollout(Path(tmp) / "sessions" / "rollout-b.jsonl", [
                _session_meta_line(ts, "resumed"),
                _token_count_line(ts, usage, usage, _reserve_rl()),
            ])
            result, _ = self._scan(tmp)

        self.assertEqual(result["ranges"]["all"]["in"], 0)
        self.assertEqual(result["reserve_ranges"]["all"]["in"], 120)
        self.assertEqual(result["reserve_ranges"]["all"]["out"], 30)
        self.assertEqual(len(result["reserve_ranges"]["all"]["sessions"]), 1)

    def test_split_preserves_source_sessions_and_hours(self):
        with tempfile.TemporaryDirectory() as tmp:
            local = datetime.now().astimezone().replace(
                hour=9, minute=0, second=0, microsecond=0)
            day_key = local.date().isoformat()
            main_usage = _usage(100, 60, 20, 10)
            reserve_usage = _usage(50, 40, 5, 3)
            _write_rollout(Path(tmp) / "sessions" / "rollout-main.jsonl", [
                _session_meta_line(_ts(local), "main"),
                _turn_context_line(_ts(local), "gpt-5.6-luna"),
                _token_count_line(_ts(local), main_usage, main_usage, _main_rl()),
            ])
            reserve_time = local + timedelta(hours=1)
            _write_rollout(Path(tmp) / "sessions" / "rollout-reserve.jsonl", [
                _session_meta_line(_ts(reserve_time), "reserve"),
                _turn_context_line(_ts(reserve_time), "gpt-reserve"),
                _token_count_line(
                    _ts(reserve_time), reserve_usage, reserve_usage, _reserve_rl()),
            ])
            result, cache = self._scan(tmp)

        self.assertEqual(len(result["ranges"]["all"]["sessions"]), 1)
        self.assertEqual(len(result["reserve_ranges"]["all"]["sessions"]), 1)
        main, reserve = USAGE._codex_accounted_day_pools(cache)
        main_day, reserve_day = main[day_key], reserve[day_key]
        self.assertEqual(main_day["hours"][9], 120)
        self.assertEqual(main_day["hours"][10], 0)
        self.assertEqual(reserve_day["hours"][9], 0)
        self.assertEqual(reserve_day["hours"][10], 55)

    def test_pure_reserve_session_does_not_activate_main_usage_or_quota(self):
        with tempfile.TemporaryDirectory() as tmp:
            now = datetime.now(timezone.utc).replace(microsecond=0)
            ts = _ts(now)
            usage = _usage(50, 40, 5, 3)
            _write_rollout(Path(tmp) / "sessions" / "rollout-reserve-only.jsonl", [
                _session_meta_line(ts, "reserve-only"),
                _turn_context_line(ts, "gpt-reserve"),
                _token_count_line(ts, usage, usage, _reserve_rl()),
            ])
            result, _ = self._scan(tmp)
            ledger = USAGE._load_ledger()["tools"]

        self.assertEqual(len(result["ranges"]["all"]["sessions"]), 0)
        self.assertEqual(len(result["reserve_ranges"]["all"]["sessions"]), 1)
        self.assertNotIn(now.astimezone().date().isoformat(), ledger["codex"])
        self.assertIn(now.astimezone().date().isoformat(), ledger["codex_reserve"])
        self.assertIsNone(result["limits"])
        self.assertIsNotNone(result["reserve_quota"])

    def test_old_mixed_codex_ledgers_are_replaced_not_added_to_reserve(self):
        for source_aware in (False, True):
            with self.subTest(source_aware=source_aware), tempfile.TemporaryDirectory() as tmp:
                USAGE._LEDGER_CACHE.update(data=None, dirty=False)
                local = datetime.now().astimezone().replace(
                    hour=9, minute=0, second=0, microsecond=0)
                ts = _ts(local)
                day_key = local.date().isoformat()
                main_usage = _usage(100, 0, 10)
                reserve_usage = _usage(50, 0, 5)
                combined = _usage(150, 0, 15)
                path = Path(tmp) / "sessions" / "rollout-mixed-ledger.jsonl"
                _write_rollout(path, [
                    _session_meta_line(ts, "mixed-ledger"),
                    _turn_context_line(ts, "gpt-5.6-luna"),
                    _token_count_line(ts, main_usage, main_usage, _main_rl()),
                    _token_count_line(
                        _ts(local + timedelta(hours=1)), reserve_usage, combined, _reserve_rl()),
                ])
                old_days = {}
                USAGE._codex_add_event(old_days, [
                    ts, day_key, 100, 0, 10, 0, 100, 0, 10, 0,
                    USAGE._codex_estimated_cost("gpt-5.6-luna", 100, 0, 10),
                    "openai/gpt-5.6-luna", None,
                ])
                USAGE._codex_add_event(old_days, [
                    _ts(local + timedelta(hours=1)), day_key, 150, 0, 15, 0, 50, 0, 5, 0,
                    USAGE._codex_estimated_cost("gpt-reserve", 50, 0, 5),
                    "gpt-reserve", None,
                ])
                old_day = old_days[day_key]
                old_day.pop("model_hours", None)  # pre-v7 aggregate/source ledger shape
                if source_aware:
                    source_id = hashlib.sha256(b"mixed-ledger").hexdigest()
                    snapshot = dict(old_day, _accounting_version=6)
                    stored = dict(old_day, _sources={source_id: snapshot})
                else:
                    stored = old_day
                USAGE._LEDGER_CACHE["data"] = {
                    "v": USAGE._LEDGER_VERSION,
                    "tools": {"codex": {day_key: stored}},
                }
                result, cache = self._scan(tmp)

                main = result["ranges"]["all"]
                reserve = result["reserve_ranges"]["all"]
                self.assertEqual(main["in"], 100)
                self.assertEqual(reserve["in"], 50)
                self.assertEqual(main["in"] + reserve["in"], 150)
                self.assertEqual(main["out"] + reserve["out"], 15)
                self.assertGreaterEqual(USAGE._CODEX_PARSER_VERSION, 7)
                self.assertEqual(USAGE._CODEX_ACCOUNTING_VERSION, 7)
                entry = cache["codex"][str(path.resolve())]
                self.assertEqual(entry["parser_version"], USAGE._CODEX_PARSER_VERSION)
                self.assertEqual(entry["accounting_version"], 7)
                ledger = USAGE._load_ledger()["tools"]
                self.assertEqual(ledger["codex"][day_key]["in"], 100)
                self.assertEqual(ledger["codex_reserve"][day_key]["in"], 50)
                self.assertNotIn("gpt-reserve", ledger["codex"][day_key]["models"])
                self.assertEqual(
                    set(ledger["codex_reserve"][day_key]["models"]), {"gpt-reserve"})
                source_id = hashlib.sha256(b"mixed-ledger").hexdigest()
                for tool in ("codex", "codex_reserve"):
                    snapshot = ledger[tool][day_key]["_sources"][source_id]
                    self.assertEqual(snapshot["_accounting_version"], 7)
                    self.assertEqual(snapshot["_ledger_version"], 7)

    def test_period_split_skips_old_sessions_and_retained_days(self):
        old, start, after = "2025-05-01", "2025-05-02", "2025-05-03"
        day = {"models": {"openai/gpt-5": {"in": 22}, "gpt-reserve": {"in": 11}}}
        cache = {"codex": {"session": {"days": {old: day, start: day}}}}
        kept = {old: {"in": 40}, start: {"in": 40}, after: {"in": 30}}
        with mock.patch.object(USAGE, "_load_ledger", return_value={
                "tools": {"codex": kept, "codex_reserve": {old: {"in": 7}}}}):
            all_pools = USAGE._codex_accounted_day_pools(cache)
            with mock.patch.object(USAGE, "_codex_split_day", wraps=USAGE._codex_split_day) as split:
                scoped = USAGE._codex_accounted_day_pools(cache, start)
                split.assert_called_once_with(day)
        self.assertEqual(scoped, tuple({k: v for k, v in pool.items() if k >= start}
                                       for pool in all_pools))
        self.assertEqual(scoped[0], {start: {"in": 40}, after: {"in": 30}})
        self.assertEqual(scoped[1][start]["in"], 11)

    def test_pruned_sources_preserve_corrected_hours_and_missing_sessions(self):
        from copy import deepcopy
        today = datetime.now().date()
        cutoff = today - timedelta(days=USAGE._LEDGER_SOURCES_RETAIN_DAYS)
        days = [(cutoff - timedelta(days=1)).isoformat(), cutoff.isoformat()]
        first = {"in": 10, "out": 1, "cached": 0, "reason": 0, "hours": [11] + [0] * 23,
                 "_accounting_version": 7, "_ledger_version": 7}
        second = dict(first, **{"in": 5, "hours": [0, 6] + [0] * 22})
        initial = {d: USAGE._ledger_values(first, second) for d in days}
        moved = dict(first, hours=[0, 11] + [0] * 22)
        for snapshots in ([first, second], [moved, second], [first]):
            sources = {str(i): dict.fromkeys(days, row) for i, row in enumerate(snapshots)}
            outputs = []
            for fast in (False, True):
                ledger = {"tools": {"codex": deepcopy(initial)}}
                with mock.patch.object(USAGE, "_load_ledger", return_value=ledger), \
                     mock.patch.object(USAGE, "_ledger_mark_dirty"):
                    merged = USAGE.ledger_reconcile("codex", dict.fromkeys(days, {}), sources,
                                                    normalized_totals=fast)
                outputs.append(({d: {k: v for k, v in row.items() if k != "_sources"}
                                 for d, row in merged.items()}, ledger))
                self.assertIn("_sources", merged[days[1]])
            self.assertEqual(*outputs)

    def test_reserve_is_in_daily_wrapped_and_separate_models(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_files(tmp)
            result, cache = self._scan(tmp)
            daily = USAGE.build_daily_costs("all", refresh=False, _cache=cache)
            wrapped = USAGE.build_wrapped("all", refresh=False, _cache=cache)

        row = daily["daily"][-1]
        main = result["ranges"]["all"]
        reserve = result["reserve_ranges"]["all"]
        self.assertEqual(row["codex"], round(main["cost"], 2))
        self.assertEqual(row["codex_reserve"], round(reserve["cost"], 2))
        self.assertEqual(row["total"], round(main["cost"] + reserve["cost"], 2))
        self.assertEqual(row["tokens"], main["in"] + main["out"] + reserve["in"] + reserve["out"])
        self.assertEqual({m["tool"] for m in daily["models"]}, {"codex", "codex_reserve"})
        self.assertEqual(wrapped["total_tokens"], row["tokens"])
        self.assertAlmostEqual(wrapped["total_cost"], row["total"], places=2)
        self.assertTrue(any("Luna Reserve" in m["name"] for m in daily["models"]))

    def test_reserve_reasoning_is_not_double_counted_in_wrapped(self):
        with tempfile.TemporaryDirectory() as tmp:
            now = datetime.now(timezone.utc).replace(minute=0, second=0, microsecond=0)
            usage = _usage(120, 80, 30, 20)
            _write_rollout(Path(tmp) / "sessions" / "rollout-reserve-only.jsonl", [
                _session_meta_line(_ts(now), "reserve-only"),
                _turn_context_line(_ts(now), "gpt-reserve"),
                _token_count_line(_ts(now), usage, usage, _reserve_rl()),
            ])
            _, cache = self._scan(tmp)
            daily = USAGE.build_daily_costs("all", refresh=False, _cache=cache)
            wrapped = USAGE.build_wrapped("all", refresh=False, _cache=cache)

        self.assertEqual(daily["daily"][-1]["tokens"], 150)
        reserve_model = next(
            model for model in daily["models"] if model["tool"] == "codex_reserve")
        self.assertEqual(reserve_model["tokens"], 150)
        self.assertEqual(reserve_model["reason"], 20)
        self.assertEqual(wrapped["total_tokens"], 150)
        self.assertEqual(sum(wrapped["hours"]), 150)
        self.assertEqual(wrapped["top_model"]["tokens"], 150)
        self.assertIn("Luna Reserve", wrapped["top_model"]["name"])

    def test_sync_shares_day_totals_across_all_five_periods(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_files(tmp)
            _, cache = self._scan(tmp)
            periods = ["all", "1d", "7d", "30d", "365d"]
            daily = USAGE.build_daily_costs("all", refresh=False, _cache=cache)["daily"]
            wrapped = {p: USAGE.build_wrapped(p, refresh=False, _cache=cache) for p in periods}
            with mock.patch.object(USAGE, "_read_scan_view", return_value=cache), \
                 mock.patch.object(USAGE, "_load_tokei_config", return_value={"device_id": "fixture", "sync_dir": tmp}), \
                 mock.patch.object(USAGE, "_write_sync_snapshot", return_value=True) as write, \
                 mock.patch.object(USAGE, "_codex_split_day", wraps=USAGE._codex_split_day) as split, \
                 mock.patch.object(USAGE, "_project_day_names", wraps=USAGE._project_day_names) as projects:
                self.assertTrue(USAGE._write_configured_sync_snapshot({}))
                expected_splits = sum(len(entry["days"]) for entry in cache["codex"].values())
                self.assertGreater(expected_splits, 0)
                self.assertEqual(split.call_count, expected_splits)
                projects.assert_called_once_with(cache)
                self.assertEqual(write.call_args.args[2]["_dashboard"], {"daily": daily, "wrapped": wrapped})

    def test_custom_provider_hides_reserve_quota(self):
        with tempfile.TemporaryDirectory() as tmp:
            self._make_files(tmp)
            result, _ = self._scan(tmp, custom_provider=True)
        self.assertIsNone(result["reserve_quota"])

    def test_swift_dashboard_and_panel_preserve_reserve_semantics(self):
        root = Path(__file__).resolve().parents[1]
        sources = root / "Tokei/Sources/Tokei"
        model = (sources / "Model.swift").read_text()
        dashboard = (sources / "DashboardView.swift").read_text()
        panel = (sources / "PanelView.swift").read_text()
        menu_bar_tokens = (sources / "MenuBarTokens.swift").read_text()

        self.assertIn("var stale: Bool?", model)
        # 过期的 Reserve 读数不得当成当前值展示。原先的做法是整行藏掉，但额度
        # 在「有」和「没有」之间反复横跳同样让人看不懂，所以改成照常画出来、
        # 压暗并标记 stale。Reserve 只在窗口翻篇后才会过期，这一行写「已重置」
        # 而不是旧百分比；卡片底部落款「上次读到」，不再用警告框。
        self.assertIn("stale: q.stale == true", panel)
        self.assertIn("x.reserveQuota?.stale == true", panel)
        self.assertIn("SubscriptionQuotaPresentation.hasResetSinceReading", panel)
        breakdown = (sources / "DashboardTokenBreakdown.swift").read_text()
        self.assertIn("usage.dashboardTools(key).values.reduce(0) { $0 + $1.total }", dashboard)
        self.assertIn('if let r = codex.reserveRanges?.get(key) { put("codex_reserve", r.in, r.out, r.cached) }', breakdown)
        self.assertIn("+ (usage.codex.reserveRanges?.get(key).cost ?? 0)", dashboard)
        self.assertIn("Self.sum([r.in, r.cached, r.out, reserve.in, reserve.cached, reserve.out])", menu_bar_tokens)

    def test_expired_reserve_quota_waits_for_a_new_reading_regardless_of_local_usage(self):
        now = datetime.now(timezone.utc).replace(minute=30, second=0, microsecond=0)
        reset = int((now - timedelta(hours=1)).timestamp())
        limits = _reserve_rl()
        limits["primary"]["resets_at"] = reset

        for consumed_after_reset in (False, True):
            with self.subTest(consumed_after_reset=consumed_after_reset), \
                 tempfile.TemporaryDirectory() as tmp:
                USAGE._LEDGER_CACHE.update(data=None, dirty=False)
                event_time = now if consumed_after_reset else now - timedelta(hours=2)
                usage = _usage(50, 0, 5)
                _write_rollout(Path(tmp) / "sessions" / "rollout-quota.jsonl", [
                    _session_meta_line(_ts(event_time), "quota"),
                    _turn_context_line(_ts(event_time), "gpt-reserve"),
                    _token_count_line(_ts(event_time), usage, usage, limits),
                ])
                result, _ = self._scan(tmp)

            quota = result["reserve_quota"]
            self.assertEqual(quota["used_percent"], 10.0)
            self.assertEqual(quota["resets_at"], reset)
            self.assertTrue(quota["stale"])

    def test_reserve_cost_uses_luna_pricing(self):
        luna = USAGE._codex_estimated_cost("gpt-5.6-luna", 1000, 900, 100)
        reserve = USAGE._codex_estimated_cost("gpt-reserve", 1000, 900, 100)
        gpt55 = USAGE._codex_estimated_cost("openai/gpt-5.5", 1000, 900, 100)
        self.assertAlmostEqual(reserve, luna, places=9)
        self.assertLess(reserve, gpt55 / 10)

    def test_reserve_helpers(self):
        self.assertTrue(USAGE._codex_is_reserve_model("gpt-reserve"))
        self.assertTrue(USAGE._codex_is_reserve_model("GPT-Reserve"))
        self.assertFalse(USAGE._codex_is_reserve_model("gpt-5.6-luna"))
        self.assertFalse(USAGE._codex_is_reserve_model(None))
        self.assertTrue(USAGE._codex_is_reserve_limits(
            {"limit_id": "base_model_inference", "limit_name": "gpt-reserve"}))
        self.assertTrue(USAGE._codex_is_reserve_limits(
            {"limit_id": "base_model_inference", "limit_name": None}))
        self.assertFalse(USAGE._codex_is_reserve_limits(
            {"limit_id": "codex", "limit_name": None}))
        self.assertFalse(USAGE._codex_is_reserve_limits(None))


if __name__ == "__main__":
    unittest.main()
