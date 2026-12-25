import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./index.js";

const base = "https://dl.lanshuagent.com/tokei/";
const names = ["Tokei-v1.0.65.dmg", "Tokei_1.0.65_x64-setup.exe", "tokei-desktop_1.0.65_amd64.deb"];

test("each original download resolves to the same platform's revision in one hop", async t => {
  const origin = t.mock.method(globalThis, "fetch", () => new Response(null, { status: 200 }));
  for (const name of names) {
    for (const method of ["GET", "HEAD"]) {
      for (const suffix of ["", "?build=20261225", "?next=https://example.invalid/"]) {
        const result = await worker.fetch(new Request(base + name + suffix, { method }));
        assert.equal(result.status, 302);
        assert.equal(result.headers.get("Location"), base + "v1.0.65-r1/" + name);
        assert.equal(result.headers.get("Cache-Control"), "no-store");
      }
    }
  }
  assert.equal(origin.mock.callCount(), 0);
});

test("no changes to the feed, other hosts, writes, fixed downloads or other releases", async t => {
  const origin = t.mock.method(globalThis, "fetch", () => new Response(null, { status: 200 }));
  const requests = ["latest.json", "usage.30s.py", "Tokei-v1.0.62.dmg",
    ...names.flatMap(name => [name + ".bak", "v1.0.65-r1/" + name, name.replace("1.0.65", "1.0.66")])]
    .map(path => new Request(base + path));
  requests.push(new Request(base + names[0], { method: "POST" }),
    new Request("https://example.invalid/tokei/" + names[0]));
  for (const request of requests) {
    assert.equal((await worker.fetch(request)).status, 200);
    assert.equal(origin.mock.calls.at(-1).arguments[0], request);
  }
});
