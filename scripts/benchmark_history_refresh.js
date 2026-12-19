// Exercise the production renderer using a deterministic clock and an in-memory desktop bridge.
function installHistoryBenchmark({ now, usage, history, detail }) {
  const RealDate = Date;
  const bench = { clock: now * 1000, usage, collectorJSON: JSON.stringify(usage), saved: null, writes: 0, onWrite: null };
  window.historyBench = bench;
  window.sampleHistoryRefresh = sampleHistoryRefresh;
  // Drive refreshes explicitly instead of racing the 10/30-second background timer.
  const setTimer = window.setTimeout.bind(window);
  window.setTimeout = (callback, delay, ...args) =>
    setTimer(callback, delay === 10000 || delay === 30000 ? 3_600_000 : delay, ...args);
  window.Date = class extends RealDate {
    constructor(...args) { super(...(args.length ? args : [bench.clock])); }
    static now() { return bench.clock; }
  };
  let callbackId = 0;
  window.__TAURI_INTERNALS__ = {
    metadata: { currentWindow: { label: "main" }, currentWebview: { label: "main" } },
    transformCallback: () => ++callbackId,
    unregisterCallback() {},
    invoke: async (command, args) => {
      switch (command) {
        case "run_collector":
          return args.args.includes("--quota-detail") ? detail : bench.collectorJSON;
        case "read_tokei_file":
          return args.name === "quota_history.json" ? bench.saved ?? history : null;
        case "write_tokei_file":
          if (args.name === "quota_history.json") {
            bench.saved = args.content;
            bench.writes++;
            bench.onWrite?.(args);
          }
          return;
        case "read_tokei_config":
        case "update_tokei_config":
          return {};
        default:
          return null;
      }
    },
  };
}

async function sampleHistoryRefresh(module, n, minutes) {
  const { recordQuotaHistory } = await import(module);
  const bench = window.historyBench;
  const frame = () => new Promise(requestAnimationFrame);
  const scroll = document.querySelector(".panel-scroll");
  const refresh = [...document.querySelectorAll("button")].find(b => b.textContent.trim() === "刷新");
  if (!refresh || scroll.scrollHeight <= scroll.clientHeight) throw Error("settings fixture unavailable");
  const times = { "new minute": [], "same minute update": [], "unchanged capture": [],
    "settings refresh to history write": [], "settings refresh through JSON packaging": [],
    "longest scroll frame during refresh": [] };
  const warmup = 8;
  for (let i = 0; i < warmup + n; i++) {
    const record = async (key, expectedWrite) => {
      const before = bench.writes;
      const start = performance.now();
      await recordQuotaHistory(bench.usage);
      const elapsed = performance.now() - start;
      if (bench.writes !== before + expectedWrite) throw Error("unexpected write count in " + key);
      if (i >= warmup) times[key].push(elapsed);
    };
    await frame();
    bench.clock += 60000;
    bench.usage.codex.pw = 40;
    await record("new minute", 1);
    bench.usage.codex.pw = 41;
    await record("same minute update", 1);
    await record("unchanged capture", 0);

    bench.usage.codex.pw = 42;
    bench.collectorJSON = JSON.stringify(bench.usage);
    await frame();
    let finished = false;
    scroll.scrollTop = (scroll.scrollHeight - scroll.clientHeight) * ((i % 32) / 31);
    const written = new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(Error("refresh did not persist history")), 5000);
      bench.onWrite = args => {
        clearTimeout(timer);
        const submitted = performance.now();
        // Approximate the cost of handing a full string payload to a JSON IPC transport.
        if (JSON.stringify(args).length <= args.content.length) throw Error("incomplete IPC envelope");
        finished = true;
        resolve({ submitted, packed: performance.now() });
      };
    });
    const start = performance.now();
    const measureFrames = async () => {
      let previous = start;
      let longest = 0;
      do {
        const wasFinished = finished;
        await frame();
        const time = performance.now();
        longest = Math.max(longest, time - previous);
        previous = time;
        if (wasFinished) return longest;
      } while (true);
    };
    const frames = measureFrames();
    refresh.click();
    const { submitted, packed } = await written;
    bench.onWrite = null;
    const longest = await frames;
    if (i >= warmup) {
      times["settings refresh to history write"].push(submitted - start);
      times["settings refresh through JSON packaging"].push(packed - start);
      times["longest scroll frame during refresh"].push(longest);
    }
  }
  const payload = JSON.parse(bench.saved);
  const points = payload.points;
  if (points.length !== Math.min(10081, minutes + 1 + warmup + n) || points.at(-1).codexWeekRemaining !== 58 ||
      points[0].timestamp !== bench.clock / 1000 - (points.length - 1) * 60) throw Error("history retention or final reading changed");
  return { times, saved: bench.saved };
}
