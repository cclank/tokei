import { L } from "../lib/i18n";
import { getRange, type TokenUsageStat } from "../lib/types";
import { CardHead, EmptyHint, QuotaStateNotice, ThinDivider, VStack } from "../ui/kit";
import { fs, T, Theme } from "../ui/theme";
import { ProviderQuotaContent, type ProviderQuotaStat } from "./providerQuota";
import type { CardContext, CardSpec } from "./spec";
import { EMPTY_TOKEN_RANGE, TokenUsageBody } from "./tokenUsage";

type QuotaStatus = "missing_key" | "invalid_key" | "no_subscription" | "unavailable";
type OpenCodeQuota = ProviderQuotaStat & { status?: QuotaStatus };

interface OpenCodeStat extends Partial<TokenUsageStat> {
  quota?: OpenCodeQuota | null;
}

const REMAINING_TITLES = new Map([
  ["opencode-go-5h", "5h 剩余"], // l10n-ignore
  ["opencode-go-weekly", "周剩余"], // l10n-ignore
  ["opencode-go-monthly", "月剩余"], // l10n-ignore
]);

function openCodeRange({ usage, range }: CardContext) {
  const stat = usage.opencode as OpenCodeStat | undefined;
  return getRange(stat?.ranges, range, EMPTY_TOKEN_RANGE);
}

function openCodeQuota({ usage, pref }: CardContext): OpenCodeQuota | undefined {
  // Hide old in-flight readings immediately after the user turns lookup off.
  if (pref<boolean | null>("openCodeGoQuotaEnabled", null) === false) return undefined;
  const stat = usage.opencode as OpenCodeStat | undefined;
  const quota = stat?.quota;
  return typeof quota?.available === "boolean" ? quota : undefined;
}

function quotaIssue(status?: QuotaStatus): string {
  switch (status) {
    case "missing_key": return L("请打开已登录的 OpenCode。");
    case "invalid_key": return L("OpenCode Go 密钥验证失败。请检查 OpenCode 中配置的 Go 密钥。");
    case "no_subscription": return L("此密钥无权查询 OpenCode Go 额度。请检查密钥权限和 Go 或 Go Plus 订阅状态。");
    default: return L("暂时无法查询 OpenCode Go 额度。");
  }
}

function OpenCodeCard({ ctx }: { ctx: CardContext }) {
  const range = openCodeRange(ctx);
  const sessions = range.sessions ?? 0;
  const hasUsage = sessions > 0;
  const quota = openCodeQuota(ctx);
  const tint = Theme.opencode;
  return (
    <VStack>
      <CardHead title="OpenCode" tint={tint} sessions={sessions} />
      {hasUsage && <TokenUsageBody r={range} tint={tint} ctx={ctx} />}
      {!hasUsage && !quota && <EmptyHint />}
      {quota && (
        <>
          {hasUsage && <ThinDivider />}
          {quota.available ? (
            <>
              <span style={{ fontSize: fs(10), fontWeight: 600, color: T.secondary }}>{L("订阅额度")}</span>
              <ProviderQuotaContent
                quota={{
                  ...quota,
                  windows: quota.windows?.map((window) => ({
                    ...window,
                    title: REMAINING_TITLES.get(window.id ?? "") ?? window.title,
                  })),
                }}
                tint={tint}
                expiresAtReset
              />
            </>
          ) : (
            <QuotaStateNotice title={L("暂未获取到额度数据")} detail={quotaIssue(quota.status)}
              source="OpenCode Go" updated={quota.updated} tint={tint} warning={quota.status === "invalid_key"} />
          )}
        </>
      )}
    </VStack>
  );
}

export const opencodeCard: CardSpec = {
  id: "opencode",
  name: "OpenCode",
  visibleKey: "showOpenCode",
  visibleDefault: true,
  tint: Theme.opencode,
  active: (ctx) => (openCodeRange(ctx).sessions ?? 0) > 0 || openCodeQuota(ctx) !== undefined,
  copyable: (ctx) => (openCodeRange(ctx).sessions ?? 0) > 0,
  render: (ctx) => <OpenCodeCard ctx={ctx} />,
};
