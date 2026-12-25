import { useEffect, useState } from "react";
import hat from "../../../Tokei/Sources/Tokei/Resources/SantaHat.svg";
import { Icon } from "./Icon";
import { fs, rgba, Theme } from "./theme";

export function brandHoliday(date: Date) {
  const key = `${date.getMonth() + 1}-${date.getDate()}`;
  if (key === "12-24" || key === "12-25") return "christmas";
  if (key === "1-1") return "🎉";
  if (key === "10-31") return "🎃";
  if (key === "2-14") return "❤️";
  return null;
}

export function BrandMark({ quick = false }: { quick?: boolean }) {
  const [holiday, setHoliday] = useState(() => brandHoliday(new Date()));
  useEffect(() => {
    // Local midnight can be 23 or 25 hours away. A sleeping WebView may skip it.
    let timer: number;
    function refresh() {
      window.clearTimeout(timer);
      const now = new Date();
      setHoliday(brandHoliday(now));
      const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
      timer = window.setTimeout(refresh, midnight.getTime() - now.getTime());
    }
    refresh();
    window.addEventListener("focus", refresh);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      window.clearTimeout(timer);
      window.removeEventListener("focus", refresh);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, []);

  const size = fs(18);
  return (
    <span aria-hidden="true" style={{ position: "relative", display: "grid", placeItems: "center", flex: "none" }}>
      <Icon name="timer" size={size} color={rgba(Theme.claude)} strokeWidth={quick ? undefined : 2.6} />
      {holiday === "christmas" ? (
        <img src={hat} alt="" draggable={false} style={{
          position: "absolute", width: size * 1.18, left: size * 0.04, top: -size * 0.35, pointerEvents: "none",
        }} />
      ) : !quick && holiday && (
        <span style={{ position: "absolute", right: -9, top: -9, fontSize: fs(11) }}>{holiday}</span>
      )}
    </span>
  );
}
