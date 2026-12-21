import { memo, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { ChevronLeft, ChevronRight, Eye, Pause, Play, RotateCcw, SlidersHorizontal, SkipForward } from "lucide-react";
import { L } from "../../../lib/i18n";
import { getPref, setPref } from "../../../lib/prefs";
import type { DashboardPayload } from "../types";
import { CaptionEditor, SummaryEditor } from "./Editors";
import { copyCaption, copyReceipt, saveReceipts } from "./export";
import { drawReceipt } from "./receipt";
import type { ReceiptMeta, ReceiptPage, SummaryChoice } from "./schema";
import { buildStory } from "./story";

type Format = ReceiptMeta["format"];
type Props = {
  year: number;
  payload: DashboardPayload;
  format: Format;
  setFormat: (value: Format) => void;
};

const Slip = memo(function Slip({ page, year, index, count, format, width }: ReceiptMeta & { page: ReceiptPage }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  useLayoutEffect(() => {
    drawReceipt(canvas.current!, page, { year, index, count, format, width });
  }, [page, year, index, count, format, width]);
  const label = width ? undefined : [
    page.label, page.hero, page.heroSuffix, page.caption, ...[...page.rows, ...(page.extra ?? [])]
      .map(row => row.name + " " + row.value), page.note, ...page.caveats ?? [], page.stamp,
  ].filter(Boolean).join(" · ");
  return <canvas ref={canvas} role="img" aria-label={label} aria-hidden={!!width} />;
});

export function Viewer({ year, payload, format, setFormat }: Props) {
  const summaryKey = "wrappedSummarySelection." + year;
  const [summary, setSummary] = useState(() => getPref<SummaryChoice | undefined>(summaryKey, undefined));
  const [hideProjects, setHideProjects] = useState(true);
  const [hideCosts, setHideCosts] = useState(true);
  const [privateView, reveal] = useState(false);
  const [draft, setDraft] = useState<string>();
  const [editing, edit] = useState<"summary" | "caption" | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, inform] = useState("");
  const [slide, setSlide] = useState("cover");
  const [playback, play] = useState<"playing" | "paused" | "finished">(() =>
    window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "paused" : "playing");

  const shared = useMemo(() => buildStory(payload, year, { hideProjects, hideCosts, summary }),
    [payload, year, hideProjects, hideCosts, summary]);
  const pages = useMemo(() => privateView
    ? buildStory(payload, year, { hideProjects: false, hideCosts: false, summary }).pages
    : shared.pages, [payload, year, summary, privateView, shared]);
  const index = Math.max(0, pages.findIndex(p => p.slide === slide));
  const count = pages.length;
  const page = pages[index];
  const playing = playback === "playing";
  const caption = draft ?? shared.caption;

  function jump(to: number) {
    play("paused");
    setSlide(pages[Math.max(0, Math.min(to, count - 1))].slide);
  }
  function togglePlayback() {
    if (playback === "finished") setSlide(pages[0].slide);
    play(playing ? "paused" : "playing");
  }
  useEffect(() => {
    if (!playing || editing || privateView || busy || document.hidden) return;
    const timer = window.setTimeout(() => {
      if (index === count - 1) play("finished");
      else setSlide(pages[index + 1].slide);
    }, 6500);
    return () => window.clearTimeout(timer);
  }, [pages, index, count, editing, busy, playing, privateView]);
  useEffect(() => {
    if (!message) return;
    const timer = window.setTimeout(() => inform(""), 3200);
    return () => window.clearTimeout(timer);
  }, [message]);

  useEffect(() => {
    function keys(event: KeyboardEvent) {
      if (event.key === "Escape" && (editing || privateView)) {
        edit(null);
        reveal(false);
        event.stopPropagation();
        event.preventDefault();
        return;
      }
      if (editing || busy || event.altKey || event.metaKey || event.ctrlKey ||
        (event.target instanceof Element && event.target.closest("textarea,select,input,[contenteditable]"))) return;
      if (event.key === "ArrowLeft") jump(index - 1);
      else if (event.key === "ArrowRight") jump(index + 1);
      else if (event.key === " " && !privateView &&
        (!(event.target instanceof HTMLButtonElement) || event.target.closest(".yr-preview"))) togglePlayback();
      else return;
      event.preventDefault();
    }
    document.addEventListener("keydown", keys, true);
    return () => document.removeEventListener("keydown", keys, true);
  });

  function changePrivacy(toggle: (value: boolean) => void, value: boolean) {
    play("paused");
    reveal(false);
    setDraft(undefined);
    inform("");
    toggle(value);
  }

  async function perform(action: () => Promise<void>, success: string, error: string) {
    if (busy || privateView) return;
    play("paused");
    setBusy(true);
    inform("");
    try { await action(); inform(success); }
    catch { inform(error); }
    finally { setBusy(false); }
  }

  // Never copy the preview canvas. The current private view may contain values
  // that are intentionally absent from the export, e.g. a project or cost.
  function renderExport(i: number) {
    const canvas = document.createElement("canvas");
    const receipt = shared.pages[i];
    drawReceipt(canvas, receipt, { year, format, index: i, count: shared.pages.length });
    return { canvas, index: i, slide: receipt.slide };
  }
  function save(all: boolean) {
    void perform(() => saveReceipts(year, format, all ? shared.pages.map((_, i) => renderExport(i)) : [renderExport(index)]),
      L("已保存到“下载”文件夹"), L("图片没能保存"));
  }
  function customise() {
    jump(count - 1);
    edit("summary");
  }

  if (!page) return <div className="yr-placeholder">{L("%@ 年还没有可打印的用量", year)}</div>;
  const playLabel = playing ? L("暂停") : L("播放");
  const PlayIcon = playing ? Pause : playback === "finished" ? RotateCcw : Play;
  return (
    <div className="yr-body">
      <div className="yr-preview">
        <div className="yr-controls">
          <button type="button" title={playLabel} aria-label={playLabel} disabled={!!editing || privateView}
            onClick={togglePlayback}><PlayIcon size={15} /></button>
          <span>{String(index + 1).padStart(2, "0")} / {String(count).padStart(2, "0")}</span>
          <button type="button" title={L("跳到总结")} aria-label={L("跳到总结")} onClick={() => jump(count - 1)}>
            <SkipForward size={15} />
          </button>
        </div>
        <div className="yr-stage">
          <button aria-label={L("上一张")} disabled={index === 0 || !!editing} onClick={() => jump(index - 1)}>
            <ChevronLeft size={21} />
          </button>
          <div className={"yr-slip yr-" + format} key={page.slide} aria-live={playing ? "off" : "polite"}>
            <Slip page={page} year={year} index={index} count={count} format={format} />
          </div>
          <button aria-label={L("下一张")} disabled={index === count - 1 || !!editing} onClick={() => jump(index + 1)}>
            <ChevronRight size={21} />
          </button>
        </div>
        <div className="yr-strip">
          {pages.map((p, i) => <button key={p.slide} aria-label={`${i + 1} · ${p.label}`} title={p.label}
            aria-current={i === index ? "step" : undefined} disabled={!!editing} onClick={() => jump(i)}>
            <Slip page={p} index={i} year={year} count={count} width={108} format={format} />
          </button>)}
        </div>
      </div>
      <aside className="yr-tools">
        <fieldset disabled={busy}>
          {editing === "summary" ? <SummaryEditor story={shared} close={() => edit(null)} update={next => {
            setDraft(undefined);
            setSummary(next);
            setPref(summaryKey, next ?? null);
          }} /> : editing === "caption" ? <CaptionEditor value={caption} update={setDraft} close={() => edit(null)}
            copy={() => void perform(() => copyCaption(caption), L("文案已复制"), L("文案没能复制"))} /> : <>
            <div className="yr-shapes">
              {(["story", "feed"] as const).map(shape => (
                <button key={shape} aria-pressed={format === shape} onClick={() => { play("paused"); setFormat(shape); }}>
                  <span className={"yr-shape-" + shape} />
                  {shape === "story" ? L("竖版 9:16") : L("动态 4:5")}
                </button>
              ))}
            </div>
            <div className="yr-privacy">
              <label><input type="checkbox" checked={hideProjects}
                onChange={e => changePrivacy(setHideProjects, e.target.checked)} />{L("隐藏项目名")}</label>
              <label><input type="checkbox" checked={hideCosts}
                onChange={e => changePrivacy(setHideCosts, e.target.checked)} />{L("隐藏费用")}</label>
              {(hideProjects || hideCosts) && <button className="yr-look" aria-pressed={privateView}
                title={L("私下查看隐藏的内容")} aria-label={L("私下查看隐藏的内容")}
                onClick={() => { reveal(!privateView); play("paused"); inform(""); }}><Eye size={16} /></button>}
            </div>
            {privateView ? <>
              <small>{L("私下查看中，导出的图片仍按隐藏设置")}</small>
              <button className="yr-primary" onClick={() => reveal(false)}>{L("查看将要分享的图片")}</button>
            </> : <>
              <button className="yr-subtle" onClick={customise}>
                <SlidersHorizontal size={15} />{L("自定义总结")}
              </button>
              <div className="yr-actions">
                <button className="yr-primary" onClick={() => save(false)}>{L("保存图片")}</button>
                <button onClick={() => void perform(() => copyReceipt(renderExport(index).canvas),
                  L("已复制图片"), L("图片没能复制"))}>{L("复制")}</button>
                <button onClick={() => save(true)}>{L("保存全部 %@ 张", count)}</button>
                <button onClick={() => { play("paused"); edit("caption"); }}>{L("文案")}</button>
              </div>
            </>}
          </>}
        </fieldset>
        <small role="status">{busy ? L("正在打印…") : message || (!editing && !privateView && L("方向键翻页 · 空格键暂停"))}</small>
      </aside>
    </div>
  );
}
