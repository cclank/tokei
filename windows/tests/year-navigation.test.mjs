import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, test } from "node:test";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { season, selectableYears } = await runtime.load("src/pages/dashboard/year/season.ts");
const { changeSummary, visibleMoments, momentIndex } = await runtime.load("src/pages/dashboard/year/navigation.ts");

test("archived art follows its year, cutoff and the actual number of receipts", () => {
  const schedule = JSON.parse(readFileSync(new URL("../../Tokei/Sources/Tokei/Resources/AnnualPosters/moments.json", import.meta.url)));
  assert.deepEqual(visibleMoments(schedule, 2025, "2026-12-31"), []);
  assert.deepEqual(visibleMoments(schedule, 2027, "2027-12-31"), []);
  assert.equal(visibleMoments(schedule, 2026, "2026-08-04").length, 5);
  assert.equal(visibleMoments(schedule, 2026, "2026-08-05").at(-1).asset, "golden");
  assert.equal(visibleMoments(schedule, 2026, "2027-01-01").at(-1).asset, "sakura");
  for (const item of schedule) {
    for (const key of ["zh", "zh-Hant", "en", "fr", "ko", "ja"]) {
      assert.equal(item.copy[key].length, 2);
      assert.ok(item.copy[key].every(text => text.length > 0));
    }
  }
  for (let n=2; n<=12; n++) {
    const sequence = Array.from({ length: n + 3 }, (_, i) => momentIndex(i, n, schedule.length));
    assert.equal(sequence[0], 0);
    assert.deepEqual(sequence.slice(-4), [7, 7, 7, 7]);
    assert.deepEqual(sequence, [...sequence].sort((a,b) => a-b));
    if (n >= 8) assert.equal(new Set(sequence).size, 8);
  }
});

test("January features the previous year and archived years stay selectable", () => {
  assert.deepEqual(season(new Date(2025, 11, 31)), { year: 2025, featured: true });
  assert.deepEqual(season(new Date(2026, 0, 7, 23, 59, 59, 999)), { year: 2025, featured: true });
  assert.deepEqual(season(new Date(2026, 0, 8)), { year: 2025, featured: false });
  assert.deepEqual(season(new Date(2026, 0, 31)), { year: 2025, featured: false });
  assert.deepEqual(season(new Date(2026, 10, 30)), { year: 2026, featured: false });
  assert.deepEqual(season(new Date(2026, 11, 1)), { year: 2026, featured: true });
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
  const viewer = readFileSync(new URL("../src/pages/dashboard/year/Viewer.tsx", import.meta.url), "utf8");
  assert.match(viewer, /const PosterViewer = lazy\(/);
  assert.doesNotMatch(viewer, /Resources\/AnnualPosters/);
});

test("previous from the gallery returns to the last available receipt, with no circular jumps", async () => {
  const {readingOrder} = await runtime.load("src/pages/dashboard/year/navigation.ts");
  for (const receipts of [1, 3, 7, 9, 10]) {
    const pages = Array.from({length:receipts + 3}, (_, i) => readingOrder(
      receipts, i >= receipts ? 0 : i, i >= receipts ? i - receipts : null, 3,
    ));
    for (const [i, order] of pages.entries()) {
      assert.equal(order.index, i);
      assert.equal(order.count, pages.length);
      assert.equal(order.first, i === 0);
      assert.equal(order.last, i === pages.length - 1);
      for (const d of [-1, 1]) {
        const dest = order.turn(d);
        if (!pages[i + d]) assert.equal(dest, null);
        else assert.equal(readingOrder(receipts, dest.receipt, dest.poster, 3).index, i + d);
      }
    }
  }
});

test("both image types use the same persistent pair of controls", () => {
  const viewer = readFileSync(new URL("../src/pages/dashboard/year/Viewer.tsx", import.meta.url), "utf8");
  const gallery = readFileSync(new URL("../src/pages/dashboard/year/PosterViewer.tsx", import.meta.url), "utf8");
  assert.equal(viewer.match(/className="yr-navigation"/g)?.length, 1);
  assert.doesNotMatch(gallery, /Chevron(Left|Right)|keydown/);
});
