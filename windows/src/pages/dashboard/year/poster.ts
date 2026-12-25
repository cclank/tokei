import { grouped, human } from "../../../lib/fmt";
import { isChinese, L } from "../../../lib/i18n";
import type { DashboardPayload } from "../types";
import { calendar } from "./insights";

export const plates = ["tide", "vinyl", "peak"] as const;
export type Plate = typeof plates[number];

// Only numbers and dates cross the boundary into the artwork. Do not pass
// daily, project or peak-day records to canvas, even from an unmasked receipt.
export function posterData(payload: DashboardPayload, year: number) {
  const { months, peaks, median, today, closed } = calendar(payload, year);
  const day = peaks[0];
  const { total_tokens, active_days, hours } = payload.wrapped;
  return {
    year, total: total_tokens, active: active_days, months, median,
    through: closed ? year + "-12-31" : today,
    hours: hours.length === 24 ? hours.map(n => Math.max(0, n || 0)) : Array<number>(24).fill(0),
    day: day && day.tokens > 0 && day.date.startsWith(year + "-")
      ? { date: day.date, tokens: day.tokens } : undefined,
  };
}
type PosterData = ReturnType<typeof posterData>;

export function paintPosters(canvas: HTMLCanvasElement, data: PosterData, art: Record<Plate, HTMLImageElement>,
                             page: Plate | "all", preview = false) {
  const order = page === "all" ? plates : [page];
  const width = preview ? 1050 : page === "all" ? 1400 : 2100;
  const height = width * 10 / 7;
  canvas.width = width;
  canvas.height = height * order.length;
  const c = canvas.getContext("2d");
  if (!c) throw new Error("Canvas unavailable");
  order.forEach((plate, i) => {
    c.save();
    c.translate(0, height * i);
    c.scale(width / 1050, width / 1050);
    c.drawImage(art[plate], 0, 0, 1050, 1500);
    draw(c, data, plate);
    c.restore();
  });
}

const blue = "#082681", cream = "#fff2dd", orange = "#ff733a";
const pad = (n: number) => String(n).padStart(2, "0");
const date = (iso: string) => L("%@月%@日", Number(iso.slice(5, 7)), Number(iso.slice(-2)));

function draw(c: CanvasRenderingContext2D, d: PosterData, page: Plate) {
  const ink = page === "tide" ? blue : cream;
  function text(value: string, x: number, y: number, width: number, size: number, color = ink,
                align: CanvasTextAlign = "left", weight = 800) {
    c.font = weight + " " + size + "px system-ui, sans-serif";
    c.fillStyle = color;
    c.textBaseline = "middle";
    c.textAlign = align;
    c.fillText(value, x, y, width);
  }
  function bar(x: number, y: number, w: number, h: number, color: string) {
    c.fillStyle = color;
    c.fillRect(x, y, w, h);
  }
  const values = page === "vinyl" ? d.hours : d.months;
  const known = values.reduce((sum, n) => sum + n, 0);
  const pct = known / d.total * 100;
  const coverage = known > d.total ? L("明细与汇总有差异") : known < d.total
    ? L("覆盖 %@", pct >= 99.95 ? ">99.9%" : pct.toFixed(1) + "%") : "";
  const max = Math.max(...values);
  const best = values.indexOf(max);
  text(L("TOKEI  知度"), 60, 54, 232, 46);
  text(d.year + "   ·   " + (plates.indexOf(page) + 1) + "/3", 990, 54, 220, 34, ink, "right");
  bar(60, 92, 930, 2, ink);
  if (page === "tide") {
    text(L("这一年，你用了"), 56, 170, 505, 72);
    text(L("本机") + (d.through ? " · " + L("截至 %@", date(d.through)) : ""), 990, 177, 415, 37, blue, "right");
    const total = human(d.total);
    const number = total.replace(/[^\d.]+$/, "");
    const unit = total.slice(number.length);
    text(number, 44, 355, unit ? 765 : 940, 288, blue, "left", 900);
    const end = Math.min(765, c.measureText(number).width);
    if (unit) text(unit, 60 + end, 388, 165, 170, "#ee4413");
    text(grouped(d.total) + " Tokens", 58, 525, 640, 51);
    text(L("活跃 %@ 天", String(d.active)), 990, 525, 256, 44, blue, "right");
    text(L("每月用量"), 60, 1126, 202, 46, cream);
    text(coverage, 280, 1127, 246, 31, cream);
    text(max ? L("%@ 月最高", String(best + 1)) + " · " + human(max) : L("暂无数据"),
      990, 1126, 438, 38, cream, "right");
    values.forEach((value, i) => {
      const x = 60 + (i + .5) * 77.5;
      const h = value ? Math.max(2, value / max * 148) : 4;
      bar(x - 26, 1323 - h, 52, h, !value ? "#92b7db" : i === best ? orange : cream);
      text(pad(i + 1), x, 1360, 56, 33, value && i === best ? orange : cream, "center");
    });
  } else if (page === "vinyl") {
    if (!max) return text(L("暂无时段数据"), 516, 753, 333, 46, cream, "center");
    const time = pad(best) + ":00";
    text(best === 23 && isChinese() ? L("深夜十一点，") : time, 55, 155, 770, 76);
    text(L("你的 AI 最忙"), 55, 236, 760, 77);
    values.forEach((n, i) => {
      const angle = i * Math.PI / 12 - Math.PI / 2;
      c.save();
      c.translate(516, 782);
      c.scale(1, 498 / 482);
      c.rotate(angle);
      for (let ray = -7; ray <= 7; ray++) {
        c.save();
        c.rotate(ray * Math.PI / 192);
        c.globalAlpha = best === i ? 1 : ray % 2 ? .18 : .5;
        bar(216, -1, 162 * n / max, 2, i === best ? orange : cream);
        c.restore();
      }
      bar(386, -1, 14, 2, i === best ? orange : cream);
      c.restore();
      text(pad(i), 516 + 422 * Math.cos(angle), 782 + 436 * Math.sin(angle), 43, 26,
        i === best ? orange : cream, "center");
    });
    text(time, 516, 762, 364, 128, cream, "center");
    text(L("用量最高的一小时"), 516, 856, 305, 31, cream, "center");
    bar(67, 1316, 5, 30, orange);
    text(time + " — " + pad(best + 1) + ":00", 95, 1330, 245, 30);
    text(L("全年累计 %@", human(max) + " Tokens"), 365, 1330, 366, 30);
    text(coverage, 989, 1330, 233, 30, cream, "right");
  } else {
    if (!d.day) return text(L("暂无数据"), 60, 230, 770, 66);
    const stamp = d.day.date.slice(5).replace("-", ".");
    const ratio = d.median > 0 ? d.day.tokens / d.median : 0;
    const headline = ratio ? ratio.toFixed(ratio >= 100 ? 0 : 1) + "×" : stamp;
    text(headline, 38, 326, 801, 420, cream, "left", 900);
    text(ratio ? L("与活跃日中位数相比") : L("这是你全年最忙的一天。"), 59, 554, 630, 44);
    if (coverage) text(L("日明细%@", coverage), 60, 620, 480, 32);
    bar(891, 346, 132, 48, cream);
    text(stamp, 957, 369, 111, 31, blue, "center");
    text(date(d.day.date), 60, 1134, 560, 85, blue);
    text(human(d.day.tokens) + " Tokens", 56, 1238, 892, 120, blue);
    text(L("全年单日用量最高"), 60, 1328, 517, 46, blue);
    if (d.median) text(L("活跃日中位数 %@", human(d.median)), 987, 1330, 388, 32, blue, "right");
  }
}
