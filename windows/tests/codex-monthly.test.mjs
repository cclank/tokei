import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { codexCard } = await runtime.load("src/cards/codex.tsx");

const now = Math.floor(Date.now() / 1000);
const monthly = { remaining: 87, reset: now + 86400, below_one: false, stale: false };
function render(stat) {
  const ctx = { usage: { claude: { ranges: {} }, codex: { ranges: {}, plan: "enterprise", ...stat } },
    range: "today", rangeLabel: "今日", refreshing: false, pref: (_, fallback) => fallback };
  assert.equal(codexCard.active(ctx), true);
  return renderToStaticMarkup(codexCard.render(ctx));
}

test("enterprise monthly-only allowance is visible without usage or a weekly prediction", () => {
  const html = render({ monthly_quota: monthly });
  assert.match(html, /月剩余/);
  assert.match(html, /87%/);
  assert.doesNotMatch(html, /5h 剩余|周剩余|本周期已花|暂未获取到额度数据/);
});

test("Codex identifies local session totals separately from the account allowance", () => {
  const html = render({ p5: 9, ranges: { today: {
    in: 25, cached: 100, out: 10, reason: 5, cost: 0, hit: 80, sessions: 1,
  } } });
  assert.match(html, /今日 总量 · 本机会话/);
  assert.match(html, /已保存历史/);
  assert.match(html, />135<\/span>/);
  assert.match(html, /91%/);
  assert.doesNotMatch(render({ monthly_quota: monthly }), /本机会话/);
});

test("month is independent of the short and weekly slots, including reset and below-one readings", () => {
  const html = render({ p5: 9, pw: 46, monthly_quota: monthly });
  for (const label of ["月剩余", "5h 剩余", "周剩余", "91%", "54%", "87%"]) {
    assert.ok(html.includes(label), label);
  }
  const low = render({ monthly_quota: { ...monthly, remaining: 0, below_one: true } });
  assert.match(low, /&lt;1%/);
  assert.doesNotMatch(low, /已用尽/);
  const stale = render({ monthly_quota: { ...monthly, stale: true, reset: now - 100 } });
  assert.match(stale, /已重置/);
  assert.doesNotMatch(stale, /87%|100%<\/span>/);
});
