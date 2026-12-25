import { isChinese, L } from "../../../lib/i18n";
import type { ReceiptChart, ReceiptMeta, ReceiptPage, ReceiptRow } from "./schema";

// Use the same 360-point slip as WrappedReceiptView. Thumbnails, the preview
// and both PNG formats share the layout and never read the unredacted payload.
type Context = CanvasRenderingContext2D;
const width = 360, left = 24, right = width - left, span = right - left;
const ink = "#101b39", blue = "#0c38a8", red = "#d43b14", sun = "#ff6729";
const cjk = '"Microsoft YaHei", "Microsoft JhengHei", "Yu Gothic", "Malgun Gothic", "Hiragino Sans GB", "Heiti TC", "Hiragino Sans", "Apple SD Gothic Neo"';
const mono = `Consolas, "Cascadia Mono", Menlo, "DejaVu Sans Mono", ${cjk}, monospace`;
const sans = `"Segoe UI", system-ui, ${cjk}, sans-serif`;

function paper(c: Context, height: number) {
  c.fillStyle = "#18181b";
  c.fillRect(0, 0, width, height);
  c.beginPath();
  c.moveTo(0, 6);
  for (let x = 0; x < width; x += 12) {
    c.lineTo(x + 6, 0);
    c.lineTo(x + 12, 6);
  }
  c.lineTo(width, height - 6);
  for (let x = width; x > 0; x -= 12) {
    c.lineTo(x - 6, height);
    c.lineTo(x - 12, height - 6);
  }
  c.closePath();
  c.clip();
  const shade = c.createLinearGradient(0, 0, width, 0);
  shade.addColorStop(0, "#f6ebd7");
  shade.addColorStop(0.1, "#fff8e8");
  shade.addColorStop(0.9, "#fff8e8");
  shade.addColorStop(1, "#f6ebd7");
  c.fillStyle = shade;
  c.fillRect(0, 0, width, height);
  c.fillStyle = "rgba(0,0,0,.014)";
  for (let y = 0; y < height; y += 3) c.fillRect(0, y, width, 1);
  c.fillStyle = c.strokeStyle = ink;
  c.textBaseline = "middle";
}

function rule(c: Context, y: number, x = left, end = right, dash = 3) {
  c.save();
  c.fillStyle = "rgba(16,27,57,.4)";
  for (; x < end; x += dash + 2) c.fillRect(x, y, Math.min(dash, end - x), 1);
  c.restore();
}

function header(c: Context, meta: ReceiptMeta, compact: boolean) {
  const y = compact ? 29 : 39;
  c.save();
  c.beginPath();
  c.arc(left + 22, y + 7, 15, Math.PI, 2 * Math.PI);
  c.fillStyle = sun;
  c.fill();
  c.strokeStyle = blue;
  c.lineWidth = 2.5;
  for (const dy of [9, 14, 19]) {
    c.beginPath();
    c.moveTo(left + 1, y + dy);
    c.bezierCurveTo(left + 15, y + dy + 5, left + 29, y + dy - 5, left + 43, y + dy);
    c.stroke();
  }
  c.restore();
  c.font = `900 17px ${sans}`;
  c.fillText(isChinese() ? "TOKEI 知度" : "TOKEI", left + 52, y); // l10n-ignore
  c.font = `bold 12px ${mono}`;
  c.textAlign = "right";
  const serial = meta.index < 0 ? "" : ` · ${String(meta.index + 1).padStart(2, "0")}/${String(meta.count).padStart(2, "0")}`;
  c.fillText(meta.year + serial, right, y + 1);
  c.font = `10px ${mono}`;
  c.fillText(L("本机") + (meta.includesCursor ? " + Grok Build" : ""), right, y + 17, 110);
  c.textAlign = "left";
  c.fillText(L("AI 编程用量计 · 年度小票"), left + 52, y + 17, 145);
  c.fillRect(left, y + (compact ? 31 : 36), span, 1.5);
}

function footer(c: Context, text: string, height: number, compact: boolean) {
  const base = height - (compact ? 21 : 28);
  const bars = compact ? 14 : 28;
  const y = base - bars - (compact ? 10 : 14);
  c.font = `10.5px ${mono}`;
  c.textAlign = "center";
  c.fillText(text.toUpperCase(), width / 2, y - (compact ? 10 : 14), span);
  c.fillText("tokei.lanshuagent.com", width / 2, base, span);
  c.textAlign = "left";
  // Decorative bars. No user information is encoded.
  const pattern = [2, 3, 1, 4, 3, 2, 1, 2, 2, 4, 3, 3];
  for (let x = left + 48, i = 0; x < right - 48; i = (i + 2) % pattern.length) {
    c.fillRect(x, y, Math.min(pattern[i], right - 48 - x), bars);
    x += pattern[i] + pattern[i + 1];
  }
  return y - 26;
}

/** Keep the price or amount intact when a project/model label is long. */
function ellipsize(c: Context, text: string, limit: number, middle = false): string {
  if (c.measureText(text).width <= limit) return text;
  const chars = Array.from(text);
  function candidate(length: number) {
    const tail = middle ? Math.floor(length / 3) : 0;
    return chars.slice(0, length - tail).join("") + "…" + (tail ? chars.slice(-tail).join("") : "");
  }
  let low = 0, high = chars.length;
  while (low + 1 < high) {
    const n = Math.floor((low + high) / 2);
    if (c.measureText(candidate(n)).width <= limit) low = n;
    else high = n;
  }
  return candidate(low);
}

function row(c: Context, item: ReceiptRow, y: number, compact: boolean) {
  c.font = `${item.bold ? 700 : 400} 12.5px ${mono}`;
  const name = item.keepNameCase ? item.name : item.name.toUpperCase();
  const value = item.keepValueCase ? item.value : item.value.toUpperCase();
  const inset = item.circled ? 6 : 0;
  const room = span - 2 * inset - 10;
  const valueWidth = Math.min(c.measureText(value).width, room - Math.min(room * 0.34, c.measureText(name).width));
  const shown = ellipsize(c, name, room - valueWidth);
  const labelEnd = left + c.measureText(shown).width;
  const valueStart = right - valueWidth - inset;
  c.fillText(shown, left, y + 9);
  if (value && valueStart - inset - labelEnd >= 24) rule(c, y + 11, labelEnd + 6, valueStart - inset - 6, 1);
  c.fillText(value, valueStart, y + 9, valueWidth);
  if (item.circled) {
    c.save();
    c.beginPath();
    c.ellipse(valueStart + valueWidth / 2, y + 9, valueWidth / 2 + inset, 10, -0.05, 0, 2 * Math.PI);
    c.strokeStyle = blue;
    c.lineWidth = 1.7;
    c.stroke();
    c.restore();
  }
  if (item.bar != null) {
    c.save();
    c.fillStyle = blue;
    c.globalAlpha = 0.09;
    c.fillRect(left, y + (compact ? 20 : 22), span, compact ? 4 : 5);
    c.globalAlpha = item.bar === 1 ? 1 : 0.62;
    c.fillRect(left, y + (compact ? 20 : 22), Math.max(3, span * Math.min(1, item.bar)), compact ? 4 : 5);
    c.restore();
  }
}

function chart(c: Context, data: ReceiptChart, y: number, height: number) {
  const gap = data.bars.length > 30 ? 1.6 : 3;
  const step = (span + gap) / data.bars.length;
  c.font = `10px ${mono}`;
  c.textAlign = "center";
  data.bars.forEach((value, i) => {
    const size = Math.max(2, Math.min(1, value) * height);
    const x = left + step * i;
    c.fillStyle = i === data.marked ? sun : blue;
    c.globalAlpha = 0.37 + 0.63 * Math.min(1, value);
    c.fillRect(x, y + height - size, step - gap, size);
    c.globalAlpha = 1;
    c.fillStyle = ink;
    if (data.ticks[i]) c.fillText(data.ticks[i], x + (step - gap) / 2, y + height + 10);
  });
  c.textAlign = "left";
}

// Find a natural break for a two-line caption/remark, including Chinese and
// Japanese text without spaces. Shrink the lines together when both are long.
function lines(c: Context, text: string, font: string, size: number) {
  const parts = text.match(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}][、。！？，：]?|\S+?(?=[\s\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]|$)|\s+/gu) ?? [];
  for (let s = size; ; s--) {
    c.font = `bold ${s}px ${font}`;
    let first = "", n = 0;
    while (n < parts.length && c.measureText(first + parts[n]).width <= span - 4) {
      first += parts[n++];
    }
    const second = parts.slice(n).join("").trim();
    if (s <= size * 0.73 || c.measureText(second).width <= span - 4) {
      return { size: s, font: c.font, text: [first.trim(), second].filter(Boolean) };
    }
  }
}

function stamp(c: Context, value: string, y: number, compact: boolean) {
  c.save();
  c.fillStyle = c.strokeStyle = red;
  c.lineWidth = 2;
  c.font = `900 ${compact ? 11.5 : 13}px ${mono}`;
  c.letterSpacing = "1.6px";
  c.textAlign = "center";
  const text = value.toUpperCase();
  const w = Math.min(196, c.measureText(text).width) + 20;
  const h = compact ? 21 : 26;
  c.translate(right - w / 2 - 4, y + h / 2 + w * 0.07 + 4);
  c.rotate(-0.14);
  c.strokeRect(-w / 2, -h / 2, w, h);
  c.fillText(text, 0, 0, w - 20);
  c.restore();
}

export function drawReceipt(canvas: HTMLCanvasElement, page: ReceiptPage, meta: ReceiptMeta): void {
  const compact = meta.format === "feed";
  const height = compact ? 450 : 640;
  canvas.width = meta.width ?? 1080;
  canvas.height = Math.round(canvas.width * height / width);
  const c = canvas.getContext("2d");
  if (!c) throw new Error("Canvas unavailable");
  c.scale(canvas.width / width, canvas.height / height);
  paper(c, height);
  header(c, meta, compact);
  const top = compact ? 72 : 88;
  const bottom = footer(c, page.footer, height, compact);
  layoutSection(c, page, compact).paint(top, bottom - top);
  if (!compact && page.coffeeRing) {
    c.beginPath();
    c.arc(right - 35, height - 170, 39, 0, Math.PI * 2);
    c.strokeStyle = "rgba(120,71,30,.15)";
    c.lineWidth = 5;
    c.stroke();
  }
}

/** Measure first, then allocate a single continuous sheet. Never stitch preview canvases. */
export function drawLongReceipt(canvas: HTMLCanvasElement, pages: ReceiptPage[], year: number, includesCursor: boolean) {
  if (!pages.length || pages.length > 10) throw new Error("Invalid receipt set");
  const c = canvas.getContext("2d");
  if (!c) throw new Error("Canvas unavailable");
  const sections = pages.map((page, i) => layoutSection(c, page, false, i + 1));
  const height = Math.ceil(96 + sections.reduce((h, item) => h + item.height + 36, 0) + 102);
  if (height > 5000) throw new Error("Receipt too large");
  canvas.width = 1080;
  canvas.height = 3 * height;
  c.scale(3, 3);
  paper(c, height);
  header(c, { year, index: -1, count: pages.length, format: "story", includesCursor }, false);
  let y = 96;
  for (const section of sections) {
    section.paint(y);
    y += section.height + 36;
    rule(c, y - 18, left, right, 5);
  }
  footer(c, pages[pages.length - 1].footer, height, false);
}

function layoutSection(c: Context, page: ReceiptPage, compact: boolean, section?: number) {
  // Lay out the body before painting so its variable-length translations
  // cannot run into the fixed footer. A dense feed keeps the disclosures.
  const blocks: Array<() => void> = [];
  let used = 0;
  function add(h: number, draw: (y: number) => void) {
    const y = used;
    blocks.push(() => draw(y));
    used += h;
  }
  const divider = () => add(compact || section ? 14 : 22, y => rule(c, y + (compact || section ? 7 : 11)));
  const badges = page.slide === "achievements";
  const dense = badges && page.rows.length > (compact ? 4 : 10);
  const heroMax = (page.heroSize ?? 92) * (section ? 0.76 : compact ? 0.62 : 1) * (dense ? 0.6 : 1);
  const suffixSize = page.slide === "cover" ? 13 : compact ? 16 : 17;
  c.font = `900 ${suffixSize}px ${mono}`;
  const room = span - (page.heroSuffix ? c.measureText(page.heroSuffix).width + 8 : 0);
  const hero = page.heroKeepCase ? page.hero : page.hero.toUpperCase();
  c.font = `900 ${heroMax}px ${sans}`;
  const fit = room / Math.max(1, c.measureText(hero).width);
  const size = Math.min(heroMax, Math.max(20, heroMax * fit));
  add(compact ? 19 : 23, y => {
    if (section) {
      c.fillRect(left, y, 24, 17);
      c.font = `bold 11px ${mono}`;
      c.fillStyle = "#fff8e8";
      c.fillText(String(section).padStart(2, "0"), left + 5, y + 9);
    } else {
      c.fillStyle = sun;
      c.beginPath();
      c.arc(left + 4, y + 8, 3.5, 0, Math.PI * 2);
      c.fill();
    }
    c.fillStyle = ink;
    c.font = `bold 12.5px ${mono}`;
    const inset = section ? 31 : 14;
    c.fillText(page.label.toUpperCase(), left + inset, y + 8, span - inset);
  });
  add(size * 1.12, y => {
    c.font = `900 ${size}px ${sans}`;
    c.fillStyle = c.strokeStyle = blue;
    const shown = ellipsize(c, hero, room, true);
    const baseline = y + size * 0.55;
    c.lineWidth = size * 0.025;
    c.lineJoin = "round";
    c.strokeText(shown, left, baseline);
    c.fillText(shown, left, baseline);
    c.fillStyle = c.strokeStyle = ink;
    if (page.heroSuffix) {
      const x = left + c.measureText(shown).width + 8;
      c.font = `900 ${suffixSize}px ${mono}`;
      c.fillText(page.heroSuffix, x, baseline + (size - suffixSize) * 0.35, right - x);
    }
  });
  if (page.estimate) {
    const { label, amount, comparison, privateOnly } = page.estimate;
    const tag = privateOnly ? L("仅自己可见") : "";
    const h = (compact ? 22 : 26) + (comparison || tag ? 15 : 0);
    add(h + 7, y => {
      c.save();
      c.fillStyle = "rgba(12,56,168,.065)";
      c.beginPath();
      c.roundRect(left, y + 4, span, h, 5);
      c.fill();
      c.font = `bold ${compact ? 13 : 14}px ${mono}`;
      const costWidth = Math.min(c.measureText(amount).width, span - 105);
      c.fillStyle = blue;
      c.textAlign = "right";
      c.fillText(amount, right - 9, y + (compact ? 15 : 17), costWidth);
      c.textAlign = "left";
      c.font = `bold 11.5px ${mono}`;
      c.fillStyle = ink;
      c.fillText(label, left + 9, y + (compact ? 15 : 17), span - costWidth - 25);
      c.font = `10.5px ${mono}`;
      const tagWidth = Math.min(91, c.measureText(tag).width);
      if (comparison) c.fillText(comparison, left + 9, y + h - 6, span - tagWidth - 25);
      if (tag) {
        c.fillStyle = blue;
        c.textAlign = "right";
        c.fillText(tag, right - 9, y + h - 6, tagWidth);
      }
      c.restore();
    });
  }
  if (page.caption) {
    const caption = lines(c, page.caption, mono, compact ? 11 : 11.5);
    add(4 + caption.text.length * caption.size * 1.28, y => {
      c.font = caption.font;
      caption.text.forEach((line, i) => c.fillText(line, left, y + 4 + (i + 0.5) * caption.size * 1.28, span));
    });
  }
  if (page.chart) {
    const data = page.chart;
    const h = section ? 57 : compact ? (page.estimate ? 27 : 36) : page.estimate ? 50 : 78;
    const pad = compact ? 8 : page.estimate ? 9 : 14;
    add(pad + h + 16, y => chart(c, data, y + pad, h));
  }
  divider();
  const addRow = (item: ReceiptRow) => {
    const h = item.bar != null ? (compact ? 27 : 35) : (compact ? 18 : 19);
    add(h, y => row(c, item, y, compact));
  };
  const limit = badges ? (compact ? 7 : 13) : (section ? page.rows.length : compact ? 5 : 7);
  const rows = page.rows.slice(0, limit);
  rows.forEach(addRow);
  if (badges && rows.length < page.rows.length) {
    addRow({ name: L("另外 %@ 个", page.rows.length - rows.length), value: "", bold: true });
  }
  if (page.note) {
    const note = lines(c, page.note, sans, compact ? 13 : 14.5);
    const h = note.text.length * note.size * 1.24;
    add(h + 17, y => {
      c.save();
      c.translate(width / 2, y + 9 + h / 2);
      c.fillStyle = sun;
      c.fillRect(-span / 2, -h / 2, 3, h);
      c.font = note.font;
      c.fillStyle = blue;
      note.text.forEach((line, i) => c.fillText(line, 10 - span / 2, (i + 0.5) * note.size * 1.24 - h / 2, span - 10));
      c.restore();
    });
  }
  const extra = section ? page.extra : page.extra?.slice(0, compact ? (rows.some(r => r.bar != null) ? 1 : 2) : 3);
  if (extra?.length) {
    divider();
    extra.forEach(addRow);
  }
  for (const text of page.caveats ?? []) {
    add(15, y => {
      c.font = `10px ${mono}`;
      c.fillText(text.toUpperCase(), left, y + 8, span);
    });
  }
  if (page.stamp && !(compact && (dense || page.estimate))) {
    const label = page.stamp;
    add(compact ? 50 : 56, y => stamp(c, label, y, compact));
  }
  return {
    height: used,
    paint(top: number, available = used) {
      c.save();
      c.translate(0, top);
      c.scale(1, Math.min(1, available / used));
      for (const draw of blocks) draw();
      c.restore();
    },
  };
}
