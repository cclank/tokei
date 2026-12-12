import { grouped, nativeMoney } from "./fmt";
import { data, L } from "./i18n";
import type { CodexServiceTier } from "./types";

export interface TierModel {
  id: string;
  name: string;
  priceRef?: string | null;
  serviceTiers?: CodexServiceTier[];
}

// A refresh can reorder rows and change totals. Only the model and rate identify a pin.
export function tierKey(model: string, t: CodexServiceTier): string {
  return JSON.stringify([model, t.tier, t.long_context, t.fallback, t.pin, t.pout, t.pcr, t.threshold]);
}

const speeds = ["standard", "fast", "ultrafast"];
function rank(t: CodexServiceTier) {
  const index = speeds.indexOf(t.tier);
  return (index < 0 ? speeds.length : index) * 2 + Number(t.long_context);
}

export function tierRows(model: TierModel) {
  return [...(model.serviceTiers ?? [])].sort((a, b) => rank(a) - rank(b)).map(t => {
    const speed = t.tier === "standard" ? "Standard" : t.tier === "fast" ? "Fast"
      : t.tier === "ultrafast" ? "Ultrafast" : L("速度未知");
    const context = t.long_context ? "· " + L("长上下文") : "";
    const estimated = t.fallback || !speeds.includes(t.tier) || Boolean(model.priceRef);
    const prefix = estimated ? "≈" : "";
    const rate = (price: number) => price > 0 && Number.isFinite(price)
      ? prefix + "$" + price.toFixed(Number.isInteger(price) ? 0 : 2) : "—";
    const notes: string[] = [];
    const limit = t.threshold;
    if (t.long_context && limit && limit > 0) {
      const tokens = limit % 1000 === 0 ? limit / 1000 + "K" : grouped(limit);
      notes.push(L("长上下文适用于输入超过 %@ 个 token 的请求。", tokens));
    }
    notes.push(model.priceRef ? L("没有公开价格，按 %@ 的单价估算", data(model.priceRef))
      : !t.requests ? L("旧记录未保存速度")
      : estimated ? L("按基础单价估算") : L("根据记录的速度设置估算"));
    return {
      source: t, key: tierKey(model.id, t), speed, context, estimated, notes,
      requests: t.requests > 0 ? L("请求数 %@", grouped(t.requests)) : "—",
      cost: prefix + nativeMoney(t.cost), rates: [rate(t.pin), rate(t.pout), rate(t.pcr)],
    };
  });
}

export type TierRow = ReturnType<typeof tierRows>[number];

export function tierShare(rows: TierRow[], current: TierRow): string {
  const { requests, cost } = current.source;
  if (rows.length === 1) return requests ? L("%@ 个请求 · %@", grouped(requests), current.cost) : current.cost;
  const totalCost = rows.reduce((sum, row) => sum + row.source.cost, 0);
  const costShare = totalCost > 0 ? Math.round(cost * 100 / totalCost) : 0;
  if (!requests) return L("占成本的 %@%%", costShare);
  const total = rows.reduce((sum, row) => sum + row.source.requests, 0);
  return L("%@ / %@ 个请求（%@%%）· 占成本的 %@%%", grouped(requests), grouped(total),
    Math.round(requests * 100 / total), costShare);
}

type Bounds = Pick<DOMRect, "left" | "top" | "right" | "bottom">;
type Size = Pick<DOMRect, "width" | "height">;

// Stay in this WebView. A focusable second window would dismiss the tray panel.
export function placeTierCard(row: Bounds, group: Bounds, card: Size, viewport: Size) {
  const gap = 11, margin = 8;
  const cx = (row.left + row.right) / 2, cy = (row.top + row.bottom) / 2;
  const clamp = (n: number, size: number, limit: number) =>
    Math.max(margin, Math.min(n, limit - size - margin));
  const arrow = (n: number, size: number) => Math.max(12, Math.min(n, size - 12));
  const right = row.right + gap, left = row.left - gap - card.width;
  if (right + card.width <= viewport.width - margin || left >= margin) {
    const onRight = right + card.width <= viewport.width - margin;
    const y = clamp(cy - card.height / 2, card.height, viewport.height);
    return { side: onRight ? "right" : "left", x: onRight ? right : left, y, arrow: arrow(cy - y, card.height) };
  }
  // Prefer to leave the entire ledger exposed so a pointer can glide between rows.
  const fitsAbove = group.top >= card.height + gap + margin;
  const fitsBelow = viewport.height - group.bottom >= card.height + gap + margin;
  const anchor = fitsAbove || fitsBelow ? group : row;
  const above = fitsAbove || (!fitsBelow && row.top >= viewport.height - row.bottom);
  const x = clamp(cx - card.width / 2, card.width, viewport.width);
  const y = clamp(above ? anchor.top - gap - card.height : anchor.bottom + gap, card.height, viewport.height);
  return { side: above ? "above" : "below", x, y, arrow: arrow(cx - x, card.width) };
}
