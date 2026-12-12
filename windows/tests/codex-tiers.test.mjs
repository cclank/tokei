import assert from "node:assert/strict";
import { after, test } from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
runtime.pref("appLanguage", "en");
const { prepareLanguage } = await runtime.load("src/lib/i18n.ts");
await prepareLanguage("en");
const { tierRows, tierShare, tierKey, placeTierCard } = await runtime.load("src/lib/codexTiers.ts");
const { tokenModelRows, ModelDetailRow } = await runtime.load("src/ui/models.tsx");
const { Theme } = await runtime.load("src/ui/theme.ts");
const fast = { tier: "fast", long_context: false, requests: 540, cost: 96.34, pin: 16, pout: 80, pcr: 0.8, fallback: false };
const long = { ...fast, long_context: true, threshold: 272000, requests: 147, cost: 82.96, pin: 32, pout: 120, pcr: 1.6 };
const model = { name: "GPT-6.3 Astra", model_id: "openai/gpt-6.3-astra", in: 400, out: 50,
  cr: 600, reason: 20, cost: 179.30, service_tiers: [long, fast] };

function entry(props = {}) {
  return tokenModelRows([{ ...model, ...props }], { reasonIncludedInOutput: true })[0];
}
function render(props) {
  return renderToStaticMarkup(createElement(ModelDetailRow, { row: entry(props), tint: Theme.codex }));
}

test("sort by speed, then context, retaining distinct rates and payload order", () => {
  const input = [long, { ...long, tier: "ultrafast" }, { ...fast, tier: "standard" },
    { ...fast, tier: "unknown" }, fast, { ...long, tier: "standard" },
    { ...fast, tier: "ultrafast" }, { ...fast, pin: 18 }];
  const rows = tierRows(entry({ service_tiers: input }));
  assert.deepEqual(rows.map(r => r.speed + (r.context ? "+" : "")),
    ["Standard", "Standard+", "Fast", "Fast", "Fast+", "Ultrafast", "Ultrafast+", "Unknown speed"]);
  assert.equal(input[0], long);
  assert.notEqual(rows[2].key, rows[3].key);
  assert.equal(tierKey("x", fast), tierKey("x", { ...fast, requests: 541, cost: 99 }));
  assert.notEqual(tierKey("x", fast), tierKey("y", fast));
});

test("shares, formatted unit rates and context thresholds follow the collector", () => {
  const rows = tierRows(entry());
  assert.deepEqual(rows[0].rates, ["$16", "$80", "$0.80"]);
  assert.deepEqual(rows[1].rates, ["$32", "$120", "$1.60"]);
  assert.equal(tierShare(rows, rows[1]), "147 of 687 requests (21%) · 46% of cost");
  assert.match(rows[1].notes[0], /272K/);
  const [different] = tierRows(entry({ service_tiers: [{ ...long, threshold: 400000 }] }));
  assert.match(different.notes[0], /400K/);
  const [legacy] = tierRows(entry({ service_tiers: [{ ...long, threshold: undefined }] }));
  assert.equal(legacy.notes.length, 1);
  assert.equal(tierShare([legacy], legacy), "147 requests · $82.96");
});

test("one tier uses a single chip, with borrowed rates marked and explained", () => {
  const props = { pref: "GPT-5.5", service_tiers: [{ ...fast, requests: 53, cost: 6.58 }] };
  const rows = tierRows(entry(props));
  assert.equal(tierShare(rows, rows[0]), "53 requests · ≈$6.58");
  assert.equal(rows[0].rates[2], "≈$0.80");
  assert.match(rows[0].notes[0], /GPT-5.5/);
  const html = render(props);
  assert.match(html, /ct-chip/);
  assert.match(html, /53 req/);
  assert.match(html, /ct-approx/);
  assert.doesNotMatch(html, /ct-ledger|ct-card/);
});

test("missing counts have no segment and no invented prices or request shares", () => {
  const unknown = { ...fast, tier: "unknown", requests: 0, cost: 12.30, pin: 0, pout: 0, pcr: 0 };
  const props = { service_tiers: [unknown, { ...fast, requests: 1, cost: 0.004 }, { ...long, fallback: true }] };
  const rows = tierRows(entry(props));
  assert.equal(rows[0].cost, "<$0.01");
  assert.equal(rows[1].cost, "≈$82.96");
  assert.equal(rows[2].requests, "—");
  assert.deepEqual(rows[2].rates, ["—", "—", "—"]);
  assert.equal(tierShare(rows, rows[2]), "13% of cost");
  const html = render(props);
  assert.equal((html.match(/flex-grow:/g) ?? []).length, 2);
  assert.equal((html.match(/class="ct-row"/g) ?? []).length, 3);
  assert.match(html, /repeating-linear-gradient/);
  assert.doesNotMatch(html, /0 req\b|ct-card/);
});

test("the old price tag and token totals remain available without tier records", () => {
  for (const value of [undefined, []]) {
    const html = render({ service_tiers: value, pin: 8, pout: 40, pcr: .4 });
    assert.doesNotMatch(html, /ct-chip|ct-ledger/);
    assert.match(html, /8\/40/);
  }
  assert.equal(entry().total, 1050);
  assert.equal(entry().hit, 60);
});

test("place beside the active row or mirror it at the right edge", () => {
  const row = { left: 70, right: 375, top: 270, bottom: 286 };
  const panel = { width: 900, height: 780 };
  const card = { width: 288, height: 140 };
  assert.deepEqual(placeTierCard(row, row, card, panel), { side: "right", x: 386, y: 208, arrow: 70 });
  const right = { left: 505, right: 840, top: 730, bottom: 746 };
  assert.deepEqual(placeTierCard(right, right, card, panel), { side: "left", x: 206, y: 632, arrow: 106 });
});

test("in the tray keep the ledger visible when there is room above or below it", () => {
  const tray = { width: 520, height: 680 }, card = { width: 288, height: 230 };
  for (const top of [100, 460]) {
    const group = { left: 42, right: 481, top, bottom: top + 112 };
    const row = { ...group, top: top + 14, bottom: top + 31 };
    const p = placeTierCard(row, group, card, tray);
    assert.ok(p.x >= 8 && p.x + card.width <= tray.width - 8);
    assert.ok(p.y >= 8 && p.y + card.height <= tray.height - 8);
    assert.ok(top === 100 ? p.side === "below" && p.y > group.bottom
      : p.side === "above" && p.y + card.height < group.top);
  }
});
