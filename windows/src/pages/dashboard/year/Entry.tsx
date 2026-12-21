import { useState } from "react";
import { L } from "../../../lib/i18n";
import { usePref } from "../../../lib/prefs";
import { fs } from "../../../ui/theme";
import { Icon } from "../../../ui/Icon";
import { season, selectableYears } from "./navigation";
import "./entry.css";

export type OpenYear = (year: number, years: number[]) => void;

export function YearPicker({ year, years, choose }: { year: number; years: number[]; choose: (year: number) => void }) {
  return (
    <select className="yr-picker" aria-label={L("选择年份")} value={year} onChange={e => choose(Number(e.target.value))}>
      {years.map(value => <option key={value} value={value}>{value}</option>)}
    </select>
  );
}

export default function YearEntry({ open, known, home = false }: { open: OpenYear; known?: number[]; home?: boolean }) {
  const { year: current, featured } = season();
  const [dismissed, dismiss] = usePref("wrappedStoryBannerDismissedYear", 0);
  const [picked, pick] = useState<number>();
  const years = selectableYears(known, current);
  const year = picked && years.includes(picked) ? picked : current;
  if (home && (!featured || dismissed === current)) return null;
  return (
    <section className="yr-entry" style={{ fontSize: fs(12) }} aria-label={L("年度小票")}>
      <span className="yr-ticket" aria-hidden="true"><b>{year}</b></span>
      <div className="yr-entry-copy">
        <strong>{home ? L("你的 %@ 年度小票已出", year) : L("年度小票")}</strong>
        <span>{L("把一年的用量打成一叠可以分享的小票")}</span>
      </div>
      <div className="yr-entry-actions">
        {!home && <YearPicker year={year} years={years} choose={pick} />}
        <button type="button" className="yr-print" onClick={() => open(year, years)}>
          {L("打印")} <Icon name="chevron.right" size={15} />
        </button>
        {home && <button type="button" className="circle-button" aria-label={L("关闭")} onClick={() => dismiss(current)}>
          <Icon name="xmark" size={15} />
        </button>}
      </div>
    </section>
  );
}
