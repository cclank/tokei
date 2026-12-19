"""Measure production web UI tab changes in Chromium with a synthetic, repeatable collector snapshot."""
import argparse
import hashlib
from datetime import date, timedelta
import json
import math
import mimetypes
from pathlib import Path
import shutil
from statistics import median
import sys
import time
from urllib.parse import parse_qs, urlparse

from playwright.sync_api import sync_playwright

parser = argparse.ArgumentParser()
parser.add_argument("checkout", type=Path)
parser.add_argument("--models", type=int, default=16)
parser.add_argument("--samples", type=int, default=100)
parser.add_argument("--browser", default=shutil.which("chromium"), help="Chromium executable (default: system or Playwright)")
parser.add_argument("--browse", action="store_true", help="exercise Codex and Gemini token details and quota charts")
parser.add_argument("--project-search", type=int, metavar="PROJECTS", help="measure search in a populated project trail")
parser.add_argument("--pages", action="store_true", help="measure warm navigation and scrolling on every main page")
parser.add_argument("--daily-charts", action="store_true", help="measure monthly and annual token charts and verify daily readings")
parser.add_argument("--quick", action="store_true", help="measure time-range changes on the compact tray surface")
parser.add_argument("--refresh-history", action="store_true", help="measure recurring history saves while scrolling settings")
parser.add_argument("--cpu-rate", type=int, default=1, help="Chromium CPU throttle factor")
parser.add_argument("--history-minutes", type=int, default=10080, help="starting minutes of log for --refresh-history")
parser.add_argument("--sparse-ledger", action="store_true", help="sample two active days a month in the daily chart benchmark")
args = parser.parse_args()
if args.sparse_ledger and not args.daily_charts:
    parser.error("--sparse-ledger requires --daily-charts")
if args.refresh_history and (args.pages or args.browse or args.quick or args.daily_charts):
    parser.error("--refresh-history runs in an isolated desktop simulation")
if args.quick and (args.pages or args.browse or args.daily_charts):
    parser.error("--quick measures the tray surface independently")
if args.cpu_rate < 1 or not 1 <= args.history_minutes <= 10080:
    parser.error("CPU rate must be positive and history minutes must be in 1..10080")
if args.project_search is not None and (args.project_search < 2 or any((
        args.pages, args.quick, args.browse, args.refresh_history, args.daily_charts))):
    parser.error("--project-search requires at least two projects and runs independently")
args.checkout = args.checkout.resolve()
if min(args.models, args.samples) < 1:
    parser.error("models and samples must be positive")
sys.path.insert(0, str((Path(__file__).resolve().parents[1] if args.project_search else args.checkout) / "tests"))
from test_codex_limits import USAGE

usage = USAGE.compute(local_only=True)
rows = [dict(name=f"Gemini model {i}", **{"in": 1000}, out=100, cached=40, thoughts=0,
             pin=2, pout=10, cost=0.003) for i in range(args.models)]
perf = {m["name"].lower().replace(" ", "-"): dict(tps=10, n=1) for m in rows}
for value in usage["gemini"]["ranges"].values():
    value.update(models=rows, perf=dict(tps=10, n=len(rows), models=perf), sessions=1)
    value["in"] = 1000 * len(rows)
history = None
dashboard = projects = detail = None
if args.browse or args.pages or args.quick or args.daily_charts or args.refresh_history:
    now = 1796126400 if args.refresh_history else int(time.time()) // 60 * 60
    for key, value in usage["codex"]["ranges"].items():
        factor = 1 if key == "today" else 3
        models = [dict(name=f"Codex model {i}", **{"in": 800 * factor}, out=60, cr=30, cw=0,
                       reason=10, cost=0.002, pin=2, pout=8) for i in range(args.models)]
        value.update(models=models, sessions=factor, **{"in": sum(m["in"] for m in models)}, out=60 * len(models))
    usage["codex"].update(p5=32, r5=now+3600, pw=41, rw=now+86400, plan="Plus")
    accounts = []
    for i in range(3):
        windows = [dict(id=w, title=t, reset=now+86400, used_pct=12+i, usage_known=True) for w, t in [
            ("antigravity-gemini-weekly", "Gemini 周"), ("antigravity-3p-weekly", "Claude/GPT 周"),
            ("antigravity-argon-weekly", "Gemini 4 Argon 周")]]
        accounts.append(dict(available=True, account=f"Account {i}", account_id=str(i), windows=windows, updated=now))
    usage["antigravity"] = dict(accounts[0], accounts=accounts)
    minutes = args.history_minutes if args.refresh_history else 10080
    points = [dict(timestamp=now-60*(minutes-i), codexWeekRemaining=100-(i%1000)/10,
                   antigravityRemaining={"antigravity-gemini-weekly": 100-(i%2000)/20},
                   codexActivity=[dict(model=f"Model {i % 2}", tokenDelta=200)], claudeActivity=[])
              for i in range(minutes)]
    history = json.dumps(dict(version=1, points=points))
    days = [(date.today()-timedelta(days=i)).isoformat() for i in reversed(range(371))]
    dashboard_data = USAGE.build_dashboard()
    dashboard_data["daily"] = [dict(date=d, codex=.1, claude=0, total=.1, tokens=2000, x_in=1500, x_out=500) for d in days]
    dashboard_data["wrapped"].update(total_tokens=2000*len(days), active_days=len(days))
    dashboard_data["models"] = [dict(name=f"Model {i}", tool="codex", cost=2.2, tokens=1000, **{"in":800},
                                     out=200, cr=0, cw=0, out_ratio=20, cost_per_k=.011) for i in range(32)]
    dashboard = json.dumps(dashboard_data)
    projects = json.dumps([dict(name=f"Project {i:03}", path=f"/repo/project-{i:03}", top_model="GPT",
                                tools=["codex","gemini"], tokens=1000, last_active=days[-1], sessions=2, cost=.2)
                           for i in range(200)])
    cycles = [dict(tool=tool, window_id="antigravity-gemini-weekly" if tool=="antigravity" else "codex-weekly",
                   window_title="Gemini 周" if tool=="antigravity" else "Codex", current=i==0, approx=False,
                   start=now-(i+1)*604800+86400, end=now-i*604800+86400, used_pct=40, tokens=5000, cost=.1,
                   devices={"fixture":5000}) for tool in ("codex","antigravity") for i in range(12)]
    daily = [dict(d=d,c=0,x=2000,g=0) for d in days]
    if args.daily_charts:
        active_days = [(i, d) for i, d in enumerate(days) if i % 13 != 4]
        if args.sparse_ledger:
            active_days = [(i, d) for i, d in enumerate(days) if i % 15 == 10]
        daily = [dict(d=d, c=(i % 5) * 103, x=2000 + i, g=(i % 3) * 71) for i, d in active_days]
    detail = json.dumps(dict(now=now, daily=daily,
                             cycles=cycles, devices=["fixture"], missing=[]))
if args.project_search:
    rows = []
    for i in range(args.project_search):
        name = ("Alpha" if i % 2 else "Beta") + f" {i:05}"
        rows.append(dict(name=name, path=f"/repo/{name}", top_model="GPT", tools=["codex"], tokens=i,
                         last_active=(date.today()-timedelta(days=i % 31)).isoformat(), sessions=1, cost=.2))
    projects = json.dumps(rows)
dist = args.checkout / "windows" / "dist"
data = json.dumps(usage)


def serve(route):
    path = urlparse(route.request.url).path
    if path == "/__tokei/collect":
        args = parse_qs(urlparse(route.request.url).query).get("arg", [])
        payload = data
        for flag, fixture in [("--quota-detail", detail), ("--dashboard", dashboard), ("--projects", projects)]:
            if flag in args and fixture is not None:
                payload = fixture
        route.fulfill(content_type="application/json", body=payload)
    elif history and path == "/__tokei/file" and "name=quota_history.json" in route.request.url:
        route.fulfill(content_type="application/json", body=history)
    else:
        file = dist / (path.lstrip("/") or "index.html")
        if file.is_file():
            route.fulfill(content_type=mimetypes.guess_type(file.name)[0] or "application/octet-stream", path=str(file))
        else:
            route.fulfill(status=404, body="")


def report(name, values):
    p95 = sorted(values)[math.ceil(0.95 * len(values)) - 1]
    print(f"{name} P50 {median(values):.2f} ms  P95 {p95:.2f} ms", flush=True)


with sync_playwright() as runner:
    browser = runner.chromium.launch(executable_path=args.browser, headless=True)
    viewport = {"width": 420, "height": 640} if args.quick else {"width": 900, "height": 850}
    page = browser.new_page(viewport=viewport)
    if args.cpu_rate > 1:
        page.context.new_cdp_session(page).send("Emulation.setCPUThrottlingRate", {"rate": args.cpu_rate})
    page.add_init_script("localStorage.setItem('appLanguage', JSON.stringify('zh'));")
    if args.refresh_history:
        page_errors = []
        page.on("pageerror", lambda err: page_errors.append(str(err)))
        fixture = dict(now=now, usage=usage, history=history, detail=detail)
        bridge = Path(__file__).with_name("benchmark_history_refresh.js").read_text()
        page.add_init_script(bridge + "\ninstallHistoryBenchmark(" + json.dumps(fixture) + ");")
    page.route("http://tokei.test/**", serve)
    page.goto("http://tokei.test/?surface=quick" if args.quick else "http://tokei.test/")
    page.get_by_text("Gemini / Antigravity", exact=True).first.wait_for()
    page.add_script_tag(path=str(Path(__file__).with_name("benchmark_browsing.js")))
    if args.project_search:
        page.get_by_role("button", name="项目足迹", exact=True).click()
        page.locator('main button[title="置顶"]').first.wait_for()
        report("project search DOM update", page.evaluate("n => sampleProjectSearch(n)", args.samples))
        browser.close()
        sys.exit(0)
    if args.refresh_history:
        page.wait_for_function("window.historyBench?.saved != null")
        page.get_by_role("button", name="设置", exact=True).click()
        page.get_by_role("switch", name="Gemini / Antigravity", exact=True).wait_for()
        module, = (dist / "assets").glob("quotaHistory-*.js")
        result = page.evaluate("args => sampleHistoryRefresh(...args)", ["/assets/" + module.name, args.samples, args.history_minutes])
        for name, values in result["times"].items():
            report(name, values)
        if page_errors:
            raise RuntimeError("Renderer errors: " + ", ".join(page_errors))
        saved = json.loads(result["saved"])
        canonical = json.dumps(saved, sort_keys=True, separators=(",", ":")).encode()
        print("History points", len(saved["points"]), "JSON bytes", len(result["saved"].encode()), "SHA-256", hashlib.sha256(canonical).hexdigest())
        browser.close()
        sys.exit(0)
    timings = page.evaluate("n => sampleTabs(n)", args.samples)
    if args.browse:
        for tool in ("Codex", "Gemini / Antigravity"):
            card = page.locator(".card").filter(has=page.get_by_text(tool, exact=True)).first
            toggle = card.get_by_role("button", name=f"按模型 ({args.models})", exact=True)
            samples = toggle.evaluate("(el, n) => sampleModels(el, n)", args.samples)
            for name, values in samples.items():
                report(f"{tool} {name}", values)

        page.get_by_role("button", name="额度曲线", exact=True).click()
        select = page.get_by_role("combobox", name="额度轨迹", exact=True)
        for tool in ("Codex", "Antigravity"):
            select.select_option(tool)
            chart = page.locator('svg rect[fill="transparent"]').first
            chart.wait_for()
            chart.scroll_into_view_if_needed()
            values = chart.evaluate("(el, n) => sampleHover(el, n)", args.samples)
            report(tool + " chart hover", values)
    if args.pages:
        page.locator(".panel-brand").click()
        page.locator(".grid .card").first.wait_for()
        screens = [
            ("settings", "设置", 'button[role="switch"]'),
            ("dashboard", "数据面板", ".dash-hscroll"),
            ("projects", "项目足迹", 'button[title="置顶"]'),
            ("history", "额度曲线", 'select[aria-label="额度轨迹"]'),
        ]
        page_samples = page.evaluate("arg => samplePages(arg)",[screens,args.samples])
        for screen, metrics in page_samples.items():
            for metric, values in metrics.items():
                report(f"{screen} {metric}", values)
    if args.daily_charts:
        if not page.get_by_role("combobox", name="额度轨迹", exact=True).is_visible():
            page.get_by_role("button", name="额度曲线", exact=True).click()
        page.get_by_role("combobox", name="额度轨迹", exact=True).select_option("Codex")
        buttons = [page.get_by_role("button", name=name, exact=True) for name in ("1月", "1年")]
        buttons[1].click()
        page.locator('svg rect[fill="transparent"]').wait_for()
        for name, values in page.evaluate("n => sampleDailyRanges(n)", args.samples).items():
            report(name + " open", values)
        for name, button, span in zip(("month", "year"), buttons, (30, 365)):
            button.click()
            chart = page.locator('svg rect[fill="transparent"]')
            chart.scroll_into_view_if_needed()
            readings = [p for p in daily if p["d"] >= (date.today()-timedelta(days=span-1)).isoformat()]
            result = chart.evaluate("(el, args) => sampleDailyReadings(el, args)", [readings, args.samples])
            report(name + " daily hover", result)
    browser.close()
for name, values in zip(("click through layout", "click through next frame callback"), zip(*timings)):
    report(name, values)
