"""Measure the first account update and the complete quota response over a real subprocess pipe."""
import argparse
import importlib.util
import json
import math
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def worker(script):
    spec = importlib.util.spec_from_file_location("collector", script)
    collector = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(collector)
    stamp = 1_800_000_000
    last = {"available": True, "account": "B", "account_id": collector._provider_credential_marker("antigravity-account", "b"), "updated": stamp - 60}
    saved = {"marker": "slow", "quota": last, "endpoint": 0}
    collector._time.time = lambda: stamp
    collector._antigravity_running_processes = lambda: [{"pid": 1}, {"pid": 2}]
    collector._provider_quota_enabled = lambda name: True
    collector._cached_provider_quota = lambda *args: {"entries": [saved]}
    collector._save_provider_quota_cache = lambda *args: None

    def read_instance(process, saved_by_marker, retries, now):
        if process["pid"] == 1:
            time.sleep(.250)
            return dict(saved, quota=dict(last, stale=True)), TimeoutError()
        time.sleep(.020)
        quota = {"available": True, "account": "A", "account_id": "fast", "updated": now}
        return {"marker": "fast", "quota": quota, "endpoint": 0}, None

    collector._antigravity_instance_quota = read_instance
    sys.argv = [str(script), "--json", "--stream-antigravity"]
    print(json.dumps(collector.scan_antigravity_quota()))


def measure(directory):
    env = dict(os.environ, HOME=str(directory), USERPROFILE=str(directory), TOKEI_AUTO_PRICING="0")
    start = time.perf_counter()
    with subprocess.Popen([sys.executable, __file__, "--worker", str(directory / "usage.30s.py")],
                          stdout=subprocess.PIPE, env=env) as process:
        first = process.stdout.readline()
        first_ms = (time.perf_counter() - start) * 1000
        rest, _ = process.communicate(timeout=10)
        ready_ms = (time.perf_counter() - start) * 1000
        if process.returncode:
            raise subprocess.CalledProcessError(process.returncode, process.args)
    _, prefix, value = first.partition(b"\t")
    update = json.loads(value if prefix else first)
    assert [(q["account"], q.get("stale", False)) for q in update["accounts"]] == [("A", False), ("B", True)]
    return first_ms, ready_ms, json.loads(rest) if rest else update


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="8516f13")
    parser.add_argument("--samples", type=int, default=35)
    parser.add_argument("--worker", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.worker:
        return worker(args.worker)
    if args.samples < 1:
        parser.error("samples must be positive")
    with tempfile.TemporaryDirectory() as tmp:
        dirs = [Path(tmp) / name for name in ("baseline", "current")]
        times = [[], []]
        for i, directory in enumerate(dirs):
            directory.mkdir()
            for name in ("usage.30s.py", "pricing.json", "pricing_overrides.json"):
                data = ((ROOT / name).read_bytes() if i else
                        subprocess.check_output(["git", "show", f"{args.baseline}:{name}"], cwd=ROOT))
                (directory / name).write_bytes(data)
        for i in range(args.samples + 2):
            values = [None, None]
            for k in ((0, 1) if i % 2 == 0 else (1, 0)):
                first, full, values[k] = measure(dirs[k])
                if i >= 2:
                    times[k].append((first, full))
            assert values[0] == values[1]
        for column, label in enumerate(("first account", "complete response")):
            pairs = [sorted(t[column] for t in build) for build in times]
            p95 = math.ceil(.95 * args.samples) - 1
            print(f"{label} | P50 {median(pairs[0]):.2f} -> {median(pairs[1]):.2f} | "
                  f"P95 {pairs[0][p95]:.2f} -> {pairs[1][p95]:.2f} ms")


if __name__ == "__main__":
    main()
