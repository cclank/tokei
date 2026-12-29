// 额度曲线页（Mac 版 QuotaHistoryView，按已提交的版本移植）：
// 周额度周期 → 额度轨迹（剩余额度阶梯线 / 长跨度每日 token 柱状图）→ 每天用了多少额度 → 最近额度变化 → 模型活动标记。
import { useEffect, useMemo, useRef, useState } from "react";
import { L } from "../lib/i18n";
import { usePrefsVersion } from "../lib/prefs";
import type { ProviderQuotaStat } from "../cards/providerQuota";
import { accountHistory, historyAccountID, historyAccountIDs, useQuotaHistory } from "../lib/quotaHistory";
import { useUsageStore } from "../lib/store";
import { Card, HStack, VStack } from "../ui/kit";
import { fs, T } from "../ui/theme";
import { dayKey, MiniSegmented } from "./quotaHistory/chartKit";
import { CycleSection } from "./quotaHistory/CycleSection";
import {
  ActivitySection,
  ChangesSection,
  DailyConsumptionSection,
  DailyTokensSection,
  QuotaEmptyState,
  QuotaSummary,
  seriesColor,
  toolTint,
} from "./quotaHistory/curveSections";
import { loadQuotaDetail, useQuotaDetail, type QuotaDailyPoint } from "./quotaHistory/detail";
import { ANTIGRAVITY_WINDOWS, dailyConsumption, recentQuotaProjection, QUOTA_HISTORY_TOOLS, type QuotaHistoryTool } from "./quotaHistory/projection";
import { QuotaHistoryChart } from "./quotaHistory/QuotaChart";

/** 跨度（小时）。 */
type QuotaHistorySpan = 1 | 6 | 24 | 168 | 720 | 8760;

const SPANS: QuotaHistorySpan[] = [1, 6, 24, 168, 720, 8760];

function spanLabel(span: QuotaHistorySpan): string {
  switch (span) {
    case 1:
      return "1h";
    case 6:
      return "6h";
    case 24:
      return "24h";
    case 168:
      return L("1周");
    case 720:
      return L("1月");
    default:
      return L("1年");
  }
}

function axisStride(span: QuotaHistorySpan): number {
  switch (span) {
    case 1:
      return 1;
    case 6:
      return 2;
    case 24:
      return 6;
    default:
      return 24;
  }
}

/** 额度% 快照只留 7 天，再长的跨度没有曲线可画，改用账本里的每日消耗。 */
const showsDailyTokens = (span: QuotaHistorySpan) => span === 720 || span === 8760;
const spanDays = (span: QuotaHistorySpan) => Math.max(Math.floor(span / 24), 1);

const selectStyle = {
  color: T.primary, background: "transparent", border: "1px solid rgba(127,127,127,0.3)",
  borderRadius: 6, padding: "4px 7px", fontSize: fs(11), maxWidth: "100%",
};

function Controls({
  tool,
  setTool,
  span,
  setSpan,
}: {
  tool: QuotaHistoryTool;
  setTool: (tool: QuotaHistoryTool) => void;
  span: QuotaHistorySpan;
  setSpan: (span: QuotaHistorySpan) => void;
}) {
  const daily = showsDailyTokens(span);
  return (
    <HStack gap={10} style={{ flexWrap: "wrap" }}>
      <VStack gap={2} style={{ flex: "1 0 170px" }}>
        <span style={{ fontSize: fs(14), fontWeight: 700, color: T.primary, whiteSpace: "nowrap" }}>{L("额度轨迹")}</span>
        <span style={{ fontSize: fs(9.5), color: T.tertiary }}>{daily ? L("按天聚合 · 真实 token 消耗") : L("按分钟聚合 · 剩余额度")}</span>
      </VStack>
      <HStack gap={10} style={{ flexWrap: "wrap" }}>
        {!daily && (
          <select aria-label={L("额度轨迹")} value={tool} onChange={event => setTool(event.target.value as QuotaHistoryTool)} style={{ ...selectStyle, width: 136 }}>
            {QUOTA_HISTORY_TOOLS.map(value => <option key={value} value={value}>{value}</option>)}
          </select>
        )}
        <MiniSegmented width={tool === "Antigravity" ? 148 : 216} value={span} onChange={setSpan}
          options={SPANS.filter(value => tool !== "Antigravity" || !showsDailyTokens(value)).map((value) => ({ value, label: spanLabel(value) }))} />
      </HStack>
    </HStack>
  );
}

function QuotaCurveSection({ tool, span }: { tool: QuotaHistoryTool; span: QuotaHistorySpan }) {
  const allPoints = useQuotaHistory();
  const quota = useUsageStore().usage?.antigravity as ProviderQuotaStat | undefined;
  const accounts = quota?.accounts ?? [];
  const storedIDs = useMemo(() => tool === "Antigravity" ? historyAccountIDs(allPoints) : [], [allPoints, tool]);
  const ids = [...new Set([...storedIDs, ...accounts.flatMap(item => historyAccountID(item) ?? [])])].sort();
  const [selected, setSelected] = useState<string>();
  const account = selected != null && ids.includes(selected) ? selected :
    accounts.filter(item => !item.stale).flatMap(item => historyAccountID(item) ?? []).sort()[0] ?? ids.find(Boolean) ?? "";
  const points = useMemo(() => tool === "Antigravity" ? accountHistory(allPoints, account) : allPoints,
    [tool, allPoints, account]);
  const [antigravityWindow, setAntigravityWindow] = useState(ANTIGRAVITY_WINDOWS[0].title);
  const selectedWindow = tool === "Antigravity" ? antigravityWindow : undefined;
  const now = Date.now() / 1000;
  const start = now - span * 3600;
  // 点都在整分钟上，按「起点向上取整到分钟」缓存，过滤结果与按精确起点过滤一致
  const startMinute = Math.ceil(start / 60) * 60;
  const projection = recentQuotaProjection(points, startMinute, tool, selectedWindow);
  // 每天用了多少额度取本机留着的全部快照（最多 7 天），不跟着跨度走，否则选 24h 时只剩今天和半个昨天
  const daily = useMemo(() => dailyConsumption(points, tool), [points, tool]);
  const colors = Object.fromEntries(projection.windowNames.map((window) => [window, seriesColor(tool, window)]));
  return (
    <>
      <Card tint={toolTint(tool)}>
        <VStack gap={12}>
          {tool === "Antigravity" && ids.length > 1 && (
            <select aria-label="Antigravity" value={account} onChange={event => setSelected(event.target.value)} style={{ ...selectStyle, alignSelf: "flex-start" }}>
              {ids.map(id => <option key={id} value={id}>{id ? accounts.find(item => historyAccountID(item) === id)?.account ?? id.slice(0, 8) : L("未归属")}</option>)}
            </select>
          )}
          {tool === "Antigravity" && (
            <select aria-label="Antigravity" value={antigravityWindow} onChange={event => setAntigravityWindow(event.target.value)} style={{ ...selectStyle, alignSelf: "flex-start" }}>
              {ANTIGRAVITY_WINDOWS.map(window => <option key={window.id} value={window.title}>{L(window.title)}</option>)}
            </select>
          )}
          <QuotaSummary projection={projection} tool={tool} />
          {projection.lineData.length === 0 ? (
            <QuotaEmptyState tool={tool} />
          ) : (
            <QuotaHistoryChart
              projection={projection}
              start={start}
              end={now}
              span={{ axisStride: axisStride(span), axisShowsDate: span >= 168 }}
              colors={colors}
            />
          )}
        </VStack>
      </Card>
      <DailyConsumptionSection daily={daily} tool={tool} selectedWindow={selectedWindow} />
      <ChangesSection projection={projection} tool={tool} />
      {tool !== "Antigravity" && <ActivitySection projection={projection} />}
    </>
  );
}

export default function QuotaHistoryPage() {
  usePrefsVersion();
  // 每次刷新后重渲染一次，让横轴的「现在」跟着走
  const quota = useUsageStore().usage?.antigravity as ProviderQuotaStat | undefined;
  const detail = useQuotaDetail();
  const mixed = !!(quota?.mixed_since || (quota?.accounts?.length ?? 0) > 1);
  // The last on-disk cycle may still describe the previous account while refreshing.
  const visibleDetail = useMemo(() => !mixed || !detail.payload ? detail : {
    ...detail, payload: { ...detail.payload, cycles: detail.payload.cycles.filter(
      cycle => cycle.tool !== "antigravity" || !cycle.current) }
  }, [mixed, detail]);
  // An early refill may change the cycle start without moving the weekly deadline.
  const readingAt = quota?.updated;
  const lastReading = useRef(readingAt);
  useEffect(() => {
    const refreshVisible = () => {
      if (document.visibilityState === "hidden") return;
      const changed = lastReading.current !== readingAt;
      lastReading.current = readingAt;
      loadQuotaDetail(changed);
    };
    refreshVisible();
    document.addEventListener("visibilitychange", refreshVisible);
    return () => document.removeEventListener("visibilitychange", refreshVisible);
  }, [readingAt]);

  return (
    <VStack gap={13}>
      {mixed &&
        <span style={{ color: T.secondary, fontSize: fs(10) }}>{L("Antigravity 周额度按账号记录。本周期的本机 Token 无法区分账号，暂不预测。")}</span>}
      <CycleSection detail={visibleDetail} />
      <HistoryGraphs daily={detail.payload?.daily} />
    </VStack>
  );
}

function HistoryGraphs({ daily }: { daily?: QuotaDailyPoint[] }) {
  const [tool, setTool] = useState<QuotaHistoryTool>("Claude Code");
  const [span, setSpan] = useState<QuotaHistorySpan>(24);
  // 账本只存有用量的日子，按行数取后 N 条会跨出区间，必须按日期截断
  const cutoff = new Date();
  cutoff.setDate(cutoff.getDate() - (spanDays(span) - 1));
  const cutoffKey = dayKey(cutoff);
  const showDaily = showsDailyTokens(span);
  const recentDaily = useMemo(() => showDaily ? daily?.filter(point => point.d >= cutoffKey) ?? [] : [],
    [daily, cutoffKey, showDaily]);

  return (
    <>
      <Controls tool={tool} setTool={setTool} span={span} setSpan={setSpan} />
      {showDaily ? <DailyTokensSection points={recentDaily} /> : <QuotaCurveSection tool={tool} span={span} />}
      <span style={{ fontSize: fs(9.5), color: T.tertiary }}>
        {showDaily
          ? L("长跨度画的是每日真实 token 消耗，已合并所有设备的账本（CLI 清理旧日志也不缩水）；额度百分比快照只保留 7 天，画不了这么长。")
          : tool === "Antigravity"
          ? L("Antigravity 额度来自本机定时快照；不同额度窗口分别记录，缺失或过期读数会跳过。历史从开始采集后逐步积累。")
          : L(
              "额度曲线来自本机定时快照；每日用量是当天剩余额度下降之和，回满不抵扣，当天有一头没采到的标「约」；模型标记来自同一分钟内本地会话 token 增量，仅表示相关活动，不等同于官方逐模型扣费归因。",
            )}
      </span>
    </>
  );
}
