"""Compare project date summaries and rewound Gemini CLI journals on generated input."""
import json
import math
import runpy
import statistics
import subprocess
import tempfile
import time
import tracemalloc
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
BASELINE = "106670c"


def compare(name, functions, argument, samples=30):
    reference = functions[0](argument)
    if not reference or functions[1](argument) != reference:
        raise ValueError(f"{name}: results differ or fixture is empty")
    timings = [[], []]
    for iteration in range(samples + 3):
        for index in (iteration % 2, 1 - iteration % 2):
            start = time.perf_counter()
            result = functions[index](argument)
            elapsed = (time.perf_counter() - start) * 1000
            if result != reference:
                raise ValueError(f"{name}: result changed during measurement")
            if iteration >= 3:
                timings[index].append(elapsed)
    for label, times in zip((BASELINE, "current"), timings):
        p95 = sorted(times)[math.ceil(samples * .95) - 1]
        print(f"{name} {label}: P50 {statistics.median(times):.2f} ms, P95 {p95:.2f} ms")


def main():
    with tempfile.TemporaryDirectory() as temporary:
        before = Path(temporary, "previous.py")
        before.write_bytes(subprocess.check_output(["git", "show", f"{BASELINE}:usage.30s.py"], cwd=ROOT))
        versions = [runpy.run_path(str(path)) for path in (before, ROOT / "usage.30s.py")]
        models = {f"gpt-{i}": {"in": 100, "out": 12} for i in range(8)}
        days = {f"2026-10-{i:02}": {"models": models, "in": 800, "out": 96} for i in range(1, 29)}
        cache = {"claude": {str(i): {"proj": f"/work/project-{i % 50}", "days": days} for i in range(150)}}
        compare("Project names", [v["_project_day_names"] for v in versions], cache)

        journal = Path(temporary, "synthetic.jsonl")
        with journal.open("w", encoding="utf-8") as file:
            for i in range(5000):
                message = {"id": str(i), "type": "gemini" if i % 2 else "user",
                           "timestamp": "2026-10-01T10:00:00Z", "model": "gemini-flash",
                           "tokens": {"input": 23, "output": 9}, "content": "sample text " * 350}
                print(json.dumps(message), file=file)
                if i >= 3000 and i % 3 == 0:
                    print(json.dumps({"$rewindTo": str(i)}), file=file)
        parsers = [v["_load_gemini_usage_file"] for v in versions]
        compare("Gemini journal", parsers, str(journal))
        for label, parse in zip((BASELINE, "current"), parsers):
            tracemalloc.start()
            parse(str(journal))
            _, peak = tracemalloc.get_traced_memory()
            tracemalloc.stop()
            print(f"Gemini journal {label}: peak traced allocations {peak / 2**20:.2f} MiB")


if __name__ == "__main__":
    main()
