import assert from "node:assert/strict";
import { after, beforeEach, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
beforeEach(() => runtime.clear());
const share = await runtime.load("src/lib/share.tsx");
const { devecoCard, piCard } = await runtime.load("src/cards/tokenUsage.tsx");
const { cursorCard, zaiCard, zedCard, sub2apiCard, devinCard } = await runtime.load("src/cards/providerQuota.tsx");
const { grokCard, grokBotDisplay, grokBotCard } = await runtime.load("src/cards/grok.tsx");
const ctx = usage => ({ usage, range: "today", rangeLabel: "今日", refreshing: false, pref: (_key, fallback) => fallback });
const r = { in: 100, out: 20, sessions: 1, requests: 3, cost: 1, cost_cny: 2 };
const usage = {
  claude: { ranges: { today: { in: 100, out: 20, sessions: 1, cost: 1 } } },
  cursor: { usage: { ranges: { today: r } } },
  zai: { usage: { ranges: { today: r } } },
};

test("DevEco distinguishes zero recorded cost from missing cost on the card and share image", () => {
  for (const [cost, recorded, label] of [[0, true, "$0.00"], [0, false, "—"], [0.85, true, "$0.85"]]) {
    const today = { in: 40, out: 8, sessions: 1, cost, has_recorded_cost: recorded,
      models: [{ name: "Example", in: 40, out: 8, cost }] };
    const source = { deveco: { ranges: { today } } };
    const html = renderToStaticMarkup(devecoCard.render(ctx(source)));
    assert.ok(html.includes("已记录费用") && html.includes(label));
    assert.doesNotMatch(html, /没有公开价/);
    const line = share.shareToolLines(source, "today", { showDevEcoCode: true }).find(l => l.id === "deveco");
    assert.equal(line.cost, recorded ? cost : null);
    const cells = share.shareLineCells(line, [0, 0.49, 1]);
    assert.equal(cells.find(cell => cell.label === "已记录费用")?.value, recorded ? label : undefined);
    if (!recorded) {
      const other = renderToStaticMarkup(piCard.render(ctx({ pi: source.deveco })));
      assert.match(other, /没有公开价/);
    }
  }
});

test("share defaults match the default-off provider cards and explicit preferences", () => {
  for (const card of [cursorCard, zaiCard]) {
    assert.equal(card.visibleDefault, false);
    assert.equal(share.currentShareVisibility()[card.visibleKey], false);
  }
  runtime.pref("showCursor", true);
  runtime.pref("showZai", false);
  const lines = share.shareToolLines(usage, "today", share.currentShareVisibility());
  assert.ok(lines.some(line => line.id === "cursor"));
  assert.equal(lines.some(line => line.id === "zai"), false);
  runtime.pref("showCursor", false);
  assert.equal(share.shareToolLines(usage, "today", share.currentShareVisibility())
    .some(line => line.id === "cursor"), false);
});

test("provider account lines stay shareable without inflating local overview totals", () => {
  const lines = share.shareToolLines(usage, "today", { showCursor: true, showZai: true });
  assert.ok(lines.some(line => line.id === "cursor"));
  assert.ok(lines.some(line => line.id === "zai"));
  const base = share.shareTotals(share.shareToolLines({ claude: usage.claude }, "today", {}));
  assert.deepEqual(share.shareTotals(lines), base);
  assert.equal(base.tokens, 120);
  assert.equal(base.cost, 1);
  assert.equal(base.tools, 1);
  assert.equal(base.cost_cny, 0);
  assert.equal(share.shareTotals(lines.filter(line => line.id !== "claude")).tokens, 0);
});

test("protected desktop login shows an explanation without offering a misleading retry or share", () => {
  const view = ctx({ cursor: { available: false, status: "protected_login" } });
  assert.equal(cursorCard.active(view), true);
  assert.equal(cursorCard.copyable(view), false);
  assert.equal(cursorCard.presentation(view), "compact");
  const html = renderToStaticMarkup(cursorCard.render(view));
  assert.match(html, /无需重新登录/);
  assert.doesNotMatch(html, /请先登录|0%|NaN/);
  assert.equal(cursorCard.active(ctx({ cursor: {} })), false);
});

test("Build quota survives an empty day, expires at reset and is separate from CLI usage", () => {
  const window = { id: "cursor-weekly", title: "共享周剩余", used_pct: 30.6, reset: Date.now() / 1000 + 600 };
  const quota = { available: true, windows: [window], plan: "Premium" };
  const empty = ctx({ cursor: quota });
  assert.equal(cursorCard.active(ctx({ cursor: { available: true } })), false);
  assert.equal(cursorCard.active(empty), true);
  assert.equal(cursorCard.copyable(empty), false);
  assert.match(renderToStaticMarkup(cursorCard.render(empty)), /Grok Build 账号.*共享周剩余.*69%/s);
  const old = renderToStaticMarkup(cursorCard.render(ctx({ cursor: { ...quota, windows: [{ ...window, reset: 1 }] } })));
  assert.match(old, /已重置/);
  assert.doesNotMatch(old, /69%/);
  const sample = { cursor: { ...quota, ...usage.cursor }, grok: { source: "cli", pct: 30.6, window: "week",
    products: [{ name: "Cursor", pct: 18 }], ranges: { today: { usage_available: true, tokens: 109, sessions: 1,
      in: 50, out: 8, cr: 30, cw: 20, reason: 1 } } } };
  const account = renderToStaticMarkup(cursorCard.render(ctx(sample)));
  assert.match(account, /Grok Build 账号.*原 Cursor/s);
  const cli = renderToStaticMarkup(grokCard.render(ctx(sample)));
  assert.match(cli, /Grok Build CLI.*共享周剩余.*69%.*Grok Build（桌面端与 CLI）.*占用 18%.*max\(3px, 18%\)/s);
  const lines = share.shareToolLines(sample, "today", { showGrok: true, showCursor: true });
  assert.equal(lines.find(l => l.id === "grok").cacheWrite, 20);
  assert.equal(share.shareTotals(lines).tokens, 109);
  sample.grok.ranges.today = { usage_available: true, tokens: 200 };
  assert.equal(share.shareTotals(share.shareToolLines(sample, "today", { showGrok: true, showCursor: true })).tokens, 200);
  sample.grok.ranges.today = { sessions: 1, tokens: 500 };
  assert.equal(share.shareTotals(share.shareToolLines(sample, "today", { showGrok: true, showCursor: true })).tokens, 0);
});

test("fallback response/message share uses the displayed period and actual drawing inputs", () => {
  const sample = { grok_bot: { ranges: { last_week: { sessions: 5, calls: 64, turns: 38 } } } };
  const display = grokBotDisplay(sample, "today");
  assert.equal(display.key, "last_week");
  assert.equal(grokBotCard.copyable(ctx(sample)), true);
  const line = share.shareToolLines(sample, display.key, {}).find(item => item.id === "grok-bot");
  assert.equal(line.calls, 64);
  assert.match(line.extra, /38/);
  const headline = share.shareLineHeadline(line, "上周");
  assert.equal(headline.value, "64");
  assert.equal(headline.caption, "上周 响应");
  const cells = share.shareLineCells(line, [0.5, 0.5, 0.5]);
  assert.ok(cells.some(cell => cell.label === "调用" && cell.value === "64"));
  assert.ok(cells.some(cell => String(cell.value).includes("38")));
  assert.equal(share.shareLineHeadline({ ...line, tokens: 200 }, "上周").caption, "上周 总量");
  assert.equal(share.shareLineHeadline({ id: "empty", name: "Empty" }, "今日"), null);
});

test("Grok Bot shows missing usage separately from authorization and quota", () => {
  const activity = { today: { sessions: 1, calls: 2, turns: 2 } };
  const render = (quota, ranges = activity) => renderToStaticMarkup(grokBotCard.render(ctx({ grok_bot: { ranges, quota } })));
  const quota = { available: true, source: "grok-bot-api", windows: [{ title: "本周期额度", used_pct: 10 }] };
  const partial = render({ ...quota, usage_fetch: { status: "partial", reported_events: 287, received_events: 226 } });
  assert.match(partial, /额度已更新 · 该时段用量明细暂不可用/);
  assert.match(partial, /90%/);
  assert.doesNotMatch(partial, /授权后显示/);
  assert.match(partial, /本次明细 226 \/ 287 条/);
  const counted = render({ ...quota, usage_fetch: { status: "partial", accepted_events: 1,
    received_events: 3, reported_events: 3 }, usage: { ranges: { today: r } } });
  assert.equal(counted.match(/本次明细 1 \/ 3 条/g)?.length, 1);
  assert.doesNotMatch(counted, /本次官方用量明细可能不全/);
  assert.doesNotMatch(render({ ...quota, stale: true, usage_fetch: { status: "partial",
    reported_events: 287, received_events: 226 } }), /本次明细/);
  assert.match(render({ ...quota, usage_fetch: { status: "complete" } }), /该时段暂无官方用量记录/);
  assert.match(render(quota, {}), /额度已更新 · 该时段用量明细暂不可用/);
  assert.match(render({ ...quota, stale: true }), /本地活动 · 该时段用量明细暂不可用/);
  assert.match(render({ ...quota, usage_fetch: { status: "partial" }, usage: { ranges: { today: r } } }),
    /本次官方用量明细可能不全/);
  assert.match(render({ ...quota, usage_fetch: { status: "unavailable" }, usage: { ranges: { today: r } } }),
    /官方用量暂未更新 · 显示已保存的记录/);
  const missing = { status: "partial", received_events: 0, accepted_events: 0, reported_events: 638 };
  assert.match(render({ ...quota, usage_fetch: missing }), /本次未获取到可计量的 Token 明细/);
  for (const stale of [false, true]) {
    const supplemented = render({ ...quota, stale, usage: { ranges: { today: r } },
      usage_fetch: { ...missing, latest_day: "2026-12-26", billing_latest: "2026-12-26 09:18" } });
    assert.equal(supplemented.match(/接口明细不全 · 最新账单 2026-12-26 09:18/g)?.length, 1);
    assert.match(supplemented, /计量记录/);
    assert.doesNotMatch(supplemented, /0 \/ 638|本次未获取|本次官方用量明细可能不全/);
  }
  assert.match(render({}), /授权后显示官方 Token/);
});

test("Grok Bot keeps dated token details visible during a gap in today's billing data", () => {
  const ranges = { today: { sessions: 1, calls: 2, turns: 1 } };
  const latest = { tokens: 3042, in: 100, out: 42, cr: 2900,
    models: [{ name: "Grok Bot Default", tokens: 3042 }] };
  const usage_fetch = { status: "partial", latest_day: "2026-12-04", latest_usage: latest };
  const render = quota => renderToStaticMarkup(grokBotCard.render(ctx({ grok_bot: { ranges, quota } })));
  const quota = { available: true, source: "grok-bot-api", usage_fetch,
    windows: [{ title: "本周期额度", used_pct: 10 }] };
  const partial = render(quota);
  assert.match(partial, /2026-12-04 账号总量/);
  assert.match(partial, /缓存读/);
  assert.match(partial, /按模型/);
  assert.match(partial, /今日 Token 明细待更新/);
  assert.match(partial, /今日本地记录 · 1 条消息 · 2 次响应/);
  assert.match(partial, /90%/);
  assert.doesNotMatch(partial, /今日 账号总量/);

  const fresh = render({ ...quota, usage: { ranges: { today: r } } });
  assert.match(fresh, /今日 账号总量/);
  assert.doesNotMatch(fresh, /2026-12-04|今日 Token 明细待更新/);
  const complete = render({ ...quota, usage_fetch: { ...usage_fetch, status: "complete" } });
  assert.doesNotMatch(complete, /2026-12-04|今日 Token 明细待更新/);
  assert.match(complete, /今日 响应/);
});

test("quota-only providers stay compact; token or request usage stays standard/copyable", () => {
  assert.equal(cursorCard.presentation(ctx({ cursor: { available: true } })), "compact");
  assert.equal(cursorCard.copyable(ctx({ cursor: { available: true } })), false);
  assert.equal(cursorCard.presentation(ctx({ cursor: usage.cursor })), "standard");
  assert.equal(cursorCard.copyable(ctx({ cursor: usage.cursor })), true);
  const requestsOnly = ctx({ cursor: { usage: { ranges: { today: { requests: 2 } } } } });
  assert.equal(cursorCard.presentation(requestsOnly), "standard");
  assert.equal(cursorCard.copyable(requestsOnly), true);
  for (const card of [zedCard, sub2apiCard]) {
    assert.equal(card.presentation(ctx({})), "compact");
    assert.equal(card.copyable(ctx({})), false);
  }
});

test("Devin displays the desktop quota expiry alongside CLI token usage", () => {
  const ranges = { today: r };
  const html = renderToStaticMarkup(devinCard.render(ctx({
    devin: { ranges, quota: { status: "cache_expired" } },
  })));
  assert.match(html, /今日 总量/);
  assert.match(html, /Devin 额度缓存已过期/);
  const unknown = renderToStaticMarkup(devinCard.render(ctx({ devin: { ranges } })));
  assert.doesNotMatch(unknown, /缓存已过期/);
});
