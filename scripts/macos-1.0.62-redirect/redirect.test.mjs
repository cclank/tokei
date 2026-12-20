import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./index.js";

const base = "https://dl.lanshuagent.com/tokei/";
const previous = base + "Tokei-v1.0.62.dmg";
const fixed = base + "Tokei-v1.0.63.dmg";

test("the cached v1.0.62 link leads to the fixed Mac DMG in one hop", async t => {
  const origin = t.mock.method(globalThis, "fetch", () => new Response(null, { status: 200 }));
  for (const method of ["GET", "HEAD"]) {
    for (const suffix of ["", "?build=20261220", "?next=https://example.invalid"]) {
      const redirect = await worker.fetch(new Request(previous + suffix, { method }));
      assert.equal(redirect.status, 302);
      assert.equal(redirect.headers.get("Location"), fixed);
      assert.equal(redirect.headers.get("Cache-Control"), "no-store");
    }
  }
  assert.equal(origin.mock.callCount(), 0);
  for (const url of [fixed, previous + ".bak", base + "latest.json", base + "usage.30s.py"]) {
    const request = new Request(url);
    assert.equal((await worker.fetch(request)).status, 200);
    assert.equal(origin.mock.calls.at(-1).arguments[0], request);
  }
});
