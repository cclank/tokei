import {
  createContext, useContext, useEffect, useLayoutEffect, useRef, useState,
  type CSSProperties, type ReactNode, type RefObject,
} from "react";
import { createPortal } from "react-dom";
import { placeTierCard, tierKey, tierRows, tierShare, type TierModel, type TierRow } from "../lib/codexTiers";
import { data, L } from "../lib/i18n";
import { fill, fs, rgba, type RGB } from "./theme";
import "./codexTiers.css";

type InspectorState = {
  active: string | null;
  pinned: string | null;
  enter: (key: string) => void;
  leave: (key: string) => void;
  toggle: (key: string) => void;
};

const Inspector = createContext<InspectorState | null>(null);

type InspectorProps = {
  rows: TierModel[];
  open: boolean;
  expanded: Set<string>;
  children: ReactNode;
};

// Keep the pin above the collapsible model rows. Changing the range or page
// unmounts the disclosure, while closing and reopening a model preserves its pin.
export function CodexTierInspector({ rows, open, expanded, children }: InspectorProps) {
  const [hover, setHover] = useState<string | null>(null);
  const [pinned, setPinned] = useState<string | null>(null);
  const timer = useRef<number | undefined>(undefined);
  const target = useRef<string | null>(null);
  const cancel = () => {
    window.clearTimeout(timer.current);
    timer.current = undefined;
  };
  const enter = (key: string) => {
    cancel();
    target.current = key;
    if (hover) setHover(key);
    else timer.current = window.setTimeout(() => setHover(key), 150);
  };
  const leave = (key: string) => {
    if (target.current !== key) return;
    cancel();
    target.current = null;
    timer.current = window.setTimeout(() => setHover(null), 90);
  };
  const toggle = (key: string) => {
    cancel();
    target.current = key;
    setHover(key);
    setPinned(previous => previous === key ? null : key);
  };

  useLayoutEffect(() => {
    const owns = (key: string, visibleOnly: boolean) => rows.some(row =>
      (!visibleOnly || (open && expanded.has(row.id))) &&
      row.serviceTiers?.some(t => tierKey(row.id, t) === key));
    if (pinned && !owns(pinned, false)) setPinned(null);
    const preview = target.current ?? hover;
    if (preview && !owns(preview, true)) {
      cancel();
      target.current = null;
      setHover(null);
    }
  }, [rows, open, expanded, hover, pinned]);

  useEffect(() => {
    const clear = () => {
      cancel();
      target.current = null;
      setHover(null);
      setPinned(null);
    };
    const escape = (event: KeyboardEvent) => {
      if (event.key !== "Escape" || !(hover || pinned || target.current)) return;
      event.preventDefault();
      event.stopPropagation(); // The quick panel handles a subsequent Escape.
      clear();
    };
    const visibility = () => { if (document.hidden) clear(); };
    window.addEventListener("keydown", escape, true);
    window.addEventListener("blur", clear);
    document.addEventListener("visibilitychange", visibility);
    return () => {
      window.removeEventListener("keydown", escape, true);
      window.removeEventListener("blur", clear);
      document.removeEventListener("visibilitychange", visibility);
    };
  }, [hover, pinned]);
  useEffect(() => cancel, []);

  return <Inspector.Provider value={{ active: hover ?? pinned, pinned, enter, leave, toggle }}>
    {children}
  </Inspector.Provider>;
}

function stripe(row: TierRow, tint: RGB): string {
  const t = row.source;
  const strength = t.tier === "standard" ? 0.42 : t.tier === "fast" ? 0.72 : t.tier === "ultrafast" ? 1 : 0;
  if (!strength) return fill(0.3);
  const color = rgba(tint, strength);
  return t.long_context
    ? "repeating-linear-gradient(135deg, " + color + " 0 1.6px, " + rgba(tint, strength * 0.28) + " 1.6px 3.2px)"
    : color;
}

function TierName({ row, tint }: { row: TierRow; tint: RGB }) {
  return <span className="ct-name">
    <span className="ct-mark" style={{ background: stripe(row, tint) }} />
    <span className="ct-speed">{row.speed}</span>
    {row.context && <span className="ct-context">{row.context}</span>}
  </span>;
}

function rateHeaders() {
  return [L("输入"), L("输出"), L("缓存输入")];
}

function accessibleRates(row: TierRow) {
  return [L("每百万 token 的美元单价"), ...rateHeaders().map((label, i) => label + " " + row.rates[i]),
    ...row.notes].join(" · ");
}

type TierProps = { model: TierModel; tint: RGB };

export function CodexTierLedger({ model, tint }: TierProps) {
  const inspector = useContext(Inspector);
  const rows = tierRows(model);
  const current = rows.find(row => row.key === inspector?.active);
  const anchor = useRef<HTMLButtonElement>(null);
  const single = rows.length === 1;
  const costWidth = Math.max(...rows.map(row => row.cost.length));
  const events = (row: TierRow) => ({
    onMouseEnter: () => inspector?.enter(row.key),
    onMouseLeave: () => inspector?.leave(row.key),
  });
  const style = { "--tier-tint": rgba(tint), "--tier-size": fs(10) + "px",
    "--tier-meta": fs(9.5) + "px", "--tier-cost-width": costWidth + "ch" } as CSSProperties;
  return <>
    <div className={single ? "ct-single" : "ct-ledger"} style={style}>
      {!single && <div className="ct-bar" aria-hidden="true">
        {rows.filter(row => row.source.requests > 0).map(row => (
          <span key={row.key} {...events(row)} style={{ flexGrow: row.source.requests,
            opacity: current && current !== row ? 0.35 : 1 }}>
            <span style={{ background: stripe(row, tint) }} />
          </span>
        ))}
      </div>}
      {rows.map(row => {
        const active = current === row;
        return <button type="button" key={row.key} className={single ? "ct-chip" : "ct-row"}
          ref={active ? anchor : undefined}
          aria-expanded={active} aria-pressed={inspector?.pinned === row.key}
          aria-label={[row.speed, row.context, row.requests, row.cost].filter(Boolean).join(", ")}
          aria-description={accessibleRates(row)}
          {...events(row)} onFocus={() => inspector?.enter(row.key)} onBlur={() => inspector?.leave(row.key)}
          onClick={() => inspector?.toggle(row.key)}
          style={single ? { background: rgba(tint, active ? 0.24 : 0.12),
            boxShadow: "inset 0 0 0 0.5px " + rgba(tint, 0.25) } : undefined}>
          {single ? <>
            <span className="ct-speed">{[row.speed, row.context].filter(Boolean).join(" ")}</span>
            {row.source.requests > 0 && <span>{row.requests}</span>}
            {row.estimated && <span className="ct-approx">≈</span>}
          </> : <>
            <TierName row={row} tint={tint} />
            <span className="ct-requests">{row.requests}</span>
            <span className="ct-cost">{row.cost}</span>
          </>}
        </button>;
      })}
    </div>
    {current && <RateCard anchor={anchor} model={model} rows={rows} current={current} tint={tint} />}
  </>;
}

type RateCardProps = TierProps & {
  anchor: RefObject<HTMLButtonElement | null>;
  current: TierRow;
  rows: TierRow[];
};

function RateCard({ anchor, model, rows, current, tint }: RateCardProps) {
  const ref = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const button = anchor.current, card = ref.current;
    if (!button || !card) return;
    const group = button.parentElement!;
    const clip = button.closest(".panel-scroll");
    const reposition = () => {
      const row = button.getBoundingClientRect();
      const view = { width: window.innerWidth, height: window.innerHeight };
      const port = clip?.getBoundingClientRect();
      const hidden = row.bottom <= (port?.top ?? 0) || row.top >= (port?.bottom ?? view.height)
        || row.right <= 0 || row.left >= view.width || !row.height;
      card.style.visibility = hidden ? "hidden" : "visible";
      if (hidden) return;
      // On very short screens, keep the active row clear even when a full
      // six-tier table cannot fit on either side of it.
      const groupBounds = group.getBoundingClientRect();
      // The 5px row highlight extends beyond the ledger content on each side.
      const bounds = { top: row.top, bottom: row.bottom, left: groupBounds.left, right: groupBounds.right };
      const measure = () => placeTierCard(bounds, groupBounds, card.getBoundingClientRect(), view);
      delete card.dataset.density;
      let position = measure();
      for (const density of ["tight", "focused"]) {
        const covered = position.side === "above" ? position.y + card.offsetHeight > row.top - 6
          : position.side === "below" && position.y < row.bottom + 6;
        if (!covered) break;
        card.dataset.density = density;
        position = measure();
      }
      card.dataset.side = position.side;
      card.style.left = position.x + "px";
      card.style.top = position.y + "px";
      card.style.setProperty("--tier-arrow", position.arrow + "px");
    };
    reposition();
    const observer = new ResizeObserver(reposition);
    observer.observe(card);
    observer.observe(group);
    if (clip) observer.observe(clip);
    window.addEventListener("resize", reposition);
    window.addEventListener("scroll", reposition, true);
    return () => {
      observer.disconnect();
      window.removeEventListener("resize", reposition);
      window.removeEventListener("scroll", reposition, true);
    };
  });

  return createPortal(
    <div ref={ref} role="tooltip" className="ct-card" style={{
      "--tier-tint": rgba(tint), "--tier-size": fs(10) + "px", "--tier-meta": fs(9.5) + "px",
    } as CSSProperties}>
      <div className="ct-head">
        <strong style={{ fontSize: fs(11) }}>{data(model.name)}</strong>
        <span>{L("每百万 token 的美元单价")}</span>
      </div>
      <table>
        <thead><tr><th />{rateHeaders().map(header => <th key={header} scope="col">{header}</th>)}</tr></thead>
        <tbody>{rows.map(row =>
          <tr key={row.key} className={row === current ? "ct-current" : undefined}>
            <th scope="row"><TierName row={row} tint={tint} /></th>
            {row.rates.map((rate, i) => <td key={i}>{rate}</td>)}
          </tr>
        )}</tbody>
      </table>
      <div className="ct-share">{tierShare(rows, current)}</div>
      {current.notes.map(note => <div className="ct-note" key={note}>{note}</div>)}
    </div>, document.body
  );
}
