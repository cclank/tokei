import { useEffect, useRef, useState, type ReactNode } from "react";
import { L } from "../lib/i18n";

const BATCH_SIZE = 20;

/** Append rows near the viewport. Mounted rows retain focus and expanded state. */
export function ProgressiveList<T>({items, renderItem, initiallyAll = false}: {
  items: T[]; renderItem: (item: T) => ReactNode; initiallyAll?: boolean;
}) {
  const [limit, setLimit] = useState(initiallyAll ? Infinity : BATCH_SIZE);
  const more = useRef<HTMLButtonElement>(null);
  const hasMore = items.length > limit;
  useEffect(() => {
    const button = more.current;
    if (!hasMore || !button || typeof IntersectionObserver === "undefined") return;
    const observer = new IntersectionObserver(([entry]) => {
      if (entry.isIntersecting) setLimit(current => current + BATCH_SIZE);
    }, {root: button.closest(".panel-scroll"), rootMargin: "120px 0px"});
    observer.observe(button);
    return () => observer.disconnect();
  }, [hasMore, limit]);
  return <>
    {(hasMore ? items.slice(0, limit) : items).map(renderItem)}
    {hasMore && <button className="plain" ref={more} onClick={() => setLimit(Infinity)}>
      {L("展开全部")} ({items.length})
    </button>}
  </>;
}
