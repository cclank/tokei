import assert from "node:assert/strict";
import { after, test } from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { geminiCard } = await runtime.load("src/cards/gemini.tsx");
const { codexCard, EMPTY_CODEX_RANGE } = await runtime.load("src/cards/codex.tsx");
const { ModelDisclosure, ModelDetailRow } = await runtime.load("src/ui/models.tsx");
const { MetricGrid } = await runtime.load("src/ui/kit.tsx");

test("Gemini model details preserve cache hit and show thinking as reasoning", () => {
  const model = {
    name: "Gemini Pro Orchestrator G1 Pro", in: 3_234_772, cached: 2_538_442,
    out: 17_810, thoughts: 16_348, cost: 7.0649682, pin: 2, pout: 10, pcr: 0.1,
  };
  const ctx = {
    usage: { gemini: { ranges: { week: { ...model, models: [model], sessions: 1 } } } },
    range: "week", rangeLabel: "本周", refreshing: false, pref: (_key, fallback) => fallback,
  };
  const element = geminiCard.render(ctx);
  const card = element.type(element.props);
  const disclosure = card.props.children.find(child => child?.type === ModelDisclosure);
  const [row] = disclosure.props.rows.build();
  assert.equal(row.total, 5_807_372);
  assert.ok(Math.abs(row.hit - 43.96930375350715) < 1e-9);
  assert.equal(row.tokCW, 0);
  assert.equal(row.tokReason, 16_348);
  const html = renderToStaticMarkup(createElement(ModelDetailRow, { row, tint: geminiCard.tint }));
  assert.match(html, /缓存读/);
  assert.match(html, /推理/);
  assert.doesNotMatch(html, /缓存写/);
});

test("Gemini uses the range and model rates and explains how streamed thinking is timed", () => {
  const name = "Gemini 4 Neon";
  const range = {
    in: 0, out: 3166, thoughts: 550, cached: 0, cost: 0, sessions: 1,
    models: [{ name, in: 0, out: 3066, thoughts: 500, cached: 0, cost: 0 }],
    perf: { n: 2, tps: 54.6, tn: 2, ttft: 10.5, models: { [name]: { n: 1, tps: 53.8 } } },
  };
  const ctx = { usage: { gemini: { ranges: { week: range } } }, range: "week", rangeLabel: "本周" };
  const element = geminiCard.render(ctx);
  const children = element.type(element.props).props.children;
  const metrics = children.find(child => child?.type === MetricGrid).props.extra;
  const speed = metrics.find(m => m.label === "平均输出速度");
  assert.equal(speed.value, "55 tok/s");
  assert.match(speed.help, /2 个有效请求/);
  assert.match(speed.help, /回复与思考 token 合计/);
  assert.match(speed.help, /包含流中的思考时间/);
  assert.equal(children.find(child => child?.type === ModelDisclosure).props.rows.build()[0].perf.tps, 53.8);
});

test("switching to Antigravity keeps Codex ledger tokens visible after live sessions disappear", () => {
  const range = { ...EMPTY_CODEX_RANGE, in: 4_000, cached: 321, out: 123, sessions: 0 };
  const usage = {
    codex: { ranges: { today: range } },
    gemini: { ranges: { today: { in: 900, out: 55, cached: 100, thoughts: 7, sessions: 1 } } },
    antigravity: { available: true, windows: [{ id: "antigravity-gemini-weekly", used_pct: 30 }] },
  };
  const ctx = {
    usage, range: "today", rangeLabel: "今日", refreshing: false,
    pref: (_key, fallback) => fallback,
  };
  assert.equal(codexCard.active(ctx), true);
  assert.equal(geminiCard.active(ctx), true);
  const html = renderToStaticMarkup(codexCard.render(ctx));
  assert.match(html, />4K<.*今日 总量/);
  assert.match(html, />321<.*输出/);
});

test("quota-only Gemini card displays each account with its own freshness", () => {
  const accounts = [
    { account_id: "a", available: true, account: "a@example.test", stale: true, updated: 1800000000 },
    { account_id: "b", available: true, account: "b@example.test", stale: false, updated: 1800000300 },
  ];
  const ctx = { usage: { antigravity: { ...accounts[1], accounts } }, range: "today", rangeLabel: "今日" };
  assert.equal(geminiCard.active(ctx), true);
  const html = renderToStaticMarkup(geminiCard.render(ctx));
  assert.match(html, /a@example\.test/);
  assert.match(html, /b@example\.test/);
  assert.doesNotMatch(html, /今日 总量/);
});
