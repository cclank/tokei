import assert from "node:assert/strict";
import { after, test } from "node:test";
import { renderToStaticMarkup } from "react-dom/server";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const { claudeCard, EMPTY_CLAUDE_RANGE } = await runtime.load("src/cards/claude.tsx");

function fixture(tokens, desktop) {
  return {
    range: "today", rangeLabel: "今日", pref: (_, fallback) => fallback,
    usage: { claude: {
      ranges: { today: { ...EMPTY_CLAUDE_RANGE, cr: tokens, sessions: 0 } },
      desktop_recorded_only: desktop,
    } },
  };
}

test("Claude history stays visible after the last session has been removed", () => {
  for (const desktop of [true, false]) {
    const ctx = fixture(123, desktop);
    assert.equal(claudeCard.active(ctx), true);
    const html = renderToStaticMarkup(claudeCard.render(ctx));
    assert.match(html, /今日 总量/);
    assert.match(html, />123</);
    assert.equal(html.includes("Claude Desktop 仅统计"), desktop);
    assert.equal(claudeCard.active(fixture(0, desktop)), false);
  }
});
