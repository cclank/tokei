import assert from "node:assert/strict";
import { after, test } from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
const RealDate = globalThis.Date;
let clock = Math.floor(RealDate.now() / 60000) * 60000;
const base = clock / 1000;
globalThis.Date = class extends RealDate {
  constructor(...args) { super(...(args.length ? args : [clock])); }
  static now() { return clock; }
};
after(async () => { globalThis.Date = RealDate; await runtime.close(); });

const gemini = "antigravity-gemini-weekly";
const fiveHour = "antigravity-gemini-5h";
const thirdParty = "antigravity-3p-weekly";
const argon = "antigravity-gemini-argon-weekly";
const legacy = {
  version: 1,
  points: [{ timestamp: base - 120, claudeWeekRemaining: 74, codexWeekRemaining: 42,
    claudeActivity: [], codexActivity: [{ model: "gpt-fixture", tokenDelta: 100 }] }],
  lastClaudeModelTotals: {}, lastCodexModelTotals: {}, hasClaudeBaseline: false, hasCodexBaseline: false,
};
let saved = JSON.stringify(legacy);
const writes = [];
window.__TAURI_INTERNALS__ = {
  invoke: async (command, args) => {
    assert.equal(args.name, "quota_history.json");
    if (command === "read_tokei_file") return saved;
    assert.equal(command, "write_tokei_file", "history must not launch a collector or make quota requests");
    saved = args.content; writes.push(JSON.parse(saved));
  },
};
const history = await runtime.load("src/lib/quotaHistory.ts");
const projection = await runtime.load("src/pages/quotaHistory/projection.ts");
const { QuotaSummary } = await runtime.load("src/pages/quotaHistory/curveSections.tsx");
const reading = (id, used_pct, extra = {}) => ({ id, used_pct, ...extra });
const usage = windows => ({ antigravity: { available: true, stale: false, windows } });

test("Antigravity captures only known, unexpired readings and preserves real zero/full values", () => {
  const input = usage([
    reading(gemini, 0, { reset: base + 1 }), reading(thirdParty, 100), reading(fiveHour, 50),
    reading("expired", 10, { reset: base }), reading("unknown", 0, { usage_known: false }),
    reading("missing", null), reading("negative", -1), reading("over", 101),
    reading("nan", NaN), reading("infinity", Infinity), reading("", 1),
  ]);
  assert.deepEqual(history.quotaCapture(input, base).antigravityRemaining, { [thirdParty]: 0, [gemini]: 100 });
  assert.equal(history.quotaCapture(input, base).antigravityRemaining[fiveHour], undefined);
  input.antigravity.stale = true;
  assert.equal(history.quotaCapture(input, base).antigravityRemaining, undefined);
  input.antigravity.stale = false; input.antigravity.available = false;
  assert.equal(history.quotaCapture(input, base).antigravityRemaining, undefined);
});

test("persisted legacy history, same-minute partial updates and independent quota pools coexist", async () => {
  await history.loadQuotaHistory();
  assert.equal(history.quotaHistoryPoints().length, 1, "v1 history without new fields must load");
  await history.recordQuotaHistory(usage([reading(gemini, 1), reading(fiveHour, 100), reading(thirdParty, 0), reading(argon, 1)]));
  clock += 30000;
  await history.recordQuotaHistory(usage([reading(gemini, 10), reading(thirdParty, 0, { usage_known: false })]));
  let points = history.quotaHistoryPoints();
  assert.equal(points.length, 2, "updates in one minute merge");
  assert.equal(points.at(-1).antigravityRemaining[gemini], 90);
  assert.equal(points.at(-1).antigravityRemaining[thirdParty], 100, "unknown partial readings preserve last valid same-minute data");
  assert.equal(points.at(-1).antigravityRemaining[fiveHour], undefined, "five-hour quotas are not recorded in history");

  clock += 30000;
  await history.recordQuotaHistory(usage([reading(gemini, 20), reading(thirdParty, 4), reading(argon, 40)]));
  points = history.quotaHistoryPoints();
  assert.equal(points.at(-1).antigravityRemaining[fiveHour], undefined, "no forward-filled quota for missing windows");
  const label = projection.ANTIGRAVITY_WINDOWS.find(w => w.id === gemini).title;
  const graph = projection.projectQuotaHistory(points, "Antigravity", label);
  assert.deepEqual(graph.windowNames, [label]);
  assert.equal(graph.points.length, 2, "Claude/Codex-only samples do not count as Antigravity samples");
  assert.deepEqual(graph.dropEvents.map(event => event.drop), [10]);
  assert.equal(graph.activityEvents.length, 0, "never copy Codex activity onto Antigravity");
  const argonLabel = projection.ANTIGRAVITY_WINDOWS.find(w => w.id === argon).title;
  assert.deepEqual(projection.projectQuotaHistory(points, "Antigravity", argonLabel).dropEvents.map(e => e.drop), [39]);
  const summary = renderToStaticMarkup(createElement(QuotaSummary, { projection: graph, tool: "Antigravity" }));
  assert.match(summary, /80\.0%/);
  assert.doesNotMatch(summary, /Claude\/GPT|Argon/);

  clock += 60000;
  await history.recordQuotaHistory(usage([reading(gemini, 0)]));
  const daily = projection.dailyConsumption(history.quotaHistoryPoints(), "Antigravity").find(row => row.window === label);
  assert.equal(daily.consumed, 10, "a refill does not cancel consumption");
  assert.equal(daily.refills, 1);
  const persisted = writes.at(-1);
  assert.equal(persisted.version, 1);
  assert.deepEqual(persisted.points[0], legacy.points[0], "existing tool history survives serialization");
  assert.equal(persisted.points.at(-1).antigravityRemaining[gemini], 100);
  assert.ok(projection.QUOTA_HISTORY_TOOLS.includes("Antigravity"));
  assert.ok(projection.ANTIGRAVITY_WINDOWS.every(window => window.id.endsWith("-weekly")));
});

test("cached hours survive retention, clock rollback, queued merges and a failed save", async (t) => {
  const isolated = await testRuntime();
  t.after(() => isolated.close());
  const start = new RealDate(2026, 10, 18, 9).getTime() / 1000;
  const point = timestamp => ({
    timestamp, codexWeekRemaining: 65, claudeActivity: [],
    codexActivity: [{ model: 'quoted "model" 🎛', tokenDelta: 4 }],
  });
  const initial = Array.from({ length: 240 }, (_, i) => point(start + i * 60))
    .filter(p => p.timestamp !== start + 25 * 60);
  initial.unshift(point(start - 604800));
  let content = JSON.stringify({ ...legacy, points: initial.reverse() });
  let failNext = false;
  window.__TAURI_INTERNALS__ = {
    invoke: async (command, args) => {
      if (command === "read_tokei_file") return content;
      assert.equal(command, "write_tokei_file");
      if (failNext) { failNext = false; throw Error("fixture write failure"); }
      content = args.content;
    },
  };
  const store = await isolated.load("src/lib/quotaHistory.ts");
  const sample = (used, total = 20) => ({
    codex: { pw: used, ranges: { today: { models: [{ name: "new", in: total }] } } },
  });
  clock = (start + 240 * 60) * 1000;
  await store.recordQuotaHistory(sample(10));
  const before = store.quotaHistoryPoints();
  assert.equal(before[0].timestamp, start);
  assert.equal(JSON.parse(content).points[0].codexActivity[0].model, 'quoted "model" 🎛');

  clock = (start + 18 * 60) * 1000;
  await Promise.all([store.recordQuotaHistory(sample(20, 24)), store.recordQuotaHistory(sample(30, 27))]);
  let stored = JSON.parse(content).points;
  assert.equal(stored[18].codexWeekRemaining, 70);
  assert.equal(stored[18].codexActivity.find(item => item.model === "new").tokenDelta, 7);
  assert.equal(before[18].codexWeekRemaining, 65);
  clock = (start + 25 * 60) * 1000;
  await store.recordQuotaHistory(sample(40, 27));
  stored = JSON.parse(content).points;
  assert.equal(stored.length, 241);
  assert.ok(stored.every((p, i) => p.timestamp === start + i * 60));
  const visible = store.quotaHistoryPoints();
  assert.deepEqual(store.quotaHistoryPointsSince(visible, start + 239 * 60 + 1), visible.slice(-1));

  await store.recordQuotaHistory(sample(undefined, 10));
  assert.equal(store.quotaHistoryPoints(), visible, "baseline-only change preserves the published snapshot");
  assert.deepEqual(JSON.parse(content).lastCodexModelTotals, { new: 10 });

  const logged = t.mock.method(console, "error", () => {});
  failNext = true;
  await store.recordQuotaHistory(sample(50, 10));
  assert.equal(logged.mock.callCount(), 1);
  assert.equal(JSON.parse(content).points[25].codexWeekRemaining, 60);
  const updated = store.quotaHistoryPoints();
  await store.recordQuotaHistory(sample(50, 10));
  assert.equal(JSON.parse(content).points[25].codexWeekRemaining, 50);
  assert.equal(store.quotaHistoryPoints(), updated);
});

test("reopening a quota curve reuses only the same visible samples and window", () => {
  const points = [60, 180, 240].map(timestamp => ({
    timestamp, antigravityRemaining: { [gemini]: 50, [argon]: 10 },
    codexWeekRemaining: 25, claudeActivity: [], codexActivity: [],
  }));
  const curve = (snapshot, start, tool = "Antigravity", window = "Gemini 周") =>
    projection.recentQuotaProjection(snapshot, start, tool, window);
  const first = curve(points, 61);
  assert.equal(curve(points, 180), first);
  assert.deepEqual(first, projection.projectQuotaHistory(points.slice(1), "Antigravity", "Gemini 周"));
  assert.deepEqual(curve(points, 181).points.map(p => p.timestamp), [240]);
  assert.equal(curve(points, 181, "Antigravity", "Gemini 4 Argon 周").latestValues.get("Gemini 4 Argon 周"), 10);
  assert.equal(curve(points, 181, "Codex", "周").latestValues.get("周"), 25);
  const changed = [...points.slice(0, -1), { ...points.at(-1), codexWeekRemaining: 17 }];
  assert.equal(curve(changed, 181, "Codex", "周").latestValues.get("周"), 17);
});

test("Antigravity keeps independent weekly timelines across reordering, cache failures and legacy data", () => {
  const a = "a".repeat(64), b = "b".repeat(64);
  const item = (account_id, used) => ({ account_id, account: account_id.slice(0, 1) + "@example.test",
    available: true, windows: [reading(gemini, used), reading(fiveHour, 40)] });
  const sample = accounts => history.quotaCapture({ antigravity: { ...accounts[0], accounts } }, base).antigravityRemaining;
  const first = sample([item(a, 10), item(b, 80)]);
  assert.deepEqual(first, { [a + ":" + gemini]: 90, [b + ":" + gemini]: 20 });
  const next = sample([{ ...item(b, 95), stale: true }, item(a, 12)]);
  assert.deepEqual(next, { [a + ":" + gemini]: 88 });
  const points = [{ [gemini]: 40 }, first, next].map((antigravityRemaining, i) => ({
    timestamp: base + 60 * i, antigravityRemaining, claudeActivity: [], codexActivity: []
  }));
  assert.deepEqual(history.historyAccountIDs(points), ["", a, b]);
  assert.deepEqual(history.accountHistory(points, a).map(p => p.antigravityRemaining[gemini]), [90, 88]);
  assert.deepEqual(history.accountHistory(points, b).map(p => p.antigravityRemaining[gemini]), [20]);
  assert.equal(history.accountHistory(points, "")[0].antigravityRemaining[gemini], 40);
  assert.equal(JSON.stringify(points).includes("@example.test"), false);
});

test("Codex minute snapshots retain the reading time and matching reset only as a pair", async () => {
  clock = (base + 900) * 1000;
  const now = clock / 1000;
  const record = (codex) => history.recordQuotaHistory({ codex });
  await record({ pw: 56, q_updated: now - 3, rw: now + 900 });
  await record({ pw: 56, q_updated: now - 2, rw: now + 950 });
  await record({ pw: 70, q_updated: now - 1, rw: now + 1000, pw_stale: true });
  const point = history.quotaHistoryPoints().at(-1);
  assert.equal(point.codexWeekRemaining, 44);
  assert.equal(point.codexReadingAt, now - 2);
  assert.equal(point.codexWeekResetAt, now + 950);
  await record({ pw: 6 });
  assert.equal(history.quotaHistoryPoints().at(-1).codexWeekResetAt, undefined);
});
