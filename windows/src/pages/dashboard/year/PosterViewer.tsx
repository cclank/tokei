import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { L } from "../../../lib/i18n";
import type { DashboardPayload } from "../types";
import { paintPosters, plates, posterData, type Plate } from "./poster";
import tide from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/tide.png";
import vinyl from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/vinyl.png";
import peak from "../../../../../Tokei/Sources/Tokei/Resources/AnnualPosters/peak.png";

type Art = Record<Plate, HTMLImageElement>;

interface Props {
  year: number;
  payload: DashboardPayload;
  busy: boolean;
  index: number;
  onTurn: (index: number) => void;
  cache: React.MutableRefObject<Art | null>;
  loading: React.ReactNode;
  actions: (render: (long: boolean) => HTMLCanvasElement) => React.ReactNode;
}

export default function PosterViewer({ year, payload, index, busy, actions, onTurn, loading, cache }: Props) {
  const data = useMemo(() => posterData(payload, year), [payload, year]);
  const [art, setArt] = useState<Art | null>(cache.current);
  const [attempt, retry] = useState(0);
  const [failed, fail] = useState(false);
  const preview = useRef<HTMLCanvasElement>(null);
  const labels = [L("年度总量"), L("黑胶时钟"), L("用量山峰")];
  const page = plates[index];

  useEffect(() => {
    if (cache.current) return;
    let current = true;
    const art: Art = { tide: new Image(), vinyl: new Image(), peak: new Image() };
    fail(false);
    Promise.all(plates.map(key => {
      art[key].src = { tide, vinyl, peak }[key];
      return art[key].decode();
    })).then(() => { if (current) { cache.current = art; setArt(art); } })
      .catch(() => { if (current) fail(true); });
    return () => { current = false; };
  }, [attempt, cache]);

  useLayoutEffect(() => {
    if (art && preview.current) paintPosters(preview.current, data, art, page, true);
  }, [data, art, page]);

  if (failed) return <div className="yr-placeholder" role="alert">
    {L("未能载入年度回顾")}<button onClick={() => retry(n => n + 1)}>{L("重试")}</button>
  </div>;
  if (!art) return loading;

  return <div className="yr-body yr-gallery">
    <div className="yr-preview">
      <div className="yr-stage">
        <div className="yr-art" key={page}>
          <canvas ref={preview} aria-label={labels[index]} role="img" />
        </div>
      </div>
    </div>
    <aside className="yr-tools">
      <fieldset disabled={busy}>
        <div className="yr-catalog">
          {plates.map((id, i) => <button key={id} aria-pressed={i === index} onClick={() => onTurn(i)}>
            <span>0{i + 1}</span>{labels[i]}
          </button>)}
        </div>
        {actions(long => {
          const canvas = document.createElement("canvas");
          paintPosters(canvas, data, art, long ? "all" : page);
          return canvas;
        })}
      </fieldset>
    </aside>
  </div>;
}
