import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { test } from "node:test";
import { testRuntime } from "./runtime.mjs";
import { compactStrings } from "../scripts/compact-strings.mjs";

test("compacted startup dictionaries preserve every key, translation and escape", async () => {
  const runtime = await testRuntime();
  try {
    const { parseStrings } = await runtime.load("src/lib/i18n.ts");
    const root = new URL("../../Tokei/Localization/", import.meta.url);
    for (const folder of readdirSync(root).filter(name => name.endsWith(".lproj"))) {
      const source = readFileSync(new URL(folder + "/Localizable.strings", root), "utf8");
      const minified = compactStrings(source);
      assert.ok(minified.length < source.length);
      assert.deepEqual(parseStrings(minified), parseStrings(source), folder);
    }
    const text = '/* "note" */\n" a b " = " https://host/a /* text */ \\"hi\\" \\n "; // end\n';
    assert.deepEqual(parseStrings(compactStrings(text)), parseStrings(text));
  } finally {
    await runtime.close();
  }
});

test("raw localization imports do not add CRLF escapes to startup bundles", () => {
  const root = new URL("../../Tokei/Localization/", import.meta.url);
  const tables = readdirSync(root).filter(name => name.endsWith(".lproj"));
  assert.ok(tables.includes("en.lproj") && tables.includes("ja.lproj"));
  for (const name of tables) {
    const bytes = readFileSync(new URL(name + "/Localizable.strings", root));
    assert.equal(bytes.includes("\r\n"), false, name + " must use LF on checkout");
  }
});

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

test("Wrapped uses the Hong Kong overrides with Traditional Chinese fallbacks", async () => {
  const runtime = await testRuntime();
  try {
    const { L, prepareLanguage, matchLanguage, isChinese } = await runtime.load("src/lib/i18n.ts");
    for (const name of ["zh-HK", "zh_Hant_HK", "yue"]) assert.equal(matchLanguage(name), "zh-Hant-HK");
    for (const name of ["zh-TW", "zh-MO", "zh-Hant"]) assert.equal(matchLanguage(name), "zh-Hant");
    assert.equal(matchLanguage("zh-Hans-HK"), "zh");
    await prepareLanguage("zh-Hant-HK");
    runtime.pref("appLanguage", "zh-Hant-HK");
    assert.equal(isChinese(), true);
    assert.equal(L("年度最常用工具"), "今年最常用工具");
    assert.equal(L("没有可比较的 %@ 年用量", "2024"), "沒有可供比較的 2024 年用量");
  } finally {
    await runtime.close();
  }
});
