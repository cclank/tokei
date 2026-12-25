import { useEffect, useRef, useState } from "react";
import { currentLanguage } from "../../../lib/i18n";
import { momentIndex, visibleMoments } from "./navigation";
import calendar from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/moments.json";
import yearSheet from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/moments-2026.jpg";
import herd from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/moments-golden.jpg";
import portrait from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/moments-sakura.jpg";

// Explicit source sizes keep SVG crops consistent in WebKit and WebView2.
const images: Record<string, { href: string; width: number; height: number }> = {
  "2026": { href: yearSheet, width: 1536, height: 1024 },
  golden: { href: herd, width: 1218, height: 815 },
  sakura: { href: portrait, width: 1208, height: 655 },
};
type Moment = typeof calendar[number];

export function eventsForYear(year: number, through?: string) {
  return visibleMoments(calendar, year, through);
}

function text(item: Moment) {
  const language = currentLanguage();
  return item.copy[language === "zh-Hant-HK" ? "zh-Hant" : language] ?? item.copy.en;
}

// Use the same crop as the Mac preview. Keep the original artwork and
// calendar out of every exported image and every dashboard record.
function Picture({ item, miniature = false }: { item: Moment; miniature?: boolean }) {
  const [x, y, w, h] = item.crop;
  // At 34px, give the face the whole circular button.
  const portrait = item.asset === "sakura";
  const crop = miniature && portrait ? [x + 110, y, 336, 336] : item.crop;
  return <svg viewBox={crop.join(" ")} role="presentation" aria-hidden="true"
    preserveAspectRatio={miniature ? "xMidYMid slice" : "xMidYMid meet"}
    width={w} height={h} data-portrait={portrait}>
    <image {...images[item.asset]} />
  </svg>;
}

interface Props {
  items: Moment[];
  receipts: number;
  page: number;
  pause: () => void;
}

export function Timeline({ items, receipts, page, pause }: Props) {
  const [choice, select] = useState<number>();
  const [expanded, expand] = useState(false);
  const host = useRef<HTMLElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  useEffect(() => { select(undefined); expand(false); }, [page]);
  useEffect(() => {
    if (!expanded) return;
    const outside = (e: Event) => {
      if (e.target instanceof Node && !host.current?.contains(e.target)) expand(false);
    };
    const escape = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      e.preventDefault();
      e.stopPropagation();
      expand(false);
      trigger.current?.focus();
    };
    document.addEventListener("pointerdown", outside);
    document.addEventListener("focusin", outside);
    document.addEventListener("keydown", escape, true);
    return () => {
      document.removeEventListener("pointerdown", outside);
      document.removeEventListener("focusin", outside);
      document.removeEventListener("keydown", escape, true);
    };
  }, [expanded]);

  const focus = choice ?? momentIndex(page, receipts, items.length);
  const item = items[focus] ?? items[0];
  const [title, caption] = text(item);
  const date = item.date.slice(0,7).replace("-", "  /  ");
  return <aside className="yr-timeline" ref={host} data-expanded={expanded}>
    <button type="button" className="yr-miniature" aria-label={date + " · " + title}
      ref={trigger} title={date + " · " + title} aria-expanded={expanded} onClick={() => {
        pause();
        expand(!expanded);
      }}><Picture item={item} miniature/></button>
    <div className="yr-memories">
      <div className="yr-moment" key={item.date}>
        <div className="yr-halo"><Picture item={item}/></div>
        <time dateTime={item.date.slice(0,7)}>{date}</time>
        <strong className={title.length > 12 ? "long" : undefined}>{title}</strong>
        <span>{caption}</span>
      </div>
      <div className="yr-months">
        {items.map((entry, i) => {
          const month = entry.date.slice(5,7);
          const label = month + " · " + text(entry)[0];
          return <button key={entry.date} type="button" aria-pressed={focus === i}
            aria-label={label} title={label} onClick={() => { pause(); select(i); }}>
            {month}
          </button>;
        })}
      </div>
    </div>
  </aside>;
}
