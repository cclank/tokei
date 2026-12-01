"""Measure production web UI tab changes in Chromium with a synthetic, repeatable collector snapshot."""
import argparse
import json
import math
import mimetypes
from pathlib import Path
import shutil
from statistics import median
import sys
from urllib.parse import urlparse

from playwright.sync_api import sync_playwright

parser = argparse.ArgumentParser()
parser.add_argument("checkout", type=Path)
parser.add_argument("--models", type=int, default=16)
parser.add_argument("--samples", type=int, default=100)
parser.add_argument("--browser", default=shutil.which("chromium"), help="Chromium executable (default: system or Playwright)")
args = parser.parse_args()
args.checkout = args.checkout.resolve()
if min(args.models, args.samples) < 1:
    parser.error("models and samples must be positive")
sys.path.insert(0, str(args.checkout / "tests"))
from test_codex_limits import USAGE

usage = USAGE.compute(local_only=True)
rows = [dict(name=f"Gemini model {i}", **{"in": 1000}, out=100, cached=40, thoughts=0,
             pin=2, pout=10, cost=0.003) for i in range(args.models)]
perf = {m["name"].lower().replace(" ", "-"): dict(tps=10, n=1) for m in rows}
for value in usage["gemini"]["ranges"].values():
    value.update(models=rows, perf=dict(tps=10, n=len(rows), models=perf), sessions=1)
    value["in"] = 1000 * len(rows)
dist = args.checkout / "windows" / "dist"
data = json.dumps(usage)


def serve(route):
    path = urlparse(route.request.url).path
    if path == "/__tokei/collect":
        route.fulfill(content_type="application/json", body=data)
    else:
        file = dist / (path.lstrip("/") or "index.html")
        if file.is_file():
            route.fulfill(content_type=mimetypes.guess_type(file.name)[0] or "application/octet-stream", path=str(file))
        else:
            route.fulfill(status=404, body="")


with sync_playwright() as runner:
    browser = runner.chromium.launch(executable_path=args.browser, headless=True)
    page = browser.new_page(viewport={"width": 900, "height": 850})
    page.add_init_script("localStorage.setItem('appLanguage', JSON.stringify('zh'));")
    page.route("http://tokei.test/**", serve)
    page.goto("http://tokei.test/")
    page.get_by_text("Gemini / Antigravity", exact=True).first.wait_for()
    timings = page.evaluate('''async n => {
      const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
      const tabs = Array.from(document.querySelectorAll("button.segment"));
      const today = tabs.find(x => x.textContent === "今日");
      const week = tabs.find(x => x.textContent === "本周");
      if (!today || !week) throw Error(tabs.map(x => x.textContent).join(","));
      const out = [];
      for (let i = 0; i < n + 10; i++) {
        await frame();
        const target = i % 2 ? today : week;
        const start = performance.now();
        target.click();
        await Promise.resolve();
        if (!target.classList.contains("on")) throw Error("range did not change");
        document.querySelector(".grid").getBoundingClientRect();
        const layout = performance.now() - start;
        await frame();
        if (i >= 10) out.push([layout, performance.now() - start]);
      }
      return out;
    }''', args.samples)
    browser.close()
for name, values in zip(("click through layout", "click through next frame callback"), zip(*timings)):
    p95 = sorted(values)[math.ceil(0.95 * len(values)) - 1]
    print(f"{name}: P50 {median(values):.2f} ms, P95 {p95:.2f} ms")
