import { useEffect, useState, type ReactNode } from "react";
import { X } from "lucide-react";
import { L } from "../../../lib/i18n";
import voyage from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/voyage.jpg";

const reduced = "(prefers-reduced-motion: reduce)";

function Dial() {
  return <svg className="yr-dial" viewBox="0 0 600 900" preserveAspectRatio="xMidYMid slice" fill="none" stroke="currentColor" aria-hidden="true">
    <g transform="translate(300,474)">
      {[91, 102, 136].map(r => <path className="yr-orbit" key={r} pathLength="1"
        d={`M -${r} 0 A ${r} ${r} 0 0 1 ${r} 0`} opacity={r === 136 ? 0.18 : 0.5} />)}
      {Array.from({ length: 49 }, (_, n) =>
        <line key={n} transform={`rotate(${n * 3.75 - 90})`} y1="-102" y2={n % 4 ? -106 : -112}
          opacity={n % 4 ? 0.55 : 0.9} />)}
      <path className="yr-lodestar" fill="currentColor"
        d="M 0 -139 Q 0 -123 11 -123 Q 0 -123 0 -109 Q 0 -123 -11 -123 Q 0 -123 0 -139Z" />
    </g>
    {[[96,128],[510,280],[132,389],[432,103],[522,418],[66,336]].map(([x,y],i) =>
      <g key={x} transform={`translate(${x},${y})`}>
        <path className="yr-star" style={{ animationDelay: -i * 0.49 + "s" }} fill="currentColor"
          d="M0 -9 Q0 0 6 0 Q0 0 0 9 Q0 0 -6 0 Q0 0 0 -9Z"/>
      </g>)}
  </svg>;
}

interface Props {
  year: number;
  ready: boolean;
  unavailable: boolean;
  onBack: () => void;
  children: ReactNode;
}

// Mounting the viewer starts playback. Keep it out of the tree until both
// the title and the local read have settled. Replaying remounts only the
// album, never the query or the user's reminder.
export function Album({ year, ready, unavailable, onBack, children }: Props) {
  const [skip, setSkip] = useState(() => window.matchMedia(reduced).matches);
  const [titleSet, setTitle] = useState(false);
  const [opened, setOpen] = useState(false);
  const open = opened || unavailable || (ready && (skip || titleSet));

  useEffect(() => {
    const motion = window.matchMedia(reduced);
    const change = () => { if (motion.matches) setSkip(true); };
    motion.addEventListener("change", change);
    const timer = window.setTimeout(() => setTitle(true), 940);
    return () => {
      window.clearTimeout(timer);
      motion.removeEventListener("change", change);
    };
  }, []);
  useEffect(() => {
    if (open) { setOpen(true); return; }
    const enter = (event: KeyboardEvent) => {
      if (event.key !== "Enter" || event.target instanceof HTMLButtonElement) return;
      event.preventDefault();
      setSkip(true);
    };
    document.addEventListener("keydown", enter);
    return () => document.removeEventListener("keydown", enter);
  }, [open]);

  return <div className="yr-book" data-open={open} data-still={skip || unavailable}>
    {!open && <div className="yr-cover">
      <img src={voyage} alt="" draggable="false" />
      <Dial/>
      <span className="yr-imprint" aria-hidden="true">TOKEI</span>
      <span className="yr-gold-year" aria-hidden="true">
        {String(year).split("").map((digit, i) =>
          <i key={i} style={{animationDelay: i * 60 + "ms"}}>{digit}</i>)}
      </span>
      <h1>{L("年度回顾")}</h1>
      <span className="yr-cover-caption" role="status">
        {ready ? L("跳过动画") : L("正在打印…")}
      </span>
      {!skip && <button className="yr-skip" onClick={() => setSkip(true)} aria-label={L("跳过动画")} />}
      <button className="yr-dismiss" title={L("关闭")} aria-label={L("关闭")} onClick={onBack}><X size={15}/></button>
    </div>}
    {open && <div className="yr-leaf">{children}</div>}
  </div>;
}
