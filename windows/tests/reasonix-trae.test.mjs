import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { reasonixCard, traeCLICard } = await runtime.load("src/cards/tokenUsage.tsx");
const { shareToolLines } = await runtime.load("src/lib/share.tsx");
const { cardTokens } = await runtime.load("src/lib/cardOrder.ts");

for (const [card, counters, total] of [
  [reasonixCard, { in: 30, out: 15, cr: 60, cw: 10, reason: 5, requests: 2, sessions: 0 }, 120],
  [traeCLICard, { in: 681, out: 112, cr: 59648, reason: 9, sessions: 1 }, 60450],
]) {
  test(card.name + " uses the same counters for visibility, card, ordering and share", () => {
    const usage = { [card.id]: { ranges: { today: counters } } };
    const ctx = { range: "today", rangeLabel: "今日", pref: (_, fallback) => fallback, usage };
    assert.equal(card.active(ctx), true);
    assert.equal(card.active({ ...ctx, range: "yesterday" }), false);
    const html = renderToStaticMarkup(card.render(ctx));
    assert.ok(html.includes(card.name));
    assert.match(html, /今日 总量/);
    assert.equal(cardTokens(card.id, usage, "today"), total);
    const line = shareToolLines(usage, "today", {}).find(l => l.id === card.id);
    assert.equal(line.tokens, total);
    assert.equal(line.sessions, counters.sessions);
    assert.equal(line.calls, counters.requests ?? null);
    assert.ok(!shareToolLines(usage, "today", { [card.visibleKey]: false }).some(l => l.id === card.id));
  });
}
