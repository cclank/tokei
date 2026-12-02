import assert from "node:assert/strict";
import { test } from "node:test";
import { testRuntime } from "./runtime.mjs";

test("collector labels preserve exact translations, model IDs and nested templates", async () => {
  const runtime = await testRuntime();
  try {
    const { data, prepareLanguage } = await runtime.load("src/lib/i18n.ts");
    await prepareLanguage("en");
    runtime.pref("appLanguage", "en");
    assert.equal(data("gemini-3.5-flash"), "gemini-3.5-flash");
    assert.equal(data("%@ token"), "%@ tokens");
    assert.equal(data("连续 120 天"), "120-day streak");
    assert.equal(data("今日请求"), "Today requests");
    runtime.pref("appLanguage", "zh");
    assert.equal(data("连续 120 天"), "连续 120 天");
  } finally {
    await runtime.close();
  }
});
