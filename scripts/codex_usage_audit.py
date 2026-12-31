"""Read-only Codex comparison. Run explicitly, never from the background collector."""
import argparse
import datetime as dt
import json
import os
from pathlib import Path
import selectors
import stat
import subprocess
import sys
import tempfile
import time

_LIMIT = 2 * 1024 * 1024
_BUNDLED_CLI = Path("/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")


def _load(path, limit=_LIMIT):
    if path == "-":
        raw = sys.stdin.buffer.read(limit + 1)
    else:
        if not stat.S_ISREG(path.lstat().st_mode):
            raise ValueError("expected a regular file")
        with path.open("rb") as stream:
            raw = stream.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("report too large")
    return json.loads(raw)


def _count(value):
    if type(value) is not int or not 0 <= value < 2 ** 63:
        raise ValueError("invalid token count")
    return value


def _day(key):
    if not isinstance(key, str) or dt.date.fromisoformat(key).isoformat() != key:
        raise ValueError("invalid date")
    return key


def account_counts(raw):
    """Whitelist aggregate fields only. Never print RPC errors or pass through metadata."""
    data = raw.get("result", raw)
    if "error" in raw or data.get("threadUsage") is not None:
        raise ValueError("not an account summary")
    lifetime = data["summary"].get("lifetimeTokens")
    buckets = data.get("dailyUsageBuckets")
    if buckets is not None and not isinstance(buckets, list):
        raise ValueError("invalid daily counters")
    days = {}
    for row in buckets or []:
        key = _day(row["startDate"])
        if key in days:
            raise ValueError("duplicate date")
        days[key] = _count(row["tokens"])
    return _count(lifetime) if lifetime is not None else None, days if buckets is not None else None


def _read_reply(proc, request_id, deadline):
    # The signed CLI can send notifications between replies. No messages are logged.
    buf = bytearray()
    total = 0
    with selectors.DefaultSelector() as poll:
        poll.register(proc.stdout, selectors.EVENT_READ)
        while time.monotonic() < deadline and poll.select(max(0, deadline - time.monotonic())):
            part = os.read(proc.stdout.fileno(), 65536)
            total += len(part)
            if not part or total > _LIMIT:
                break
            buf.extend(part)
            while b"\n" in buf:
                line, _, buf = buf.partition(b"\n")
                msg = json.loads(line)
                if type(msg.get("id")) is int and msg["id"] == request_id and "method" not in msg:
                    if "error" in msg or not isinstance(msg.get("result"), dict):
                        raise ValueError("account read unavailable")
                    return msg["result"]
    raise ValueError("app-server did not return counters")


def _request_account(proc):
    def send(method, **payload):
        proc.stdin.write(json.dumps({"method": method, **payload}).encode() + b"\n")
        proc.stdin.flush()

    deadline = time.monotonic() + 15
    send("initialize", id=1, params={"clientInfo": {"name": "tokei_usage_audit", "version": "1.0"}})
    _read_reply(proc, 1, deadline)
    send("initialized")
    send("account/usage/read", id=2)
    return account_counts(_read_reply(proc, 2, deadline))


def read_account():
    """Manual opt-in. No PATH lookup, credential reads, login, sessions or tools."""
    if sys.platform != "darwin" or sys.version_info < (3, 11):
        raise ValueError("use --account-json on this system")
    import tomllib
    home = Path.home()
    config = home / ".codex/config.toml"
    if config.exists():
        with config.open("rb") as f:
            cfg = tomllib.load(f)
        if (cfg.get("model_provider", "openai") != "openai"
                or cfg.get("cli_auth_credentials_store", "file") != "file"
                or any(k in cfg for k in ("chatgpt_base_url", "openai_base_url", "auth_base_url",
                                         "profile", "otel"))):
            raise ValueError("unsupported Codex configuration")
    if not _BUNDLED_CLI.is_file() or _BUNDLED_CLI.resolve() != _BUNDLED_CLI:
        raise ValueError("bundled Codex CLI unavailable")
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(home)}
    with tempfile.TemporaryDirectory(prefix="tokei-audit-") as tmp:
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict",
                        '-R=anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2" and identifier "codex"',
                        str(_BUNDLED_CLI)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, cwd=tmp, env=env, check=True, timeout=5)
        cmd = [str(_BUNDLED_CLI), "app-server", "--listen", "stdio://", "--log-dir", tmp,
               "--disable", "apps", "--disable", "plugins", "--disable", "hooks",
               "-c", "analytics.enabled=false"]
        with subprocess.Popen(cmd, cwd=tmp, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL) as proc:
            try:
                return _request_account(proc)
            finally:
                try:
                    proc.stdin.close()
                except OSError:
                    pass
                try:
                    proc.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


def _card_total(row):
    # The UI exposes *uncached* input, in contrast to the ledger.
    return _count(row["in"]) + _count(row["cached"]) + _count(row["out"])


def _ledger_counts(ledger, tool):
    if ledger.get("v") != 1 or not isinstance(ledger.get("tools"), dict):
        raise ValueError("unsupported ledger")
    # Ledger input includes cache reads and output includes reasoning.
    return {_day(d): _count(row["in"]) + _count(row["out"])
            for d, row in ledger["tools"].get(tool, {}).items()}


def local_counts(folder):
    ledger = _load(folder / "ledger.json", 64 * 1024 * 1024)
    snap = folder / "last_usage.json"
    today = dt.date.today().isoformat()
    try:
        before = snap.stat()
        card = _load(snap, 32 * 1024 * 1024)["codex"]
        after = snap.stat()
        fresh = (isinstance(card, dict) and before.st_ino == after.st_ino and before.st_mtime_ns == after.st_mtime_ns
                 and dt.date.fromtimestamp(before.st_mtime).isoformat() == today)
    except (OSError, ValueError, TypeError, KeyError, RecursionError):
        card, fresh = {}, False
    pools = {}
    for tool, key in (("codex", "ranges"), ("codex_reserve", "reserve_ranges")):
        days = _ledger_counts(ledger, tool)
        state = "ledger"
        ranges = card.get(key) if fresh else None
        if fresh and ranges and "all" in ranges and "today" in ranges:
            lifetime = _card_total(ranges["all"])
            current = _card_total(ranges["today"])
            # The collector defers today's ledger write. Accept only a complete match
            # for all other days, never distribute a residual over previous dates.
            if lifetime - current != sum(days.values()) - days.get(today, 0):
                state = "snapshot_mismatch"
            elif current > days.get(today, 0):
                days[today] = current
                state = "ledger_plus_today"
            elif current < days.get(today, 0):
                state = "snapshot_behind"
        pools[tool] = (days, state)
    if not any(d for d, _ in pools.values()):
        raise ValueError("no local counters")
    return pools


def compare(pools, account=(None, None)):
    lifetime, buckets = account
    main, main_status = pools["codex"]
    reserve, reserve_status = pools["codex_reserve"]
    primary, extra = sum(main.values()), sum(reserve.values())
    rows = []
    remote = buckets or {}
    for d in sorted(main.keys() | reserve.keys() | remote.keys()):
        local = main.get(d, 0) + reserve.get(d, 0) if d in main or d in reserve else None
        value = remote.get(d)
        delta = value - local if value is not None and local is not None else None
        rows.append({"date": d, "local": local, "account": value, "delta": delta})
    shared = [row for row in rows if row["delta"] is not None]
    local_start = min(main.keys() | reserve.keys())
    # Per-date absence is unknown. These totals partition the reported counters
    # only, so a missing date never receives a made-up zero or a per-day delta.
    coverage = None
    if buckets:
        coverage = {
            "account_first": min(remote), "account_last": max(remote),
            "account_before_local": sum(v for d, v in remote.items() if d < local_start),
            "account_only": sum(row["account"] for row in rows if row["local"] is None),
            "local_only": sum(row["local"] for row in rows if row["account"] is None),
            "shared_delta": sum(row["delta"] for row in shared) if shared else None,
            "account_lifetime_minus_buckets": lifetime - sum(remote.values()) if lifetime is not None else None,
        }
    return {
        "local_main": primary, "local_reserve": extra, "local_total": primary + extra,
        "local_first": local_start, "local_last": max(main.keys() | reserve.keys()),
        "main_source": main_status, "reserve_source": reserve_status,
        "account_lifetime": lifetime, "delta": lifetime - primary - extra if lifetime is not None else None,
        "compared_days": len(shared), "coverage": coverage,
        "first_different_shared_date": next((row["date"] for row in rows if row["delta"]), None),
        "daily": rows,
    }


def previous_counts(raw):
    """Extract only date and device counters from a prior report, ledger or sync backup."""
    if "daily" in raw and "local_total" in raw:
        days = {}
        seen = set()
        for row in raw["daily"]:
            day = _day(row["date"])
            if day in seen:
                raise ValueError("duplicate date")
            seen.add(day)
            if row["local"] is not None:
                days[day] = _count(row["local"])
        if sum(days.values()) != _count(raw["local_total"]):
            raise ValueError("incomplete previous report")
    else:
        ledger = raw.get("_ledger", raw)
        main, reserve = (_ledger_counts(ledger, tool) for tool in ("codex", "codex_reserve"))
        days = {d: main.get(d, 0) + reserve.get(d, 0) for d in main.keys() | reserve.keys()}
    if not days:
        raise ValueError("no previous device totals")
    return days


def local_history(result, previous):
    """An observed decrease between snapshots is distinct from an account/device gap."""
    current = {r["date"]: r["local"] for r in result["daily"] if r["local"] is not None}
    shared = previous.keys() & current.keys()
    decreases = [{"date": d, "previous": previous[d], "current": current[d],
                  "decrease": previous[d] - current[d]}
                 for d in sorted(shared) if current[d] < previous[d]]
    return {"compared_days": len(shared), "decreases": decreases,
            "decrease_tokens": sum(r["decrease"] for r in decreases),
            "missing_dates": sorted(previous.keys() - current.keys())}


def main():
    parser = argparse.ArgumentParser(description="对照本机 Codex 账本和可选的账号统计，不修改历史。")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--account-json", type=lambda s: "-" if s == "-" else Path(s),
                        help="account/usage/read JSON 文件或 -（标准输入）")
    source.add_argument("--account", action="store_true", help="通过已登录的 Mac 版 ChatGPT 内置 Codex 联网查询一次")
    parser.add_argument("--previous", type=Path, help="对比同一台设备先前的 --json 报告、账本或含账本的同步快照")
    parser.add_argument("--json", action="store_true", help="输出逐日数字，缺失数据为 null")
    options = parser.parse_args()
    stage = "本机账本不可用，请先在 Tokei 刷新 Codex 用量。"
    try:
        pools = local_counts(Path.home() / ".tokei")
        previous = None
        if options.previous:
            stage = "旧记录不可用，请指定同一设备的历史对账报告或包含本机逐日用量的账本。"
            previous = previous_counts(_load(options.previous, 64 * 1024 * 1024))
        account = (None, None)
        if options.account:
            stage = "未取得账号数据。请检查 Mac 版 ChatGPT、Codex 登录状态及 Python 3.11+，或使用 --account-json。"
            account = read_account()
        elif options.account_json:
            stage = "账号数据格式无效，需要 account/usage/read 的完整响应或 result。"
            account = account_counts(_load(options.account_json))
        result = compare(pools, account)
        if previous:
            result["history"] = local_history(result, previous)
    except (OSError, KeyError, TypeError, AttributeError, ValueError, subprocess.SubprocessError,
            OverflowError, RecursionError):
        parser.exit(1, stage + "\n")
    if options.json:
        print(json.dumps(result, ensure_ascii=True))
        return
    print(f"本机合计 {result['local_total']:,}  ·  普通 {result['local_main']:,}  ·  Reserve {result['local_reserve']:,}")
    print("本机账本", result["local_first"], "—", result["local_last"])
    if "snapshot_mismatch" in (result["main_source"], result["reserve_source"]):
        print("本机卡片与按日账本尚未对齐，以上采用账本。请刷新后复核。")
    if "history" in result:
        history = result["history"]
        print(f"新旧本机记录共有 {history['compared_days']} 天，{len(history['decreases'])} 天读数下降，"
              f"下降合计 {history['decrease_tokens']:,}，另有 {len(history['missing_dates'])} 天缺少当前读数。")
        if history["decreases"]:
            biggest = max(history["decreases"], key=lambda row: row["decrease"])
            print(f"降幅最大的用量日期 {biggest['date']}  ·  {biggest['previous']:,} → {biggest['current']:,}")
            print("这是用量所属日期，不能据此推断发生变化的时间。去重修正也可能使读数下降。")
    if options.account or options.account_json:
        if result["account_lifetime"] is None:
            print("账号累计未提供")
        else:
            print(f"账号累计 {result['account_lifetime']:,}  ·  账号减本机 {result['delta']:+,}")
        coverage = result["coverage"]
        if coverage:
            print("账号日统计", coverage["account_first"], "—", coverage["account_last"])
            print(f"仅账号有记录 {coverage['account_only']:,}（其中本机起始日前 {coverage['account_before_local']:,}）"
                  f"  ·  仅本机有记录 {coverage['local_only']:,}")
            if coverage["shared_delta"] is not None:
                print(f"共同日期 {result['compared_days']} 天  ·  合计差额 {coverage['shared_delta']:+,}"
                      f"  ·  首个读数不同的共同日期 {result['first_different_shared_date'] or '未发现'}")
            if coverage["account_lifetime_minus_buckets"] is not None:
                print(f"账号累计减账号逐日合计 {coverage['account_lifetime_minus_buckets']:+,}")
        else:
            print("账号未提供逐日统计")
        print("设备、账号和日期边界可能不同，差额无法直接认定为漏计。逐日明细请加 --json。")


if __name__ == "__main__":
    main()
