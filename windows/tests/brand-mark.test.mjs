import assert from "node:assert/strict";
import { after, test } from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { BrandMark, brandHoliday } = await runtime.load("src/ui/BrandMark.tsx");

test("the hat uses local midnight and returns every Christmas", () => {
  for (const year of [2026, 2027]) {
    assert.equal(brandHoliday(new Date(year, 11, 23, 23, 59, 59)), null);
    assert.equal(brandHoliday(new Date(year, 11, 24)), "christmas");
    assert.equal(brandHoliday(new Date(year, 11, 25, 23, 59, 59)), "christmas");
    assert.equal(brandHoliday(new Date(year, 11, 26)), null);
  }
  assert.equal(brandHoliday(new Date(2027, 0, 1)), "🎉");
});

test("main and quick headers keep the timer with a single decorative hat", t => {
  t.mock.timers.enable({ apis: ["Date"], now: new Date(2026, 11, 25).getTime() });
  for (const quick of [false, true]) {
    const html = renderToStaticMarkup(createElement(BrandMark, { quick }));
    assert.match(html, /<svg/);
    assert.equal(html.match(/<img /g)?.length, 1);
    assert.match(html, /alt=""/);
    assert.doesNotMatch(html, /🎄/);
  }
  t.mock.timers.setTime(new Date(2026, 11, 26).getTime());
  assert.doesNotMatch(renderToStaticMarkup(createElement(BrandMark)), /<img /);
});
