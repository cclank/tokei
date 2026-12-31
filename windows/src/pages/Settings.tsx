// 同一组导航保留编辑中的字段，未访问的页面不挂载原生权限控件。
import { memo, useEffect, useRef, useState } from "react";
import { CARDS } from "../cards/registry";
import type { CardSpec } from "../cards/spec";
import { call, inTauri } from "../lib/collector";
import { L, LANGUAGE_KEY, selectedLanguage, setLanguage, type LangSetting } from "../lib/i18n";
import { autostartEnabled, openExternal, setAutostart, updateTokeiConfig } from "../lib/native";
import { getPref, setPref, usePrefsVersion } from "../lib/prefs";
import { useRefreshUsage, useUsageStore } from "../lib/store";
import { Icon } from "../ui/Icon";
import { FONT_SIZE_KEY, fs, rgba, T, Theme } from "../ui/theme";
import { CARD_CONFIG_KEYS, minimaxKeyStored, writeCollectorFlag } from "./settings/collectorConfig";
import { PrivacySection } from "./settings/PrivacySection";
import { Note, SIcon, Segmented, SettingsSection, StackedValue, TintToggleRow, ToggleGrid, ToggleRow } from "./settings/controls";
import { DiagnosticsSection, PricingSection } from "./settings/MaintenanceSections";
import { ProviderQuotaSection } from "./settings/ProviderQuotaSection";
import { DoubaoWorkQuotaSection } from "./settings/DoubaoWorkQuotaSection";
import { antigravityTraySettings, TRAY_QUOTA_SOURCES, trayQuotaEnabled } from "../lib/trayQuota";
import type { Usage } from "../lib/types";
import { MENU_BAR_CONTENT_KEY, TOKEN_PERIOD_KEY, tokenPeriod, TRAY_TOKEN_SOURCES, trayContent, trayTokenEnabled } from "../lib/trayTokens";
import { normalizeTrayClickAction, openQuickPanel, TRAY_CLICK_KEY, type TrayClickAction } from "../lib/surface";

const GITHUB_URL = "https://github.com/cclank/tokei";

/** AppLanguage.allCases 与各自的选项名：各语言用自己的写法，切到任何语言都认得出来。 */
const LANGUAGE_OPTIONS: { value: LangSetting; label: () => string }[] = [
  { value: "system", label: () => L("跟随系统") },
  { value: "zh", label: () => "简体中文" }, // l10n-ignore
  { value: "zh-Hant", label: () => "繁體中文" }, // l10n-ignore
  { value: "zh-Hant-HK", label: () => "繁體中文（香港）" }, // l10n-ignore
  { value: "en", label: () => "English" },
  { value: "fr", label: () => "Français" },
  { value: "ja", label: () => "日本語" }, // l10n-ignore
  { value: "ko", label: () => "한국어" },
];

/** 「显示卡片」的顺序照 Mac 版设置页（与首页卡片顺序在末尾几张上不同）。 */
const SETTINGS_CARD_ORDER = [
  "claude", "codex", "gemini", "zed", "kiro", "cursor", "grok", "sub2api", "orcarouter", "zai", "grok-bot", "doubaowork",
  "qoder", "qoderwork", "qodercli", "qodercli_cn", "hermes", "zcode", "mimocode", "deveco", "openclaw",
  "pi", "prime_agent", "workbuddy", "workbuddy-ai", "codebuddy", "deepseek_harness", "opencode",
  "qwencode", "qwenwork", "kimicode", "musecode", "cmdcode", "reasonix", "trae_cli", "copilot", "devin", "minimax",
];

/** 设置页上的名字与卡片「未检测到本地数据」里的名字不同的几张。 */
const CARD_LABELS: Record<string, () => string> = {
  gemini: () => "Gemini / Antigravity",
  qwenwork: () => L("千问办公"),
};

function cardLabel(spec: CardSpec): string {
  const override = CARD_LABELS[spec.id];
  if (override) return override();
  return typeof spec.name === "function" ? spec.name() : spec.name;
}

function settingsCards(): CardSpec[] {
  const rank = (spec: CardSpec) => {
    const index = SETTINGS_CARD_ORDER.indexOf(spec.id);
    return index < 0 ? SETTINGS_CARD_ORDER.length + CARDS.indexOf(spec) : index;
  };
  return [...CARDS].sort((a, b) => rank(a) - rank(b));
}

const sortedCards = settingsCards();
const trayKeys = [MENU_BAR_CONTENT_KEY, TOKEN_PERIOD_KEY, ...TRAY_TOKEN_SOURCES.map(s => s.key), ...TRAY_QUOTA_SOURCES.map(s => s.key)];

function GitHubMark({ size }: { size: number }) {
  return (
    <svg width={size} height={size} viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">
      <path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z" />
    </svg>
  );
}

function SettingsHeader({ onClose }: { onClose?: () => void }) {
  const [version, setVersion] = useState<string | null>(null);
  useEffect(() => {
    if (!inTauri) return;
    import("@tauri-apps/api/app")
      .then(({ getVersion }) => getVersion())
      .then(setVersion)
      .catch(() => setVersion(null));
  }, []);
  return (
    <div style={{ display: "flex", alignItems: "center", gap: 10, paddingBottom: 2 }}>
      <span
        style={{
          width: 30,
          height: 30,
          borderRadius: 15,
          flex: "none",
          display: "grid",
          placeItems: "center",
          background: rgba(Theme.claude, 0.16),
          color: rgba(Theme.claude),
        }}
      >
        <Icon name="gearshape.fill" size={fs(13)} strokeWidth={2.4} />
      </span>
      <div style={{ display: "flex", flexDirection: "column", gap: 1, minWidth: 0 }}>
        <div style={{ display: "flex", alignItems: "baseline", gap: 6 }}>
          <span style={{ fontSize: fs(15), fontWeight: 700, color: T.primary }}>{L("设置")}</span>
          {version && <span style={{ fontSize: fs(9), fontFamily: "var(--mono)", color: T.tertiary }}>v{version}</span>}
        </div>
      </div>
      <div style={{ flex: 1 }} />
      <button className="st-circle" title="GitHub" onClick={() => void openExternal(GITHUB_URL)} style={{ width: 24, height: 24 }}>
        <GitHubMark size={13} />
      </button>
      {onClose && (
        <button className="st-circle" title={L("关闭设置")} onClick={onClose} style={{ width: 24, height: 24 }}>
          <Icon name="xmark" size={fs(10)} strokeWidth={3} />
        </button>
      )}
    </div>
  );
}

function CardVisibilityToggle({ spec, toggle }: { spec: CardSpec; toggle: (spec: CardSpec, enabled: boolean) => void }) {
  usePrefsVersion([spec.visibleKey]);
  return <TintToggleRow toolID={spec.id} name={cardLabel(spec)} tint={spec.tint}
    on={getPref(spec.visibleKey, spec.visibleDefault)} onChange={enabled => toggle(spec, enabled)} />;
}

/** 显示卡片：开关就是首页卡片的显示偏好，几张卡同时决定采集脚本要不要去查它的额度。 */
function AgentsSection() {
  const [query, setQuery] = useState("");
  const term = query.trim().toLowerCase();
  const matches = sortedCards.filter(spec => !term || spec.id.includes(term) || cardLabel(spec).toLowerCase().includes(term));
  const refresh = useRefreshUsage();
  usePrefsVersion(["showKiro"]);
  const [kiroError, setKiroError] = useState(false);
  const toggle = (spec: CardSpec, enabled: boolean) => {
    const configKey = CARD_CONFIG_KEYS[spec.visibleKey];
    if (spec.visibleKey === "showKiro") {
      void updateTokeiConfig({ [configKey]: enabled }).then(() => {
        setPref(spec.visibleKey, enabled);
        setKiroError(false);
        refresh();
      }, () => setKiroError(true));
      return;
    }
    setPref(spec.visibleKey, enabled);
    if (!configKey) return;
    if (spec.visibleKey === "showQoderIde") {
      void writeCollectorFlag(configKey, enabled);
    } else if (spec.visibleKey === "showMiniMax") {
      // MiniMax 额度要联网：卡片开着且填过 Key 才查。
      void minimaxKeyStored()
        .then((stored) => writeCollectorFlag(configKey, enabled && stored))
        .then(refresh);
    } else {
      void writeCollectorFlag(configKey, enabled).then(refresh);
    }
  };
  return (
    <SettingsSection icon="square.grid.2x2" title={L("显示卡片")}>
      <div className="st-search" style={{ fontSize: fs(11.5) }}>
        <SIcon name="magnifyingglass.circle" size={13} />
        <input type="text" autoComplete="off" value={query} onChange={event => setQuery(event.target.value)}
          aria-label={L("搜索工具")} placeholder={L("搜索工具")} />
        {query && <button type="button" className="st-circle" aria-label={L("清除搜索")} onClick={() => setQuery("")}>
          <Icon name="xmark" size={10} />
        </button>}
      </div>
      {!matches.length && <Note>{L("未找到匹配的工具")}</Note>}
      <ToggleGrid>
        {matches.map((spec) => (
          <CardVisibilityToggle key={spec.id} spec={spec} toggle={toggle} />
        ))}
      </ToggleGrid>
      {kiroError ? <Note>{L("无法保存 Kiro 设置，请检查本机配置文件。")}</Note> :
        getPref("showKiro", false) && matches.some(spec => spec.id === "kiro") && <Note>{L("通过已登录的 Kiro CLI 查询 /usage，每 10 分钟刷新一次。额度仅在本机显示。")}</Note>}
    </SettingsSection>
  );
}

function AppearanceSection() {
  usePrefsVersion([TRAY_CLICK_KEY]);
  const fontSize = getPref<string>(FONT_SIZE_KEY, "small") === "large" ? "large" : "small";
  const trayAction = normalizeTrayClickAction(getPref(TRAY_CLICK_KEY, "quick"));
  const [savingTray, setSavingTray] = useState(false);
  const [trayError, setTrayError] = useState<string | null>(null);
  useEffect(() => {
    let disposed = false;
    void call<TrayClickAction>("get_tray_click_action").then((action) => {
      if (!disposed && action) setPref(TRAY_CLICK_KEY, normalizeTrayClickAction(action));
    }).catch((err) => { if (!disposed) setTrayError(String(err)); });
    return () => { disposed = true; };
  }, []);
  const changeTrayAction = async (action: TrayClickAction) => {
    if (savingTray) return;
    setSavingTray(true);
    setTrayError(null);
    try {
      const saved = await call<TrayClickAction>("set_tray_click_action", { action });
      setPref(TRAY_CLICK_KEY, saved ?? action);
    } catch (err) {
      setTrayError(String(err));
    } finally {
      setSavingTray(false);
    }
  };
  return (
    <SettingsSection icon="textformat.size" title={L("界面")}>
      <StackedValue title={L("语言")}>
        <select
          className="st-select"
          aria-label={L("语言")}
          value={selectedLanguage()}
          onChange={(event) => setLanguage(event.target.value as LangSetting)}
          style={{ fontSize: fs(10) }}
        >
          {LANGUAGE_OPTIONS.map((option) => (
            <option key={option.value} value={option.value}>
              {option.label()}
            </option>
          ))}
        </select>
      </StackedValue>
      <StackedValue title={L("点击托盘图标")}>
        <div aria-busy={savingTray} style={savingTray ? { pointerEvents: "none", opacity: 0.65 } : undefined}>
          <Segmented
            label={L("点击托盘图标")}
            value={trayAction}
            onChange={(value) => void changeTrayAction(value)}
            options={[
              { value: "quick", label: L("快捷面板") },
              { value: "window", label: L("主窗口") },
            ]}
          />
        </div>
      </StackedValue>
      <button type="button" className="st-action" onClick={() => void openQuickPanel()} style={{ fontSize: fs(10), alignSelf: "flex-end" }}>{L("预览")}</button>
      {trayError && <Note>{trayError}</Note>}
      <StackedValue title={L("字体大小")}>
        <Segmented
          label={L("字体大小")}
          value={fontSize}
          onChange={(value) => setPref(FONT_SIZE_KEY, value)}
          options={[
            { value: "small", label: L("小") },
            { value: "large", label: L("大") },
          ]}
        />
      </StackedValue>
    </SettingsSection>
  );
}

/**
 * Mac「菜单栏」的对应配置：Windows 通过托盘悬停提示展示额度或 Token，
 * 共用来源和周期偏好；菜单栏文字样式与信息量仅在 Mac 上提供。
 */
export function TrayQuotaSection({ usage = null }: { usage?: Usage | null } = {}) {
  usePrefsVersion(trayKeys);
  const content = trayContent();
  return (
    <SettingsSection icon="menubar.rectangle" title={L("托盘显示")}>
      <StackedValue title={L("显示内容")}>
        <Segmented label={L("显示内容")} value={content} options={[
          { value: "quota", label: L("额度百分比") },
          { value: "tokens", label: L("Token 用量") },
        ]} onChange={value => setPref(MENU_BAR_CONTENT_KEY, value)} />
      </StackedValue>
      {content === "tokens" ? <>
        <StackedValue title={L("用量范围")}>
          <Segmented label={L("用量范围")} value={tokenPeriod()} options={[
            { value: "today", label: L("今日") },
            { value: "cycle", label: L("本周期") },
          ]} onChange={value => setPref(TOKEN_PERIOD_KEY, value)} />
        </StackedValue>
        <StackedValue title={L("用量来源")}>
          <ToggleGrid>{TRAY_TOKEN_SOURCES.map(source => <TintToggleRow key={source.id} toolID={source.id}
            name={source.label} tint={source.tint} on={trayTokenEnabled(source)}
            onChange={enabled => setPref(source.key, enabled)} />)}</ToggleGrid>
        </StackedValue>
        <Note>{L("今日沿用卡片的统计范围。本周期按实际额度重置时间统计：Claude、Codex 为周周期，Grok 为周/月周期。没有匹配的周期记录时显示「—」。")}</Note>
        {getPref("menuBarTokenAntigravity", false) && <Note>{L("Gemini / Antigravity 的今日用量包含 Gemini CLI；本周期为 Antigravity 各周额度池的本机用量合计。")}</Note>}
      </> : <>
        <ToggleGrid>
          {TRAY_QUOTA_SOURCES.map((source) => (
            <TintToggleRow key={source.id} toolID={source.id.startsWith("kimi") ? "kimicode" : source.id.replace(/5h|Week|Fable$/, "")}
              name={source.label()} tint={source.tint}
              on={trayQuotaEnabled(source)} onChange={(enabled) => setPref(source.key, enabled)} />
          ))}
        </ToggleGrid>
        <StackedValue title="Antigravity">
          {antigravityTraySettings(usage).map((source) => (
            <TintToggleRow key={source.id} toolID="antigravity" name={source.settingsLabel()} tint={source.tint}
              on={trayQuotaEnabled(source)} onChange={(enabled) => setPref(source.key, enabled)} />
          ))}
        </StackedValue>
      </>}
      <Note>{L("Windows 通过托盘悬停提示展示所选数据。")}</Note>
    </SettingsSection>
  );
}

function LiveTrayQuotaSection() {
  const { usage } = useUsageStore();
  return <TrayQuotaSection usage={usage} />;
}

/** 「登录时启动」= Windows 的开机自启（tauri-plugin-autostart）。 */
function SystemSection() {
  const [enabled, setEnabled] = useState<boolean | null>(null);
  const [error, setError] = useState("");
  useEffect(() => {
    const load = () =>
      autostartEnabled()
        .then(setEnabled)
        .catch((err) => {
          setEnabled(false);
          setError(String(err));
        });
    void load();
    // 托盘右键菜单里也能勾「登录时启动」，面板再次弹出时按实际状态刷新。
    window.addEventListener("focus", load);
    return () => window.removeEventListener("focus", load);
  }, []);
  const toggle = async (next: boolean) => {
    setError("");
    try {
      await setAutostart(next);
      setEnabled(await autostartEnabled());
    } catch (err) {
      setError(String(err));
      setEnabled(await autostartEnabled().catch(() => !next));
    }
  };
  return (
    <SettingsSection icon="gearshape.2" title={L("系统")}>
      <ToggleRow title={L("登录时启动")} on={enabled === true} disabled={enabled === null} onChange={(next) => void toggle(next)} />
      {error && <Note color={rgba(Theme.red, 0.85)}>{error}</Note>}
    </SettingsSection>
  );
}

const categories = [
  { id: "general", icon: "gearshape.2", title: () => L("通用"), compact: () => L("通用") },
  { id: "cards", icon: "square.grid.2x2", title: () => L("卡片"), compact: () => L("卡片") },
  { id: "tray", icon: "menubar.rectangle", title: () => L("托盘显示"), compact: () => L("托盘") },
  { id: "privacy", icon: "lock.shield", title: () => L("隐私与额度"), compact: () => L("隐私") },
  { id: "data", icon: "stethoscope", title: () => L("诊断与价格"), compact: () => L("维护") },
] as const;
type Category = typeof categories[number]["id"];

export default memo(function SettingsPage({ onClose }: { onClose?: () => void } = {}) {
  usePrefsVersion([LANGUAGE_KEY, FONT_SIZE_KEY]);
  const header = useRef<HTMLDivElement>(null);
  const [active, setActive] = useState<Category>("general");
  const [visited, setVisited] = useState<readonly Category[]>(["general"]);
  const select = (next: Category) => {
    setVisited(current => current.includes(next) ? current : [...current, next]);
    setActive(next);
    header.current?.closest(".panel-scroll")?.scrollTo({ top: 0 });
  };
  return (
    <div className="st-page">
      <div className="st-pinned" ref={header}>
        <SettingsHeader onClose={onClose} />
        <nav className="st-nav" aria-label={L("设置")}>
          {categories.map(category => (
            <button type="button" key={category.id} aria-pressed={category.id === active}
              aria-label={category.title()} title={category.title()}
              style={{ fontSize: fs(11.5) }} onClick={() => select(category.id)}>
              <SIcon name={category.icon} size={fs(12)} />
              <span className="st-full">{category.title()}</span>
              <span className="st-short">{category.compact()}</span>
            </button>
          ))}
        </nav>
      </div>
      <div hidden={active !== "general"}>
        <div className="st-pair"><AppearanceSection /><SystemSection /></div>
      </div>
      {visited.includes("cards") && <div hidden={active !== "cards"}><AgentsSection /></div>}
      {visited.includes("tray") && <div hidden={active !== "tray"}><LiveTrayQuotaSection /></div>}
      {visited.includes("privacy") && <div hidden={active !== "privacy"}>
        <div className="st-pair">
          <div className="st-stack"><PrivacySection /><DoubaoWorkQuotaSection /></div>
          <ProviderQuotaSection />
        </div>
      </div>}
      {visited.includes("data") && <div hidden={active !== "data"}>
        <div className="st-pair"><DiagnosticsSection /><PricingSection /></div>
      </div>}
    </div>
  );
});
