// 「一个额度周期用了多少」：当前周期 + 过去几个周期（Mac 版 QuotaHistoryView 的 cycleSection）。
import { useState } from "react";
import { ChevronDown, ChevronUp } from "lucide-react";
import * as Fmt from "../../lib/fmt";
import { data, L } from "../../lib/i18n";
import { Card, HStack, Spacer, VStack } from "../../ui/kit";
import { fs, rgba, T, Theme, type RGB } from "../../ui/theme";
import { MONO, oneLine, ROUNDED, WidestOf } from "./chartKit";
import { ANTIGRAVITY_WINDOWS } from "./projection";
import { cycleCostLabel, cycleDurationDays, deviceBreakdown, projectedCost, projectedTotal, type QuotaCycle, type QuotaDetailSnapshot } from "../../lib/quotaDetail";

const COLLAPSED_CYCLE_LIMIT = 8;
/** 有周期数据的工具按固定顺序排，免得刷新一次卡片就换个位置。 */
const CYCLE_TOOL_ORDER = ["antigravity", "claude", "codex", "grok"];

export function cycleName(tool: string): string {
  switch (tool) {
    case "antigravity": return "Antigravity";
    case "claude":
      return "Claude Code";
    case "grok":
      return "Grok";
    default:
      return "Codex";
  }
}

export function cycleTint(tool: string): RGB {
  switch (tool) {
    case "antigravity": return Theme.gemini;
    case "claude":
      return Theme.claude;
    case "grok":
      return Theme.grok;
    default:
      return Theme.codex;
  }
}

function missingHint(tool: string): string {
  switch (tool) {
    case "claude":
      return L("Claude Code 还没有周额度卡片：可打开 Claude Desktop 的 Usage 页面，") + L("或在设置的「隐私与额度」开启 Claude Code CLI 额度查询。");
    case "grok":
      return L("Grok 还没有额度卡片：登录一次 grok.com 让 Tokei 抓到额度读数。");
    default:
      return L("Codex 还没有周额度卡片：跑一次 codex 让它刷新额度读数。");
  }
}

function CyclePlaceholder({ text }: { text: string }) {
  return (
    <div style={{ height: 58, display: "grid", placeItems: "center", textAlign: "center", fontSize: fs(11), color: T.tertiary }}>{text}</div>
  );
}

function CycleProgress({ used, tint, cachedAt }: { used: number; tint: RGB; cachedAt?: number | null }) {
  const ratio = Math.min(Math.max(used, 0), 100) / 100;
  return (
    <HStack gap={8}>
      <div style={{ flex: 1, height: 7, borderRadius: 3.5, background: "rgba(255, 255, 255, 0.08)", position: "relative", overflow: "hidden" }}>
        <div style={{ position: "absolute", left: 0, top: 0, bottom: 0, width: `${ratio * 100}%`, borderRadius: 3.5, background: rgba(tint, 0.85) }} />
      </div>
      {cachedAt != null && (
        <span style={{ fontSize: fs(9), fontFamily: MONO, color: T.tertiary, whiteSpace: "nowrap" }}>
          {L("上次读到 · %@", Fmt.reset(cachedAt))}
        </span>
      )}
      <span
        style={{
          fontSize: fs(10),
          fontWeight: 600,
          fontFamily: MONO,
          color: T.secondary,
          whiteSpace: "nowrap",
          minWidth: 62,
          textAlign: "right",
          flex: "none",
        }}
      >
        {L("已用 %@%%", used.toFixed(0))}
      </span>
    </HStack>
  );
}

function CycleCard({ cycle }: { cycle: QuotaCycle }) {
  const tint = cycleTint(cycle.tool);
  const projected = projectedTotal(cycle);
  const cost = cycleCostLabel(cycle);
  const estimate = projectedCost(cycle);
  const breakdown = deviceBreakdown(cycle);
  return (
    <VStack gap={9}>
      <HStack gap={8} align="baseline">
        <span style={{ fontSize: fs(12), fontWeight: 700, color: rgba(tint), whiteSpace: "nowrap" }}>
          {cycle.tool === "antigravity" ? `Antigravity · ${data(cycle.window_title ?? "")}`
            : L(cycle.window === "month" ? "%@ 月额度" : "%@ 周额度", cycleName(cycle.tool))}
        </span>
        <Spacer />
        <span style={{ fontSize: fs(9.5), color: T.tertiary, whiteSpace: "nowrap" }}>{L("%@ 后回满", Fmt.countdown(cycle.end))}</span>
      </HStack>
      {cycle.used_pct != null
        ? <CycleProgress used={cycle.used_pct} tint={tint} cachedAt={cycle.cached_reading_at} />
        : <span style={{ fontSize: fs(9.5), color: T.tertiary }}>{L("暂未获取到额度数据")}</span>}
      <HStack gap={8} align="baseline">
        <VStack gap={2}>
          <span style={{ fontSize: fs(9.5), color: T.tertiary }}>{cycle.usage_scope === "local" ? L("本机本周期已用") : L("这个周期已经用了")}</span>
          <HStack gap={7} align="baseline">
            <span style={{ fontSize: fs(25), fontWeight: 700, fontFamily: ROUNDED, color: T.primary, whiteSpace: "nowrap" }}>
              {(cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens)}
            </span>
            <span style={{ fontSize: fs(10), color: T.tertiary }}>tokens</span>
          </HStack>
          <HStack gap={6}>
            {cost != null && <span title={L("按 API 价估算；缺少完整明细时，周期首尾按 token 占比分摊")} style={{ fontSize: fs(11), fontWeight: 600, fontFamily: MONO, color: T.secondary, whiteSpace: "nowrap" }}>≈ {cost}</span>}
            <span style={{ fontSize: fs(9.5), fontFamily: MONO, color: T.tertiary }}>{Fmt.grouped(cycle.tokens)}</span>
          </HStack>
        </VStack>
        <Spacer />
        {projected != null && (
          <VStack gap={2} style={{ alignItems: "flex-end" }}>
            <span title={L("按本周期已记录用量与额度比例折算，估算随模型组合和设备覆盖变化。")}
              style={{ fontSize: fs(9.5), color: T.tertiary, whiteSpace: "nowrap" }}>{cycle.usage_scope === "local" ? L("额度用满时本机约") : L("用满额度约")}</span>
            <span style={{ fontSize: fs(17), fontWeight: 700, fontFamily: ROUNDED, color: T.secondary, whiteSpace: "nowrap" }}>
              {Fmt.human(projected)}
            </span>
            {estimate != null && <span style={{ fontSize: fs(10), fontFamily: MONO, color: T.tertiary, whiteSpace: "nowrap" }}>≈ ${estimate.toFixed(0)}</span>}
          </VStack>
        )}
      </HStack>
      {breakdown.length > 1 && (
        <span style={{ fontSize: fs(9), fontFamily: MONO, color: T.tertiary, ...oneLine }}>
          {breakdown.map((item) => `${data(item.name)} ${Fmt.human(item.tokens)}`).join("  ·  ")}
        </span>
      )}
      {cycle.usage_scope === "local" && (
        <span style={{ fontSize: fs(9), color: T.tertiary }}>
          {cycle.inferred_refill
            ? L("额度提前回升，约从 %@ 起算本机用量。额度为账号级读数。", Fmt.reset(cycle.start))
            : L("Antigravity 的 Token 和成本来自本机会话，额度为账号级读数。")}
        </span>
      )}
    </VStack>
  );
}

function CompletedCycles({
  tool,
  cycles,
  compactTitle,
  expanded,
  onToggle,
}: {
  tool: string;
  cycles: QuotaCycle[];
  compactTitle: boolean;
  expanded: boolean;
  onToggle: () => void;
}) {
  const tint = cycleTint(tool);
  const peak = Math.max(Math.max(...cycles.map((cycle) => cycle.tokens), 1), 1);
  const uneven = cycles.some((cycle) => cycle.window !== "month" && cycleDurationDays(cycle) < 6.5);
  const visible = expanded ? cycles : cycles.slice(0, COLLAPSED_CYCLE_LIMIT);
  const hiddenCount = Math.max(0, cycles.length - COLLAPSED_CYCLE_LIMIT);
  // 按最宽的「用到100%」留列宽：译文（使用率 100%）更长，写死宽度会截断
  const usedSample = L("用到%@%%", "100");
  return (
    <VStack gap={6}>
      <span style={{ fontSize: fs(11), fontWeight: 600, color: T.secondary }}>
        {cycles[0]?.usage_scope === "local" ? L("本机过去几个周期") : compactTitle ? L("过去几个周期") : L("%@ 过去几个周期", cycleName(tool))}
      </span>
      {uneven && (
        <span style={{ fontSize: fs(9), color: T.tertiary }}>{L("额度提前回满时，周期可能不足 7 天。建议比较时长相近的周期。")}</span>
      )}
      {visible.map((cycle) => (
        <HStack key={`${cycle.tool}-${cycle.window_id ?? ""}-${cycle.start}`} gap={8}>
          <span style={{ fontSize: fs(9.5), fontFamily: MONO, color: T.tertiary, width: 92, flex: "none", whiteSpace: "nowrap" }}>
            {`${Fmt.day(cycle.start)} → ${Fmt.day(cycle.end)}`}
          </span>
          <span style={{ fontSize: fs(9.5), fontFamily: MONO, color: T.tertiary, width: 38, flex: "none", textAlign: "right", whiteSpace: "nowrap" }}>
            {L("%@天", cycleDurationDays(cycle).toFixed(1))}
          </span>
          <div style={{ flex: 1, height: 7, minWidth: 0, position: "relative" }}>
            <div
              style={{
                position: "absolute",
                left: 0,
                top: 0,
                bottom: 0,
                width: `${(cycle.tokens / peak) * 100}%`,
                borderRadius: 3.5,
                background: rgba(tint, 0.55),
              }}
            />
          </div>
          <span
            style={{
              fontSize: fs(11),
              fontWeight: 600,
              fontFamily: ROUNDED,
              color: T.secondary,
              width: 52,
              flex: "none",
              textAlign: "right",
              whiteSpace: "nowrap",
            }}
          >
            {(cycle.approx ? "≈" : "") + Fmt.human(cycle.tokens)}
          </span>
          <span style={{ fontSize: fs(9), fontFamily: MONO, color: T.tertiary, minWidth: 52, flex: "none", textAlign: "right" }}>
            <WidestOf samples={[usedSample]}>{cycle.used_pct != null ? L("用到%@%%", cycle.used_pct.toFixed(0)) : "—"}</WidestOf>
          </span>
        </HStack>
      ))}
      {hiddenCount > 0 && (
        <button
          className="plain"
          onClick={onToggle}
          style={{
            display: "flex",
            alignItems: "center",
            gap: 5,
            width: "100%",
            paddingTop: 2,
            fontSize: fs(9.5),
            fontWeight: 600,
            color: rgba(tint, 0.9),
          }}
        >
          {expanded ? <ChevronUp size={fs(9.5)} strokeWidth={2.6} /> : <ChevronDown size={fs(9.5)} strokeWidth={2.6} />}
          <span>{expanded ? L("收起更早周期") : L("查看更早的 %@ 个周期", hiddenCount)}</span>
        </button>
      )}
    </VStack>
  );
}

export function CycleSection({ detail }: { detail: QuotaDetailSnapshot }) {
  const [cycleTool, setCycleTool] = useState<string | null>(null);
  const [antigravityWindow, setAntigravityWindow] = useState(ANTIGRAVITY_WINDOWS[0].id);
  const [expanded, setExpanded] = useState<Set<string>>(() => new Set());
  const payload = detail.payload;
  const allCycles = payload?.cycles ?? [];
  const present = new Set(allCycles.map((cycle) => cycle.tool));
  const cycleTools = CYCLE_TOOL_ORDER.filter((tool) => present.has(tool));
  const visibleTools = cycleTool && cycleTools.includes(cycleTool) ? [cycleTool] : cycleTools;
  const antigravityWindows = ANTIGRAVITY_WINDOWS.filter(window => allCycles.some(cycle => cycle.tool === "antigravity" && cycle.window_id === window.id));
  const selectedAntigravityWindow = antigravityWindows.find(window => window.id === antigravityWindow)?.id ?? antigravityWindows[0]?.id;

  let subtitle = L("从上次额度回满算到下次回满");
  if (payload && payload.devices.length > 1 && cycleTool !== "antigravity") subtitle += L(" · %@ 台设备已合并", payload.devices.length);
  // 首屏是上次落盘的缓存，刷新完会自己变，标出来免得误当成实时值。
  if (detail.refreshing && payload) subtitle += L(" · 更新中");

  const toggle = (tool: string) =>
    setExpanded((current) => {
      const next = new Set(current);
      if (next.has(tool)) next.delete(tool);
      else next.add(tool);
      return next;
    });

  const group = (tool: string) => {
    const cycles = allCycles.filter(cycle => cycle.tool === tool && (tool !== "antigravity" || cycle.window_id === selectedAntigravityWindow));
    const current = cycles.find(cycle => cycle.current);
    const past = cycles.filter(cycle => !cycle.current).sort((a, b) => b.start - a.start);
    const tint = cycleTint(tool);
    const history = (compactTitle: boolean) => (
      <CompletedCycles tool={tool} cycles={past} compactTitle={compactTitle} expanded={expanded.has(tool)} onToggle={() => toggle(tool)} />
    );
    const picker = tool === "antigravity" && (
      <select aria-label="Antigravity" value={selectedAntigravityWindow} onChange={event => setAntigravityWindow(event.target.value)}
        style={{ color: T.primary, background: "transparent", border: "1px solid rgba(127,127,127,0.3)", borderRadius: 6, padding: "4px 7px", fontSize: fs(11), alignSelf: "flex-start" }}>
        {antigravityWindows.map(window => <option key={window.id} value={window.id}>{L(window.title)}</option>)}
      </select>
    );
    if (current) {
      return (
        <Card key={tool} tint={tint}>
          <VStack gap={12}>
            {picker}
            <CycleCard cycle={current} />
            {past.length > 0 && (
              <>
                <div style={{ height: 1, background: rgba(tint, 0.18), flex: "none" }} />
                {history(true)}
              </>
            )}
          </VStack>
        </Card>
      );
    }
    if (past.length) {
      return (
        <Card key={tool} tint={tint}>
          <VStack gap={12}>{picker}{history(false)}</VStack>
        </Card>
      );
    }
    return null;
  };

  return (
    <VStack gap={10}>
      <HStack gap={10} align="baseline">
        <VStack gap={2}>
          <span style={{ fontSize: fs(14), fontWeight: 700, color: T.primary }}>{L("一个额度周期用了多少")}</span>
          <span style={{ fontSize: fs(9.5), color: T.tertiary }}>{subtitle}</span>
        </VStack>
        <Spacer />
        {cycleTools.length > 1 && (
          <select aria-label={L("一个额度周期用了多少")} value={cycleTool ?? ""} onChange={event => setCycleTool(event.target.value || null)}
            style={{ width: 150, color: T.primary, background: "transparent", border: "1px solid rgba(127,127,127,0.3)", borderRadius: 6, padding: "4px 7px", fontSize: fs(11) }}>
            <option value="">{L("全部")}</option>
            {cycleTools.map(tool => <option key={tool} value={tool}>{cycleName(tool)}</option>)}
          </select>
        )}
      </HStack>
      {!payload ? (
        <Card tint={Theme.codex}>
          <CyclePlaceholder text={L("正在读取额度周期…")} />
        </Card>
      ) : visibleTools.length === 0 ? (
        <Card tint={Theme.codex}>
          <CyclePlaceholder text={L("所有订阅的额度重置时间都拿不到，定位不了周期")} />
        </Card>
      ) : (
        visibleTools.map(group)
      )}
      {cycleTool === null &&
        (payload?.missing ?? []).map((tool) => (
          <span key={tool} style={{ fontSize: fs(9), color: T.tertiary }}>
            {missingHint(tool)}
          </span>
        ))}
    </VStack>
  );
}
