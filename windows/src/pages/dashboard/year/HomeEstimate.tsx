import type { ReactNode } from "react";
import { L } from "../../../lib/i18n";
import { useUsageStore } from "../../../lib/store";
import { reminderEstimate } from "./estimate";

export default function HomeEstimate({ year, children }: { year: number; children: ReactNode }) {
  const { usage, updatedAt, previewing } = useUsageStore();
  const estimate = previewing && !usage?._annual_estimate ? undefined : reminderEstimate(usage, updatedAt, year);
  if (!estimate) return children;
  return <>
    <strong>{L("我的 %@ 年度回顾", year)}<small>{estimate.label}</small></strong>
    <span className="yr-price" title={L("成本按 API 价估算,非订阅实付")}>
      <b>{estimate.amount}</b>
      {estimate.comparison && <span>{estimate.comparison}</span>}
    </span>
  </>;
}
