import type { SummaryChoice } from "./schema";

export function season(date = new Date()) {
  const month = date.getMonth();
  return { year: date.getFullYear() - (month === 0 ? 1 : 0), featured: month === 0 || month === 11 };
}

export function selectableYears(known: number[] = [], current = season().year) {
  const years = new Set([current, ...known.filter(year => Number.isInteger(year) && year > 2000 && year < 10000)]);
  return [...years].sort((a, b) => b - a);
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
