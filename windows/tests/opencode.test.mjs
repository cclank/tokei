import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { opencodeCard } = await runtime.load("src/cards/opencode.tsx");
const { reset } = await runtime.load("src/lib/fmt.ts");
const { decodeUsagePreview, encodeUsagePreview } = await runtime.load("src/lib/usagePreview.ts");

const now = Math.floor(Date.now() / 1000);
const localRanges = { today: { sessions: 1, in: 120, out: 30 } };
const quota = {
  available: true,
  updated: now - 60,
  windows: [
    { id: "opencode-go-5h", title: "5 小时", used_pct: 20, reset: now + 3600 },
    { id: "opencode-go-weekly", title: "周", used_pct: 45, reset: now + 86400 },
    { id: "opencode-go-monthly", title: "月", used_pct: 0, reset: now + 3 * 86400 },
  ],
};

function context(opencode, enabled) {
  return {
    usage: { claude: { ranges: {} }, codex: { ranges: {} }, opencode },
    range: "today",
    rangeLabel: "今日",
    refreshing: false,
    pref: (key, fallback) => key === "openCodeGoQuotaEnabled" && enabled !== undefined ? enabled : fallback,
  };
}

function render(ctx) {
  return renderToStaticMarkup(opencodeCard.render(ctx));
}

test("OpenCode keeps its existing usage card for absent, empty, or disabled quota", () => {
  for (const value of [undefined, {}, quota]) {
    const ctx = context({ ranges: localRanges, quota: value }, value === quota ? false : undefined);
    assert.ok(opencodeCard.active(ctx));
    assert.ok(opencodeCard.copyable(ctx));
    const html = render(ctx);
    assert.match(html, /今日 总量/);
    assert.doesNotMatch(html, /订阅额度/);
  }
  assert.equal(opencodeCard.active(context({ ranges: {}, quota: {} })), false);
});

test("OpenCode shows remaining percentages and reset times below local usage or on their own", () => {
  const withUsage = render(context({ ranges: localRanges, quota }));
  assert.match(withUsage, /今日 总量.*订阅额度/s);
  const ctx = context({ quota });
  assert.ok(opencodeCard.active(ctx));
  assert.equal(opencodeCard.copyable(ctx), false);
  const html = render(ctx);
  assert.match(html, /订阅额度/);
  assert.doesNotMatch(html, /今日 总量|暂无数据|已用 \d/);
  for (const [index, window] of quota.windows.entries()) {
    const title = ["5h 剩余", "周剩余", "月剩余"][index];
    const remaining = 100 - window.used_pct;
    assert.ok(html.includes(`>${title}<`));
    assert.ok(html.includes(`>${remaining}%<`));
    assert.ok(html.includes(`width:max(3px, ${remaining}%)`));
    assert.ok(html.includes(reset(window.reset)));
  }
  assert.doesNotMatch(html, />Go(?: Plus)?</);
  for (const plan of ["Go", "Go Plus"]) {
    const known = render(context({ quota: { ...quota, plan } }));
    assert.ok(known.includes(`>${plan}<`));
    assert.doesNotMatch(known, /Go \/ Go Plus/);
  }
});

test("OpenCode shows each throughput metric once beside quota", () => {
  const ranges = { today: { ...localRanges.today, perf: { n: 1, tps: 100, ttft: 1.2 } } };
  const html = render(context({ ranges, quota }));
  assert.equal(html.match(/>平均输出速度</g)?.length, 1);
  assert.equal(html.match(/>TTFT 中位数</g)?.length, 1);
  assert.match(html, /100 tok\/s/);
  assert.match(html, /1\.2s/);
  assert.match(html, /订阅额度/);
});

test("OpenCode keeps stale readings for current windows and hides pre-reset percentages", () => {
  const windows = [{ ...quota.windows[0], reset: now - 30 }, ...quota.windows.slice(1)];
  for (const stale of [false, true]) {
    const html = render(context({ quota: { ...quota, windows, stale } }));
    assert.match(html, /已重置/);
    assert.doesNotMatch(html, />80%</);
    assert.match(html, />55%</);
    assert.match(html, stale ? /上次读到/ : /额度更新于/);
  }
});

test("OpenCode quota failures show a status even when there are no local sessions", () => {
  const messages = {
    missing_key: /请打开已登录的 OpenCode/,
    invalid_key: /OpenCode Go 密钥验证失败/,
    no_subscription: /请检查密钥权限和 Go 或 Go Plus 订阅状态/,
    unavailable: /暂时无法查询 OpenCode Go 额度/,
  };
  for (const [status, message] of Object.entries(messages)) {
    const ctx = context({ quota: { available: false, status } });
    assert.ok(opencodeCard.active(ctx));
    const html = render(ctx);
    assert.match(html, message);
    assert.doesNotMatch(html, /订阅额度|>\d+%</);
  }
});

test("The startup preview caches OpenCode usage ranges only", () => {
  const { usage } = context({ ranges: localRanges, quota });
  const updatedAt = Date.now();
  const preview = decodeUsagePreview(encodeUsagePreview(usage, updatedAt), updatedAt);
  assert.deepEqual(preview.usage.opencode, { ranges: localRanges });
  assert.deepEqual(usage.opencode.quota, quota);
});

test("Startup mirrors only explicit native OpenCode Go consent without writing it", async () => {
  const startupRuntime = await testRuntime();
  let saved;
  let patch;
  window.__TAURI_INTERNALS__ = {
    async invoke(command, args) {
      if (command === "read_tokei_config") return saved;
      if (command === "update_tokei_config") patch = args.patch;
      if (command === "has_secret") return false;
    },
  };
  try {
    const { syncCollectorConfigOnLaunch } = await startupRuntime.load("src/pages/settings/collectorConfig.ts");
    const { getPref } = await startupRuntime.load("src/lib/prefs.ts");
    for (const [config, enabled] of [
      [{}, false],
      [{ opencode_go_quota_enabled: "true" }, false],
      [{ opencode_go_quota_enabled: 1 }, false],
      [{ opencode_go_quota_enabled: false }, false],
      [{ opencode_go_quota_enabled: true }, true],
    ]) {
      saved = config;
      patch = undefined;
      startupRuntime.pref("openCodeGoQuotaEnabled", !enabled);
      await syncCollectorConfigOnLaunch();
      assert.equal(getPref("openCodeGoQuotaEnabled", !enabled), enabled);
      assert.ok(patch);
      assert.equal(Object.hasOwn(patch, "opencode_go_quota_enabled"), false);
    }
  } finally {
    await startupRuntime.close();
  }
});
