import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { kiroCard } = await runtime.load("src/cards/providerQuota.tsx");
const { CARDS } = await runtime.load("src/cards/registry.ts");
const { CARD_CONFIG_KEYS } = await runtime.load("src/pages/settings/collectorConfig.ts");
const { previewUsage } = await runtime.load("src/lib/usagePreview.ts");
const ctx = (kiro) => ({
  usage: { claude: { ranges: {} }, codex: { ranges: {} }, kiro },
  range: "today", pref: (_, fallback) => fallback, refreshing: false,
});
function render(quota) {
  return renderToStaticMarkup(kiroCard.render(ctx(quota)));
}

test("Kiro is an opt-in compact credit card, excluded from sharing and startup preview", () => {
  const input = ctx({ available: true, plan: "Kiro Pro+" });
  assert.equal(CARDS.filter((card) => card.id === "kiro").length, 1);
  assert.equal(kiroCard.visibleDefault, false);
  assert.equal(CARD_CONFIG_KEYS[kiroCard.visibleKey], "kiro_quota_enabled");
  assert.equal(kiroCard.presentation(input), "compact");
  assert.equal(kiroCard.copyable(input), false);
  assert.equal(kiroCard.active(input), true);
  assert.equal(previewUsage(input.usage).kiro, undefined);
});

test("Kiro shows plan balance and monthly use without fabricating account tokens", () => {
  const html = render({
    available: true, plan: "Kiro Pro+",
    windows: [{ id: "kiro-month", title: "月剩余", used_pct: 73.519,
                remaining_label: "26.5%", detail: "529.62 Credits" }],
    details: [
      { label: "本月已用", value: "1,470.38 / 2,000 · 73.5%" },
      { label: "赠送剩余", value: "150.5 Credits" },
      { label: "重置日期", value: "2027-01-01" },
    ],
  });
  for (const expected of ["Kiro Pro+", "月剩余", "529.62 Credits", "本月已用", "73.5%",
                          "赠送剩余", "150.5 Credits", "重置日期", "2027-01-01"]) {
    assert.ok(html.includes(expected), expected);
  }
  assert.doesNotMatch(html, /今日 总量|Token|API 价|Cache Hit|00:00/);
  assert.ok(html.includes("width:max(3px, 26.48"));
  assert.ok(html.includes(">26.5%<"));
});

test("Kiro distinguishes CLI setup, login, summary only, and temporary failure", () => {
  for (const [status, message] of [["missing_cli", "安装 Kiro CLI"], ["check_login", "检查登录状态"],
                                  ["no_details", "核对 /usage"], ["unavailable", "自动重试"]]) {
    const html = render({ available: false, status });
    assert.ok(html.includes(message));
    assert.doesNotMatch(html, /0 Credits|月剩余|>0%</);
  }
});
