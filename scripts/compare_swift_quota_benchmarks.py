"""Run two compiled history benchmarks in ABBA order and compare equal workloads."""
import math
import statistics
import subprocess
import sys
from collections import defaultdict


def measure(binary):
    output = subprocess.check_output([binary, "20", "--week", "--timings"], text=True)
    records = {}
    for line in output.splitlines():
        if line.startswith("samples|"):
            _, tool, phase, checksum, samples = line.split("|")
            values = list(map(float, samples.split(",")))
            if len(values) != 20:
                raise ValueError(f"{tool} {phase}: expected 20 samples")
            records[tool, phase] = (checksum, values)
    return records


def main():
    before, after = sys.argv[1:]
    totals = defaultdict(list)
    reference = None
    for name, binary in [("previous", before), ("current", after), ("current", after), ("previous", before)]:
        records = measure(binary)
        checks = {key: value[0] for key, value in records.items()}
        expected = {("Codex", "frame"), *(("Antigravity", phase) for phase in ("frame", "daily", "recovery", "projection"))}
        if set(checks) != expected or (reference is not None and checks != reference):
            raise ValueError(f"Incomplete or inconsistent benchmark results: {checks}")
        reference = checks
        for key, (_, values) in records.items():
            totals[name, key].extend(values)
    for tool, phase in reference:
        for name in ("previous", "current"):
            times = sorted(totals[name, (tool, phase)])
            p95 = times[math.ceil(0.95 * len(times)) - 1]
            print(f"{tool} {phase} {name} P50 {statistics.median(times):.4f} ms P95 {p95:.4f} ms")


if __name__ == "__main__":
    main()
