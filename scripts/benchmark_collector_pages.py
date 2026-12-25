"""Compare collector subprocesses with isolated synthetic sessions and identical page JSON."""
import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import tempfile
import textwrap
import time

ROOT = Path(__file__).resolve().parents[1]


def claude_user_turn(seq, stamp):
    return {"parentUuid": None, "isSidechain": False, "type": "user",
            "uuid": f"00000000-0000-4000-8000-{seq:012x}", "timestamp": stamp.isoformat()}


def sessions(home, now, events, cost_state_interval=0, codex_multiday=False, claude_turns=False):
    for i in range(64):
        project = f"/fixture/project-{i}"
        start = now - timedelta(days=7 * (i % 52) + (5 if i % 2 else 1), minutes=events // 2)
        claude = home / ".claude/projects" / f"-fixture-project-{i}" / f"s{i}.jsonl"
        codex = home / ".codex/sessions" / start.strftime("%Y/%m/%d") / f"rollout-{i}.jsonl"
        for path in (claude, codex):
            path.parent.mkdir(parents=True, exist_ok=True)
        claude_rows = []
        codex_start = start - timedelta(days=13) if codex_multiday else start
        codex_rows = [
            {"type": "session_meta", "timestamp": codex_start.isoformat(),
             "payload": {"id": f"session-{i}", "cwd": project, "originator": "codex_cli_rs"}},
            {"type": "turn_context", "timestamp": codex_start.isoformat(),
             "payload": {"model": "gpt-5.4", "cwd": project}},
        ]
        for j in range(events):
            stamp = (start + timedelta(minutes=j)).isoformat()
            if claude_turns and j % 8 == 0:
                user = claude_user_turn(i * events + j, start + timedelta(minutes=j, seconds=-1))
                claude_rows.append(user)
            claude_rows.append({
                "type": "assistant", "timestamp": stamp, "cwd": project, "uuid": f"a-{i}-{j}",
                "requestId": f"req-{i}-{j}", "message": {"id": f"m-{i}-{j}",
                "model": "claude-opus-4-5", "usage": {"input_tokens": 800, "output_tokens": 200}},
            })
            if claude_turns:
                claude_rows[-1]["parentUuid"] = user["uuid"]
            if cost_state_interval and (j + 1) % cost_state_interval == 0:
                claude_rows.append({"type": "cost-state", "sessionId": f"session-{i}",
                                    "startTime": int(start.timestamp() * 1000) + i,
                                    "modelUsage": {"claude-opus-4-5": {"inputTokens": (j + 1) * 800,
                                                                      "outputTokens": (j + 1) * 200},
                                                   "claude-haiku-4-5": {"outputTokens": j + 1}}})
            usage = {"input_tokens": 500 + i, "cached_input_tokens": 200, "output_tokens": 80, "reasoning_output_tokens": 20}
            codex_stamp = (codex_start + timedelta(days=13 * j / max(1, events - 1))).isoformat() if codex_multiday else stamp
            codex_rows.append({"type": "event_msg", "timestamp": codex_stamp, "payload": {"type": "token_count",
                "info": {"total_token_usage": {k: v * (j + 1) for k, v in usage.items()}, "last_token_usage": usage}}})
        for path, rows in [(claude, claude_rows), (codex, codex_rows)]:
            lines = (json.dumps(row, separators=(",", ":") if row["type"] == "user" else None)
                     for row in rows)
            path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def prepare(directory, ref, now, events, gemini_events=0, *, seed_cache_from=None, cost_state_interval=0, codex_multiday=False, claude_turns=False):
    home = directory / "user"
    directory.mkdir()
    source = "Tokei/Sources/Tokei/DataLoader.swift"
    swift = ((ROOT / source).read_text() if ref is None else
             subprocess.check_output(["git", "show", f"{ref}:{source}"], cwd=ROOT, text=True))
    def embedded(name):
        body = swift.split(f'private static let {name} = """', 1)[1].split('"""', 1)[0]
        return textwrap.dedent(body)
    launcher = embedded("scriptLauncherPython")
    sync_launcher = embedded("syncSnapshotPython")
    files = ["usage.30s.py", "pricing.json", "pricing_overrides.json"]
    for name in files:
        if ref is None:
            shutil.copyfile(ROOT / name, directory / name)
        else:
            (directory / name).write_bytes(subprocess.check_output(["git", "show", f"{ref}:{name}"], cwd=ROOT))
    sessions(home, now, events, cost_state_interval, codex_multiday, claude_turns)
    if gemini_events:
        for i in range(64):
            chats = home / ".gemini/tmp" / f"fixture-{i}" / "chats"
            chats.mkdir(parents=True)
            messages = [{"type": "gemini", "id": f"{i}-{j}", "timestamp": now.isoformat(),
                         "model": "gemini-3.5-flash", "tokens": {"input": 100, "output": 10, "cached": 5}}
                        for j in range(gemini_events)]
            (chats / f"session-{i}.json").write_text(json.dumps({"sessionId": str(i), "messages": messages}))
    state = home / ".tokei"
    state.mkdir()
    sync = state / "sync"
    sync.mkdir()
    (state / "config.json").write_text('{"auto_pricing_enabled":false}', encoding="utf-8")
    tmp = directory / "tmp"
    tmp.mkdir()
    env = {k: v for k, v in os.environ.items() if k in ("PATH", "SystemRoot", "COMSPEC", "LANG", "LC_ALL")}
    env.update(HOME=str(home), USERPROFILE=str(home), LOCALAPPDATA=str(home / "AppData/Local"),
               APPDATA=str(home / "AppData/Roaming"), TMPDIR=str(tmp), TMP=str(tmp), TEMP=str(tmp),
               TZ="UTC", PYTHONHASHSEED="0", PYTHONIOENCODING="utf-8")
    def run(args):
        sync_run = args == ["--write-sync"]
        script = str(directory / files[0])
        command = ([sys.executable, "-c", sync_launcher, script, "fixture", str(sync), ""] if sync_run
                   else [sys.executable, "-c", launcher, script, *args])
        start = time.perf_counter()
        if "--stream-ports" in args:
            with subprocess.Popen(command, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE) as proc:
                first = proc.stdout.readline()
                first_ms = (time.perf_counter() - start) * 1000
                tail, _ = proc.communicate(timeout=90)
                if proc.returncode:
                    raise subprocess.CalledProcessError(proc.returncode, command)
            total_ms = (time.perf_counter() - start) * 1000
            rows = json.loads(first)
            if tail.strip():
                ports = json.loads(tail)
                for row in rows:
                    if row["path"] in ports:
                        row["ports"] = ports[row["path"]]
            return (first_ms, total_ms), rows
        output = subprocess.check_output(command,
                                         cwd=directory, env=env, stdin=subprocess.DEVNULL, timeout=90)
        elapsed = (time.perf_counter() - start) * 1000
        if sync_run:
            return elapsed, json.loads((sync / "fixture.json").read_bytes())["_dashboard"]
        return elapsed, json.loads(output)

    local = ["--json", "--no-sync-snapshot", "--local-only"]
    if seed_cache_from is not None:
        current = {name: (directory / name).read_bytes() for name in files}
        for name in files:
            (directory / name).write_bytes(subprocess.check_output(["git", "show", f"{seed_cache_from}:{name}"], cwd=ROOT))
        run(local)
        for name, data in current.items():
            (directory / name).write_bytes(data)
    _, usage = run(local)
    for tool in ("claude", "codex"):
        assert usage[tool]["ranges"]["all"]["sessions"] == 64, tool
    if gemini_events:
        assert usage["gemini"]["ranges"]["all"]["sessions"] == 64
        usage["antigravity"] = {"accounts": [{"account_id": "a"}, {"account_id": "b"}]}
    (state / "last_usage.json").write_text(json.dumps(usage), encoding="utf-8")
    anchors = [{"reset": int((now + timedelta(days=2 - 7 * i)).timestamp()), "max_used": 45} for i in range(52)]
    (state / "quota_cycles.json").write_text(json.dumps({"anchors": {"claude": anchors, "codex": anchors}}))
    return run, state


def append_claude_request(state, now, index, claude_turns=False):
    path = state.parent / ".claude/projects/-fixture-project-0/s0.jsonl"
    request = {
        "type": "assistant", "timestamp": (now + timedelta(seconds=index)).isoformat(),
        "cwd": "/fixture/project-0", "uuid": f"append-{index}", "requestId": f"append-{index}",
        "message": {"id": f"append-{index}", "model": "claude-opus-4-5",
                    "usage": {"input_tokens": 800, "output_tokens": 200}},
    }
    with path.open("a", encoding="utf-8") as f:
        if claude_turns:
            user = claude_user_turn(2**44 + index, now + timedelta(seconds=index - 1))
            f.write(json.dumps(user, separators=(",", ":")) + "\n")
            request["parentUuid"] = user["uuid"]
        f.write(json.dumps(request) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    # v1.0.66 main includes Codex service_tiers. Older schemas fail the strict JSON comparison.
    parser.add_argument("--baseline", default="1c4d8c6ff30f70627c632d6d66f1e9cc4b1f2acc")
    parser.add_argument("--samples", type=int, default=20)
    parser.add_argument("--events-per-session", type=int, default=128)
    parser.add_argument("--gemini-events-per-session", type=int, default=0)
    parser.add_argument("--cost-state-interval", type=int, default=0,
                        help="append a cumulative Claude cost-state every N requests, with one side-call token per request")
    parser.add_argument("--claude-turns", action="store_true",
                        help="include Claude user-turn checkpoints and start a new turn on each append")
    workload = parser.add_mutually_exclusive_group()
    workload.add_argument("--refresh-workload", action="store_true",
                        help="measure local collection with unchanged logs and with one Claude append per refresh")
    workload.add_argument("--upgrade-quota", action="store_true",
                          help="measure subscription detail after upgrading the baseline scan cache in place")
    workload.add_argument("--project-preview", action="store_true",
                          help="measure time until project rows arrive and until current ports arrive")
    workload.add_argument("--antigravity-history", type=int, metavar="EVENTS",
                          help="benchmark local refresh and subscription detail with retained Antigravity events")
    workload.add_argument("--quota-history", action="store_true",
                          help="measure first and repeat reads with a week of minute samples and 104 cycles")
    workload.add_argument("--codex-multiday", action="store_true",
                          help="measure subscription detail with each Codex session spread over 14 calendar days")
    workload.add_argument("--multiday-dashboard", action="store_true",
                          help="measure local refreshes and opening dashboard periods with 14-day Codex sessions")
    workload.add_argument("--dashboard-periods", action="store_true",
                          help="time just the dashboard periods and subscription detail on the multiday fixture")
    options = parser.parse_args()
    if options.antigravity_history is not None and options.antigravity_history < 1:
        parser.error("antigravity-history must be positive")
    if options.samples < 1:
        parser.error("samples must be positive")
    if options.events_per_session < 1:
        parser.error("events-per-session must be positive")
    if options.gemini_events_per_session < 0:
        parser.error("gemini-events-per-session must be nonnegative")
    if options.cost_state_interval < 0:
        parser.error("cost-state-interval must be nonnegative")
    scenarios = [
        ("project open", ["--projects", "--prefer-cache"]),
        ("project manual refresh", ["--projects"]),
        ("project expired cache", ["--projects", "--prefer-cache"]),
        ("dashboard all", ["--dashboard", "--period", "all"]),
        ("subscription detail", ["--quota-detail"]),
        ("device sync snapshot", ["--write-sync"]),
    ]
    if options.antigravity_history:
        scenarios = [("unchanged local refresh", ["--json", "--no-sync-snapshot", "--local-only"]),
                     ("subscription detail", ["--quota-detail"])]
    elif options.project_preview:
        scenarios = [("project list", ["--projects", "--prefer-cache", "--stream-ports"])]
    elif options.quota_history:
        scenarios = [(name, ["--quota-detail"]) for name in ("first subscription detail", "repeat subscription detail")]
    elif options.upgrade_quota or options.codex_multiday:
        scenarios = [("subscription detail", ["--quota-detail"])]
    elif options.refresh_workload or options.multiday_dashboard:
        local = ["--json", "--no-sync-snapshot", "--local-only"]
        scenarios = [("unchanged local refresh", local), ("active local refresh", local)]
    if options.dashboard_periods:
        scenarios = []
    if options.multiday_dashboard or options.dashboard_periods:
        scenarios.extend((f"dashboard {period}", ["--dashboard", "--period", period])
                         for period in ("1d", "7d", "all"))
        scenarios.append(("subscription detail", ["--quota-detail"]))
    with tempfile.TemporaryDirectory() as tmp:
        now = datetime.now(timezone.utc).replace(hour=12, minute=0, second=0, microsecond=0)
        builds = [
            prepare(Path(tmp) / version, ref, now, options.events_per_session, options.gemini_events_per_session,
                    cost_state_interval=options.cost_state_interval, claude_turns=options.claude_turns,
                    codex_multiday=options.codex_multiday or options.multiday_dashboard or options.dashboard_periods,
                    seed_cache_from=options.baseline if ref is None and options.upgrade_quota else None)
            for version, ref in [("baseline", options.baseline), ("current", None)]
        ]
        if options.antigravity_history:
            stamp = int(now.timestamp()) - 2 * 86400
            models = ["gemini-flash-worker-agy", "claude-sonnet-4-6", "gemini-pro-orchestrator-g1-pro"]
            events = {f"{i:032x}": [stamp - i % 86400, models[i % 3], 150, 50, 20, 5]
                      for i in range(options.antigravity_history)}
            for _, state in builds:
                (state / "antigravity_quota_usage.json").write_text(json.dumps(
                    {"version": 1, "events": events, "sources": {}}, separators=(",", ":")))
                path = state / "quota_cycles.json"
                anchors = json.loads(path.read_text())
                for pool in ("gemini", "3p", "gemini-argon"):
                    anchors["anchors"][f"antigravity-{pool}-weekly"] = [
                        {"reset": stamp + 4 * 86400, "max_used": 30}]
                path.write_text(json.dumps(anchors))
        original_anchors = []
        if options.quota_history:
            start = int(now.timestamp()) - 8 * 86400
            points = [{"timestamp": start + i * 60, "claudeWeekRemaining": i % 99,
                       "codexWeekRemaining": i % 97} for i in range(7 * 1440)]
            for _, state in builds:
                original_anchors.append((state / "quota_cycles.json").read_bytes())
                (state / "quota_history.json").write_text(json.dumps({"version": 1, "points": points}))
        for name, args in scenarios:
            times = [[], []]
            port_times = [[], []]
            for i in range(options.samples + 2):
                values = [None, None]
                for k in ([0, 1] if i % 2 == 0 else [1, 0]):
                    run, state = builds[k]
                    if name in ("project open", "project list", "project expired cache"):
                        stamp = time.time() - (120 if name == "project expired cache" else 0)
                        os.utime(state / "cache/scan_cache.d/manifest.json", (stamp, stamp))
                    if name.endswith("subscription detail"):
                        os.utime(state / "last_usage.json")
                    if name == "first subscription detail":
                        (state / "quota_cycles.json").write_bytes(original_anchors[k])
                    if name == "active local refresh":
                        append_claude_request(state, now, i, options.claude_turns)
                    elapsed, value = run(args)
                    if options.project_preview:
                        elapsed, total_ms = elapsed
                        if i >= 2:
                            port_times[k].append(total_ms)
                    if name.endswith("local refresh"):
                        ranges = {tool: value[tool]["ranges"] for tool in ("claude", "codex", "gemini") if tool in value}
                        expected = 64 * options.events_per_session + (i + 1 if name == "active local refresh" else 0)
                        assert ranges["claude"]["all"]["in"] == expected * 800
                        interval = options.cost_state_interval
                        side_tokens = 64 * (options.events_per_session // interval) * interval if interval else 0
                        assert ranges["claude"]["all"]["out"] == expected * 200 + side_tokens
                        if not (options.multiday_dashboard or options.claude_turns):
                            value = ranges
                    if name.endswith("subscription detail"):
                        value.pop("now")
                        assert len(value["cycles"]) == (107 if options.antigravity_history else 104)
                        if options.antigravity_history:
                            assert sum(c["tokens"] for c in value["cycles"] if c["tool"] == "antigravity") == 205 * options.antigravity_history
                    if name.startswith("project"):
                        assert len(value) == 64
                    values[k] = value
                    if i >= 2:
                        times[k].append(elapsed)
                if values[0] != values[1]:
                    raise ValueError(f"Different JSON for {name}")
            digest = hashlib.sha256(json.dumps(values[1], sort_keys=True).encode()).hexdigest()[:10]
            measurements = [(name, times)]
            if options.project_preview:
                measurements.append(("projects with live ports", port_times))
            for label, samples in measurements:
                p95 = [sorted(t)[math.ceil(len(t) * 0.95) - 1] for t in samples]
                p50 = [median(t) for t in samples]
                print(f"{label} | P50 {p50[0]:.2f} -> {p50[1]:.2f} | P95 {p95[0]:.2f} -> {p95[1]:.2f} ms | {p95[0]/p95[1]:.2f}x | {digest}", flush=True)


if __name__ == "__main__":
    main()
