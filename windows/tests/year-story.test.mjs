import assert from "node:assert/strict";
import { after, beforeEach, test } from "node:test";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
beforeEach(() => runtime.clear());
const { buildStory } = await runtime.load("src/pages/dashboard/year/story.ts");
const { annualEstimate, reminderEstimate } = await runtime.load("src/pages/dashboard/year/estimate.ts");
const { posterData, paintPosters } = await runtime.load("src/pages/dashboard/year/poster.ts");
const { normalizePayload } = await runtime.load("src/pages/dashboard/types.ts");
const { prepareLanguage } = await runtime.load("src/lib/i18n.ts");
const hidden = { hideProjects: true, hideCosts: true };
const visible = { hideProjects: false, hideCosts: false };
const page = (story, slide) => story.pages.find((p) => p.slide === slide);

function fixture() {
  return normalizePayload({
    wrapped_years: [2026, 2025],
    wrapped: {
      period: "2026",
      total_tokens: 1000,
      total_cost: 1432.56,
      active_days: 2,
      streak_max: 1,
      hours: [500, 500, ...Array(22).fill(0)],
      weekday: [0, 0, 0, 0, 0, 0, 1000],
      projects: [
        { name: "PrivateClient", tokens: 250, cost: 1300 },
        { name: "Sensitive", tokens: 150, cost: 100 },
      ],
      project_count: 11,
      project_tokens: 500,
      peak_days: [{ date: "2026-01-04", tokens: 700, projects: ["PrivateClient"] }],
      achievements: [
        { title: "破千刀", desc: "≈$1,432", icon: "banknote" },
        { title: "周末战士", desc: "周末占比 100%", icon: "umbrella" },
      ],
    },
    daily: [
      { date: "2025-12-29", tokens: 9000 },
      { date: "2026-01-04", tokens: 700 },
      { date: "2026-02-01", tokens: 300 },
      { date: "2027-01-01", tokens: 9000 },
    ],
    tool_tokens: { codex: 120, codex_reserve: 180, cursor: 700, grok_bot: 3000 },
    tool_months: {
      cursor: [600, 100, ...Array(10).fill(0)],
      codex: [80, 40, ...Array(10).fill(0)],
      codex_reserve: [20, 160, ...Array(10).fill(0)],
    },
    models: [
      { tool: "cursor", name: "Grok 4.7 (Cursor)", tokens: 700, in: 50, cr: 600, out: 50, cost: 400 },
      { tool: "codex", name: "GPT (Codex)", in: 80, out: 40, reason: 30, cost: 800 },
      { tool: "codex_reserve", name: "GPT (Codex Reserve)", in: 140, out: 40, reason: 10, cost: 232.56 },
      { tool: "grok_bot", name: "Ignore me", tokens: 3000, cost: 3000 },
    ],
    provider_models: [{ tool: "cursor", name: "Already counted", tokens: 700 }],
    story: {
      today: "2026-02-01",
      previous_year: {
        year: 2025,
        tokens: 7000,
        active_days: 110,
        tokens_to_date: 500,
        active_days_to_date: 1,
        through: "2025-02-01",
        first_day: "2025-01-15",
      },
    },
  });
}

test("posters use the same year as the cover and expose no project or billing fields", () => {
  const source = fixture();
  source.cursor_account_tokens = 500000;
  const snapshot = posterData(source, 2026);
  assert.equal(snapshot.total, 1000);
  assert.equal(snapshot.active, 2);
  assert.deepEqual(snapshot.months, [700, 300, ...Array(10).fill(0)]);
  assert.equal(snapshot.through, "2026-02-01");
  assert.equal(snapshot.median, 0);
  assert.equal(snapshot.day.tokens, 700);
  assert.equal(page(buildStory(source, 2026, hidden), "cover").hero, "1K");
  source.daily = [];
  source.wrapped.hours = [];
  const partial = posterData(source, 2026);
  assert.deepEqual(partial.day, { date: "2026-01-04", tokens: 700 });
  assert.equal(partial.total, 1000);
  assert.equal(partial.hours.length, 24);
  assert.doesNotMatch(JSON.stringify(partial), /PrivateClient|Sensitive|cost|projects|1432/);
});

test("single-poster and long exports preserve resolution and page order", () => {
  const source = posterData(fixture(), 2026);
  const order = [], text = [];
  const ctx = {
    save() {}, restore() {}, translate() {}, scale() {}, rotate() {}, fillRect() {},
    fillText(s) { text.push(s); }, measureText() { return { width: 200 }; },
    drawImage(plate) { order.push(plate); },
  };
  const canvas = { getContext: () => ctx };
  const art = { tide: 1, vinyl: 2, peak: 3 };
  paintPosters(canvas, source, art, "vinyl");
  assert.deepEqual([canvas.width, canvas.height], [2100, 3000]);
  assert.deepEqual(order, [2]);
  order.length = 0;
  paintPosters(canvas, source, art, "all");
  assert.deepEqual([canvas.width, canvas.height], [1400, 6000]);
  assert.deepEqual(order, [1, 2, 3]);
  assert.ok(text.includes("1,000 Tokens"));
  assert.doesNotMatch(text.join(" "), /PrivateClient|Sensitive|US\$/);
});

test("separate Build account appears on the receipt, without inflating the CLI total", async () => {
  await prepareLanguage("en");
  runtime.pref("appLanguage", "en");
  const p = fixture();
  p.cursor_account_tokens = 6500;
  p.tool_tokens = { grok: 1000 };
  p.tool_months = { grok: [700, 300, ...Array(10).fill(0)] };
  p.models = [{ tool: "grok", name: "Grok 4.7 (Grok Build)", tokens: 1000, in: 950, out: 50 }];
  const story = buildStory(p, 2026, hidden);
  assert.equal(story.includesCursor, false);
  assert.equal(page(story, "tools").hero, "Grok Build CLI");
  assert.ok(page(story, "cover").rows.some(r => r.name === "Grok Build account (separate)" && r.value === "6,500"));
  assert.ok(page(story, "cover").rows.some(r => r.value === "1,000"));
});

test("calendar-year payloads preserve one Cursor account, combine pools, and count reasoning once", async () => {
  await prepareLanguage("en");
  runtime.pref("appLanguage", "en");
  const p = fixture();
  assert.deepEqual(p.wrapped_years, [2026, 2025]);
  const story = buildStory(p, 2026, hidden);
  assert.deepEqual(
    story.pages.map((p) => p.slide),
    ["cover", "tokens", "tools", "models", "rhythm", "days", "months", "projects", "achievements", "summary"],
  );
  assert.equal(story.includesCursor, true);
  assert.deepEqual(
    page(story, "tools").rows.map((r) => [r.name, r.value]),
    [
      ["Grok Build account", "700 70%"],
      ["Codex", "300 30%"],
    ],
  );
  assert.match(page(story, "tools").note, /February.*Codex.*Grok Build account/);
  assert.match(page(story, "tools").caveats[0], /once across devices/);
  assert.deepEqual(
    page(story, "models").rows.map((r) => r.name),
    ["Grok 4.7", "GPT"],
  );
  assert.equal(page(story, "tokens").hero, "130");
  assert.equal(page(story, "models").rows[1].value, "300 30%");
  assert.equal(page(story, "cover").heroSuffix, "TOKENS");
  assert.equal(page(story, "cover").rows[2].value, "1,000");
  assert.match(page(story, "cover").caption, /100%/);
  assert.equal(page(story, "cover").chart.bars.length, 53);
  assert.equal(page(story, "cover").chart.marked, 0);
  assert.equal(page(story, "projects").hero, "80%");
  assert.equal(page(story, "projects").rows[2].value, "100 20%");
  assert.equal(page(story, "months").chart.marked, 0);
  assert.equal(page(story, "months").chart.bars.length, 12);
  assert.equal(page(story, "days").rows.length, 2);
  assert.equal(page(story, "rhythm").chart.marked, 0);
  assert.equal(page(story, "rhythm").chart.bars.length, 24);
  assert.doesNotMatch(JSON.stringify(story), /Already counted|Ignore me/);
});

test("privacy applies to every receipt, the caption, available choices and previously saved cost selections", () => {
  const p = fixture();
  const summary = { headline: "cost", stats: ["topModel", "output", "tokens"], badge: "破千刀" };
  const open = buildStory(p, 2026, { ...visible, summary });
  assert.equal(page(open, "summary").hero, "US$1,432.56");
  assert.match(open.caption, /US\$1,432.56/);
  assert.match(page(open, "projects").rows[0].name, /PrivateClient/);
  const redacted = buildStory(p, 2026, { ...hidden, summary });
  assert.doesNotMatch(JSON.stringify(redacted), /PrivateClient|Sensitive|\$|破千刀|1,432|1432|咖啡|账单最高/);
  assert.equal(page(redacted, "achievements").rows.length, 1);
  assert.equal(page(redacted, "achievements").heroSuffix, "/ 12");
  p.wrapped.total_cost = 11289;
  p.wrapped.projects[0].name = "DIFFERENT";
  p.wrapped.achievements[0].title = "破万刀";
  p.models[0].cost = 5000;
  assert.deepEqual(buildStory(p, 2026, { ...hidden, summary }), redacted);
  const unique = buildStory(p, 2026, {
    ...hidden,
    summary: { headline: "tokens", stats: ["cost", "tokens", "streak", "output", "output"], badge: "" },
  });
  assert.equal(new Set(unique.selection.stats).size, 3);
  assert.ok(!unique.selection.stats.includes("tokens") && !unique.selection.stats.includes("cost"));
  assert.equal(unique.selection.badge, "");
});

test("annual home and cover keep private estimates separate from export", () => {
  const p = fixture();
  const price = annualEstimate(p.wrapped.total_cost);
  assert.equal(price.amount, "US$1,432.56");
  assert.equal(price.comparison, "≈ 358 杯咖啡 · US$4/杯");
  assert.deepEqual(page(buildStory(p, 2026, visible), "cover").estimate, price);
  assert.equal(page(buildStory(p, 2026, hidden), "cover").estimate, undefined);
  const mixed = annualEstimate(98558.10, true);
  assert.equal(mixed.amount, "US$98,558.10");
  assert.equal(mixed.label, "API 美元估价");
  assert.equal(mixed.comparison, "≈ 24,640 杯咖啡 · US$4/杯");
  assert.equal(annualEstimate(0, true), undefined);
  assert.equal(annualEstimate(0, true, true), undefined);
  assert.equal(annualEstimate(NaN), undefined);
  assert.equal(annualEstimate(Infinity), undefined);
  assert.equal(annualEstimate(-1), undefined);
  assert.equal(annualEstimate(0.001).amount, "<US$0.01");
  assert.equal(annualEstimate(1.005).amount, "US$1.01");
  assert.match(annualEstimate(3.99).comparison, /不到 1 杯/);
  assert.match(annualEstimate(3.995).comparison, /≈ 1 杯/);
  assert.deepEqual(annualEstimate(5.995), annualEstimate(6));
  assert.match(annualEstimate(5.994).comparison, /≈ 1 杯/);
  assert.match(annualEstimate(6).comparison, /≈ 2 杯/);
});

test("reminder uses the selected year's local ledger, with reserve and no account duplication", () => {
  const range = (cost, cost_cny) => ({ year: { cost, cost_cny } });
  const usage = {
    codex: { ranges: range(4), reserve_ranges: range(2) },
    grok: { ranges: range(6) }, grok_bot: { ranges: range(800) }, cursor: { ranges: range(600) },
    opencode: { ranges: range(0, 2) }, deepseek_harness: { ranges: range(0, 6) },
  };
  const december = new Date(2026, 11, 25).getTime();
  const home = reminderEstimate(usage, december, 2026);
  assert.deepEqual(home, annualEstimate(6, true));
  assert.equal(home.amount, "US$6.00");
  assert.doesNotMatch(JSON.stringify(home), /CNY|¥|人民币/);
  usage.deepseek_harness.ranges.year.cost_cny = 2000;
  assert.deepEqual(reminderEstimate(usage, december, 2026), home);
  assert.equal(reminderEstimate({ opencode: usage.opencode }, december, 2026), undefined);
  usage.grok.ranges.year.usage_available = true;
  assert.deepEqual(reminderEstimate(usage, december, 2026), annualEstimate(12, true));
  assert.equal(reminderEstimate(usage, new Date(2027, 0, 1).getTime(), 2026), undefined);
  assert.equal(reminderEstimate(usage, null, 2026), undefined);
  assert.equal(reminderEstimate(null, december, 2026), undefined);
  usage._annual_estimate = { year: 2026, cost: 11.23, cost_cny: 8 };
  assert.deepEqual(reminderEstimate(usage, december, 2026), annualEstimate(11.23, true));
  assert.deepEqual(reminderEstimate(usage, new Date(2027, 0, 1).getTime(), 2026), annualEstimate(11.23, true));
  assert.equal(reminderEstimate(usage, december, 2025), undefined);
});

test("partial USD estimates never create a full-bill comparison or a money badge", () => {
  const payload = fixture();
  payload.wrapped.cost_cny = 4;
  const partial = buildStory(payload, 2026, visible);
  assert.match(page(partial, "tokens").extra[0].name, /部分/);
  assert.equal(page(partial, "tokens").extra[0].value, "US$1,432.56");
  assert.doesNotMatch(JSON.stringify(partial), /破千刀|咖啡|账单最高|¥/);
  payload.wrapped.total_cost = 0;
  const none = buildStory(payload, 2026, visible);
  assert.equal(page(none, "tokens").extra[0].value, "暂无美元数据");
  assert.ok(!none.choices.headlines.some((f) => f.id === "cost"));
});

test("failed comparisons, missing model detail and gaps in monthly leadership are not filled in", () => {
  const p = fixture();
  p.story.previous_year.first_day = "2025-02-01";
  p.models = [p.models[0]];
  p.tool_months = { cursor: [700, 0, ...Array(10).fill(0)], codex: [0, 0, 300, ...Array(9).fill(0)] };
  p.wrapped.hours = [100, ...Array(23).fill(0)];
  const story = buildStory(p, 2026, visible);
  assert.ok(!story.choices.headlines.some((f) => ["yearChange", "output", "topModel", "peakHour", "cacheReuse"].includes(f.id)));
  assert.match(page(story, "models").caveats[0], /70%/);
  assert.doesNotMatch(page(story, "tools").note, /超过/);
  assert.doesNotMatch(page(story, "rhythm").hero, /夜猫子/);
  assert.ok(!page(story, "models").extra.some((r) => r.value.includes("US$")));
  assert.equal(buildStory(p, 2025, hidden).pages.length, 0);
  assert.equal(buildStory(normalizePayload({ wrapped: { period: "2026" } }), 2026, hidden).pages.length, 0);
});

test("the median uses active dates only, and leap day compares with last February 28", () => {
  const p = fixture();
  p.wrapped.period = "2028";
  p.story.today = "2028-02-29";
  p.story.previous_year = { year: 2027, tokens_to_date: 1000, active_days_to_date: 20, first_day: "2027-01-09", through: "2027-02-28" };
  p.daily = Array.from({ length: 14 }, (_, i) => ({
    date: "2028-01-" + String(i + 1).padStart(2, "0"),
    tokens: i < 7 ? 4 : i < 12 ? 5 : 30,
  }));
  p.daily.push({ date: "2028-02-29", tokens: 0 });
  const story = buildStory(p, 2028, hidden);
  assert.match(page(story, "cover").caption, /6\.7×/);
  assert.equal(page(story, "cover").chart, undefined);
  assert.match(page(story, "cover").rows[1].value, /366/);
  assert.equal(page(story, "days").rows[3].value, "4.5");
  assert.equal(page(story, "months").rows[0].value, "0%");
  p.story.previous_year.through = "2027-03-01";
  assert.equal(page(buildStory(p, 2028, hidden), "months").rows.length, 0);
});

test("Copilot output-only receipts keep the coverage disclosure on every page", () => {
  const p = normalizePayload({
    wrapped: { period: "2026", total_tokens: 240 },
    models: [{ tool: "copilot", name: "Sample", out: 130, reason: 110 }],
  });
  const story = buildStory(p, 2026, hidden);
  assert.equal(page(story, "tokens").hero, "240");
  assert.equal(page(story, "tokens").rows.length, 1);
  assert.ok(story.pages.every((p) => p.caveats.includes("GitHub Copilot · 仅输出")));
});

test("all supported languages format receipts, dates, currencies and captions without exposing placeholders", async () => {
  for (const lang of ["zh", "zh-Hant", "zh-Hant-HK", "en", "fr", "ko", "ja"]) {
    await prepareLanguage(lang);
    runtime.pref("appLanguage", lang);
    const p = fixture();
    p.story.today = "2027-01-10";
    const story = buildStory(p, 2026, { ...visible, summary: { headline: "cost" } });
    assert.match(page(story, "cover").caption, /86%/, lang);
    assert.equal(page(story, "summary").hero, "US$1,432.56", lang);
    assert.doesNotMatch(JSON.stringify(story.pages) + story.caption, /%(?:\d+\$)?@|NaN|undefined|Invalid Date/, lang);
    const safe = buildStory(p, 2026, { ...hidden, summary: story.selection });
    assert.doesNotMatch(JSON.stringify(safe), /PrivateClient|Sensitive|US\$|1,432|1432/, lang);
  }
});

test("unverified per-model prices cannot win a cost ranking even if errors cancel", async () => {
  const { insights } = await runtime.load("src/pages/dashboard/year/insights.ts");
  const payload = fixture();
  const verified = insights(payload, 2026);
  assert.ok(verified.costliest);
  payload.models[1].cost_unverified = true;
  const checked = insights(payload, 2026);
  assert.equal(checked.costliest, undefined);
  assert.equal(checked.models.total, verified.models.total);
  assert.equal(checked.tools.total, 1000);
});
