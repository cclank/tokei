import Foundation

@main
struct LocalizationCheck {
    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        // 中文：key 原样返回，带参数的照常替换，%% 还原成 %
        L10n.forcedLanguage = .zh
        expect(L("防休眠") == "防休眠", "Chinese returns the key itself")
        expect(L("已用 %@%%", "38") == "已用 38%", "Chinese formats arguments: \(L("已用 %@%%", "38"))")
        expect(L10n.data("连续 12 天") == "连续 12 天", "Chinese leaves collector text alone")

        // Match script and region without changing the user's defaults.
        let locales: [(String, AppLanguage)] = [
            ("zh", .zh), ("zh-CN", .zh), ("zh-Hans-HK", .zh), ("zh-SG", .zh),
            ("zh-Hant", .zhHant), ("zh-Hant-TW", .zhHant), ("zh_TW", .zhHant), ("zh-MO", .zhHant),
            ("zh-HK", .zhHK), ("zh-Hant-HK", .zhHK), ("zh_Hant_HK", .zhHK), ("yue-Hant-HK", .zhHK),
            ("en-HK", .en), ("zh-Hant-TW-u-rg-hkzzzz", .zhHant), ("fr-CA", .fr),
            ("ja-JP", .ja), ("ko-KR", .ko), ("de-DE", .en)
        ]
        for (tag, language) in locales {
            expect(AppLanguage.matching(tag) == language, "locale matching: \(tag)")
        }
        expect(AppLanguage.initialSelection(preferred: ["en-HK", "zh-Hant-HK", "zh-CN"]) == .zhHK,
               "First Chinese preference keeps its region")
        expect(AppLanguage.initialSelection(preferred: ["en-HK", "fr"]) == .system, "No Chinese preference")
        expect(AppLanguage(rawValue: "zh") == .zh, "existing Simplified preference survives")
        for lang in [AppLanguage.zhHant, .zhHK] {
            L10n.forcedLanguage = lang
            expect(L10n.isChinese && Fmt.human(1_500_000_000) == "15.0億", "Traditional units")
            expect(Fmt.weekdayLabels.first == "一", "Traditional weekday")
            expect(L("设置") == "設定", "Traditional and Hong Kong share settings")
            expect(L10n.data("连续 12 天") == "連續 12 天", "collector template")
            expect(L10n.data("单日 10 亿 token") == "單日 10 億 token", "collector token unit")
            expect(L10n.syncOutput("多设备同步完成") == "多裝置同步完成", "sync output")
            expect(L("已用 %@%%", 32) == "已用 32%", "percent formatting")
            expect(L10n.data("主项目占 65%") == (lang == .zhHK ? "主項目佔 65%" : "主專案佔 65%"),
                   "localized project term in a collector template")
            expect(L("隐私与额度") == (lang == .zhHK ? "私隱與額度" : "隱私權與額度"), "privacy settings")
            expect(L("你的 %@ 年度小票已出", 2026) == (lang == .zhHK ? "你的 2026 年度收據已準備好" : "你的 2026 年度收據已備妥"),
                   "story banner uses the selected locale")
        }

        // Hong Kong uses standard written Chinese in the app and on shared receipts.
        L10n.forcedLanguage = .zhHK
        expect(L("打印") == "查看收據", "Shared Traditional Chinese action")
        expect(L("菜单栏") == "選單列" && L("菜单栏样式") == "選單列樣式", "Hong Kong menu bar labels")
        expect(L("账号") == "帳戶" && L("项目足迹") == "項目足跡", "Hong Kong terminology")
        expect(L("已连续用机 %@ 分钟,起来活动一下 🧍", 45) == "你已連續使用電腦 45 分鐘，請起來活動一下。🧍",
               "Written reminder")
        expect(L("我的用量高峰在 %@。", "22:00") == "我的用量高峰時段是 22:00。", "Written share caption")
        expect(L("%@ 那天，我的 token 用量是平日的 %@。", "11月12日", L("%@×", "14.5"))
                == "11月12日當天，我的 token 用量是平常的 14.5 倍。", "Written highlight with both values")

        // 英文
        L10n.forcedLanguage = .en
        expect(L("防休眠") == "Caffeine", "English lookup: \(L("防休眠"))")
        expect(L("已用 %@%%", "38") == "Used 38%", "English formats: \(L("已用 %@%%", "38"))")
        expect(L("这句词表里没有") == "这句词表里没有", "unknown keys fall back to the original")

        // 法文缺的词条回退英文，而不是中文
        L10n.forcedLanguage = .fr
        expect(L("Grok 登录已过期") == "Grok login expired",
               "French falls back to English: \(L("Grok 登录已过期"))")
        expect(L("设置") != "设置" && L("设置") != "Settings", "French has its own entry for 设置")

        // 按位置的占位符让译文可以调换语序
        expect(L10n.format("%2$@ – %1$@ %%", ["a", "b"]) == "b – a %", "positional placeholders")
        expect(L10n.format("%@ / %@", [1, 2]) == "1 / 2", "non-string arguments")

        // 采集器文案：精确匹配、套模板、参数里的中文一并翻译
        L10n.forcedLanguage = .en
        expect(L10n.data("5 小时") == "5 hours", "exact collector key: \(L10n.data("5 小时"))")
        expect(L10n.data("连续 12 天") == "12-day streak", "template: \(L10n.data("连续 12 天"))")
        expect(L10n.data("主项目占 64%") == "Main project 64%",
               "template with a literal percent: \(L10n.data("主项目占 64%"))")
        expect(L10n.data("合成 (Claude)") == "Synthetic (Claude)",
               "template args pass through: \(L10n.data("合成 (Claude)"))")
        expect(L10n.data("%@ token") == "%@ tokens", "an exact ASCII key still uses the language table")
        expect(L10n.data("Opus 5.5") == "Opus 5.5", "non-Chinese data is untouched")

        // Price update report: several collector lines, each translated on its own.
        let priceReport = "已更新 454 个在线模型，保留 144 个历史模型 → /tmp/pricing.json\n"
            + "已核对 12 个 OpenAI 官方模型价格\n"
        expect(L10n.dataLines(priceReport)
                == "Updated 454 active models, kept 144 retired models → /tmp/pricing.json\n"
                + "Verified official prices for 12 OpenAI models",
               "price update report: \(L10n.dataLines(priceReport))")
        expect(L10n.dataLines("已更新 454 个在线模型 → /tmp/pricing.json")
                == "Updated 454 active models → /tmp/pricing.json",
               "price update without retired models")
        L10n.forcedLanguage = .zh
        expect(L10n.dataLines(priceReport + "\n")
                == priceReport.trimmingCharacters(in: .newlines),
               "Chinese keeps the price update report as is")
        L10n.forcedLanguage = .en

        // 数字单位：中文用「亿」，其他语言用 B
        L10n.forcedLanguage = .zh
        expect(Fmt.human(1_500_000_000) == "15.0亿", "Chinese uses 亿: \(Fmt.human(1_500_000_000))")
        L10n.forcedLanguage = .en
        expect(Fmt.human(1_500_000_000) == "1.5B", "English uses B: \(Fmt.human(1_500_000_000))")
        expect(Fmt.human(250_000_000) == "250.0M", "English keeps M below a billion")
        expect(Fmt.weekdayLabels.first == "Mon" && Fmt.weekdayLabels.count == 7,
               "English weekdays start on Monday: \(Fmt.weekdayLabels)")
        L10n.forcedLanguage = .zh
        expect(Fmt.weekdayLabels == ["一", "二", "三", "四", "五", "六", "日"], "Chinese weekdays")

        // Sync detail: script messages are translated, Git's own lines pass through.
        let syncFailure = "From github.com:someone/tokei-data\n"
            + "Tokei sync error: 同步仓库必须位于 main 分支，当前为 feature/x"
        L10n.forcedLanguage = .en
        expect(L10n.syncOutput(syncFailure)
                == "From github.com:someone/tokei-data\n"
                + "Tokei sync error: The sync repository must be on the main branch; currently on feature/x",
               "sync failure detail: \(L10n.syncOutput(syncFailure))")
        expect(L10n.syncOutput("检测到其他设备同时更新，正在重试 2/3\n多设备同步完成")
                == "Another device updated at the same time; retrying 2/3\nMulti-device sync complete",
               "sync progress lines: \(L10n.syncOutput("检测到其他设备同时更新，正在重试 2/3\n多设备同步完成"))")
        expect(L10n.syncOutput("Tokei sync error: 无法检查本地提交 abc123 的本机快照")
                == "Tokei sync error: Cannot inspect this device’s snapshot in local commit abc123",
               "the longer commit template wins")
        expect(L10n.syncOutput("Tokei sync error: 检测到未完成的 MERGE_HEAD，已停止且未改动仓库")
                == "Tokei sync error: Found an unfinished MERGE_HEAD; stopped without changing the repository",
               "operation name is kept")
        L10n.forcedLanguage = .zh
        expect(L10n.syncOutput(syncFailure) == syncFailure, "Chinese keeps the sync detail as is")

        print("localization checks passed")
    }
}
