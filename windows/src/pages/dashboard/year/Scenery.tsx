import type { CSSProperties } from "react";

const pad = (n: number) => String(n).padStart(2, "0");
const atmosphere: Record<string, string> = {
  tokens: "ocean", tools: "ocean", projects: "ocean", tide: "ocean",
  models: "dusk", months: "dusk", rhythm: "night", vinyl: "night",
  days: "ember", achievements: "ember", peak: "ember",
};
const stars = Array.from({length: 92}, (_, n) =>
  <circle key={n} cx={(n * 0.618034 % 1) * 1160} cy={76 + 399 * Math.abs(Math.sin(n * 4.279))}
    r={n % 13 ? .8 : 1.8} fill="#fff1d5" opacity={.14 + .43 * Math.abs(Math.sin(n * 1.391))} />);
const waves = [0, 1, 2].map(band => <g key={band} transform={'translate(0 '+band*112+')'}>
  {Array.from({length: 12}, (_, line) => {
    const points = Array.from({length: 93}, (_, n) => {
      const p = n / 92 * 11 - band * 2.3 + line * .15;
      const y = 514 + 44 * Math.sin(p) + 16 * Math.cos(1.73*p + line * .032) + line * 8;
      return Math.round(n / 92 * 1160) + ',' + Math.round(y);
    }).join(" ");
    return <polyline key={line} points={points} fill="none" stroke="currentColor"
      opacity={line ? .21 - line * .015 : .55} strokeWidth={line ? .65 : 1} />;
  })}
</g>);

interface Props {
  chapter: string;
  position: number;
  count: number;
  figure: string;
  line: string;
  timeline: boolean;
}

/** A single noninteractive backdrop. Only two short animations run per turn.
 * It receives filtered labels, never project names or unfiltered usage. */
export function Scenery({chapter, position, count, figure, line, timeline}: Props) {
  const style = { "--altitude": (43 - Math.sin(position * .47) * 6) + "%",
                  "--arc": (position * 28 - 112) + "deg" } as CSSProperties;
  return <>
    <div className="yr-weather" data-mood={atmosphere[chapter] ?? "sunrise"} style={style}>
      {!timeline && <div className="yr-sun" aria-hidden="true"/>}
      <svg viewBox="0 0 1160 884" preserveAspectRatio="none" aria-hidden="true">
        {stars}
        <g className="yr-swells" key={chapter}>
          {waves}
          <g transform={timeline ? "translate(188 605) rotate(12)" : "translate(1000 465) rotate(8)"} stroke="currentColor" strokeWidth=".55">
            <path fill="#ff7842" d="M-19 -10 L1 -39 V-4Z"/>
            <path fill="#d63317" d="M1 -39 L25 -14 L1 -4Z"/>
            <path fill="#ff6b2b" d="M-34 -18 L-15 0 H12Z"/>
            <path fill="#ffc883" d="M34 -17 L15 0 H-12Z"/>
          </g>
        </g>
      </svg>
      <div className="yr-note" key={"note-" + chapter}>
        <small>✦ ─── {pad(position + 1)} / {pad(count)}</small>
        <span className={figure.length > 6 ? "long" : undefined}>{figure}</span>
        <p>{line}</p>
      </div>
    </div>
    <div className="yr-progress" aria-hidden="true">
      {Array.from({length: count}, (_, i) => <div key={i} data-lit={i <= position} />)}
    </div>
  </>;
}
