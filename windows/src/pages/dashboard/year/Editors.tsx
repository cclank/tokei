import { L } from "../../../lib/i18n";
import type { SummaryChoice, YearStory } from "./schema";
import { changeSummary } from "./navigation";

export function SummaryEditor({ story, update, close }: {
  story: YearStory;
  update: (choice?: SummaryChoice) => void;
  close: () => void;
}) {
  const { choices, selection } = story;
  function picker(key: "headline" | "badge" | number, label: string) {
    const options = key === "headline" ? choices.headlines : key === "badge" ? choices.badges : choices.stats;
    const value = typeof key === "number" ? selection.stats?.[key] : selection[key];
    return <label className="yr-select" key={key}>
      {label}
      <select value={value ?? ""} onChange={e => update(changeSummary(selection, key, e.target.value))}>
        {key !== "headline" && <option value="">{L("不显示")}</option>}
        {options.map(option => <option key={option.id} value={option.id}>{option.label}</option>)}
      </select>
    </label>;
  }
  return <>
    <strong>{L("自定义总结小票")}</strong>
    {picker("headline", L("主打数字"))}
    {[0, 1, 2].map(i => picker(i, L("辅助数据 %@", i + 1)))}
    {picker("badge", L("徽章"))}
    <small>{L("被隐藏的内容不会出现在这里，已选的会自动换成可分享的数据。")}</small>
    <div className="yr-actions">
      <button onClick={() => update()}>{L("恢复自动")}</button>
      <button className="yr-primary" onClick={close}>{L("完成")}</button>
    </div>
  </>;
}

export function CaptionEditor({ value, update, copy, close }: {
  value: string;
  update: (text?: string) => void;
  copy: () => void;
  close: () => void;
}) {
  return <>
    <label className="yr-caption">
      <strong>{L("分享文案")}</strong>
      <textarea spellCheck={false} value={value} onChange={e => update(e.target.value)} />
    </label>
    <small>{L("文案在本地生成，不会自动发布。")}</small>
    <button className="yr-primary" disabled={!value.trim()} onClick={copy}>{L("复制文案")}</button>
    <div className="yr-actions">
      <button onClick={() => update()}>{L("重置")}</button>
      <button onClick={close}>{L("完成")}</button>
    </div>
  </>;
}
