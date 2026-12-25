import type { Estimate } from "./estimate";

// The same receipt description feeds the on-screen preview and the saved PNG.
export interface ReceiptRow {
  name: string;
  value: string;
  bold?: boolean;
  circled?: boolean;
  bar?: number;
  keepNameCase?: boolean;
  keepValueCase?: boolean;
}

export interface ReceiptChart {
  bars: number[];
  marked?: number;
  ticks: Record<number, string>;
}

export interface ReceiptPage {
  slide: string;
  label: string;
  hero: string;
  heroSize?: number;
  heroKeepCase?: boolean;
  heroSuffix?: string;
  estimate?: Estimate;
  caption?: string;
  rows: ReceiptRow[];
  chart?: ReceiptChart;
  note?: string;
  extra?: ReceiptRow[];
  caveats?: string[];
  stamp?: string;
  footer: string;
  coffeeRing?: boolean;
}

export interface ReceiptMeta {
  width?: number;
  includesCursor?: boolean;
  year: number;
  index: number;
  count: number;
  format: "story" | "feed";
}

export interface SummaryChoice {
  headline?: string;
  stats?: string[];
  badge?: string;
}

export interface StoryOptions {
  hideProjects: boolean;
  hideCosts: boolean;
  summary?: SummaryChoice;
}

export interface Choice { id: string; label: string }

export interface YearStory {
  pages: ReceiptPage[];
  notes?: Record<string, [string, string]>;
  caption: string;
  includesCursor: boolean;
  choices: { headlines: Choice[]; stats: Choice[]; badges: Choice[] };
  selection: SummaryChoice;
}
