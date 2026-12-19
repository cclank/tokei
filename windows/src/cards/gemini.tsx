// Gemini / Antigravity 卡片（PanelView.geminiBlock）。
// 本地 token 来自 Gemini CLI（usage.gemini）；Antigravity 的套餐额度（usage.antigravity，
// ProviderQuotaStat）独立于所选区间的本地用量。
import { Fragment, memo } from "react";
import * as Fmt from "../lib/fmt";
import { usePrefsVersion } from "../lib/prefs";
import { L } from "../lib/i18n";
import { getRange, modelPerf, type PerfStat, type Ranges } from "../lib/types";
import { CardHead, CostHeadline, metric, MetricGrid, perfMetrics, ThinDivider, VStack, type Metric } from "../ui/kit";
import { ModelDisclosure, type ModelRow } from "../ui/models";
import { Theme } from "../ui/theme";
import { EMPTY_QUOTA, ProviderQuotaContent, type ProviderQuotaStat } from "./providerQuota";
import type { CardContext, CardSpec } from "./spec";

/** Model.swift GeminiModelStat。 */
export interface GeminiModelStat {
  name: string;
  in: number;
  out: number;
  cached: number;
  thoughts: number;
  cost: number;
  /** 输入单价 $/M */
  pin: number;
  /** 输出单价 $/M */
  pout: number;
  /** 缓存读单价 $/M；老数据没有 */
  pcr?: number | null;
}

/** Model.swift GeminiRange。 */
export interface GeminiRange {
  hit: number;
  in: number;
  out: number;
  cached: number;
  thoughts: number;
  cost: number;
  models?: GeminiModelStat[];
  sessions?: number;
  perf?: PerfStat | null;
}

export interface GeminiStat {
  ranges: Ranges<GeminiRange>;
  profiles?: { label: string | null; tokens: Partial<Record<CardContext["range"], number>> }[];
}

export const EMPTY_GEMINI_RANGE: GeminiRange = { hit: 0, in: 0, out: 0, cached: 0, thoughts: 0, cost: 0, models: [], sessions: 0 };

function geminiRange(ctx: CardContext): GeminiRange {
  const stat = ctx.usage.gemini as GeminiStat | undefined;
  return getRange(stat?.ranges, ctx.range, EMPTY_GEMINI_RANGE);
}

/** GeminiRange.totalTokens */
const geminiTotal = (r: GeminiRange) => r.in + r.out + r.cached + r.thoughts;

/** GeminiRange.hasUsage */
const geminiHasUsage = (r: GeminiRange) => (r.sessions ?? 0) > 0 || geminiTotal(r) > 0;

// The quota is shared by all token periods. A new second also refreshes
// countdowns when a parent render spans a reset boundary.
const GeminiQuotas = memo(function GeminiQuotas({quota}: {quota: ProviderQuotaStat; nowSecond: number}) {
  usePrefsVersion();
  return (quota.accounts ?? [quota]).map(account => (
    <Fragment key={account.account_id ?? "primary"}>
      {account.available && <><ThinDivider /><ProviderQuotaContent quota={account} tint={Theme.gemini} /></>}
      {account.status === "unavailable" && <span>{L("暂时无法读取")}</span>}
    </Fragment>
  ));
});

function GeminiCard({ ctx }: { ctx: CardContext }) {
  const r = geminiRange(ctx);
  const quota = (ctx.usage.antigravity as ProviderQuotaStat | undefined) ?? EMPTY_QUOTA;
  const hasUsage = geminiHasUsage(r);
  const extra: Metric[] = [
    metric("arrow.down", L("输入"), Fmt.human(r.in)),
    metric("arrow.up", L("输出"), Fmt.human(r.out)),
    metric("bolt.fill", L("缓存"), Fmt.human(r.cached)),
  ];
  if (r.thoughts > 0) extra.push(metric("brain", L("推理"), Fmt.human(r.thoughts)));
  extra.push(...perfMetrics(r.perf, true, L(
    "共 %@ 个有效请求。回复与思考 token 合计 ÷ 流式时长合计。流式时长从首个 token 到结束，包含流中的思考时间。首个 token 前的等待见 TTFT。", r.perf?.n ?? 0,
  )));
  // 与 Mac 相同，匹配当前时间范围里每个模型自己的计时数据。
  const models = r.models ?? [];
  const buildRows = (): ModelRow[] => models.map((m) => {
    const denom = m.cached + m.in;
    return {
      id: m.name,
      name: m.name,
      pin: m.pin,
      pout: m.pout,
      pcr: m.pcr ?? 0,
      cost: m.cost,
      total: m.in + m.out + m.cached + m.thoughts,
      hit: denom > 0 ? (m.cached / denom) * 100 : 0,
      tokIn: m.in,
      tokOut: m.out,
      tokCR: m.cached,
      tokCW: 0,
      tokReason: m.thoughts,
      perf: modelPerf(r.perf, m.name),
      hasBreakdown: true,
    };
  });
  return (
    <VStack>
      <CardHead title="Gemini / Antigravity" tint={Theme.gemini} sessions={r.sessions ?? 0} />
      {hasUsage && <CostHeadline value={Fmt.human(geminiTotal(r))} caption={L("%@ 总量", ctx.rangeLabel)} />}
      {hasUsage && <MetricGrid
        top={[metric("dollarsign.circle", L("≈成本"), Fmt.dollars(r.cost))]}
        hit={r.hit}
        extra={extra}
        tint={Theme.gemini}
      />}
      {models.length > 0 && <ModelDisclosure rows={{ count: models.length, build: buildRows }} tint={Theme.gemini} periodLabel={ctx.rangeLabel} alwaysShowCost />}
      {((ctx.usage.gemini as GeminiStat | undefined)?.profiles ?? []).map(profile => {
        const tokens = profile.tokens[ctx.range] ?? 0;
        return tokens > 0 && <div key={JSON.stringify(profile.label)}>{profile.label ?? L("未归属")} · {Fmt.human(tokens)} Token</div>;
      })}
      <GeminiQuotas quota={quota} nowSecond={Math.floor(Date.now() / 1000)} />
    </VStack>
  );
}

export const geminiCard: CardSpec = {
  id: "gemini",
  name: "Gemini",
  visibleKey: "showGemini",
  visibleDefault: true,
  tint: Theme.gemini,
  active: (ctx) => {
    const quota = ctx.usage.antigravity as ProviderQuotaStat | undefined;
    return geminiHasUsage(geminiRange(ctx)) || Boolean(quota?.available || quota?.status);
  },
  render: (ctx) => <GeminiCard ctx={ctx} />,
};
