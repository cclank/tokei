import { Fragment, lazy, Suspense, memo, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import { ChevronLeft, ChevronRight, Eye, Images, Printer, Pause, Play, Share, SlidersHorizontal, SkipForward } from "lucide-react";
import { L } from "../../../lib/i18n";
import { getPref, setPref } from "../../../lib/prefs";
import type { DashboardPayload } from "../types";
import { CaptionEditor, SummaryEditor } from "./Editors";
import { canShareReceipt, copyCaption, copyReceipt, saveReceipts, shareReceipt } from "./export";
import { drawLongReceipt, drawReceipt } from "./receipt";
import type { ReceiptMeta, ReceiptPage, SummaryChoice } from "./schema";
import { annualEstimate } from "./estimate";
import { buildStory } from "./story";
import { readingOrder } from "./navigation";
import { Scenery } from "./Scenery";
import { Timeline, eventsForYear } from "./Timeline";
import { plates, type Plate } from "./poster";

const PosterViewer = lazy(() => import("./PosterViewer"));

function PosterLoading({ year }: { year: number }) {
  return <div className="yr-placeholder yr-opening" role="status" aria-label={L("加载中…")}>
    <span aria-hidden="true">{year}</span>
    <strong>{L("年度海报")}</strong>
  </div>;
}

type Format = ReceiptMeta["format"];
type Props = {
  year: number;
  payload: DashboardPayload;
  format: Format;
  setFormat: (value: Format) => void;
};

const Slip = memo(function Slip({ page, year, index, count, format, width, includesCursor }: ReceiptMeta & { page: ReceiptPage }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  useLayoutEffect(() => {
    drawReceipt(canvas.current!, page, { year, index, count, format, width, includesCursor });
  }, [page, year, index, count, format, width, includesCursor]);
  const label = width ? undefined : [
    page.label, page.hero, page.heroSuffix, page.estimate?.label, page.estimate?.amount, page.estimate?.comparison,
    page.estimate?.privateOnly && L("仅自己可见"), page.caption, ...[...page.rows, ...(page.extra ?? [])]
      .map(row => row.name + " " + row.value), page.note, ...page.caveats ?? [], page.stamp,
  ].filter(Boolean).join(" · ");
  return <canvas ref={canvas} role="img" aria-label={label} aria-hidden={!!width} />;
});

export function Viewer({ year, payload, format, setFormat }: Props) {
  const summaryKey = "wrappedSummarySelection." + year;
  const [summary, setSummary] = useState(() => getPref<SummaryChoice | undefined>(summaryKey, undefined));
  const [hideProjects, setHideProjects] = useState(true);
  const [hideCosts, setHideCosts] = useState(true);
  const [personal, showPersonal] = useState(true);
  const [privateView, reveal] = useState(false);
  const [draft, setDraft] = useState<string>();
  const [editing, edit] = useState<"summary" | "caption" | null>(null);
  const [busy, setBusy] = useState(false);
  const [more, setMore] = useState(false);
  const menu = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const canShare = useMemo(canShareReceipt, []);
  const [message, inform] = useState("");
  const [slide, setSlide] = useState("cover");
  const [poster, setPoster] = useState<number | null>(null);
  const posters = poster != null;
  const art = useRef<Record<Plate, HTMLImageElement> | null>(null);
  const [backwards, setBackwards] = useState(false);
  const [playback, play] = useState<"playing" | "paused">(() =>
    window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "paused" : "playing");

  const shared = useMemo(() => buildStory(payload, year, { hideProjects, hideCosts, summary }),
    [payload, year, hideProjects, hideCosts, summary]);
  const pages = useMemo(() => privateView
    ? buildStory(payload, year, { hideProjects: false, hideCosts: false, summary }).pages
    : shared.pages, [payload, year, summary, privateView, shared]);
  const index = Math.max(0, pages.findIndex(p => p.slide === slide));
  const count = pages.length;
  const page = pages[index];
  // Only the live cover gets this annotation. Export, captions and thumbnails
  // use the filtered story, even when copying directly from the first page.
  const displayPage = useMemo(() => {
    if (page?.slide !== "cover" || !hideCosts || !(privateView || personal)) return page;
    const { total_cost, cost_cny } = payload.wrapped;
    const mixed = (cost_cny ?? 0) > 0 || payload.models.some(m => m.tool !== "grok_bot" && (m.cost_cny ?? 0) > 0);
    const estimate = annualEstimate(total_cost, mixed);
    return estimate ? { ...page, estimate: { ...estimate, privateOnly: true } } : page;
  }, [page, payload, privateView, hideCosts, personal]);
  const playing = playback === "playing";
  const caption = draft ?? shared.caption;
  const order = readingOrder(count, index, poster, plates.length);
  const events = useMemo(() => eventsForYear(year, payload.story?.today), [year, payload.story?.today]);

  function jump(to: number) {
    play("paused");
    inform("");
    setPoster(null);
    setMore(false);
    setBackwards(to < order.index);
    setSlide(pages[Math.max(0, Math.min(to, count - 1))].slide);
  }
  function openPoster(i: number) {
    if (privateView || editing || busy) return;
    inform("");
    play("paused");
    setMore(false);
    setBackwards(count + i < order.index);
    setPoster(i);
  }
  function turn(delta: -1 | 1) {
    const target = order.turn(delta);
    if (!target) return;
    if (target.poster === null) jump(target.receipt);
    else openPoster(target.poster);
  }
  function togglePlayback() {
    play(playing ? "paused" : "playing");
  }
  useEffect(() => {
    if (!playing || posters || !page || editing || privateView || busy || document.hidden) return;
    const timer = window.setTimeout(() => {
      if (document.hidden) return;
      setBackwards(false);
      if (index === count - 1) openPoster(0);
      else setSlide(pages[index + 1].slide);
    }, 6500);
    return () => window.clearTimeout(timer);
  }, [pages, page, posters, index, count, editing, busy, playing, privateView]);
  useEffect(() => {
    if (!message) return;
    const timer = window.setTimeout(() => inform(""), 3200);
    return () => window.clearTimeout(timer);
  }, [message]);

  useEffect(() => {
    const system = window.matchMedia("(prefers-reduced-motion: reduce)");
    const stop = () => { if (system.matches) play("paused"); };
    system.addEventListener("change", stop);
    return () => system.removeEventListener("change", stop);
  }, []);

  useEffect(() => {
    if (!more) return;
    function outside(event: Event) {
      if (event.target instanceof Node && !menu.current?.contains(event.target) &&
        !trigger.current?.contains(event.target)) setMore(false);
    }
    document.addEventListener("pointerdown", outside);
    document.addEventListener("focusin", outside);
    return () => {
      document.removeEventListener("pointerdown", outside);
      document.removeEventListener("focusin", outside);
    };
  }, [more]);

  useEffect(() => {
    function keys(event: KeyboardEvent) {
      if (event.key === "Escape" && (more || editing || privateView)) {
        if (more) trigger.current?.focus();
        setMore(false);
        edit(null);
        reveal(false);
        event.stopPropagation();
        event.preventDefault();
        return;
      }
      if (editing || more || busy || event.altKey || event.metaKey || event.ctrlKey ||
        (event.target instanceof Element && event.target.closest("textarea,select,input,[contenteditable]"))) return;
      if (event.key === "ArrowLeft") turn(-1);
      else if (event.key === "ArrowRight") turn(1);
      else if (event.key === " " && !posters && !privateView &&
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
    drawReceipt(canvas, receipt, { year, format, index: i, count: shared.pages.length, includesCursor: shared.includesCursor });
    return { canvas, index: i, slide: receipt.slide };
  }
  function renderLong() {
    const canvas = document.createElement("canvas");
    drawLongReceipt(canvas, shared.pages, year, shared.includesCursor);
    return canvas;
  }
  function actions(render: (long: boolean) => HTMLCanvasElement) {
    return <>
      <div className="yr-actions" data-share={canShare}>
        {[false, true].map(long => {
          const shareLabel = long ? L("分享长图") : L("分享此页");
          return <Fragment key={String(long)}>
            <button className={long ? "yr-primary" : undefined} onClick={() => void perform(
              () => copyReceipt(render(long)), long ? L("已复制长图") : L("已复制图片"),
              L("图片没能复制"))}>
              {long ? L("复制长图") : L("复制单图")}
            </button>
            {canShare && <button className="yr-share" aria-label={shareLabel} title={shareLabel}
              onClick={() => void perform(() => shareReceipt(render(long), year, long), "", L("分享失败"))}>
              <Share size={15} aria-hidden="true"/>
            </button>}
          </Fragment>;
        })}
      </div>
      {posters && <small role="status">{busy ? L("正在打印…") : message}</small>}
    </>;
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
  const PlayIcon = playing ? Pause : Play;
  const chapter = poster == null ? page.slide : plates[poster];
  const [figure, line] = shared.notes?.[chapter] ?? [String(year), L("年度回顾")];
  return <>
    <Scenery chapter={chapter} position={order.index} count={order.count} figure={figure} line={line}
      timeline={events.length > 0 && !editing} />
    {events.length > 0 && !editing && <Timeline items={events} page={order.index} receipts={count}
      pause={() => play("paused")} />}
    <div className="yr-sections">
      <button aria-pressed={!posters} disabled={busy} onClick={() => {
        if (posters) jump(index);
      }}><Printer size={15}/>{L("年度小票")}</button>
      <button aria-pressed={posters} disabled={busy || !!editing || privateView} onClick={() => {
        if (!posters) openPoster(0);
      }}><Images size={15}/>{L("年度海报")}</button>
    </div>
    <section className="yr-reader" data-back={backwards} data-editing={!!editing}>
      {!editing && <div className="yr-navigation">
        <button type="button" aria-label={L("上一张")} disabled={busy || order.first}
          onClick={() => turn(-1)}><ChevronLeft size={21} /></button>
        <button type="button" aria-label={L("下一张")} disabled={busy || order.last || (index === count - 1 && privateView)}
          onClick={() => turn(1)}><ChevronRight size={21} /></button>
      </div>}
    {posters ? <Suspense fallback={<PosterLoading year={year} />}>
      <PosterViewer payload={payload} year={year} busy={busy} actions={actions}
        loading={<PosterLoading year={year} />} index={poster} onTurn={openPoster} cache={art} />
    </Suspense> : <div className="yr-body" data-editing={!!editing}>
      <div className="yr-preview">
        <div className="yr-controls">
          <button type="button" title={playLabel} aria-label={playLabel} disabled={busy || !!editing || privateView}
            onClick={togglePlayback}><PlayIcon size={15} /></button>
          <span>{String(index + 1).padStart(2, "0")} / {String(count).padStart(2, "0")}</span>
          <button type="button" title={L("跳到总结")} aria-label={L("跳到总结")} disabled={busy || !!editing} onClick={() => jump(count - 1)}>
            <SkipForward size={15} />
          </button>
        </div>
        <div className="yr-stage">
          <div className={"yr-slip yr-" + format} data-opening={index === 0} key={page.slide} aria-live={playing ? "off" : "polite"}>
            <Slip page={displayPage} year={year} index={index} count={count} format={format} includesCursor={shared.includesCursor} />
          </div>
        </div>
        <div className="yr-strip">
          {pages.map((p, i) => <button key={p.slide} aria-label={`${i + 1} · ${p.label}`} title={p.label}
            aria-current={i === index ? "step" : undefined} disabled={busy || !!editing} onClick={() => jump(i)}>
            <Slip page={p} index={i} year={year} count={count} width={108} format={format} includesCursor={shared.includesCursor} />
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
                <button key={shape} aria-label={shape === "story" ? L("竖版 9:16") : L("动态 4:5")} aria-pressed={format === shape} onClick={() => { play("paused"); setFormat(shape); }}>
                  {shape === "story" ? "9:16" : "4:5"}
                </button>
              ))}
            </div>
            <div className="yr-privacy">
              <label><input type="checkbox" checked={hideProjects}
                onChange={e => changePrivacy(setHideProjects, e.target.checked)} />{L("隐藏项目名")}</label>
              <label><input type="checkbox" checked={hideCosts}
                onChange={e => { showPersonal(false); changePrivacy(setHideCosts, e.target.checked); }} />{L("分享时隐藏费用")}</label>
              {(hideProjects || hideCosts) && <button className="yr-look" aria-pressed={privateView}
                title={L("私下查看隐藏的内容")} aria-label={L("私下查看隐藏的内容")}
                onClick={() => { showPersonal(false); reveal(!privateView); play("paused"); inform(""); }}><Eye size={16} /></button>}
            </div>
            {privateView ? <>
              <small>{L("私下查看中，导出的图片仍按隐藏设置")}</small>
              <button className="yr-primary" onClick={() => reveal(false)}>{L("查看将要分享的图片")}</button>
            </> : <>
              <div className="yr-copy">
                {actions(long => long ? renderLong() : renderExport(index).canvas)}
                <button ref={trigger} className="yr-more" aria-expanded={more} aria-label={L("更多操作")}
                  title={L("更多操作")} onClick={() => { play("paused"); setMore(value => !value); }}>•••</button>
              </div>
              {more && <div ref={menu} className="yr-more-actions" onClick={() => setMore(false)}>
                <button onClick={customise}><SlidersHorizontal size={15} />{L("自定义总结")}</button>
                <button onClick={() => { play("paused"); edit("caption"); }}>{L("文案")}</button>
                <button onClick={() => save(false)}>{L("保存图片")}</button>
                <button onClick={() => save(true)}>{L("保存全部 %@ 张", count)}</button>
              </div>}
            </>}
          </>}
        </fieldset>
        <small role="status">{busy ? L("正在打印…") : message || (!editing && !privateView &&
          (index === count - 1 ? <button className="yr-finale" onClick={() => openPoster(0)}>
            {L("揭晓三张海报")} <ChevronRight size={14} />
          </button> : L("方向键翻页 · 空格键暂停")))}</small>
      </aside>
    </div>}
    </section>
  </>;
}
