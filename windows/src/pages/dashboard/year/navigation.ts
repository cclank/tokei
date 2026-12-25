import type { SummaryChoice } from "./schema";

// One bounded sequence, including when privacy removes the badge receipt.
// Turning back from the first poster reaches the summary. The tab shortcut
// can still return to the receipt from which a user entered the gallery.
export function readingOrder(receipts: number, receipt: number, poster: number | null, posters: number) {
  const index = poster == null ? receipt : receipts + poster;
  const count = receipts + posters;
  function turn(delta: -1 | 1) {
    const to = index + delta;
    if (!receipts || to < 0 || to >= count) return null;
    return to < receipts ? { receipt: to, poster: null } : { receipt, poster: to - receipts };
  }
  return { index, count, turn, first: index === 0, last: index === count - 1 };
}

// The timeline is editorial and never enters a receipt, a poster or an export.
export function visibleMoments<T extends { date: string }>(items: T[], year: number, through?: string) {
  const now = new Date();
  const local = [now.getFullYear(), now.getMonth() + 1, now.getDate()]
    .map(n => String(n).padStart(2, "0")).join("-");
  return items.filter(item => item.date.startsWith(year + "-") && item.date <= (through || local));
}

export function momentIndex(page: number, receipts: number, length: number): number {
  if (length < 2 || page <= 0) return 0;
  if (page >= receipts - 1) return length - 1;
  return Math.round(page * (length - 1) / (receipts - 1));
}

// Moving a stat onto another picker swaps their values and preserves the other choices.
export function changeSummary(selection: SummaryChoice, slot: "headline" | "badge" | number, value: string): SummaryChoice {
  if (slot === "badge") return { ...selection, badge: value };
  const stats = [...(selection.stats ?? [])];
  const other = stats.indexOf(value);
  if (slot === "headline") {
    if (other >= 0 && selection.headline) stats[other] = selection.headline;
    return { ...selection, headline: value, stats };
  }
  if (!value) stats.splice(slot, 1);
  else if (other >= 0) {
    if (slot < stats.length) [stats[slot], stats[other]] = [value, stats[slot]];
  } else if (value !== selection.headline) stats[Math.min(slot, stats.length)] = value;
  return { ...selection, stats };
}
