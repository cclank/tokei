import assert from "node:assert/strict";
import { after, beforeEach, test } from "node:test";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
after(() => runtime.close());
const calls = [];
window.__TAURI_INTERNALS__ = { invoke: (...args) => { calls.push(args); } };
const { copyCaption, copyReceipt, saveReceipts } = await runtime.load("src/pages/dashboard/year/export.ts");
beforeEach(() => { calls.length = 0; });

function page(slide, index, bytes) {
  return {
    slide, index, canvas: {
      width: 1080, height: 1350,
      toBlob(done, type) {
        assert.equal(type, "image/png");
        done(bytes ? new Blob([new Uint8Array(bytes)], { type }) : null);
      },
    },
  };
}

test("save all sends a single binary request with ordered page sizes and no paths", async () => {
  await saveReceipts(2026, "feed", [page("cover", 0, [1, 2]), page("summary", 1, [3, 4, 5])]);
  assert.equal(calls.length, 1);
  const [name, data, options] = calls[0];
  assert.equal(name, "save_wrapped");
  assert.deepEqual([...new Uint8Array(data)], [1, 2, 3, 4, 5]);
  assert.deepEqual(JSON.parse(options.headers["x-tokei-receipts"]), {
    year: 2026, format: "feed", pages: [
      { slide: "cover", index: 0, size: 2 },
      { slide: "summary", index: 1, size: 3 },
    ],
  });
});

test("failed encoding or invalid shape and metadata never start a save", async () => {
  await assert.rejects(saveReceipts(2026, "feed", [page("cover", 0, [1]), page("summary", 1, null)]));
  await assert.rejects(saveReceipts(2026, "story", [page("cover", 0, [1])]));
  await assert.rejects(saveReceipts(2026, "feed", [page("../cover", 0, [1])]));
  await assert.rejects(saveReceipts(2026, "feed", []));
  assert.equal(calls.length, 0);
});

test("copy writes PNG or plain text and reports a denied clipboard", async t => {
  const original = Object.getOwnPropertyDescriptor(globalThis, "ClipboardItem");
  t.after(() => {
    if (original) Object.defineProperty(globalThis, "ClipboardItem", original);
    else delete globalThis.ClipboardItem;
    delete navigator.clipboard;
  });
  globalThis.ClipboardItem = class { constructor(items) { this.items = items; } };
  const copied = [];
  navigator.clipboard = {
    async write([item]) { copied.push(await item.items["image/png"]); },
    async writeText(text) { copied.push(text); },
  };
  const { canvas } = page("cover", 0, [3, 5]);
  await copyReceipt(canvas);
  await copyCaption("caption");
  assert.equal(copied[0].type, "image/png");
  assert.deepEqual([...new Uint8Array(await copied[0].arrayBuffer())], [3, 5]);
  assert.equal(copied[1], "caption");
  delete navigator.clipboard;
  await assert.rejects(copyReceipt(canvas));
  await assert.rejects(copyCaption("caption"));
});
