"""Compare the same fixture on two checkouts (each run gets an isolated test profile)."""
import argparse
from datetime import datetime
import hashlib
import json
import math
import os
from pathlib import Path
from statistics import median
import subprocess
import sys
from time import perf_counter

parser = argparse.ArgumentParser()
parser.add_argument("checkout", type=Path)
parser.add_argument("--messages", type=int, default=500)
parser.add_argument("--samples", type=int, default=100)
parser.add_argument("--desktop", action="store_true", help="use the checkout's Windows/Linux desktop Python invocation")
args = parser.parse_args()
args.checkout = args.checkout.resolve()
if min(args.messages, args.samples) < 1:
    parser.error("messages and samples must be positive")
sys.path.insert(0, str(args.checkout / "tests"))
from test_codex_limits import USAGE
from test_gemini_usage import gemini_message

chats = Path(USAGE.GEMINI_DIR) / "bench" / "chats"
chats.mkdir(parents=True)
stamp = datetime.now().astimezone().replace(hour=0, minute=0, second=0, microsecond=0).isoformat()
for index in range(100):
    messages = [gemini_message(str(j), 100, stamp) for j in range(args.messages)]
    (chats / f"session-{index}.json").write_text(json.dumps({"sessionId": str(index), "messages": messages}))

cache = {}


def scan():
    return USAGE.scan_gemini(USAGE.range_bounds(), cache)["ranges"]["all"]["in"]


command = [sys.executable]
env = os.environ.copy()
launcher = args.checkout / "windows/src-tauri/src/collector_main.py"
if args.desktop and launcher.is_file():
    command.extend(["-c", launcher.read_text()])
env["TOKEI_WINDOWS_STATE_DIR"] = str(Path(USAGE.HOME) / ".tokei")
command.extend([str(args.checkout / "usage.30s.py"), "--json", "--local-only", "--no-sync-snapshot"])


def refresh():
    result = subprocess.check_output(command, env=env)
    usage = json.loads(result)
    assert "gemini" not in (usage.get("_errors") or {})
    gemini = usage["gemini"]
    digest = hashlib.sha256(json.dumps(gemini, sort_keys=True).encode()).hexdigest()
    assert gemini["ranges"]["all"]["sessions"] == 100
    return digest


for fn in (scan, refresh):
    expected = fn()
    times = []
    for _ in range(args.samples):
        start = perf_counter()
        result = fn()
        times.append((perf_counter() - start) * 1000)
        assert result == expected
    p95 = sorted(times)[math.ceil(0.95 * len(times)) - 1]
    print(f"{fn.__name__} P50 {median(times):.2f} ms  P95 {p95:.2f} ms  output {expected}", flush=True)
