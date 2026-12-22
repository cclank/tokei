import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, test } from "node:test";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { changeSummary, season, selectableYears } = await runtime.load("src/pages/dashboard/year/navigation.ts");

test("January features the previous year and archived years stay selectable", () => {
  assert.deepEqual(season(new Date(2025, 11, 31)), { year: 2025, featured: true });
  assert.deepEqual(season(new Date(2026, 0, 31)), { year: 2025, featured: true });
  assert.deepEqual(season(new Date(2026, 1, 1)), { year: 2026, featured: false });
  assert.deepEqual(selectableYears([2026, 2024, 2024, 0, 90000, 2019.5], 2025), [2026, 2025, 2024]);
});

test("custom summary swaps duplicates, keeps manual omissions and resets badges", () => {
  const initial = { headline: "tokens", stats: ["topTool", "activeDays", "streak"], badge: "example" };
  const headline = changeSummary(initial, "headline", "topTool");
  assert.deepEqual(headline.stats, ["tokens", "activeDays", "streak"]);
  const swap = changeSummary(initial, 0, "streak");
  assert.deepEqual(swap.stats, ["streak", "activeDays", "topTool"]);
  assert.deepEqual(changeSummary(swap, 1, "").stats, ["streak", "topTool"]);
  assert.equal(changeSummary(swap, "badge", "").badge, "");
  assert.equal(initial.stats[0], "topTool");
});

test("the home banner cannot arrive after the cards while the receipt viewer stays lazy", () => {
  const app = readFileSync(new URL("../src/App.tsx", import.meta.url), "utf8");
  assert.match(app, /import YearEntry from "\.\/pages\/dashboard\/year\/Entry"/);
  const banner = app.slice(app.indexOf("{!isQuickSurface && mode === \"cards\""), app.indexOf("<Activity mode="));
  assert.match(banner, /<YearEntry home/);
  assert.doesNotMatch(banner, /ready|Suspense/);
  assert.match(app, /const YearWrapped = lazy\(/);
});
