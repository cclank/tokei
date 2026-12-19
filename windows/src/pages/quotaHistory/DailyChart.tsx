// 长跨度（1月 / 1年）下画每日真实 token 消耗的堆叠柱状图（Mac 版 QuotaDailyChart）：
// 额度百分比快照只保留 7 天，月 / 年区间没有曲线可画。
import { useMemo, useState, type MouseEvent } from "react";
import * as Fmt from "../../lib/fmt";
import { L } from "../../lib/i18n";
import { fs, rgba, T, Theme } from "../../ui/theme";
import {
  axisDate,
  CHART_HEIGHT,
  ChartLegend,
  dayKey,
  GRID_X,
  GRID_Y,
  HoverBubble,
  HoverRow,
  LEGEND_GAP,
  legendHeight,
  MONO,
  monoWidth,
  niceTicks,
  useElementWidth,
} from "./chartKit";
import { dailyTotal, type QuotaDailyPoint } from "./detail";

const BUBBLE_WIDTH = 150;

const TOOLS = [
  { name: "Claude Code", color: rgba(Theme.claude), value: (p: QuotaDailyPoint) => p.c },
  { name: "Codex", color: rgba(Theme.codex), value: (p: QuotaDailyPoint) => p.x },
  { name: "Grok", color: rgba(Theme.grok), value: (p: QuotaDailyPoint) => p.g },
];

/** "2026-10-09" → 本地零点的 Date。 */
function parseDay(key: string): Date | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(key);
  if (!match) return null;
  const day = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
  return dayKey(day) === key ? day : null;
}

/** 两个本地零点之间差几天（夏令时那天不是整 24 小时，取整）。 */
const daysBetween = (a: Date, b: Date) => Math.round((b.getTime() - a.getTime()) / 86_400_000);

export function QuotaDailyChart({ points }: { points: QuotaDailyPoint[] }) {
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const { firstDay, dayCount, bars, bySlot, maximum } = useMemo(() => {
    const days = points
      .map((point) => ({ point, day: parseDay(point.d) }))
      .filter((item): item is { point: QuotaDailyPoint; day: Date } => item.day !== null);
    const firstDay = days.reduce((min, item) => item.day < min ? item.day : min, days[0]?.day ?? new Date());
    const bars = days.map(({ point, day }) => ({ point, index: daysBetween(firstDay, day) }));
    const bySlot = new Map<number, QuotaDailyPoint>();
    let dayCount = 1;
    let maximum = 0;
    for (const { index, point } of bars) {
      if (!bySlot.has(index)) bySlot.set(index, point);
      dayCount = Math.max(dayCount, index + 1);
      maximum = Math.max(maximum, dailyTotal(point));
    }
    return { firstDay, dayCount, bars, bySlot, maximum };
  }, [points]);
  const dayAt = (index: number) => new Date(firstDay.getFullYear(), firstDay.getMonth(), firstDay.getDate() + index);

  const axisFont = fs(8.5);
  const yTicks = niceTicks(maximum);
  const yMax = yTicks[yTicks.length - 1] || 1;
  const yLabelWidth = Math.max(...yTicks.map((value) => monoWidth(Fmt.human(value), axisFont)));
  const plotTop = legendHeight() + LEGEND_GAP;
  const plotBottom = CHART_HEIGHT - Math.ceil(axisFont * 1.3) - 6;
  const plotLeft = Math.ceil(yLabelWidth) + 6;
  const plotRight = Math.max(plotLeft + 1, width - 1);
  const plotWidth = plotRight - plotLeft;
  const plotHeight = plotBottom - plotTop;
  const slot = plotWidth / dayCount;
  const barWidth = Math.min(slot, Math.max(1, slot * 0.8));
  const yOf = (tokens: number) => plotTop + (1 - tokens / yMax) * plotHeight;

  // Sparse ledgers can span a year with only a handful of active days.
  const maxTicks = Math.max(1, Math.min(9, Math.floor(plotWidth / (monoWidth("00-00", axisFont) + 8))));
  const stride = Math.ceil(dayCount / maxTicks);
  const xTicks: number[] = [];
  for (let index = 0; index < dayCount; index += stride) xTicks.push(index);

  // One filled path per tool keeps the number of SVG nodes independent of the range.
  const paths = TOOLS.map(() => "");
  if (width > 0) {
    for (const { point, index } of bars) {
      const x = (plotLeft + index * slot + (slot - barWidth) / 2).toFixed(3);
      let base = 0;
      for (const [i, tool] of TOOLS.entries()) {
        const tokens = tool.value(point);
        if (tokens <= 0) continue;
        const bottom = yOf(base);
        base += tokens;
        paths[i] += `M${x},${yOf(base).toFixed(3)}h${barWidth.toFixed(3)}V${bottom.toFixed(3)}H${x}Z`;
      }
    }
  }

  return (
    <div ref={ref} style={{ position: "relative", height: CHART_HEIGHT, minWidth: 0 }}>
      <div style={{ position: "absolute", left: 0, right: 0, top: 0 }}>
        <ChartLegend items={TOOLS.map((tool) => ({ label: tool.name, color: tool.color }))} />
      </div>
      {width > 0 && (
        <svg width={width} height={CHART_HEIGHT} style={{ position: "absolute", left: 0, top: 0, overflow: "visible" }}>
          {yTicks.map((value) => (
            <g key={`y${value}`}>
              <line x1={plotLeft} x2={plotRight} y1={yOf(value)} y2={yOf(value)} stroke={GRID_Y} strokeWidth={1} />
              <text
                x={plotLeft - 5}
                y={yOf(value)}
                textAnchor="end"
                dominantBaseline="central"
                fontSize={axisFont}
                fontFamily={MONO}
                fill={T.tertiary}
              >
                {Fmt.human(value)}
              </text>
            </g>
          ))}
          {xTicks.map((index) => {
            const x = plotLeft + index * slot;
            const label = axisDate(dayAt(index).getTime() / 1000);
            const fits = x + 2 + monoWidth(label, axisFont) <= width;
            return (
              <g key={`x${index}`}>
                <line x1={x} x2={x} y1={plotTop} y2={plotBottom} stroke={GRID_X} strokeWidth={1} />
                {fits && (
                  <text x={x + 2} y={plotBottom + 4} dominantBaseline="hanging" fontSize={axisFont} fontFamily={MONO} fill={T.tertiary}>
                    {label}
                  </text>
                )}
              </g>
            );
          })}
          {paths.map((d, i) => d && <path key={TOOLS[i].name} d={d} fill={TOOLS[i].color} />)}
        </svg>
      )}
      {width > 0 && <DailyHover key={firstDay.getTime() + "/" + dayCount} bySlot={bySlot} dayCount={dayCount} width={width}
        plotLeft={plotLeft} plotWidth={plotWidth} plotTop={plotTop} plotHeight={plotHeight} />}
    </div>
  );
}

function DailyHover({ bySlot, dayCount, width, plotLeft, plotWidth, plotTop, plotHeight }: {
  bySlot: Map<number, QuotaDailyPoint>; dayCount: number; width: number;
  plotLeft: number; plotWidth: number; plotTop: number; plotHeight: number;
}) {
  const [selected, setSelected] = useState<number | null>(null);
  const hover = selected === null ? null : bySlot.get(selected);
  const onMove = (event: MouseEvent<SVGRectElement>) => {
    const rect = event.currentTarget.getBoundingClientRect();
    const index = Math.floor((event.clientX - rect.left) / rect.width * dayCount);
    setSelected(bySlot.has(index) ? index : null);
  };
  return (
    <>
      <svg width={width} height={CHART_HEIGHT} style={{ position: "absolute", left: 0, top: 0, pointerEvents: "none" }}>
        <rect x={plotLeft} y={plotTop} width={plotWidth} height={Math.max(0, plotHeight)} fill="transparent"
          pointerEvents="all" onMouseMove={onMove} onMouseLeave={() => setSelected(null)} />
      </svg>
      {hover && (
        <HoverBubble width={BUBBLE_WIDTH} left={plotLeft + 6} top={plotTop + 4}>
          <span style={{ fontSize: fs(9.5), fontWeight: 600, fontFamily: MONO, color: T.primary }}>{hover.d}</span>
          {TOOLS.map((tool) => (
            <HoverRow key={tool.name} color={tool.color} title={tool.name} value={Fmt.human(tool.value(hover))} />
          ))}
          <span style={{ fontSize: fs(8.5), fontFamily: MONO, color: T.tertiary }}>{L("合计 %@", Fmt.grouped(dailyTotal(hover)))}</span>
        </HoverBubble>
      )}
    </>
  );
}
