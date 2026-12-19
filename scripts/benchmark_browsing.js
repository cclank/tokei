// Browser-side measurements for the production UI benchmark.
async function sampleTabs(n) {
  const frame = () => new Promise((resolve) => requestAnimationFrame(resolve));
  const tabs = Array.from(document.querySelectorAll("button.segment"));
  const today = tabs.find((x) => x.textContent === "今日");
  const week = tabs.find((x) => x.textContent === "本周");
  if (!today || !week) throw Error(tabs.map((x) => x.textContent).join(","));
  const out = [];
  for (let i = 0; i < n + 10; i++) {
    await frame();
    const target = i % 2 ? today : week;
    const start = performance.now();
    target.click();
    await Promise.resolve();
    if (!target.classList.contains("on")) throw Error("range did not change");
    document.querySelector(".grid").getBoundingClientRect();
    const layout = performance.now() - start;
    await frame();
    if (i >= 10) out.push([layout, performance.now() - start]);
  }
  return out;
}

async function sampleModels(button, n) {
  const frame = () => new Promise(requestAnimationFrame);
  const measure = async (target) => {
    await frame();
    const start = performance.now();
    target.click();
    await Promise.resolve();
    button.closest(".card").getBoundingClientRect();
    return performance.now() - start;
  };
  button.scrollIntoView({ block: "nearest" });
  await frame();
  await frame();
  const open = [],
    detail = [],
    scroll = [];
  for (let i = 0; i < n + 5; i++) {
    const t = await measure(button);
    const row = button.nextElementSibling.querySelector("button");
    if (!row) throw Error("missing model");
    const d = await measure(row);
    if (!row.parentElement.querySelector(".tag"))
      throw Error("missing token details");
    await measure(row);
    if (i >= 5) {
      open.push(t);
      detail.push(d);
    }
    if (i < n + 4) await measure(button);
  }
  const panel = document.querySelector(".panel-scroll");
  button.scrollIntoView({ block: "start" });
  const origin = panel.scrollTop;
  let previous = await frame();
  for (let i = 0; i < n; i++) {
    panel.scrollTop = origin + 8 * (i % 40);
    const next = await frame();
    scroll.push(next - previous);
    previous = next;
  }
  await measure(button);
  return { open, detail, scroll };
}

async function sampleHover(rect, n) {
  const frame = () => new Promise(requestAnimationFrame);
  const box = rect.getBoundingClientRect();
  const chart = rect.closest("svg").parentElement;
  const values = [];
  for (let i = 0; i < n + 5; i++) {
    await frame();
    const start = performance.now();
    const changed = new Promise((resolve, reject) => {
      const timeout = setTimeout(() => {
        observer.disconnect();
        reject(Error("no tooltip update"));
      }, 1000);
      const observer = new MutationObserver(() => {
        if (!chart.querySelector('div[style*="pointer-events: none"]')) return;
        clearTimeout(timeout);
        observer.disconnect();
        resolve();
      });
      observer.observe(chart, {
        subtree: true,
        childList: true,
        attributes: true,
        characterData: true,
      });
    });
    rect.dispatchEvent(
      new MouseEvent("mousemove", {
        bubbles: true,
        clientX: box.left + (0.1 + (0.8 * ((i * 17) % 101)) / 101) * box.width,
        clientY: box.top + 10,
      }),
    );
    await changed;
    chart.getBoundingClientRect();
    if (i >= 5) values.push(performance.now() - start);
  }
  return values;
}

async function samplePages([screens, n]) {
  const frame = () => new Promise(requestAnimationFrame);
  const button = (t) =>
    document.querySelector('button[aria-label="' + t + '"]');
  const main = document.querySelector("main");
  const scroll = async () => {
    const height = main.scrollHeight - main.clientHeight;
    if (height <= 0) throw Error("fixture doesn't scroll");
    let last = await frame();
    const times = [];
    for (let i = 0; i < n; i++) {
      main.scrollTop = height * ((i % 32) / 31);
      const next = await frame();
      times.push(next - last);
      last = next;
    }
    main.scrollTop = 0;
    return times;
  };
  const enter = async (b, selector) => {
    const start = performance.now();
    b.click();
    await Promise.resolve();
    const deadline = start + 5000;
    const visible = () =>
      Array.from(main.querySelectorAll(selector)).find(
        (el) => el.getClientRects().length,
      );
    while (!visible()) {
      if (performance.now() > deadline) throw Error("missing " + selector);
      await frame();
    }
    visible().getBoundingClientRect();
    return performance.now() - start;
  };
  const result = { home: { open: [], scroll: await scroll() } };
  for (const [name, title, selector] of screens) {
    result[name] = { open: [], scroll: [] };
    const b = button(title);
    await enter(b, selector);
    await frame();
    await frame();
    if (name === "settings") {
      const toggle = main.querySelector(
        'button[role="switch"][aria-label="Gemini / Antigravity"]',
      );
      const initial = toggle.getAttribute("aria-checked");
      result[name].toggle = [];
      for (let i = 0; i < n; i++) {
        await frame();
        const previous = toggle.getAttribute("aria-checked");
        const start = performance.now();
        toggle.click();
        await Promise.resolve();
        toggle.getBoundingClientRect();
        if (toggle.getAttribute("aria-checked") === previous)
          throw Error("card setting did not change");
        result[name].toggle.push(performance.now() - start);
      }
      if (toggle.getAttribute("aria-checked") !== initial) toggle.click();
    }
    result[name].scroll = await scroll();
    await enter(b, ".grid .card");
    for (let i = 0; i < n; i++) {
      await frame();
      result[name].open.push(await enter(b, selector));
      await frame();
      result.home.open.push(await enter(b, ".grid .card"));
    }
  }
  return result;
}

async function sampleDailyRanges(n) {
  const find = (label) => Array.from(document.querySelectorAll("button.segment"))
    .find((button) => button.textContent === label);
  const ranges = [["month", find("1月")], ["year", find("1年")]];
  const results = { month: [], year: [] };
  for (let i = 0; i < n + 5; i++) {
    for (const [name, button] of ranges) {
      await new Promise(requestAnimationFrame);
      const start = performance.now();
      button.click();
      await Promise.resolve();
      if (!button.classList.contains("on")) throw Error("daily range did not change");
      document.querySelector('svg rect[fill="transparent"]').getBoundingClientRect();
      if (i >= 5) results[name].push(performance.now() - start);
    }
  }
  return results;
}

async function sampleDailyReadings(rect, [points, n]) {
  const box = rect.getBoundingClientRect();
  const chart = rect.closest("svg").parentElement;
  const bubble = () => chart.querySelector('div[style*="pointer-events: none"]');
  const first = Date.parse(points[0].d);
  const offset = (date) => (Date.parse(date) - first) / 86_400_000;
  const slots = offset(points.at(-1).d) + 1;
  const move = (slot) => rect.dispatchEvent(new MouseEvent("mousemove", {
    bubbles: true, clientX: Math.round(box.left + box.width * (slot + 0.5) / slots),
    clientY: box.top + 8,
  }));
  const times = [];
  for (let i = 0; i < n + 5; i++) {
    const point = points[(i * 17) % points.length];
    await new Promise(requestAnimationFrame);
    const changed = new Promise((resolve, reject) => {
      const observer = new MutationObserver(() => {
        if (!bubble()?.textContent.includes(point.d)) return;
        observer.disconnect();
        clearTimeout(timeout);
        resolve();
      });
      const timeout = setTimeout(() => { observer.disconnect(); reject(Error("missing reading " + point.d)); }, 1500);
      observer.observe(chart, { subtree: true, childList: true, characterData: true, attributes: true });
    });
    const start = performance.now();
    move(offset(point.d));
    await changed;
    chart.getBoundingClientRect();
    if (i >= 5) times.push(performance.now() - start);
    const total = (point.c + point.x + point.g).toLocaleString("en-US");
    if (!bubble().textContent.includes("合计 " + total)) throw Error("incorrect daily total for " + point.d);
  }
  const present = new Set(points.map((p) => offset(p.d)));
  for (let i = 1; i < slots; i++) {
    if (present.has(i)) continue;
    move(i);
    await new Promise(requestAnimationFrame);
    await new Promise(requestAnimationFrame);
    if (bubble()) throw Error("missing day showed a reading");
    break;
  }
  return times;
}

async function sampleProjectSearch(n) {
  const main = document.querySelector("main");
  const input = main.querySelector("input");
  const setValue = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
  const samples = [];
  for (let i = 0; i < n + 5; i++) {
    const label = i % 2 === 0 ? "Alpha" : "Beta";
    await new Promise(requestAnimationFrame);
    const ready = new Promise((resolve, reject) => {
      const observer = new MutationObserver(() => {
        const pin = main.querySelector('button[title="置顶"]');
        if (pin?.parentElement?.textContent.includes(label)) {
          observer.disconnect();
          clearTimeout(timer);
          resolve();
        }
      });
      const timer = setTimeout(() => { observer.disconnect(); reject(Error("Search results missing")); }, 5000);
      observer.observe(main, { subtree: true, childList: true, characterData: true });
    });
    const start = performance.now();
    setValue.call(input, label.toUpperCase());
    input.dispatchEvent(new Event("input", { bubbles: true }));
    await ready;
    if (i >= 5) samples.push(performance.now() - start);
  }
  return samples;
}
