import { L } from "../../../lib/i18n";
import type { Usage } from "../../../lib/types";

export type Estimate = { label: string; amount: string; comparison?: string; privateOnly?: boolean };
export const coffeePrice = 4;
const positive = (value?: number | null) => typeof value === "number" && Number.isFinite(value) && value > 0 ? value : 0;
export const money = (value: number) => value > 0 && value < 0.005
  ? "<US$0.01"
  : "US$" + value.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });

// Use the same half-up cents as money() for coffee counts, even for merged
// or older snapshots with sub-cent precision.
export const roundedUSD = (value: number) => value >= 0.005 && value < 1e14
  ? Number(value.toLocaleString("en-US", { useGrouping: false, maximumFractionDigits: 2 }))
  : value;

// Only the USD subtotal can contribute to the amount and coffee count.
export function annualEstimate(usd: number, partial = false, forSharing = false): Estimate | undefined {
  const dollars = roundedUSD(positive(usd));
  if (!dollars) return;
  const label = partial ? (forSharing ? L("API 估算小计（部分）") : L("API 美元估价")) : L("API 估价");
  const result: Estimate = { label, amount: money(dollars) };
  const count = Math.round(dollars / coffeePrice);
  if (!(forSharing && partial) && Number.isSafeInteger(count)) {
    const cups = dollars < coffeePrice ? L("不到 1 杯咖啡")
      : count === 1 ? L("≈ 1 杯咖啡") : L("≈ %@ 杯咖啡", count.toLocaleString("en-US"));
    result.comparison = cups + " · " + L("US$4/杯");
  }
  return result;
}

// Match DashboardView.usageTotalCost, including reserve usage exactly once.
// Do not sum arbitrary providers: accounts and legacy aliases duplicate device usage.
const deviceTools = [
  "claude", "codex", "gemini", "hermes", "zcode", "mimocode", "deveco", "openclaw", "pi", "prime_agent",
  "workbuddy", "workbuddy_ai", "codebuddy", "deepseek_harness", "opencode", "qwencode", "kimicode",
  "musecode", "cmdcode", "reasonix", "trae_cli", "copilot", "devin", "minimax",
];

export function reminderEstimate(usage: Usage | null, updatedAt: number | null, year: number) {
  if (!usage || !updatedAt) return;
  const ledger = usage._annual_estimate;
  if (ledger) return ledger.year === year ? annualEstimate(ledger.cost, positive(ledger.cost_cny) > 0) : undefined;
  if (new Date(updatedAt).getFullYear() !== year) return;
  const grok = usage.grok?.ranges?.year;
  let usd = positive(usage.codex?.reserve_ranges?.year?.cost) + (grok?.usage_available ? positive(grok.cost) : 0);
  for (const key of deviceTools) usd += positive(usage[key]?.ranges?.year?.cost);
  const partial = positive(usage.deepseek_harness?.ranges?.year?.cost_cny) > 0 || positive(usage.opencode?.ranges?.year?.cost_cny) > 0;
  return annualEstimate(usd, partial);
}
