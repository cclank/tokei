import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, test } from "node:test";
import { testRuntime } from "./runtime.mjs";

const runtime = await testRuntime();
const { formatDiagnostics, runDiagnostics } = await runtime.load("src/pages/settings/diagnostics.ts");
after(() => runtime.close());

test("packaged webviews only connect back to the app and its native IPC", () => {
  const bundle = JSON.parse(readFileSync(new URL("../src-tauri/tauri.conf.json", import.meta.url), "utf8"));
  const csp = bundle.app.security.csp;
  assert.equal(csp["default-src"], "'none'");
  assert.equal(csp["script-src"], "'self'");
  assert.equal(csp["script-src-attr"], "'none'");
  assert.equal(csp["connect-src"], "'self' ipc: http://ipc.localhost");
  assert.equal(csp["form-action"], "'none'");
  for (const platform of ["windows", "linux"]) {
    const override = JSON.parse(readFileSync(new URL("../src-tauri/tauri." + platform + ".conf.json",
      import.meta.url), "utf8"));
    assert.equal(override.app?.security?.csp, undefined);
  }
});

const fixture = "PRIVATE-FIXTURE";
const common = {
  exitCode: 0, timedOut: false, elapsed: 1, stderr: fixture,
  script: { path: "/home/" + fixture, python: fixture, exists: true, size: 90 },
};

test("copyable diagnostics contain counts and known tools, never raw paths or errors", () => {
  const stdout = JSON.stringify({
    codex: {}, _errors: { codex: fixture, [fixture]: fixture },
    _pricing: { count: 4, updated_at: fixture },
  });
  for (const output of [stdout, fixture]) {
    const report = formatDiagnostics({ ...common, stdout: output });
    assert.equal(report.includes(fixture), false);
    assert.ok(report.includes("stdout:"));
    if (output === stdout) assert.ok(report.includes("errors: 2 codex"));
  }
});

test("diagnostics do not request quotas or create a sync snapshot", async () => {
  const old = globalThis.fetch;
  let observed;
  globalThis.fetch = async (url) => {
    observed = new URL(url, "http://localhost").searchParams.getAll("arg");
    return new Response("{}");
  };
  try {
    await runDiagnostics();
    assert.deepEqual(observed, ["--json", "--no-sync-snapshot", "--local-only"]);
  } finally {
    globalThis.fetch = old;
  }
});
