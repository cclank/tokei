// 界面语言，与 Mac 版 L10n.swift 同一套规则：
// 中文是源语言，代码里写的中文原文就是 key；其他语言查 Tokei/Localization/<lang>.lproj 的词表
// （直接读 Mac 版那份，不另存一份）。法、日、韩缺词先回退英文，再回退中文原文。
import { getPref, invalidatePrefs, setPref } from "./prefs";

export type Lang = "zh" | "zh-Hant" | "zh-Hant-HK" | "en" | "fr" | "ja" | "ko";
export type LangSetting = "system" | Lang;

export const LANGUAGE_KEY = "appLanguage";

/** 解析 .strings：`"键" = "值";`，支持 \" \\ \n 转义与注释。 */
export function parseStrings(source: string): Record<string, string> {
  const table: Record<string, string> = {};
  let i = 0;
  const n = source.length;
  const readString = (): string | null => {
    if (source[i] !== '"') return null;
    i++;
    let out = "";
    while (i < n && source[i] !== '"') {
      if (source[i] === "\\" && i + 1 < n) {
        const next = source[i + 1];
        out += next === "n" ? "\n" : next === "t" ? "\t" : next;
        i += 2;
      } else {
        out += source[i++];
      }
    }
    i++;
    return out;
  };
  const skip = () => {
    for (;;) {
      while (i < n && /\s/.test(source[i])) i++;
      if (source.startsWith("/*", i)) {
        const end = source.indexOf("*/", i + 2);
        i = end < 0 ? n : end + 2;
      } else if (source.startsWith("//", i)) {
        const end = source.indexOf("\n", i);
        i = end < 0 ? n : end + 1;
      } else return;
    }
  };
  while (i < n) {
    skip();
    const key = readString();
    if (key === null) {
      i++;
      continue;
    }
    skip();
    if (source[i] !== "=") continue;
    i++;
    skip();
    const value = readString();
    if (value !== null) table[key] = value;
    skip();
    if (source[i] === ";") i++;
  }
  return table;
}

const sources = {
  "zh-Hant": () => import("../../../Tokei/Localization/zh-Hant.lproj/Localizable.strings?raw"),
  "zh-Hant-HK": () => import("../../../Tokei/Localization/zh-Hant-HK.lproj/Localizable.strings?raw"),
  en: () => import("../../../Tokei/Localization/en.lproj/Localizable.strings?raw"),
  fr: () => import("../../../Tokei/Localization/fr.lproj/Localizable.strings?raw"),
  ja: () => import("../../../Tokei/Localization/ja.lproj/Localizable.strings?raw"),
  ko: () => import("../../../Tokei/Localization/ko.lproj/Localizable.strings?raw"),
};
const tables: Partial<Record<Exclude<Lang, "zh">, Record<string, string>>> = {};
const loading = new Map<Exclude<Lang, "zh">, Promise<void>>();
function table(lang: Exclude<Lang, "zh">): Record<string, string> {
  return tables[lang] ?? {};
}

function loadTable(lang: Exclude<Lang, "zh">): Promise<void> {
  if (tables[lang]) return Promise.resolve();
  const pending = loading.get(lang);
  if (pending) return pending;
  const promise = sources[lang]().then(({ default: source }) => { tables[lang] = parseStrings(source); })
    .finally(() => loading.delete(lang));
  loading.set(lang, promise);
  return promise;
}

// The production Vite plugin fills missing fr/ja/ko entries at build time.
// Development and tests load the raw, separate source tables.
declare const __TOKEI_BUNDLED_ENGLISH__: boolean;
const bundledEnglish = typeof __TOKEI_BUNDLED_ENGLISH__ !== "undefined" && __TOKEI_BUNDLED_ENGLISH__;

function ready(lang: Lang) {
  if (lang === "zh") return true;
  return tables[lang] && (lang === "zh-Hant-HK" ? tables["zh-Hant"] : lang === "zh-Hant" || bundledEnglish || tables.en);
}

let loadedLanguage: Lang | undefined;
export async function prepareLanguage(lang = requestedLanguage()): Promise<void> {
  if (lang === "zh") { loadedLanguage = "zh"; return; }
  const required = [loadTable(lang)];
  if (lang === "zh-Hant-HK") required.push(loadTable("zh-Hant"));
  else if (!bundledEnglish && lang !== "zh-Hant" && lang !== "en") required.push(loadTable("en"));
  try { await Promise.all(required); }
  catch (err) { console.error("Tokei language load failed", err); }
  if (ready(lang)) loadedLanguage = lang;
}

/** 跟随系统时取浏览器 / WebView 的首选语言，不支持的回退英文。 */
export function matchLanguage(identifier: string): Lang {
  const parts = identifier.toLowerCase().replace(/_/g, "-").split(/-[a-z0-9]-/)[0].split("-");
  const lang = parts[0];
  if (lang === "zh" || lang === "yue") {
    if (parts.includes("hans")) return "zh";
    if (lang === "yue" || parts.includes("hk")) return "zh-Hant-HK";
    if (parts.some(part => ["hant", "tw", "mo"].includes(part))) return "zh-Hant";
    return "zh";
  }
  return lang === "fr" || lang === "ja" || lang === "ko" ? lang : "en";
}

/** 用户没选过时：系统语言列表里只要有中文就用中文（与 Mac 版一致）。 */
export function selectedLanguage(): LangSetting {
  const raw = getPref<string | null>(LANGUAGE_KEY, null);
  if (raw && ["system", "zh", ...Object.keys(sources)].includes(raw)) return raw as LangSetting;
  const all = navigator.languages?.length ? navigator.languages : [navigator.language || "en"];
  return all.map(matchLanguage).find(lang => lang.startsWith("zh")) ?? "system";
}

function requestedLanguage(selected = selectedLanguage()): Lang {
  return selected === "system" ? matchLanguage(navigator.languages?.[0] ?? navigator.language ?? "en") : selected;
}

export function currentLanguage(): Lang {
  const requested = requestedLanguage();
  return ready(requested) ? requested : loadedLanguage ?? requested;
}

let languageChange = 0;
export function setLanguage(value: LangSetting) {
  const change = ++languageChange;
  void prepareLanguage(requestedLanguage(value)).then(() => {
    if (change === languageChange) { dataPatterns = null; setPref(LANGUAGE_KEY, value); }
  });
}

// Other WebViews share the preference, but have their own module cache.
window.addEventListener("storage", (event) => {
  if (event.key !== LANGUAGE_KEY && event.key !== null) return;
  void prepareLanguage().then(() => { dataPatterns = null; invalidatePrefs(); });
});

export function isChinese(): boolean {
  return currentLanguage().startsWith("zh");
}

function lookup(key: string, lang = currentLanguage()): string {
  if (lang === "zh") return key;
  const own = table(lang)[key];
  if (own !== undefined) return own;
  if (lang === "zh-Hant-HK" && table("zh-Hant")[key] !== undefined) return table("zh-Hant")[key];
  if (lang !== "en" && table("en")[key] !== undefined) return table("en")[key];
  return key;
}

/** `%@` 按顺序、`%1$@` 按位置取参数，`%%` 是百分号本身。 */
export function format(template: string, args: unknown[]): string {
  const values = args.map((value) => String(value));
  let next = 0;
  return template.replace(/%(%|@|(\d+)\$@)/g, (_match, token: string, position?: string) => {
    if (token === "%") return "%";
    if (token === "@") return values[next++] ?? "";
    const index = Number(position) - 1;
    return values[index] ?? "";
  });
}

/** 界面文案：L("防休眠")、L("额度来源 %@ · %@", source, updated)。 */
export function L(key: string, ...args: unknown[]): string {
  const value = lookup(key);
  return args.length ? format(value, args) : value;
}

const templateCJK = /[一-鿿]/;
let dataPatterns: { key: string; regex: RegExp }[] | null = null;

function patterns() {
  if (dataPatterns) return dataPatterns;
  const result: { key: string; regex: RegExp }[] = [];
  const lang = currentLanguage();
  const templates = lang === "zh" || lang.startsWith("zh-") ? "zh-Hant" : bundledEnglish ? lang : "en";
  for (const key of Object.keys(table(templates))) {
    if (!key.includes("%@")) continue;
    const pieces = key.split("%@");
    if (!templateCJK.test(pieces.join(""))) continue;
    const body = pieces
      .map((piece) => piece.replace(/%%/g, "%").replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
      .join("(.+?)");
    result.push({ key, regex: new RegExp(`^${body}$`) });
  }
  result.sort((a, b) => b.key.length - a.key.length);
  dataPatterns = result;
  return result;
}

/** 翻译采集器给的中文文案（额度窗口名、成就描述……），查不到时套带 %@ 的模板。 */
export function data(text: string): string {
  return dataInLanguage(text, currentLanguage());
}

function dataInLanguage(text: string, lang: Lang): string {
  if (!text || lang === "zh") return text;
  const exact = lookup(text, lang);
  if (exact !== text) return exact;
  // Every template has at least one literal CJK character. Model IDs commonly have none.
  if (!templateCJK.test(text)) return text;
  for (const { key, regex } of patterns()) {
    const match = regex.exec(text);
    if (!match) continue;
    const translated = lookup(key, lang);
    if (translated === key) return text;
    return format(translated, match.slice(1).map((arg) => dataInLanguage(arg, lang)));
  }
  return text;
}

/** Translates multi-line collector output (e.g. the price update report) line by line. */
export function dataLines(text: string): string {
  return text
    .split(/\r?\n/)
    .map((line) => data(line.trim()))
    .filter(Boolean)
    .join("\n");
}
