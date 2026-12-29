// 通用 token 卡片（PanelView.tokenUsageBlock）和用它的十几家工具，外加 Kimi Code。
import * as Fmt from "../lib/fmt";
import { data, L } from "../lib/i18n";
import { getRange, hasRecordedCost, tokenRange, type Ranges, type TokenModelStat, type TokenUsageRange } from "../lib/types";
import {
  CardHead,
  CostHeadline,
  EmptyHint,
  LabeledBadge,
  metric,
  MetricGrid,
  perfMetrics,
  QuotaRow,
  QuotaStateNotice,
  StaleQuotaFootnote,
  ThinDivider,
  UsageEmptyHint,
  VStack,
  type Metric,
} from "../ui/kit";
import { ModelDisclosure, tokenModelRows, UnresolvedRouteNote } from "../ui/models";
import { fs, T, Theme, type RGB } from "../ui/theme";
import { recentUsageHint } from "./shared";
import type { CardContext, CardSpec } from "./spec";

export const EMPTY_TOKEN_RANGE: TokenUsageRange = {};

export function tokenUsageMetrics(r: TokenUsageRange, inclusiveIO = false, showEmptyCacheWrite = true): Metric[] {
  const t = tokenRange(r);
  if (inclusiveIO) {
    const items = [metric("arrow.down", L("输入"), Fmt.human(t.in + t.cr + t.cw)), metric("arrow.up", L("输出"), Fmt.human(t.out + t.reason))];
    if (t.cr > 0) items.push(metric("bolt.fill", L("其中缓存读"), Fmt.human(t.cr)));
    if (t.reason > 0) items.push(metric("brain", L("其中推理"), Fmt.human(t.reason)));
    if (t.cw > 0) items.push(metric("square.stack.3d.up.fill", L("其中缓存写"), Fmt.human(t.cw)));
    return items;
  }
  const items = [
    metric("arrow.down", L("输入"), Fmt.human(t.in)),
    metric("arrow.up", L("输出"), Fmt.human(t.out)),
    metric("bolt.fill", L("缓存读"), Fmt.human(t.cr)),
  ];
  if (t.cw > 0 || showEmptyCacheWrite) items.push(metric("square.stack.3d.up.fill", L("缓存写"), Fmt.human(t.cw)));
  if (t.reason > 0) items.push(metric("brain", L("推理"), Fmt.human(t.reason)));
  return items;
}

/** 有 token、却既没有公开价也没有 Credits 的模型：不按别的模型猜价。 */
export function unpricedModels(models: TokenModelStat[]): TokenModelStat[] {
  return models.filter(
    (m) =>
      m.in + m.out + (m.cr ?? 0) + (m.cw ?? 0) + (m.reason ?? 0) > 0 && m.cost === 0 && (m.cost_cny ?? 0) === 0 && (m.credits ?? 0) === 0,
  );
}

/** 「≈成本」：用到的模型全没有公开价时写「—」，$0.00 看着像算出来的结果。 */
export function estimatedCostLabel(r: TokenUsageRange): string {
  const t = tokenRange(r);
  const used = t.models.filter((m) => m.in + m.out + (m.cr ?? 0) + (m.cw ?? 0) + (m.reason ?? 0) > 0);
  if (t.cost === 0 && (t.cost_cny ?? 0) === 0 && used.length > 0 && unpricedModels(used).length === used.length) return "—";
  return Fmt.nativeMoney(t.cost, t.cost_cny);
}

export function UnpricedModelsNote({ models }: { models: TokenModelStat[] }) {
  const unpriced = unpricedModels(models);
  if (!unpriced.length) return null;
  if (unpriced.every((m) => Fmt.unresolvedRoute(m.name))) return <UnresolvedRouteNote />;
  return (
    <span style={{ fontSize: fs(9), color: T.tertiary }}>
      {L("≈成本未计入没有公开价的模型：%@", unpriced.map((m) => data(m.name)).join(" · "))}
    </span>
  );
}

export interface TokenUsageOptions {
  inclusiveIO?: boolean;
  showsCost?: boolean;
  recordedCostOnly?: boolean;
  showsCredits?: boolean;
  showsRequests?: boolean;
  reasonIncludedInOutput?: boolean;
  outputOnly?: boolean;
}

/** 通用卡片的正文（卡头之下）：总量、指标格、未计价说明、按模型。 */
export function TokenUsageBody({
  r: raw,
  tint,
  ctx,
  inclusiveIO = false,
  showsCost = true,
  recordedCostOnly = false,
  showsCredits = false,
  showsRequests = false,
  reasonIncludedInOutput = false,
  outputOnly = false,
}: { r: TokenUsageRange; tint: RGB; ctx: CardContext } & TokenUsageOptions) {
  const r = tokenRange(raw);
  const total = outputOnly ? r.out + r.reason : r.in + r.out + r.cr + r.cw + (reasonIncludedInOutput ? 0 : r.reason);
  const requests = showsRequests && r.requests > 0 ? [metric("waveform", L("调用"), Fmt.human(r.requests))] : [];
  const credit = showsCredits && r.credits > 0 ? [metric("circle.hexagongrid.fill", outputOnly ? "Premium Requests" : "Credits", Fmt.credits(r.credits))] : [];
  return (
    <>
      <CostHeadline value={Fmt.human(total)} caption={outputOnly ? `${ctx.rangeLabel} · ${L("仅输出")}` : L("%@ 总量", ctx.rangeLabel)} />
      <MetricGrid
        top={showsCost && !outputOnly ? [recordedCostOnly
          ? metric("dollarsign.circle", L("已记录费用"), hasRecordedCost(r) ? Fmt.nativeMoney(r.cost, r.cost_cny) : "—")
          : metric("dollarsign.circle", L("≈成本"), estimatedCostLabel(raw))] : []}
        hit={outputOnly ? 0 : r.hit}
        extra={[...credit, ...requests, ...(outputOnly ? [metric("arrow.up", L("输出"), Fmt.human(r.out)), metric("brain", L("推理"), Fmt.human(r.reason))] : tokenUsageMetrics(raw, inclusiveIO)), ...perfMetrics(r.perf)]}
        tint={tint}
      />
      {showsCost && !recordedCostOnly && !outputOnly && <UnpricedModelsNote models={r.models} />}
      {outputOnly && r.models.map(m => <div key={m.model_id ?? m.name}>{data(m.name)} · {L("仅输出")}: {Fmt.human(m.out + (m.reason ?? 0))} ({L("输出")} {Fmt.human(m.out)} · {L("推理")} {Fmt.human(m.reason ?? 0)})</div>)}
      {!outputOnly && r.models.length > 0 && (
        <ModelDisclosure
          rows={tokenModelRows(r.models, { reasonIncludedInOutput, inclusiveIO, perf: r.perf })}
          tint={tint}
          periodLabel={ctx.rangeLabel}
        />
      )}
    </>
  );
}

export function TokenUsageCard({ title, r, tint, ctx, ...options }: { title: string; r: TokenUsageRange; tint: RGB; ctx: CardContext } & TokenUsageOptions) {
  const sessions = r.sessions ?? 0;
  const hasRequests = options.showsRequests && (r.requests ?? 0) > 0;
  return (
    <VStack>
      <CardHead title={title} tint={tint} sessions={sessions} />
      {sessions > 0 || hasRequests || (options.showsCredits && (r.credits ?? 0) > 0) ? <TokenUsageBody r={r} tint={tint} ctx={ctx} {...options} /> : <EmptyHint />}
    </VStack>
  );
}

interface TokenUsageCardConfig extends TokenUsageOptions {
  id: string;
  /** usage 里的键（与 id 不总一样：workbuddy-ai 对应 workbuddy_ai）。 */
  key: string;
  name: string;
  title: string;
  visibleKey: string;
  tint: RGB;
  /** CodeBuddy 只有 Credits 也算有数据。 */
  activeWhenTokensOrCredits?: boolean;
}

function rangeOf(ctx: CardContext, key: string): TokenUsageRange {
  const stat = ctx.usage[key] as { ranges?: Ranges<TokenUsageRange> } | undefined;
  return getRange(stat?.ranges, ctx.range, EMPTY_TOKEN_RANGE);
}

function tokenCard(config: TokenUsageCardConfig): CardSpec {
  return {
    id: config.id,
    name: config.name,
    visibleKey: config.visibleKey,
    visibleDefault: true,
    tint: config.tint,
    active: (ctx) => {
      const r = tokenRange(rangeOf(ctx, config.key));
      if (config.activeWhenTokensOrCredits) return r.sessions > 0 || r.in + r.out + r.cr + r.cw + r.reason > 0 || r.credits > 0;
      return r.sessions > 0 || (!!config.showsRequests && r.requests > 0);
    },
    render: (ctx) => (
      <TokenUsageCard
        title={config.title}
        r={rangeOf(ctx, config.key)}
        tint={config.tint}
        ctx={ctx}
        inclusiveIO={config.inclusiveIO}
        showsCost={config.showsCost}
        recordedCostOnly={config.recordedCostOnly}
        showsCredits={config.showsCredits}
        showsRequests={config.showsRequests}
        reasonIncludedInOutput={config.reasonIncludedInOutput}
        outputOnly={config.outputOnly}
      />
    ),
  };
}

export const zcodeCard = tokenCard({ id: "zcode", key: "zcode", name: "ZCode", title: "ZCode", visibleKey: "showZcode", tint: Theme.zcode });
export const mimocodeCard = tokenCard({
  id: "mimocode",
  key: "mimocode",
  name: "MiMoCode",
  title: "MiMoCode",
  visibleKey: "showMimoCode",
  tint: Theme.mimocode,
});
export const devecoCard = tokenCard({
  id: "deveco",
  key: "deveco",
  name: "DevEco Code",
  title: "DevEco Code",
  visibleKey: "showDevEcoCode",
  tint: Theme.deveco,
  recordedCostOnly: true,
});
export const piCard = tokenCard({ id: "pi", key: "pi", name: "Pi", title: "Pi Coding Agent", visibleKey: "showPi", tint: Theme.pi });
export const primeAgentCard = tokenCard({
  id: "prime_agent",
  key: "prime_agent",
  name: "Prime Agent",
  title: "Prime Agent",
  visibleKey: "showPrimeAgent",
  tint: Theme.primeAgent,
});
export const workbuddyCard = tokenCard({
  id: "workbuddy",
  key: "workbuddy",
  name: "WorkBuddy",
  title: "WorkBuddy",
  visibleKey: "showWorkBuddy",
  tint: Theme.workbuddy,
  showsCredits: true,
});
export const workbuddyAICard = tokenCard({
  id: "workbuddy-ai",
  key: "workbuddy_ai",
  name: "WorkBuddy Intl.",
  title: "WorkBuddy Intl.",
  visibleKey: "showWorkBuddyAI",
  tint: Theme.workbuddyAI,
  showsCredits: true,
});
export const codebuddyCard = tokenCard({
  id: "codebuddy",
  key: "codebuddy",
  name: "CodeBuddy",
  title: "CodeBuddy",
  visibleKey: "showCodeBuddy",
  tint: Theme.codebuddy,
  showsCost: false,
  showsCredits: true,
  activeWhenTokensOrCredits: true,
});
export const deepseekHarnessCard = tokenCard({
  id: "deepseek_harness",
  key: "deepseek_harness",
  name: "DeepSeek Harness",
  title: "DeepSeek Harness",
  visibleKey: "showDeepSeekHarness",
  tint: Theme.deepseekHarness,
  inclusiveIO: true,
});
export const qwencodeCard = tokenCard({
  id: "qwencode",
  key: "qwencode",
  name: "Qwen Code",
  title: "Qwen Code",
  visibleKey: "showQwenCode",
  tint: Theme.qwencode,
});
export const musecodeCard = tokenCard({
  id: "musecode",
  key: "musecode",
  name: "Muse Code",
  title: "Muse Code",
  visibleKey: "showMuseCode",
  tint: Theme.musecode,
  reasonIncludedInOutput: true,
});
export const cmdcodeCard = tokenCard({
  id: "cmdcode",
  key: "cmdcode",
  name: "Command Code",
  title: "Command Code",
  visibleKey: "showCmdCode",
  tint: Theme.cmdcode,
});

export const reasonixCard = tokenCard({
  id: "reasonix",
  key: "reasonix",
  name: "Reasonix",
  title: "Reasonix",
  visibleKey: "showReasonix",
  showsRequests: true,
  tint: Theme.reasonix,
});
export const traeCLICard = tokenCard({
  id: "trae_cli",
  key: "trae_cli",
  name: "TRAE Code CLI",
  title: "TRAE Code CLI",
  visibleKey: "showTraeCLI",
  tint: Theme.traeCLI,
});

export const copilotCard = tokenCard({
  id: "copilot",
  key: "copilot",
  name: "GitHub Copilot",
  title: "GitHub Copilot",
  visibleKey: "showCopilot",
  tint: Theme.copilot,
  showsCost: false,
  outputOnly: true,
  showsCredits: true,
  activeWhenTokensOrCredits: true,
});

// ---- Kimi Code：本地 token 统计 + 官方额度（5h 滚动窗口 + 订阅周期） ----

interface KimiCodeStat {
  ranges: Ranges<TokenUsageRange>;
  subscription_period?: string | null;
  p7?: number | null;
  r7?: number | null;
  p7_stale?: boolean | null;
  p5?: number | null;
  pw?: number | null;
  r5?: number | null;
  rw?: number | null;
  q_updated?: number | null;
  p5_stale?: boolean | null;
  pw_stale?: boolean | null;
  plan?: string | null;
}

function KimiCodeCard({ ctx }: { ctx: CardContext }) {
  const x = (ctx.usage.kimicode ?? { ranges: undefined }) as KimiCodeStat;
  const r = tokenRange(getRange(x.ranges, ctx.range, EMPTY_TOKEN_RANGE));
  const hasQuota = x.p5 != null || x.pw != null || x.p7 != null;
  const hasStale = x.p5_stale === true || x.pw_stale === true || x.p7_stale === true;
  const tint = Theme.kimicode;
  const items = tokenUsageMetrics(r, false, false);
  if (r.requests > 0) {
    items.push(metric("waveform", L("调用"), Fmt.human(r.requests)));
  }
  if (r.tool_calls > 0) items.push(metric("wrench.and.screwdriver", L("工具调用"), Fmt.human(r.tool_calls)));
  const speedHelp = r.perf ? L("按 %@ 次匹配的模型调用计算，输出 Token 总数除以解码总时长，排除首字等待和工具执行。", r.perf.n) : undefined;
  items.push(...perfMetrics(r.perf, true, speedHelp));
  const period = x.subscription_period === "month" ? L("月剩余") : x.subscription_period === "week" ? L("周剩余") : L("订阅额度剩余");
  return (
    <VStack>
      <CardHead title="Kimi Code" tint={tint} sessions={r.sessions} />
      {r.sessions > 0 ? (
        <>
          <CostHeadline value={Fmt.human(r.in + r.out + r.cr + r.cw + r.reason)} caption={L("%@ 总量", ctx.rangeLabel)} />
          <MetricGrid hit={r.hit} extra={items} tint={tint} />
          {r.models.length > 0 && <ModelDisclosure rows={tokenModelRows(r.models, { perf: r.perf })} tint={tint} periodLabel={ctx.rangeLabel} />}
        </>
      ) : hasQuota ? (
        <UsageEmptyHint
          rangeLabel={ctx.rangeLabel}
          refreshing={ctx.refreshing}
          recent={recentUsageHint(ctx, (key) => {
            const range = tokenRange(getRange(x.ranges, key, EMPTY_TOKEN_RANGE));
            return range.in + range.out + range.cr + range.cw + range.reason;
          })}
        />
      ) : (
        <EmptyHint />
      )}
      {(hasQuota || hasStale) && <ThinDivider />}
      {x.p5 != null && <QuotaRow title={L("5h 剩余")} pct={100 - x.p5} reset={x.r5} tint={tint} stale={x.p5_stale === true} />}
      {x.p7 != null && <QuotaRow title={L("周剩余")} pct={100 - x.p7} reset={x.r7} tint={tint} stale={x.p7_stale === true} />}
      {x.pw != null && <QuotaRow title={period} pct={100 - x.pw} reset={x.rw} tint={tint} stale={x.pw_stale === true} />}
      {hasStale && (
        <StaleQuotaFootnote
          updated={x.q_updated}
          help={L(
            "Tokei 只读查询额度。登录过期时，请在 Kimi Code CLI 中恢复登录。",
          )}
        />
      )}
      {x.plan && <LabeledBadge label="plan" value={x.plan.split("LEVEL_").join("")} tint={tint} />}
      {r.sessions > 0 && !hasQuota && !hasStale && (
        <>
          <ThinDivider />
          <QuotaStateNotice
            title={L("暂未获取到额度数据")}
            detail={L("桌面端用量可直接统计。查询额度需要有效的 Kimi Code CLI 登录。")}
            source={L("Kimi Code 本地登录态")}
            updated={null}
            tint={tint}
          />
        </>
      )}
    </VStack>
  );
}

export const kimicodeCard: CardSpec = {
  id: "kimicode",
  name: "Kimi Code",
  visibleKey: "showKimiCode",
  visibleDefault: true,
  tint: Theme.kimicode,
  active: ({ usage, range }) => {
    const x = (usage.kimicode ?? {}) as KimiCodeStat;
    const r = tokenRange(getRange(x.ranges, range, EMPTY_TOKEN_RANGE));
    return r.sessions > 0 || x.p5 != null || x.pw != null || x.p7 != null ||
      x.p5_stale === true || x.pw_stale === true || x.p7_stale === true;
  },
  render: (ctx) => <KimiCodeCard ctx={ctx} />,
};
