import { isChinese, L } from "../../../lib/i18n";
import type { ReceiptChart, ReceiptMeta, ReceiptPage, ReceiptRow } from "./schema";

// Use the same 360-point slip as WrappedReceiptView. Thumbnails, the preview
// and both PNG formats share the layout and never read the unredacted payload.
type Context = CanvasRenderingContext2D;
const width = 360, left = 24, right = width - left, span = right - left;
const ink = "#1b1b1b", blue = "#1d3fbb", red = "#c8321e";
const cjk = '"Microsoft YaHei", "Microsoft JhengHei", "Yu Gothic", "Malgun Gothic", "Hiragino Sans GB", "Heiti TC", "Hiragino Sans", "Apple SD Gothic Neo"';
const mono = `Consolas, "Cascadia Mono", Menlo, "DejaVu Sans Mono", ${cjk}, monospace`;
const pen = `"Segoe Print", "Bradley Hand", "Ink Free", KaiTi, "Yu Kyokasho", "Hiragino Mincho ProN", ${cjk}, cursive`;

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
  shade.addColorStop(0, "#e8e6df");
  shade.addColorStop(0.1, "#f6f5f0");
  shade.addColorStop(0.9, "#f6f5f0");
  shade.addColorStop(1, "#e8e6df");
  c.fillStyle = shade;
  c.fillRect(0, 0, width, height);
  c.fillStyle = "rgba(0,0,0,.022)";
  for (let y = 0; y < height; y += 3) c.fillRect(0, y, width, 1);
  c.fillStyle = c.strokeStyle = ink;
  c.textBaseline = "middle";
}

function rule(c: Context, y: number, x = left, end = right, dash = 3) {
  for (; x < end; x += dash + 2) c.fillRect(x, y, Math.min(dash, end - x), 1);
}

function header(c: Context, meta: ReceiptMeta, compact: boolean) {
  const y = compact ? 29 : 39;
  c.font = `900 17px ${mono}`;
  c.fillText(isChinese() ? "TOKEI 知度" : "TOKEI", left, y); // l10n-ignore
  c.font = `12.5px ${mono}`;
  c.textAlign = "right";
  c.fillText(`${meta.year} · ${meta.index + 1}/${meta.count}`, right, y + 1);
  c.textAlign = "left";
  c.font = `10.5px ${mono}`;
  c.fillText(L("AI 编程用量计 · 年度小票").toUpperCase(), left, y + 19, span);
  rule(c, y + (compact ? 35 : 37));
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
  for (let x = left, i = 0; x < right; i = (i + 2) % pattern.length) {
    c.fillRect(x, y, Math.min(pattern[i], right - x), bars);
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
    c.fillRect(left, y + (compact ? 20 : 22), Math.max(3, span * Math.min(1, item.bar)), compact ? 4 : 6);
  }
}

function chart(c: Context, data: ReceiptChart, y: number, height: number) {
  const step = (span + 3) / data.bars.length;
  c.font = `10px ${mono}`;
  c.textAlign = "center";
  data.bars.forEach((value, i) => {
    const size = Math.max(2, Math.min(1, value) * height);
    const x = left + step * i;
    c.fillStyle = i === data.marked ? red : ink;
    c.fillRect(x, y + height - size, step - 3, size);
    c.fillStyle = ink;
    if (data.ticks[i]) c.fillText(data.ticks[i], x + (step - 3) / 2, y + height + 10);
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

  // Lay out the body before painting so its variable-length translations
  // cannot run into the fixed footer. A dense feed keeps the disclosures.
  const blocks: Array<() => void> = [];
  let used = 0;
  function add(h: number, draw: (y: number) => void) {
    const y = used;
    blocks.push(() => draw(y));
    used += h;
  }
  const divider = () => add(compact ? 14 : 22, y => rule(c, y + (compact ? 7 : 11)));
  const badges = page.slide === "achievements";
  const dense = badges && page.rows.length > (compact ? 4 : 10);
  const heroMax = (page.heroSize ?? 92) * (compact ? 0.62 : 1) * (dense ? 0.6 : 1);
  const suffixSize = compact ? 16 : 20;
  c.font = `900 ${suffixSize}px ${mono}`;
  const room = span - (page.heroSuffix ? c.measureText(page.heroSuffix).width + 8 : 0);
  const hero = page.heroKeepCase ? page.hero : page.hero.toUpperCase();
  c.font = `900 ${heroMax}px ${mono}`;
  const fit = room / Math.max(1, c.measureText(hero).width);
  const size = Math.min(heroMax, Math.max(20, heroMax * fit));
  add(compact ? 19 : 23, y => {
    c.font = `bold 12.5px ${mono}`;
    c.fillText(page.label.toUpperCase(), left, y + 8, span);
  });
  add(size * 1.12, y => {
    c.font = `900 ${size}px ${mono}`;
    const shown = ellipsize(c, hero, room, true);
    const baseline = y + size * 0.55;
    c.lineWidth = size * 0.025;
    c.lineJoin = "round";
    c.strokeText(shown, left, baseline);
    c.fillText(shown, left, baseline);
    if (page.heroSuffix) {
      const x = left + c.measureText(shown).width + 8;
      c.font = `900 ${suffixSize}px ${mono}`;
      c.fillText(page.heroSuffix, x, baseline + (size - suffixSize) * 0.35, right - x);
    }
  });
  if (page.caption) {
    const caption = lines(c, page.caption, mono, compact ? 11 : 11.5);
    add(4 + caption.text.length * caption.size * 1.28, y => {
      c.font = caption.font;
      caption.text.forEach((line, i) => c.fillText(line, left, y + 4 + (i + 0.5) * caption.size * 1.28, span));
    });
  }
  if (page.chart) {
    const data = page.chart;
    const h = compact ? 38 : 84;
    const pad = compact ? 8 : 14;
    add(pad + h + 16, y => chart(c, data, y + pad, h));
  }
  divider();
  const addRow = (item: ReceiptRow) => {
    const h = item.bar != null ? (compact ? 27 : 35) : (compact ? 18 : 19);
    add(h, y => row(c, item, y, compact));
  };
  const rows = page.rows.slice(0, badges ? (compact ? 7 : 13) : (compact ? 5 : 7));
  rows.forEach(addRow);
  if (badges && rows.length < page.rows.length) {
    addRow({ name: L("另外 %@ 个", page.rows.length - rows.length), value: "", bold: true });
  }
  if (page.note) {
    const note = lines(c, page.note, pen, compact ? 17 : 21);
    const h = note.text.length * note.size * 1.24;
    add(h + 17, y => {
      c.save();
      c.translate(width / 2, y + 9 + h / 2);
      c.rotate(-0.035);
      c.font = note.font;
      c.fillStyle = blue;
      note.text.forEach((line, i) => c.fillText(line, -span / 2, (i + 0.5) * note.size * 1.24 - h / 2, span - 4));
      c.restore();
    });
  }
  const extra = page.extra?.slice(0, compact ? (rows.some(r => r.bar != null) ? 1 : 2) : 3);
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
  if (page.stamp && !(compact && dense)) {
    const label = page.stamp;
    add(compact ? 50 : 56, y => stamp(c, label, y, compact));
  }
  c.save();
  c.translate(0, top);
  c.scale(1, Math.min(1, (bottom - top) / used));
  for (const draw of blocks) draw();
  c.restore();
  if (!compact && page.coffeeRing) {
    c.beginPath();
    c.arc(right - 35, height - 170, 39, 0, Math.PI * 2);
    c.strokeStyle = "rgba(120,71,30,.15)";
    c.lineWidth = 5;
    c.stroke();
  }
}
