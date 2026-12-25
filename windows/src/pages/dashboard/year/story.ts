// The preview, PNGs, caption and summary picker only receive this filtered
// presentation. No renderer needs the unredacted collector payload.
import { grouped, human } from "../../../lib/fmt";
import { currentLanguage, data, isChinese, L } from "../../../lib/i18n";
import type { DashboardPayload, WrappedAchievement } from "../types";
import { annualEstimate, coffeePrice, money, roundedUSD } from "./estimate";
import { insights, percent } from "./insights";
import type { ReceiptChart, ReceiptPage, ReceiptRow, StoryOptions, YearStory } from "./schema";

type Insights = ReturnType<typeof insights>;
type Fact = { id: string; label: string; value: string; sentence: string };

const costBadges = new Map([
  ["破千刀", "US$1K"], // l10n-ignore
  ["破万刀", "US$10K"], // l10n-ignore
  ["十万刀", "US$100K"], // l10n-ignore
]);
const pct = (n: number) => (n > 0 && n < 0.5 ? "<1%" : n >= 99.5 && n < 100 ? ">99%" : Math.round(n) + "%");
const signed = (n: number) => (n === 0 ? "0%" : (n > 0 ? "+" : "−") + pct(Math.abs(n)));
const dayCount = (n: number) => (n === 1 ? L("1 天") : L("%@ 天", n));
const hour = (index: number) => String(index).padStart(2, "0") + ":00";
const shortName = (s: string) => (s.length > 22 ? s.slice(0, 14) + "…" + s.slice(-6) : s);
const row = (name: string, value: string | number, options?: Partial<ReceiptRow>): ReceiptRow => ({
  name,
  value: String(value),
  ...options,
});

function chart(values: number[], marked: number, ticks: Record<number, string>): ReceiptChart {
  return { bars: values.map((n) => n / values[marked]), marked, ticks };
}

function badgeTitle(title: string) {
  const threshold = costBadges.get(title);
  return threshold ? L("突破 %@", threshold) : data(title);
}

function badgeDetail(badge: WrappedAchievement, dollars: string) {
  if (costBadges.has(badge.title)) return "≈" + dollars;
  if (!isChinese() && badge.tokens != null && badge.tokens_template) return L(badge.tokens_template, human(badge.tokens));
  return data(badge.desc);
}

function personality(s: Insights, active: number, streak: number) {
  switch (s.trait) {
    case "night":
      return [L("夜猫子"), L("%@ 的 token 用在 22:00 到次日 05:00 之间", pct(s.late)), L("夜越深，终端越亮。")];
    case "early":
      return [L("早起鸟"), L("%@ 的 token 用在 05:00 到 09:00 之间", pct(s.early)), L("天刚亮，token 已经在跑了。")];
    case "weekend":
      return [L("周末战士"), L("%@ 的 token 用在周末", pct(s.weekend)), L("周末也没让终端闲着。")];
    case "explorer":
      return [L("模型探索家"), L("全年用过 %@ 个模型", s.models.items.length), L("货比三家，才知道谁最合手。")];
    case "loyal":
      return [L("工具死忠"), L("%@ 的 token 都交给了 %@", pct(s.tools.items[0].share), s.tools.items[0].name), L("认准了就不换。")];
    case "streak":
      return [L("马拉松选手"), L("最长连续 %@ 有用量", dayCount(streak)), L("连续用量，耐力惊人。")];
    default:
      return [L("稳健派"), L("全年 %@ 天有用量，没有哪一项特别突出", active), L("按自己的节奏来。")];
  }
}

function changeSentence(change: NonNullable<Insights["change"]>) {
  const value = pct(Math.abs(change.percent));
  if (change.percent >= 0)
    return change.toDate
      ? L("我的 token 用量比 %@ 年同期多了 %@。", change.year, value)
      : L("我的 token 用量比 %@ 年多了 %@。", change.year, value);
  return change.toDate
    ? L("我的 token 用量比 %@ 年同期少了 %@。", change.year, value)
    : L("我的 token 用量比 %@ 年少了 %@。", change.year, value);
}

// With five items show all five. Larger lists keep a final combined row.
function rankedRows(items: { name: string; tokens: number; share: number }[], model: boolean) {
  const listed = items.length === 5 ? 5 : 4;
  const rows = items.slice(0, listed);
  const rest = items.slice(listed);
  if (rest.length)
    rows.push({
      name: model ? L("另外 %@ 个", rest.length) : L("其他"),
      tokens: rest.reduce((n, v) => n + v.tokens, 0),
      share: rest.reduce((n, v) => n + v.share, 0),
    });
  const largest = Math.max(...rows.map((r) => r.share));
  return rows.map((v, i) =>
    row(model ? data(v.name) : v.name, human(v.tokens) + " " + pct(v.share), {
      bar: v.share / largest,
      bold: model && i === 0,
      keepNameCase: model && i < listed,
    }),
  );
}

function chooseSummary(facts: Fact[], lead: Fact, badges: WrappedAchievement[], choice: StoryOptions["summary"]) {
  const headline = facts.find((f) => f.id === choice?.headline) ?? lead;
  const stats: Fact[] = [];
  const wanted = Math.min(3, choice?.stats?.length ?? 3);
  const picks = Array.isArray(choice?.stats) ? choice.stats.map((id) => facts.find((f) => f.id === id)) : [];
  // Never select money as an automatic replacement.
  for (const f of [...picks, ...facts.filter((f) => f.id !== "cost")]) {
    if (stats.length >= wanted) break;
    if (f && f !== headline && !stats.includes(f)) stats.push(f);
  }
  const badge = choice?.badge === "" ? "" : ((badges.find((b) => b.title === choice?.badge) ?? badges[0])?.title ?? "");
  const choices = facts.map((f) => ({ id: f.id, label: f.label + " · " + f.value }));
  return {
    headline,
    stats,
    badge,
    selection: { headline: headline.id, stats: stats.map((f) => f.id), badge },
    choices: {
      headlines: choices,
      stats: choices.filter((c) => c.id !== headline.id),
      badges: badges.map((b) => ({ id: b.title, label: badgeTitle(b.title) })),
    },
  };
}

// Match the first reliable lead in the same order as the macOS receipt.
// Pick its remark at the same time so a fallback never explains a different metric.
function opening(s: Insights, total: number, facts: Fact[], typical: string) {
  const use = (id: string, note: string) => ({ lead: facts.find((f) => f.id === id)!, note });
  if (s.change && Math.abs(s.change.percent) >= 25) {
    return use("yearChange", s.change.percent >= 0 ? L("去年的你，大概想不到。") : L("少而精，也是一种进步。"));
  }
  if (s.ratio >= 3) return use("dayRatio", L("平日一天大约 %@ token，那天显然不平常。", typical));
  if (s.monthShare >= 25 && s.months.filter((n) => n > 0).length >= 3) return use("busiestMonth", L("那个月到底在赶什么？"));
  if (s.splitTotal === total && s.cacheShare >= 60) return use("cacheReuse", L("能复用的，绝不重算。"));
  if (s.projectCount >= 2 && s.focus >= 75) return use("projectFocus", L("心思都花在了刀刃上。"));
  const rate = pct(s.attendance);
  if (s.attendance >= 75) return use("tokens", L("出勤率 %@，比健身房会员卡勤快多了。", rate));
  if (s.attendance >= 40) return use("tokens", L("出勤率 %@，细水长流。", rate));
  return use("tokens", L("出勤率 %@，贵精不贵多。", rate));
}

export function buildStory(payload: DashboardPayload, year: number, options: StoryOptions): YearStory {
  const w = payload.wrapped;
  const total = w.total_tokens;
  const pages: ReceiptPage[] = [];
  if (w.period !== String(year) || !(total > 0)) {
    return { pages, caption: "", includesCursor: false, choices: { headlines: [], stats: [], badges: [] }, selection: {} };
  }
  const s = insights(payload, year);
  const { tools, models, peaks, busiest, change, previous, splitTotal, cacheShare } = s;
  const hasRhythm = s.peakHour >= 0 || s.trait !== "steady";
  const [trait, traitStat, remark] = personality(s, w.active_days, w.streak_max);
  const showUSD = !options.hideCosts && w.total_cost > 0;
  const compareCosts = showUSD && !s.partialUSD;
  const badges = w.achievements.filter((a) => compareCosts || !costBadges.has(a.title));
  const categories = options.hideCosts || s.partialUSD ? 12 : 13;
  const costLabel = s.partialUSD ? L("API 估算小计（部分）") : L("API 估算合计");
  const dollars = money(w.total_cost);

  const locale = currentLanguage();
  const days = new Intl.DateTimeFormat(locale, { month: "short", day: "numeric", timeZone: "UTC" });
  const months = new Intl.DateTimeFormat(locale, { month: "long", timeZone: "UTC" });
  const day = (iso: string) => (Number.isFinite(Date.parse(iso)) ? days.format(new Date(iso)) : iso);
  const month = (index: number) => months.format(Date.UTC(year, index, 1));
  const typical = s.median < 1000 && !Number.isInteger(s.median) ? s.median.toFixed(1) : human(Math.round(s.median));
  const comparison = change ? L(change.toDate ? "对比 %@ 年同期" : "对比 %@ 年", change.year) : "";
  const title = L("我的 %@ 年度回顾", year);
  const coverage = (n: number) => (n < total ? [L("明细覆盖 %@ 的 token", pct(percent(n, total)))] : []);

  const facts: Fact[] = [];
  const add = (id: string, label: string, value: string, sentence: string) => facts.push({ id, label, value, sentence });
  add("tokens", L("token 总量"), human(total), L("我在 %@ 年用了 %@ token。", year, human(total)));
  if (w.active_days) add("activeDays", L("活跃天数"), String(w.active_days), L("这一年我有 %@ 天在用 AI 写代码。", w.active_days));
  if (hasRhythm) add("personality", L("编程人格"), trait, L("我的编程人格是「%@」。", trait));
  if (tools.total === total) {
    const name = tools.items[0].name;
    add("topTool", L("年度最常用工具"), name, L("我最常用的工具是 %@。", name));
  }
  if (busiest >= 0) {
    const name = s.running ? L("%@（本月至今）", month(busiest)) : month(busiest);
    add("busiestMonth", L("最忙的月份"), name, L("%@ 是我最忙的月份，占全年的 %@。", name, pct(s.monthShare)));
  }
  if (s.ratio > 0) {
    const times = s.ratio >= 100 ? grouped(s.ratio) : s.ratio.toFixed(1);
    add("dayRatio", L("最猛的一天"), times + "×", L("%@ 那天，我的 token 用量是平日的 %@。", day(peaks[0].date), L("%@×", times)));
  }
  if (splitTotal === total && cacheShare > 0)
    add("cacheReuse", L("缓存复用"), pct(cacheShare), L("我的 token 有 %@ 是缓存复用。", pct(cacheShare)));
  if (w.streak_max >= 2) add("streak", L("最长连续"), dayCount(w.streak_max), L("我最长连续用了 %@。", dayCount(w.streak_max)));
  if (change?.percent) add("yearChange", comparison, signed(change.percent), changeSentence(change));
  if (models.total >= total) {
    const name = data(models.items[0].name);
    add("topModel", L("本命模型"), name, L("我用得最多的模型是 %@。", name));
  }
  if (s.focus > 0) {
    if (s.projectCount === 1) add("projectFocus", L("项目专注度"), pct(s.focus), L("我的项目 token 全在一个项目里。"));
    else add("projectFocus", L("前两个项目占比"), pct(s.focus), L("我的前两个项目占了全部项目 token 的 %@。", pct(s.focus)));
  }
  if (splitTotal === total && s.output > 0)
    add("output", L("输出 token"), human(s.output), L("AI 为我生成了 %@ 输出 token。", human(s.output)));
  if (s.timed === total && s.peakHour >= 0) add("peakHour", L("高峰时段"), hour(s.peakHour), L("我的用量高峰在 %@。", hour(s.peakHour)));
  if (showUSD)
    add(
      "cost",
      costLabel,
      dollars,
      s.partialUSD ? L("按 API 价格估算，有美元记录的部分约 %@。", dollars) : L("按 API 价格估算约 %@。", dollars),
    );

  const { lead, note } = opening(s, total, facts, typical);
  const peakWeek = Math.max(...s.weeks);
  const end = !s.closed && s.today ? s.today.slice(5).replace("-", "/") : "12/31";
  pages.push({
    slide: "cover",
    label: title,
    hero: human(total),
    heroSize: 66,
    heroSuffix: "TOKENS",
    estimate: options.hideCosts ? undefined : annualEstimate(w.total_cost, s.partialUSD, true),
    caption: lead.id === "tokens" ? undefined : lead.sentence,
    chart: s.weeks.reduce((a, b) => a + b, 0) === total ? {
      bars: s.weeks.map(value => value / peakWeek),
      marked: s.weeks.indexOf(peakWeek),
      ticks: { 1: "01", 13: "04", 26: "07", 39: "10", 51: "12" },
    } : undefined,
    note,
    rows: [
      row(L("期间"), "01/01 – " + end),
      row(L("活跃天数"), w.active_days + " / " + s.yearDays),
      row(L("token 总量"), grouped(total), { bold: true }),
      ...(payload.cursor_account_tokens && !s.includesCursor
        ? [row(L("Grok Build 账号（另计）"), grouped(payload.cursor_account_tokens))] : []),
      ...(tools.items.length ? [row(L("工具"), tools.items.length)] : []),
    ],
    stamp: L(s.closed ? "年度结清" : "仍在计数"),
    footer: L("感谢你的每一次提交"),
  });

  const tokens: ReceiptPage = {
    slide: "tokens",
    label: L(s.output > 0 ? "AI 为你生成的输出" : "今年烧掉的 token"),
    hero: human(s.output || total),
    caption: s.output ? L("输出 token，推理只算一次") : undefined,
    rows: s.output ? [row(L("token 总量"), human(total), { bold: true })] : [],
    footer: L("TOKEN 售出，概不退换"),
  };
  if (splitTotal > 0 && !(s.includesCopilot && tools.items.length === 1)) {
    const out = percent(s.output, splitTotal);
    tokens.rows.push(
      row(L("缓存读取"), pct(cacheShare), { circled: cacheShare >= 50 }),
      row(L("输入"), pct(percent(s.input, splitTotal))),
      row(L("输出"), pct(out)),
      row(L("缓存写入"), pct(percent(s.write, splitTotal))),
    );
    if (splitTotal === total) {
      if (cacheShare >= 50) tokens.note = L("%@ 是缓存复用，很环保。", pct(cacheShare));
      else if (out > 0 && out <= 5) tokens.note = L("每写 1 个 token，要先读 %@ 个。", grouped((100 - out) / out));
    }
  }
  tokens.caveats = coverage(splitTotal);
  if (showUSD) {
    tokens.extra = [row(costLabel, dollars, { bold: true })];
    if (s.partialUSD) tokens.caveats.push(L("部分费用没有美元记录，未计入"));
    tokens.caveats.push(L("按 API 价格估算"));
  } else if (!options.hideCosts && s.partialUSD) tokens.extra = [row(L("费用"), L("暂无美元数据"))];
  const words = Math.floor(s.output * 0.6),
    copies = Math.round(words / 587287);
  if (copies) tokens.caveats.push(L("≈ %@ 字，约 %@ 部《战争与和平》", human(words), grouped(copies)));
  const coffees = compareCosts ? Math.round(roundedUSD(w.total_cost) / coffeePrice) : 0;
  if (Number.isSafeInteger(coffees) && coffees >= 10) {
    tokens.coffeeRing = true;
    tokens.caveats.push(L("≈ %@ 杯咖啡", grouped(coffees)));
  }
  pages.push(tokens);

  if (tools.items.length) {
    const top = tools.items[0],
      count = tools.items.length;
    const item: ReceiptPage = {
      slide: "tools",
      label: L("年度最常用工具"),
      hero: top.name,
      heroSize: 42,
      rows: rankedRows(tools.items, false),
      extra: [row(L("工具"), count)],
      caveats: coverage(tools.total),
      footer: L("忠诚本身就是回报"),
    };
    const e = s.evolution;
    if (e && "changes" in e) {
      item.note = L("%@起，%@ 超过了 %@。", month(e.month), e.to, e.from);
      item.extra?.push(row(L("领先工具更替"), e.changes));
    } else if (e?.leader) item.note = L("%@ 连续 %@ 个月领跑。", e.leader, e.months);
    else if (tools.total >= total) {
      if (count === 1) item.note = L("从一而终，别无二心。");
      else if (top.share < 50) item.note = L("%@ 个工具雨露均沾，谁也不得罪。", count);
      else if (count >= 3) item.note = L("试了 %@ 个工具，真爱只有一个。", count);
      else item.note = L("嘴上说都试试，心里只有它。");
    }
    if (s.includesCursor) item.caveats?.unshift(L("Grok Build 按账号统计，跨设备只计一次"));
    pages.push(item);
  }

  if (models.items.length) {
    const top = models.items[0],
      count = models.items.length;
    const item: ReceiptPage = {
      slide: "models",
      label: L(models.total < total ? "模型" : "本命模型"),
      hero: data(top.name),
      heroSize: 56,
      heroKeepCase: true,
      rows: rankedRows(models.items, true),
      extra: [],
      caveats: coverage(models.total),
      footer: L("模型偶有幻觉，恕不负责"),
    };
    const costly = compareCosts && s.costliest;
    if (models.total >= total) {
      if (count === 1) item.note = L("全年只用一个模型，够专一。");
      else if (costly && costly.name !== top.name) {
        item.note = L("%@ 用得不算最多，账单却最高。品味不便宜。", shortName(data(costly.name)));
      } else if (top.share >= 70) {
        item.note = L("%@ 包办了 %@，其他模型都在坐冷板凳。", shortName(data(top.name)), pct(top.share));
      } else if (count >= 8) item.note = L("换过 %@ 个模型，还在找对的那个？", count);
      else item.note = L("%@ 领跑，但你没把鸡蛋放在一个篮子里。", shortName(data(top.name)));
    }
    if (costly) {
      item.extra?.push(row(data(costly.name), money(costly.cost), { bold: true, circled: true, keepNameCase: true }));
      item.caveats?.push(L("账单最高") + " · " + L("按 API 价格估算"));
    }
    item.extra?.push(row(L("模型数"), count));
    pages.push(item);
  }

  if (hasRhythm) {
    const item: ReceiptPage = {
      slide: "rhythm",
      label: L("编程人格"),
      hero: trait,
      heroSize: 56,
      caption: traitStat,
      note: remark,
      rows: [],
      footer: L("看来是 24 小时营业"),
    };
    if (s.peakHour >= 0) {
      item.chart = chart(w.hours, s.peakHour, { 0: "00", 6: "06", 12: "12", 18: "18", 23: "23" });
      item.rows.push(row(L("高峰时段"), hour(s.peakHour), { bold: true }));
      if (s.timed < total) item.caveats = [L("有时段记录的 token 占 %@", pct(percent(s.timed, total)))];
    }
    if (s.weekday >= 0) {
      const weekdays = [L("周一"), L("周二"), L("周三"), L("周四"), L("周五"), L("周六"), L("周日")];
      item.rows.push(row(L("最忙的星期"), weekdays[s.weekday]), row(L("周末占比"), pct(s.weekend)));
    }
    if (s.peakHour >= 0) item.rows.push(row(L("深夜占比"), pct(s.late)));
    pages.push(item);
  }

  if (peaks.length) {
    const peak = facts.find((f) => f.id === "dayRatio");
    const biggest = day(peaks[0].date);
    const item: ReceiptPage = {
      slide: "days",
      label: L("最猛的一天"),
      hero: peak?.value ?? biggest,
      caption: peak?.sentence,
      rows: peaks.map((v, i) => row(i + 1 + ". " + day(v.date), human(v.tokens), { bold: i === 0 })),
      extra: [row(L("最长连续"), dayCount(w.streak_max), { circled: w.streak_max >= 7 })],
      note: L("不管 %@ 那天上线了什么，希望它没出事。", biggest),
      footer: L("记得喝水"),
    };
    if (s.median > 0) item.rows.push(row(L("平日的一天"), typical));
    else if (w.active_days < 14) item.caveats = [L("有用量的日子不足 %@ 天，暂不与平日比较", 14)];
    if (!s.closed && w.streak_cur > 0) item.extra?.push(row(L("当前连续"), dayCount(w.streak_cur)));
    pages.push(item);
  }

  if (busiest >= 0) {
    const item: ReceiptPage = {
      slide: "months",
      label: L("最忙的月份"),
      hero: month(busiest),
      heroSize: 80,
      rows: [],
      caption: L(s.running ? "%@ token，占全年的 %@（本月至今）" : "%@ token，占全年的 %@", human(s.months[busiest]), pct(s.monthShare)),
      chart: chart(s.months, busiest, { 0: "1", 2: "3", 5: "6", 8: "9", 11: "12" }),
      note: L("那个月到底在赶什么？"),
      footer: L("月结清单，概不赊账"),
    };
    if (change) {
      item.rows.push(
        row(comparison, signed(change.percent), { bold: true, circled: true }),
        row(L("活跃天数变化"), (change.activeDays >= 0 ? "+" : "−") + Math.abs(change.activeDays)),
      );
      if (change.toDate && change.through) item.caveats = [L("与去年同期比较，截至 %@", day(change.through))];
    } else if (previous?.year === year - 1) {
      if (previous.first_day && !previous.first_day.startsWith(previous.year + "-01-")) {
        item.caveats = [L("%@ 年的记录从 %@ 开始", previous.year, day(previous.first_day))];
      } else if (!previous.tokens && !previous.tokens_to_date) {
        item.caveats = [L("没有可比较的 %@ 年用量", previous.year)];
      }
    }
    pages.push(item);
  }

  if (w.projects.length && s.projectTotal > 0) {
    const listed = w.projects.slice(0, s.projectCount === 5 ? 5 : 4);
    const value = (n: number) => (s.knownTotal ? human(n) + " " + pct(percent(n, s.projectTotal)) : human(n));
    const rows = listed.map((project, i) =>
      row(options.hideProjects ? L("匿名项目 %@", String.fromCharCode(65 + i)) : project.name, value(project.tokens), {
        bold: i === 0,
        keepNameCase: !options.hideProjects,
      }),
    );
    const rest = s.projectTotal - listed.reduce((n, v) => n + v.tokens, 0);
    if (rest > 0 && s.projectCount > listed.length) rows.push(row(L("另外 %@ 个", s.projectCount - listed.length), value(rest)));
    const share = percent(listed[0].tokens, s.projectTotal);
    const item: ReceiptPage = {
      slide: "projects",
      label: L("项目专注度"),
      hero: s.focus ? pct(s.focus) : human(s.projectTotal),
      caption: !s.focus ? L("已列出的项目 token") : s.projectCount === 1 ? L("项目 token 全在一个项目里") : L("前两个项目占全部项目 token"),
      rows,
      extra: [row(L("项目数"), s.projectCount)],
      note: options.hideProjects
        ? L("项目名已隐藏，你自己心里有数。")
        : s.knownTotal && share >= 50
          ? L("%@ 占了 %@，绝对主角。", shortName(rows[0].name), pct(share))
          : s.projectCount >= 10
            ? L("碰过 %@ 个项目，都写完了吗？", s.projectCount)
            : L("%@ 是今年的心头好。", shortName(rows[0].name)),
      caveats: w.project_tokens != null ? coverage(w.project_tokens) : [],
      footer: L("项目按现状售出，含 bug"),
    };
    if (w.max_projs_day > 0) item.extra?.push(row(L("单日最多项目"), w.max_projs_day));
    pages.push(item);
  }

  if (badges.length) {
    pages.push({
      slide: "achievements",
      label: L("积分卡"),
      hero: String(badges.length),
      heroSuffix: "/ " + categories,
      caption: L("已解锁成就"),
      rows: badges.map((a) => row("✓  " + badgeTitle(a.title), badgeDetail(a, dollars), { bold: true })),
      caveats: badges.some((a) => costBadges.has(a.title)) ? [L("按 API 价格估算")] : [],
      note:
        badges.length === categories
          ? L("全部成就解锁，集齐了！")
          : badges.length >= 5
            ? L("解锁 %@ 个，快成收藏家了。", badges.length)
            : L("解锁 %@ 个，明年继续。", badges.length),
      stamp: badges.length >= 5 && badges.length <= 10 ? L("VIP 会员") : undefined,
      footer: L("积分不可兑换现金"),
    });
  }

  const { headline, stats, badge, choices, selection } = chooseSummary(facts, lead, badges, options.summary);
  const keepCase = headline.id === "topModel" || headline.id === "topTool";
  const showsCost = [headline, ...stats].some((f) => f.id === "cost") || costBadges.has(badge);
  pages.push({
    slide: "summary",
    label: title,
    hero: headline.value,
    heroKeepCase: keepCase,
    heroSize: 80,
    caption: keepCase ? headline.label : headline.sentence,
    rows: stats.map((f) => row(f.label, f.value, { bold: true, keepValueCase: f.id === "topModel" })),
    stamp: badge ? badgeTitle(badge) : L("以 token 付讫"),
    note: s.closed ? L("好年。%@ 再来一张？", year + 1) : L("这一年还没结束，小票还会变长。"),
    caveats: showsCost ? [L("按 API 价格估算")] : [],
    footer: L("请保留此小票，绩效考核时出示"),
  });
  if (s.includesCopilot) {
    for (const item of pages) (item.caveats ??= []).unshift("GitHub Copilot · " + L("仅输出"));
  }
  const caption = [
    L("我的 %@ 年 AI 编程小票，由 Tokei 打印。", year),
    headline.sentence,
    stats.map((f) => L("%@：%@", f.label, f.value)).join(" · "),
    "#TokeiWrapped",
  ]
    .filter(Boolean)
    .join("\n");
  // Margin notes are never part of the outgoing picture. Only aggregate
  // numbers from this same, privacy-filtered year can appear in the margin.
  const notes: Record<string, [string, string]> = {};
  const known = (n: number, complete: boolean) => (complete ? "" : "≥") + n;
  if (w.active_days > 0) notes.cover = [dayCount(w.active_days), L("有 AI 相伴的日子")];
  if (splitTotal === total) notes.tokens = [pct(cacheShare), L("缓存读取占总量")];
  if (tools.items.length) notes.tools = [known(tools.items.length, tools.total === total), L("一路用过的工具")];
  if (models.items.length) notes.models = [known(models.items.length, models.total === total), L("与你对话过的模型")];
  if (s.peakHour >= 0) {
    notes.rhythm = [hour(s.peakHour), L("用量最高的一小时")];
    notes.vinyl = [hour(s.peakHour), human(w.hours[s.peakHour]) + " Tokens"];
  }
  if (peaks[0]?.date.startsWith(year + "-") && peaks[0].tokens > 0) {
    const stamp = peaks[0].date.slice(5).replace("-", ".");
    notes.days = [stamp, L("全年单日用量最高")];
    notes.peak = [stamp, human(peaks[0].tokens) + " Tokens"];
  }
  if (busiest >= 0) {
    notes.months = [month(busiest), L("最忙的月份")];
    notes.tide = [month(busiest), human(s.months[busiest]) + " Tokens"];
  }
  if (s.projectCount) notes.projects = [known(s.projectCount, w.project_count != null), L("灵感落脚的项目")];
  if (badges.length) notes.achievements = [String(badges.length), L("这一年收集的成就")];
  if (w.streak_max > 0) notes.summary = [dayCount(w.streak_max), L("最长的一段连续记录")];
  return { pages, caption, choices, selection, includesCursor: s.includesCursor, notes };
}
