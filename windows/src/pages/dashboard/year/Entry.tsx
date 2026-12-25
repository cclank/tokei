import { lazy, Suspense, useEffect, useState } from "react";
import { L } from "../../../lib/i18n";
import { getPref, setPref, usePref } from "../../../lib/prefs";
import { fs } from "../../../ui/theme";
import { Icon } from "../../../ui/Icon";
import { season, selectableYears } from "./season";
import "./entry.css";

const HomeEstimate = lazy(() => import("./HomeEstimate"));

export type OpenYear = (year: number, years: number[]) => void;

const key = "wrappedStoryBannerDismissedYear";
export function acknowledgeYear(year: number) {
  const current = season();
  if (current.featured && year === current.year && getPref(key, 0) < year) setPref(key, year);
}

export function YearPicker({ year, years, choose }: { year: number; years: number[]; choose: (year: number) => void }) {
  return (
    <select className="yr-picker" aria-label={L("选择年份")} value={year} onChange={e => choose(Number(e.target.value))}>
      {years.map(value => <option key={value} value={value}>{value}</option>)}
    </select>
  );
}

export default function YearEntry({ open, known, home = false }: { open: OpenYear; known?: number[]; home?: boolean }) {
  const { year: current, featured } = season();
  const [dismissed] = usePref(key, 0);
  // Refresh the local date at midnight and on return from sleep, even if the
  // underlying usage snapshot hasn't changed. No collector or polling timer.
  const [, refresh] = useState(0);
  useEffect(() => {
    let timer: number;
    function check() {
      clearTimeout(timer);
      const now = new Date();
      timer = window.setTimeout(check, now.setHours(24, 0, 0, 0) - Date.now());
      refresh(n => n + 1);
    }
    check();
    window.addEventListener("focus", check);
    return () => { clearTimeout(timer); window.removeEventListener("focus", check); };
  }, []);
  const [picked, pick] = useState<number>();
  const years = selectableYears(known, current);
  const year = picked && years.includes(picked) ? picked : current;
  if (home && (!featured || dismissed >= current)) return null;
  const invitation = <>
    <strong>{home ? L("你的 %@ 年度小票已出", year) : L("年度回顾")}</strong>
    <span>{L("翻完年度小票，收藏三张海报")}</span>
  </>;
  return (
    <section className="yr-entry" data-home={home} style={{ fontSize: fs(12) }} aria-label={L("年度回顾")}>
      <span className="yr-ticket" aria-hidden="true"><b>{year}</b></span>
      <div className="yr-entry-copy">
        {home ? <Suspense fallback={invitation}><HomeEstimate year={year}>{invitation}</HomeEstimate></Suspense>
          : invitation}
      </div>
      <div className="yr-entry-actions">
        {!home && <YearPicker year={year} years={years} choose={pick} />}
        <button type="button" className="yr-print" aria-label={L("打印")} onClick={() => { acknowledgeYear(year); open(year, years); }}>
          {L("打印")} <Icon name="chevron.right" size={15} />
        </button>
        {home && <button type="button" className="circle-button" aria-label={L("关闭")}
          title={L("本年度不再提醒，仍可在数据面板查看")} onClick={() => acknowledgeYear(current)}>
          <Icon name="xmark" size={15} />
        </button>}
      </div>
    </section>
  );
}
