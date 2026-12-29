import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { CARDS } = await runtime.load("src/cards/registry.ts");
const Fmt = await runtime.load("src/lib/fmt.ts");

const pending = "路由模型未识别";
function render(id, name, cost) {
  const model = { name, cost, in: 100, out: 5, cr: 0, cw: 0, reason: 0, pin: 0, pout: 0 };
  const today = { ...model, cached: 0, hit: 0, models: [model], sessions: 1 };
  const ctx = {
    range: "today", rangeLabel: "今日", pref: (_, fallback) => fallback,
    usage: { [id]: { ranges: { today } } },
  };
  return renderToStaticMarkup(CARDS.find((c) => c.id === id).render(ctx));
}

test("unidentified routes keep tokens and never look free on the four Magpie cards", () => {
  for (const id of ["claude", "codex", "pi", "zcode"]) {
    const html = render(id, pending, 0);
    assert.match(html, />105</, id);
    assert.match(html, />—</, id);
    assert.equal(html.split("已统计未识别路由的 Token").length, 2, id);
    assert.doesNotMatch(html, /\$0\.00/, id);
  }
});

test("known zero, independent search fees and sub-cent charges stay distinct", () => {
  assert.equal(Fmt.routedCost(0, Fmt.unresolvedRoute("group/auto")), "—");
  for (const id of ["claude", "codex"]) {
    const priced = render(id, "GPT-6 Astra", 0);
    assert.match(priced, /\$0\.00/);
    assert.doesNotMatch(priced, /已统计未识别路由/);
    assert.match(render(id, pending, 0.01), /\$0\.01/);
    assert.match(render(id, pending, 0.001), /&lt;\$0\.01/);
  }
});
