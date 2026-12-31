"""端到端冒烟：在干净的临时 HOME 里以子进程跑采集脚本的每个入口。

这是 Windows 版的底线检查（CI 在 windows-latest 上跑同一份）：脚本能启动、能写账本和
缓存（文件锁）、stdout 按 UTF-8 输出中文、读得了带中文的 config.json 和同步快照，
Windows 风格的工作目录（C:\\…）也能归到项目上。macOS / Linux 上跑同样有效。
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = Path(os.environ.get("TOKEI_SMOKE_COLLECTOR", ROOT / "usage.30s.py")).resolve()
PROJECT = "C:\\Users\\dev\\演示项目"


def _today_stamp(now, minutes_ago):
    # The first fixture is 20 minutes old. Compress the timeline just after
    # midnight so both cumulative Codex readings count toward today's totals.
    midnight = now.replace(hour=0, minute=0, second=0, microsecond=0)
    span = min(timedelta(minutes=20), now - midnight)
    return (now - span * minutes_ago / 20).isoformat()


def _claude_records(now):
    records = []
    for i, (inp, out, cr, cw) in enumerate(((1200, 300, 40_000, 2_000), (800, 150, 42_000, 0))):
        stamp = _today_stamp(now, 10 - i)
        records.append({
            "type": "user", "timestamp": stamp, "uuid": f"u{i}", "parentUuid": None,
            "cwd": PROJECT, "message": {"role": "user", "content": "帮我看看这个函数 ⚡"},
        })
        records.append({
            "type": "assistant", "timestamp": stamp, "uuid": f"a{i}", "parentUuid": f"u{i}",
            "requestId": f"req-{i}", "isSidechain": False, "cwd": PROJECT,
            "message": {
                "id": f"msg-{i}", "model": "claude-opus-5-5",
                "usage": {"input_tokens": inp, "output_tokens": out,
                          "cache_read_input_tokens": cr, "cache_creation_input_tokens": cw},
            },
        })
    return records


def _codex_lines(now):
    def event(minutes, kind, payload):
        return json.dumps({"timestamp": _today_stamp(now, minutes),
                           "type": kind, "payload": payload}, ensure_ascii=False)

    def usage(total):
        inp, cached, out, reasoning = total
        return {"input_tokens": inp, "cached_input_tokens": cached,
                "output_tokens": out, "reasoning_output_tokens": reasoning}

    return [
        event(20, "session_meta", {"id": "smoke-session", "cwd": PROJECT, "originator": "codex_cli_rs"}),
        event(19, "turn_context", {"model": "gpt-6-sol", "cwd": PROJECT}),
        event(18, "event_msg", {"type": "token_count", "info": {
            "total_token_usage": usage((5000, 4000, 600, 100)),
            "last_token_usage": usage((5000, 4000, 600, 100))}}),
        event(17, "event_msg", {"type": "token_count", "info": {
            "total_token_usage": usage((9000, 7000, 900, 150)),
            "last_token_usage": usage((4000, 3000, 300, 50))}}),
    ]


class SmokeTimelineTests(unittest.TestCase):
    def test_early_run_keeps_both_providers_in_today(self):
        for now in (datetime(2026, 12, 19, 0, 0, 1), datetime(2026, 12, 19, 0, 17, 53)):
            with self.subTest(now=now):
                claude = _claude_records(now)
                codex = [json.loads(line) for line in _codex_lines(now)]
                stamps = [datetime.fromisoformat(row["timestamp"]) for row in claude + codex]
                self.assertTrue(all(at.date() == now.date() and at <= now for at in stamps))
                self.assertLess(stamps[-2], stamps[-1])


class CrossPlatformSmokeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory(prefix="tokei-smoke-")
        home = Path(cls._tmp.name)
        cls.home = home
        now = datetime.now().astimezone()

        claude = home / ".claude" / "projects" / "C--Users-dev-demo" / "smoke.jsonl"
        claude.parent.mkdir(parents=True)
        claude.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in _claude_records(now)) + "\n",
                          encoding="utf-8")

        day = now.strftime("%Y/%m/%d").split("/")
        codex = home / ".codex" / "sessions" / day[0] / day[1] / day[2] / "rollout-smoke.jsonl"
        codex.parent.mkdir(parents=True)
        lines = _codex_lines(now)
        final = json.loads(lines[-1])
        final["payload"]["rate_limits"] = {
            "limit_id": "codex", "plan_type": "enterprise", "spend_control_reached": False,
            "individual_limit": {"unit": "credit", "limit": "5000", "used": "650",
                                 "remaining_percent": 87, "resets_at": int(now.timestamp()) + 86400},
        }
        lines[-1] = json.dumps(final)
        rollout = "\n".join(lines) + "\n"
        if os.environ.get("TOKEI_SMOKE_COMPRESSED_CODEX") == "1":
            compressed = subprocess.check_output(["zstd", "-q", "-c"], input=rollout.encode("utf-8"), timeout=10)
            codex.with_suffix(".jsonl.zst").write_bytes(compressed)
        else:
            codex.write_text(rollout, encoding="utf-8")

        cls.sync_dir = home / "sync"
        cls.sync_dir.mkdir()
        tokei = home / ".tokei"
        tokei.mkdir()
        (tokei / "config.json").write_text(json.dumps({
            "device_id": "smoke-pc", "sync_dir": str(cls.sync_dir),
            "auto_sync": False, "note": "中文配置",
            "auto_pricing_enabled": False,
        }, ensure_ascii=False), encoding="utf-8")

        env = {key: os.environ[key] for key in
               ("PATH", "SYSTEMROOT", "WINDIR", "TEMP", "TMP", "TMPDIR", "TZ", "LANG", "LC_ALL")
               if key in os.environ}
        env.update({
            "HOME": str(home), "USERPROFILE": str(home),
            "TOKEI_AUTO_PRICING": "0", "TOKEI_CODEX_LIVE_QUOTA": "0",
            "TOKEI_KIMI_LIVE_QUOTA": "0", "TOKEI_ANTIGRAVITY_QUOTA": "0", "TOKEI_DEVIN_QUOTA": "0",
            "APPDATA": str(home / "AppData" / "Roaming"),
            "LOCALAPPDATA": str(home / "AppData" / "Local"),
        })
        # 故意不设 PYTHONIOENCODING / PYTHONUTF8：Windows 上要靠脚本自己把 stdout 切到 UTF-8。
        cls.env = env

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def run_script(self, *args):
        result = subprocess.run([sys.executable, str(SCRIPT), *args], env=self.env,
                                capture_output=True, timeout=180)
        stderr = result.stderr.decode("utf-8", errors="replace")
        self.assertEqual(result.returncode, 0, f"{args} failed:\n{stderr[-3000:]}")
        return result.stdout.decode("utf-8")

    def test_json_counts_tokens_writes_sync_snapshot_and_survives_a_second_run(self):
        for attempt in range(2):  # 第二轮走缓存、账本合并与文件锁
            payload = json.loads(self.run_script("--json"))
            claude = payload["claude"]["ranges"]["today"]
            self.assertEqual(claude["in"], 2000, f"run {attempt + 1}")
            self.assertEqual(claude["out"], 450)
            self.assertEqual(claude["cr"], 82_000)
            self.assertEqual(claude["cw"], 2_000)
            self.assertEqual([m["name"] for m in claude["models"]], ["Opus 5.5"])
            self.assertEqual(payload["codex"]["monthly_quota"]["remaining"], 87)
            self.assertIsNone(payload["codex"]["p5"])
            self.assertIsNone(payload["codex"]["pw"])
            codex = payload["codex"]["ranges"]["today"]
            self.assertEqual((codex["in"], codex["cached"], codex["out"]), (2000, 7000, 900))
            self.assertEqual([m["name"] for m in codex["models"]], ["GPT-6 Sol"])

        snapshot = self.sync_dir / "smoke-pc.json"
        self.assertTrue(snapshot.is_file(), "同步快照没写出来")
        peer = json.loads(snapshot.read_text(encoding="utf-8"))
        self.assertNotIn("monthly_quota", peer["codex"])
        self.assertNotIn("individual_limit", peer["codex"])
        self.assertTrue((self.home / ".tokei" / "ledger.json").is_file(), "账本没落盘")

    def test_projects_keep_windows_style_working_directories(self):
        projects = self.run_script("--projects")
        self.assertIn("演示项目", projects, "C:\\ 开头的工作目录被当成非绝对路径过滤掉了")

    def test_every_other_entry_point_runs(self):
        for args in (("--dashboard",), ("--daily-costs",), ("--wrapped",), ("--quota-detail",)):
            with self.subTest(args=args):
                json.loads(self.run_script(*args))
        self.assertTrue(self.run_script().strip(), "SwiftBar 文本输出为空")


if __name__ == "__main__":
    unittest.main()
