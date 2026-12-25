import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { kimicodeCard } = await runtime.load("src/cards/tokenUsage.tsx");
const { grokCard } = await runtime.load("src/cards/grok.tsx");
const { cursorCard } = await runtime.load("src/cards/providerQuota.tsx");

const model = { name: "local", in: 100, out: 50, cr: 450, requests: 2, cost: 0 };
const today = { ...model, sessions: 1, tokens: 600, models: [model] };
const future = Math.floor(Date.now() / 1000) + 10000;
function render(card, value) {
  return renderToStaticMarkup(card.render({
    usage: { [card.id]: value }, range: "today", rangeLabel: "今日",
    refreshing: false, pref: (_, fallback) => fallback,
  }));
}

test("Kimi renders one matched throughput and separate named remaining quotas", () => {
  const html = render(kimicodeCard, {
    ranges: { today: { ...today, tool_calls: 8, perf: { n: 2, g: 1, o: 50, tps: 50, tn: 2, ttft: 0.5 } } },
    p5: 10, p7: 55, pw: 88, subscription_period: "month", r5: future, r7: future, rw: future,
  });
  assert.doesNotMatch(html, /次均 Token|缓存写/);
  assert.match(html, />调用<.*>2</s);
  assert.match(html, /工具调用.*8/s);
  assert.equal(html.match(/data-metric="[^"]*平均输出速度/g)?.length, 1);
  assert.equal(html.match(/data-metric="[^"]*TTFT 中位数/g)?.length, 1);
  assert.match(html, /5h 剩余.*90%.*周剩余.*45%.*月剩余.*12%/s);
  const legacy = render(kimicodeCard, { ranges: { today: { sessions: 1, in: 100 } }, pw: 1, rw: future });
  assert.match(legacy, /订阅额度剩余/);
  assert.doesNotMatch(legacy, /月剩余|周剩余|次均 Token|工具调用|平均输出速度|TTFT/);
});

test("Grok Build uses model calls, without inventing speed or a second quota", () => {
  const html = render(grokCard, {
    ranges: { today: { ...today, usage_available: true, usage_calls: 2, turns: 1, tools: 0 } },
    window: "week", pct: 30, reset: future,
  });
  assert.doesNotMatch(html, /次均 Token/);
  assert.match(html, />调用<.*>2<.*>轮次<.*>1</s);
  assert.match(html, /共享周剩余.*70%/s);
  assert.doesNotMatch(html, /平均输出速度|TTFT|>工具</);
  const account = render(cursorCard, { available: true, usage: { ranges: { today } } });
  assert.match(account, /账号用量可能包含 CLI，单列统计.*>请求<.*>2</s);
  assert.doesNotMatch(account, /次均 Token/);
});

test("Kimi still shows recorded cache writes", () => {
  const html = render(kimicodeCard, { ranges: { today: { ...today, cw: 15, tokens: 615 } } });
  assert.match(html, />缓存写<.*>15</s);
});
