// Calendar-year calculations shared by the receipts and caption. Keep the
// thresholds in sync with WrappedStory.swift and CALCULATION.md §8.
import type { DashboardPayload, WrappedPreviousYear } from "../types";
import { L } from "../../../lib/i18n";

const toolLabels = new Map(
  Object.entries({
    claude: "Claude Code",
    codex: "Codex",
    codex_reserve: "Codex",
    gemini: "Gemini",
    antigravity: "Antigravity",
    grok: "Grok Build CLI",
    hermes: "Hermes",
    openclaw: "OpenClaw",
    opencode: "OpenCode",
    zcode: "ZCode",
    mimocode: "MiMoCode",
    deveco: "DevEco Code",
    devin: "Devin",
    minimax: "MiniMax Code",
    qwencode: "Qwen Code",
    kimicode: "Kimi Code",
    musecode: "Muse Code",
    cmdcode: "Command Code",
    reasonix: "Reasonix",
    trae_cli: "TRAE Code CLI",
    copilot: "GitHub Copilot",
    pi: "Pi",
    prime_agent: "Prime Agent",
    workbuddy: "WorkBuddy",
    workbuddy_ai: "WorkBuddy Intl.",
    codebuddy: "CodeBuddy",
    deepseek_harness: "DeepSeek Harness",
    qoder: "Qoder",
    qoder_ide: "Qoder",
    qoderwork: "QoderWork",
    qodercli: "Qoder CLI",
    qodercli_cn: "Qoder CN",
  }),
);
const toolName = (id: string) => id === "cursor" ? L("Grok Build 账号") : toolLabels.get(id) ?? id;
const suffixes = new Set([...toolLabels.values(), "Codex Reserve", "Cursor", "Grok Build"]);
const includesReasoning = new Set(["codex", "codex_reserve", "openclaw", "musecode"]);

function modelName(name: string): string {
  // Only remove a known tool suffix. Keep "(1M)" and translated placeholders.
  const match = /^(.+) \(([^)]+)\)$/.exec(name);
  return match && suffixes.has(match[2]) && !/[\u4e00-\u9fff]/.test(match[1]) ? match[1] : name;
}

export const sum = (values: number[]) => values.reduce((a, b) => a + b, 0);
export const percent = (a: number, b: number) => (b > 0 ? (a * 100) / b : 0);
const positive = (n?: number | null) => Math.max(0, n ?? 0);
const byName = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);
const peak = (values: number[]) => (Math.max(...values) > 0 ? values.indexOf(Math.max(...values)) : -1);

function rankings(payload: DashboardPayload) {
  const w = payload.wrapped;
  const byTool = new Map<string, number>();
  const byModel = new Map<string, { name: string; tokens: number; cost: number }>();
  let input = 0,
    output = 0,
    read = 0,
    write = 0;
  let partialUSD = positive(w.cost_cny) > 0;
  const addTool = (key: string, n: number) => {
    const name = toolName(key);
    if (n > 0 && key !== "grok_bot") byTool.set(name, (byTool.get(name) ?? 0) + n);
  };
  // The separate account counter and provider_models can overlap local CLI
  // rows. Neither contributes here. Older payloads may carry inline Cursor rows.
  for (const row of payload.models) {
    if (row.tool === "grok_bot") continue;
    if (positive(row.cost_cny)) partialUSD = true;
    const i = positive(row.in),
      cr = positive(row.cr),
      cw = positive(row.cw);
    const out = positive(row.out) + (includesReasoning.has(row.tool) ? 0 : positive(row.reason));
    const tokens = row.tokens ?? i + out + cr + cw;
    if (tokens <= 0) continue;
    input += i;
    output += out;
    read += cr;
    write += cw;
    addTool(row.tool, tokens);
    const name = modelName(row.name || toolName(row.tool));
    const model = byModel.get(name) ?? { name, tokens: 0, cost: 0 };
    model.tokens += tokens;
    model.cost += positive(row.cost);
    byModel.set(name, model);
  }
  // The ledger can retain tool totals after individual conversations disappear.
  if (payload.tool_tokens && Object.keys(payload.tool_tokens).length) {
    byTool.clear();
    for (const [key, tokens] of Object.entries(payload.tool_tokens)) addTool(key, tokens);
  }
  function rank(rows: { name: string; tokens: number }[]) {
    const total = sum(rows.map((r) => r.tokens));
    const items = rows
      .sort((a, b) => b.tokens - a.tokens || byName(a.name, b.name))
      .map((r) => ({ ...r, share: percent(r.tokens, Math.max(total, w.total_tokens)) }));
    return { total, items };
  }
  const tools = rank([...byTool].map(([name, tokens]) => ({ name, tokens })));
  const models = rank([...byModel.values()]);
  const modelCost = sum([...byModel.values()].map((m) => m.cost));
  const costliest =
    !partialUSD &&
    !payload.models.some((m) => m.tool !== "grok_bot" && m.cost_unverified) &&
    w.total_cost > 0 &&
    models.total === w.total_tokens &&
    Math.abs(modelCost - w.total_cost) <= 0.005 * (payload.models.length + 1)
      ? [...byModel.values()].filter((m) => m.cost > 0).sort((a, b) => b.cost - a.cost || byName(a.name, b.name))[0]
      : undefined;
  return {
    tools,
    models,
    input,
    output,
    read,
    write,
    splitTotal: input + output + read + write,
    partialUSD,
    costliest,
    includesCursor: byTool.has(toolName("cursor")),
    includesCopilot: byTool.has("GitHub Copilot"),
  };
}

export function calendar(payload: DashboardPayload, year: number) {
  const today = payload.story?.today;
  const closed = year < (today ? Number(today.slice(0, 4)) : new Date().getFullYear());
  const days = payload.daily
    .filter((day) => day.date.startsWith(year + "-") && day.date.length === 10 && positive(day.tokens))
    .map((day) => ({ date: day.date, tokens: positive(day.tokens) }))
    .sort((a, b) => b.tokens - a.tokens || byName(a.date, b.date));
  const months = Array<number>(12).fill(0);
  const weeks = Array<number>(53).fill(0);
  for (const d of days) {
    const month = Number(d.date.slice(5, 7)) - 1;
    if (month >= 0 && month < 12) months[month] += d.tokens;
    const date = Date.parse(d.date + "T00:00:00Z");
    if (Number.isFinite(date) && new Date(date).toISOString().slice(0, 10) === d.date) {
      weeks[Math.floor((date - Date.UTC(year, 0, 1)) / (7 * 86400000))] += d.tokens;
    }
  }
  // Median active day, retaining the half-token for even-length histories.
  const median = days.length < 14 ? 0 : (days[Math.floor((days.length - 1) / 2)].tokens + days[Math.floor(days.length / 2)].tokens) / 2;
  const ratio = median > 0 ? days[0].tokens / median : 0;
  const busiest = peak(months);
  const monthShare = percent(months[busiest] ?? 0, sum(months));
  const running = !closed && Number(today?.slice(5, 7)) === busiest + 1;
  const previous = payload.story?.previous_year;
  const change = previous && previous.year === year - 1 ? annualChange(previous, payload, closed) : null;
  return {
    closed,
    today,
    peaks: days.length ? days.slice(0, 3) : (payload.wrapped.peak_days?.slice(0, 3) ?? []),
    months,
    weeks,
    median,
    ratio,
    busiest,
    monthShare,
    running,
    change,
    previous,
    yearDays: new Date(year, 1, 29).getMonth() === 1 ? 366 : 365,
  };
}

function annualChange(previous: WrappedPreviousYear, payload: DashboardPayload, closed: boolean) {
  const baseline = closed ? previous.tokens : previous.tokens_to_date;
  const active = closed ? previous.active_days : previous.active_days_to_date;
  const w = payload.wrapped;
  if (!baseline || !active || !w.active_days || !previous.first_day?.startsWith(previous.year + "-01-")) return null;
  if (!closed) {
    const today = payload.story?.today;
    if (!today || today.length !== 10 || !today.startsWith(w.period + "-")) return null;
    const through = previous.year + "-" + today.slice(5).replace("02-29", "02-28");
    if (through !== previous.through || previous.first_day > through) return null;
  }
  return {
    year: previous.year,
    percent: percent(w.total_tokens - baseline, baseline),
    toDate: !closed,
    activeDays: w.active_days - active,
    through: previous.through,
  };
}

function toolEvolution(monthly: DashboardPayload["tool_months"]) {
  const months = Array.from({ length: 12 }, () => new Map<string, number>());
  let total = 0;
  for (const [key, series] of Object.entries(monthly ?? {})) {
    if (key === "grok_bot" || series.length !== 12) continue;
    const name = toolName(key);
    series.forEach((n, i) => {
      months[i].set(name, (months[i].get(name) ?? 0) + positive(n));
      total += positive(n);
    });
  }
  const leaders = months.map((month) => {
    if (percent(sum([...month.values()]), total) < 2) return null;
    const ranked = [...month].sort((a, b) => b[1] - a[1]);
    return ranked[0][1] === ranked[1]?.[1] ? null : ranked[0][0];
  });
  const changes: { month: number; from: string; to: string }[] = [];
  leaders.forEach((leader, i) => {
    const previous = leaders[i - 1];
    if (leader && previous && leader !== previous) changes.push({ month: i, from: previous, to: leader });
  });
  const known = leaders.filter((v): v is string => !!v);
  if (changes.length) return { ...changes[changes.length - 1], changes: changes.length };
  if (known.length >= 2 && new Set(known).size === 1 && leaders.lastIndexOf(known[0]) - leaders.indexOf(known[0]) + 1 === known.length) {
    return { leader: known[0], months: known.length };
  }
  return null;
}

export function insights(payload: DashboardPayload, year: number) {
  const w = payload.wrapped;
  const stats = rankings(payload);
  const dates = calendar(payload, year);
  const hours = w.hours.length === 24 ? w.hours : [];
  const weekdays = w.weekday.length === 7 ? w.weekday : [];
  const timed = sum(hours);
  const weekend = percent(sum(weekdays.slice(5)), sum(weekdays));
  const late = percent(sum(hours.slice(22)) + sum(hours.slice(0, 5)), timed);
  const early = percent(sum(hours.slice(5, 9)), timed);
  // Strongest threshold-relative signal wins. Incomplete hours cannot qualify.
  const traits = [
    ["night", timed === w.total_tokens ? late : 0, 30],
    ["early", timed === w.total_tokens ? early : 0, 12],
    ["weekend", weekend, 30],
    ["explorer", stats.models.items.length, 8],
    ["loyal", stats.tools.total >= w.total_tokens ? (stats.tools.items[0]?.share ?? 0) : 0, 80],
    ["streak", w.streak_max, 30],
  ] as const;
  const contenders = traits.filter(([, value, min]) => value >= min).sort((a, b) => b[1] / b[2] - a[1] / a[2]);
  const trait = contenders.length ? contenders[0][0] : "steady";
  const projectCount = Math.max(w.projects.length, w.project_count ?? 0);
  const projectTotal = Math.max(sum(w.projects.map((p) => p.tokens)), w.project_tokens ?? 0);
  const knownTotal = positive(w.project_tokens) > 0 || w.project_count === w.projects.length;
  const topTwo = sum(w.projects.slice(0, 2).map((p) => p.tokens));
  const focus = knownTotal && (w.projects.length >= 2 || topTwo === projectTotal) ? percent(topTwo, projectTotal) : 0;
  return {
    ...stats,
    ...dates,
    evolution: toolEvolution(payload.tool_months),
    trait,
    timed,
    early,
    late,
    weekend,
    peakHour: peak(hours),
    weekday: peak(weekdays),
    projectCount,
    projectTotal,
    knownTotal,
    focus,
    cacheShare: percent(stats.read, stats.splitTotal),
    attendance: percent(w.active_days, dates.yearDays),
  };
}
