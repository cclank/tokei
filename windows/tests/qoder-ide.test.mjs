import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { qoderIdeCard } = await runtime.load("src/cards/qoder.tsx");
const { cardTokens } = await runtime.load("src/lib/cardOrder.ts");
const { decodeUsagePreview, encodeUsagePreview } = await runtime.load("src/lib/usagePreview.ts");
const ctx = (billing, today = { in: 2, cached: 10, out: 3, calls: 1 }) => ({
  usage: { qoder: { ranges: { today }, billing } },
  range: "today", rangeLabel: "今日", pref: (_, fallback) => fallback,
});
const render = (value) => renderToStaticMarkup(qoderIdeCard.render(value));

test("member IDE billing stays independent of CLI, local token totals and ordering", () => {
  const c = ctx({ ranges: { today: { credits: 3.25, partial: true } }, as_of: 1798372800, stale: true });
  const html = render(c);
  assert.match(html, /成员积分 · 部分/);
  assert.match(html, /3\.25/);
  assert.match(html, /上次读到/);
  assert.equal(cardTokens("qoder", c.usage, "today"), 15);
  assert.equal(cardTokens("qodercli", c.usage, "today"), 0);
  assert.doesNotMatch(render(ctx(undefined)), /成员积分/);
  assert.doesNotMatch(render({ ...c, range: "yesterday" }), /3\.25/);
  assert.match(render(ctx({ ranges: {}, stale: true })), /—/);
});

test("a billed account without device tokens never fabricates calls or sessions", () => {
  const c = ctx({ ranges: { today: { credits: 0.002, partial: false } }, stale: false }, {});
  assert.equal(qoderIdeCard.active(c), true);
  assert.equal(qoderIdeCard.active({ ...c, range: "yesterday" }), false);
  const html = render(c);
  assert.match(html, /&lt;0\.01/);
  assert.doesNotMatch(html, /会话|模型调用|今日 总量|上次读到/);
});

test("a cold start keeps device counters without the previously selected member's bill", () => {
  const { usage } = ctx({ ranges: { today: { credits: 89, partial: false } }, stale: false });
  const now = Date.now();
  const saved = encodeUsagePreview(usage, now);
  assert.doesNotMatch(saved, /billing|credits/);
  const preview = decodeUsagePreview(saved, now);
  assert.equal(preview.usage.qoder.ranges.today.cached, 10);
  assert.equal(preview.usage.qoder.billing, undefined);
});
