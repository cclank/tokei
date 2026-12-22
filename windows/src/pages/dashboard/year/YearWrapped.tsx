import { useEffect, useState } from "react";
import { collectJSON, inTauri } from "../../../lib/collector";
import { currentLanguage, L } from "../../../lib/i18n";
import { fs } from "../../../ui/theme";
import { normalizePayload, type DashboardPayload } from "../types";
import { YearPicker } from "./Entry";
import { selectableYears } from "./navigation";
import { Viewer } from "./Viewer";
import "./viewer.css";

interface Props {
  initialYear: number;
  knownYears: number[];
  onBack: () => void;
}

// Share only pending reads (including React StrictMode's second mount). Never
// persist the annual payload or cache a failed response across visits.
const pending = new Map<number, Promise<DashboardPayload>>();
function loadYear(year: number) {
  const existing = pending.get(year);
  if (existing) return existing;
  const request = collectJSON<DashboardPayload>(["--dashboard", "--period", String(year)])
    .then(raw => {
      if (raw.wrapped?.period !== String(year)) throw new Error("Unexpected receipt year");
      return normalizePayload(raw);
    })
    .finally(() => pending.delete(year));
  pending.set(year, request);
  return request;
}

export default function YearWrapped({ initialYear, knownYears, onBack }: Props) {
  const [year, setYear] = useState(initialYear);
  const [known, setKnown] = useState(knownYears);
  const [payload, setPayload] = useState<DashboardPayload>();
  const [failed, setFailed] = useState(false);
  const [visit, refresh] = useState(0);
  const [format, setFormat] = useState<"story" | "feed">("story");

  useEffect(() => {
    let current = true;
    setFailed(false);
    loadYear(year).then(data => {
      if (!current) return;
      setKnown(selectableYears(data.wrapped_years));
      setPayload(data);
    }).catch(() => { if (current) setFailed(true); });
    return () => { current = false; };
  }, [year, visit]);

  useEffect(() => {
    const hide = () => {
      setPayload(undefined);
      refresh(n => n + 1);
    };
    const visibility = () => { if (document.hidden) hide(); };
    const escape = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        event.preventDefault();
        onBack();
      }
    };
    document.addEventListener("visibilitychange", visibility);
    document.addEventListener("keydown", escape);
    // Closing a Tauri window hides it in the tray without unmounting React.
    const listener = inTauri && import("@tauri-apps/api/event")
      .then(({ listen }) => listen("tokei://panel-hidden", hide));
    return () => {
      document.removeEventListener("visibilitychange", visibility);
      document.removeEventListener("keydown", escape);
      if (listener) void listener.then(off => off());
    };
  }, [onBack]);

  const years = selectableYears([...known, year]);
  const selected = payload?.wrapped.period === String(year) ? payload : undefined;
  return (
    <section className="yr-workspace" style={{ fontSize: fs(12) }} aria-label={L("年度小票")}>
      <header className="yr-heading">
        <button type="button" onClick={onBack}><span aria-hidden="true">←</span> {L("返回")}</button>
        <strong>{L("年度小票")}</strong>
        <YearPicker year={year} years={years} choose={next => {
          setPayload(undefined);
          setFailed(false);
          setYear(next);
        }} />
        {selected && <span className="yr-source">{L("这台设备")}{selected.tool_tokens?.cursor ? " + Cursor" : ""}</span>}
      </header>
      {failed ? <div className="yr-placeholder" role="alert">
        {L("年度小票没能打印出来")}
        <button onClick={() => refresh(n => n + 1)}>{L("重试")}</button>
      </div> : !selected ? <div className="yr-placeholder" role="status">
        <span className="spinner" />{L("正在打印…")}
      </div> : selected.wrapped.total_tokens > 0 ? (
        <Viewer key={year + "-" + visit + "-" + currentLanguage()} year={year}
          payload={selected} format={format} setFormat={setFormat} />
      ) : <div className="yr-placeholder" role="status">{L("%@ 年还没有可打印的用量", year)}</div>}
    </section>
  );
}
