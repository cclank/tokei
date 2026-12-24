import AppKit
import CryptoKit
import Foundation
import SwiftUI

enum AntigravityAccountStatusTone: Equatable {
    case ready
    case cooling
    case exhausted
}

enum AntigravityAccountStatus: Equatable {
    case recovered(resetWindows: [ProviderQuotaWindow])
    case available
    case cooling(nextResetAt: Int?)
    case weeklyExhausted(resetAt: Int?)
    case unknown

    var priorityRank: Int {
        switch self {
        case .recovered: return 0
        case .available: return 1
        case .cooling: return 2
        case .weeklyExhausted: return 3
        case .unknown: return 4
        }
    }

    var tone: AntigravityAccountStatusTone {
        switch self {
        case .recovered, .available: return .ready
        case .cooling, .unknown: return .cooling
        case .weeklyExhausted: return .exhausted
        }
    }
}

struct AntigravityAccountDetailRow: Identifiable, Equatable {
    enum Tone: Equatable {
        case ready
        case exhausted
        case normal
        case muted
    }

    let id: String
    let title: String
    let value: String
    let tone: Tone
}

struct AntigravityAccountEvaluation: Identifiable, Equatable {
    let snapshot: AntigravityAccountSnapshot
    let status: AntigravityAccountStatus
    let badgeText: String
    let detailRows: [AntigravityAccountDetailRow]
    let nextNotificationReset: Int?

    var id: String { snapshot.id }
}

enum AntigravityAccountMonitor {
    private static let formatterLock = NSLock()
    private static let hourMinuteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let monthDaySlashFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd"
        return f
    }()
    private static let monthDayTimeSlashFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    static func hourMinute(_ epoch: Int) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return hourMinuteFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    static func monthDaySlash(_ epoch: Int) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return monthDaySlashFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    static func monthDayTimeSlash(_ epoch: Int) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return monthDayTimeSlashFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(epoch)))
    }

    static func shortPlanName(_ plan: String?) -> String? {
        guard let raw = plan?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        var value = raw
        for prefix in ["Google One AI ", "Google AI ", "Google "] {
            if value.lowercased().hasPrefix(prefix.lowercased()) {
                value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        if value.lowercased().hasSuffix(" tier") {
            value = String(value.dropLast(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.isEmpty ? raw : value
    }

    static func shortCountdown(to epoch: Int, now: Date = Date()) -> String {
        let seconds = Int(TimeInterval(epoch) - now.timeIntervalSince1970)
        if seconds <= 0 { return L("即将重置") }
        if seconds < 60 { return "<1m" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours >= 24 {
            let days = hours / 24
            let remHours = hours % 24
            return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
        }
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    static func isDepleted(_ window: ProviderQuotaWindow?) -> Bool {
        guard let window, window.usage_known, let remaining = window.resolvedRemainingPct else { return false }
        return remaining <= 0
    }

    static func hasReset(_ window: ProviderQuotaWindow?, nowEpoch: Int) -> Bool {
        guard let reset = window?.reset, reset > 0 else { return false }
        return nowEpoch >= reset
    }

    /// 评估单个历史 Antigravity 账号在 `now` 时刻的恢复状态、胶囊文案及详情行。
    static func evaluate(
        _ snapshot: AntigravityAccountSnapshot,
        now: Date = Date()
    ) -> AntigravityAccountEvaluation {
        let nowEpoch = Int(now.timeIntervalSince1970)
        let geminiWeekly = snapshot.window(id: "antigravity-gemini-weekly")
        let gemini5h = snapshot.window(id: "antigravity-gemini-5h")
        let thirdPartyWeekly = snapshot.window(id: "antigravity-3p-weekly")
        let thirdParty5h = snapshot.window(id: "antigravity-3p-5h")
        let argonWeekly = snapshot.window(id: "antigravity-gemini-argon-weekly")

        let geminiWeeklyDepleted = isDepleted(geminiWeekly)
        let geminiWeeklyResetPassed = geminiWeeklyDepleted && hasReset(geminiWeekly, nowEpoch: nowEpoch)
        let geminiWeeklyBlocking = geminiWeeklyDepleted && !geminiWeeklyResetPassed

        let thirdPartyWeeklyDepleted = isDepleted(thirdPartyWeekly)
        let thirdPartyWeeklyResetPassed = thirdPartyWeeklyDepleted && hasReset(thirdPartyWeekly, nowEpoch: nowEpoch)
        let thirdPartyWeeklyBlocking = thirdPartyWeeklyDepleted && !thirdPartyWeeklyResetPassed

        let status: AntigravityAccountStatus
        let nextNotificationReset: Int?

        let hasReading = [geminiWeekly, gemini5h, thirdPartyWeekly, thirdParty5h]
            .compactMap { $0 }.contains { $0.usage_known && $0.resolvedRemainingPct != nil }
        if !hasReading {
            status = .unknown
            nextNotificationReset = nil
        } else if geminiWeeklyBlocking {
            status = .weeklyExhausted(resetAt: geminiWeekly?.reset)
            nextNotificationReset = geminiWeekly?.reset.flatMap { $0 > nowEpoch ? $0 : nil }
        } else if geminiWeekly == nil && gemini5h == nil && thirdPartyWeeklyBlocking {
            status = .weeklyExhausted(resetAt: thirdPartyWeekly?.reset)
            nextNotificationReset = thirdPartyWeekly?.reset.flatMap { $0 > nowEpoch ? $0 : nil }
        } else {
            var recoveredWindows: [ProviderQuotaWindow] = []
            var activeCoolingResets: [Int?] = []

            if geminiWeeklyResetPassed, let geminiWeekly {
                recoveredWindows.append(geminiWeekly)
            }
            if isDepleted(gemini5h), let gemini5h {
                if hasReset(gemini5h, nowEpoch: nowEpoch) {
                    recoveredWindows.append(gemini5h)
                } else {
                    activeCoolingResets.append(gemini5h.reset)
                }
            }
            if thirdPartyWeeklyResetPassed, let thirdPartyWeekly {
                recoveredWindows.append(thirdPartyWeekly)
            }
            if isDepleted(thirdParty5h) && !thirdPartyWeeklyBlocking, let thirdParty5h {
                if hasReset(thirdParty5h, nowEpoch: nowEpoch) {
                    recoveredWindows.append(thirdParty5h)
                } else {
                    activeCoolingResets.append(thirdParty5h.reset)
                }
            }

            let gemini5hStillCooling = isDepleted(gemini5h) && !hasReset(gemini5h, nowEpoch: nowEpoch)
            let futureResets = activeCoolingResets.compactMap { reset -> Int? in
                guard let reset, reset > nowEpoch else { return nil }
                return reset
            }
            let earliestCoolingReset = futureResets.min()

            if !gemini5hStillCooling && !recoveredWindows.isEmpty {
                status = .recovered(resetWindows: recoveredWindows)
                nextNotificationReset = earliestCoolingReset
            } else if !activeCoolingResets.isEmpty {
                status = .cooling(nextResetAt: earliestCoolingReset)
                nextNotificationReset = earliestCoolingReset
            } else {
                status = .available
                nextNotificationReset = nil
            }
        }

        let badgeText: String = {
            switch status {
            case .unknown:
                return L("未知")
            case .recovered:
                return L("预计已恢复")
            case .available:
                return L("上次可用")
            case .cooling(let nextResetAt):
                if let nextResetAt {
                    return shortCountdown(to: nextResetAt, now: now)
                }
                return L("冷却中")
            case .weeklyExhausted(let resetAt):
                if let resetAt {
                    return L("周耗尽 · %@", monthDaySlash(resetAt))
                }
                return L("周耗尽")
            }
        }()

        var detailRows: [AntigravityAccountDetailRow] = []
        if let gemini5h {
            if geminiWeeklyBlocking {
                detailRows.append(AntigravityAccountDetailRow(
                    id: gemini5h.id,
                    title: gemini5h.title,
                    value: L("受周额度限制"),
                    tone: .muted
                ))
            } else {
                detailRows.append(detailRow(for: gemini5h, isWeekly: false, nowEpoch: nowEpoch))
            }
        }
        if let geminiWeekly {
            detailRows.append(detailRow(for: geminiWeekly, isWeekly: true, nowEpoch: nowEpoch))
        }
        if let thirdParty5h, isDepleted(thirdParty5h) {
            if thirdPartyWeeklyBlocking {
                detailRows.append(AntigravityAccountDetailRow(
                    id: thirdParty5h.id,
                    title: thirdParty5h.title,
                    value: L("受周额度限制"),
                    tone: .muted
                ))
            } else {
                detailRows.append(detailRow(for: thirdParty5h, isWeekly: false, nowEpoch: nowEpoch))
            }
        }
        if let thirdPartyWeekly, isDepleted(thirdPartyWeekly) {
            detailRows.append(detailRow(for: thirdPartyWeekly, isWeekly: true, nowEpoch: nowEpoch))
        }
        if let argonWeekly, isDepleted(argonWeekly) {
            detailRows.append(detailRow(for: argonWeekly, isWeekly: true, nowEpoch: nowEpoch))
        }

        return AntigravityAccountEvaluation(
            snapshot: snapshot,
            status: status,
            badgeText: badgeText,
            detailRows: detailRows,
            nextNotificationReset: nextNotificationReset
        )
    }

    private static func detailRow(
        for window: ProviderQuotaWindow,
        isWeekly: Bool,
        nowEpoch: Int
    ) -> AntigravityAccountDetailRow {
        let depleted = isDepleted(window)
        let resetPassed = hasReset(window, nowEpoch: nowEpoch)
        if resetPassed, let reset = window.reset {
            let stamp = isWeekly ? monthDaySlash(reset) : hourMinute(reset)
            return AntigravityAccountDetailRow(
                id: window.id,
                title: window.title,
                value: L("预计已重置（%@）", stamp),
                tone: .ready
            )
        }
        guard window.usage_known, let remaining = window.resolvedRemainingPct else {
            return AntigravityAccountDetailRow(
                id: window.id,
                title: window.title,
                value: L("未知"),
                tone: .muted
            )
        }
        let pctLabel = "\(Int(remaining.rounded()))%"
        if let reset = window.reset {
            let stamp: String
            if isWeekly {
                stamp = depleted ? monthDayTimeSlash(reset) : monthDaySlash(reset)
            } else {
                stamp = hourMinute(reset)
            }
            let value = isWeekly && depleted
                ? "\(pctLabel) · \(stamp)"
                : L("%@ · %@ 重置", pctLabel, stamp)
            return AntigravityAccountDetailRow(
                id: window.id,
                title: window.title,
                value: value,
                tone: depleted ? .exhausted : .normal
            )
        }
        return AntigravityAccountDetailRow(
            id: window.id,
            title: window.title,
            value: pctLabel,
            tone: depleted ? .exhausted : .normal
        )
    }

    /// 按「已恢复 → 可用 → 5h 冷却中（最快恢复升序）→ 周耗尽」排序。
    static func sorted(
        _ snapshots: [AntigravityAccountSnapshot],
        now: Date = Date()
    ) -> [AntigravityAccountEvaluation] {
        snapshots
            .map { evaluate($0, now: now) }
            .sorted { lhs, rhs in
                if lhs.status.priorityRank != rhs.status.priorityRank {
                    return lhs.status.priorityRank < rhs.status.priorityRank
                }
                switch (lhs.status, rhs.status) {
                case (.cooling(let lReset), .cooling(let rReset)),
                     (.weeklyExhausted(let lReset), .weeklyExhausted(let rReset)):
                    let lVal = lReset ?? Int.max
                    let rVal = rReset ?? Int.max
                    if lVal != rVal { return lVal < rVal }
                default:
                    break
                }
                return lhs.id < rhs.id
            }
    }
}

struct AntigravityRecoveryNotice: Equatable {
    let account: String
    let maskedAccount: String
    let windowTitles: [String]
    let title: String
    let body: String
    let dedupeKeys: [String]
}

final class AntigravityRecoveryNotifier {
    static let historyKey = "antigravityOfflineHistoryOn"
    static let enabledKey = "antigravityRecoveryNotificationOn"
    static let defaultStateURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/antigravity_recovery_notifications.json")

    private static let maxNoticeAgeSeconds = 15 * 60
    private static let retentionSeconds = 30 * 86400

    private struct PersistedState: Codable {
        var version = 1
        var notified: [String: Int] = [:]
    }

    private let stateURL: URL
    private let defaults: UserDefaults
    private let deliver: (AntigravityRecoveryNotice) -> Void
    private let lock = NSLock()
    private var notifiedCache: [String: Int]?

    var enabled: Bool {
        defaults.bool(forKey: Self.historyKey) && defaults.bool(forKey: Self.enabledKey)
    }

    init(
        stateURL: URL = AntigravityRecoveryNotifier.defaultStateURL,
        defaults: UserDefaults = .standard,
        deliver: ((AntigravityRecoveryNotice) -> Void)? = nil
    ) {
        self.stateURL = stateURL
        self.defaults = defaults
        self.deliver = deliver ?? { notice in
            DispatchQueue.main.async {
                guard defaults.bool(forKey: Self.historyKey), defaults.bool(forKey: Self.enabledKey) else { return }
                ReminderHUD.enqueue(
                    title: notice.title,
                    body: notice.body,
                    tint: Theme.gemini,
                    duration: 5.5
                )
            }
        }
    }

    static func accountKey(_ account: String) -> String {
        let normalized = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func dedupeKey(account: String, windowId: String, reset: Int) -> String {
        "\(accountKey(account))|\(windowId)|\(reset)"
    }

    func testNotification() {
        guard enabled else { return }
        let title = L("Tokei · Antigravity 预计重置")
        let body = L("%@ 的 %@ 已到预计重置时间，请切回账号确认。", "ka•••3@gmail.com", "Gemini 5h")
        DispatchQueue.main.async {
            NSSound(named: "Glass")?.play()
            ReminderHUD.show(title: title, body: body, tint: Theme.gemini, duration: 5.0)
        }
    }

    @discardableResult
    func process(
        otherAccounts: [AntigravityAccountSnapshot],
        now: Date = Date()
    ) -> [AntigravityRecoveryNotice] {
        guard enabled, !otherAccounts.isEmpty else { return [] }
        let nowEpoch = Int(now.timeIntervalSince1970)
        var notices: [AntigravityRecoveryNotice] = []

        lock.lock()
        var records = loadNotifiedRecordsLocked(nowEpoch: nowEpoch)
        var dirty = false

        for snapshot in otherAccounts {
            let evaluation = AntigravityAccountMonitor.evaluate(snapshot, now: now)
            guard case .recovered(let resetWindows) = evaluation.status else { continue }

            var pendingTitles: [String] = []
            var pendingKeys: [String] = []
            for window in resetWindows {
                guard let reset = window.reset, reset > 0 else { continue }
                guard let observed = snapshot.updated, observed < reset,
                      reset <= nowEpoch, nowEpoch - reset <= Self.maxNoticeAgeSeconds else { continue }
                let key = Self.dedupeKey(account: snapshot.account, windowId: window.id, reset: reset)
                guard records[key] == nil else { continue }
                records[key] = nowEpoch
                pendingKeys.append(key)
                pendingTitles.append(L10n.data(window.title))
                dirty = true
            }

            guard !pendingKeys.isEmpty else { continue }
            let separator = L10n.isChinese ? "、" : ", " // l10n-ignore
            let masked = ProviderAccountLabel.masked(snapshot.account)
            let windowsText = pendingTitles.joined(separator: separator)
            let notice = AntigravityRecoveryNotice(
                account: snapshot.account,
                maskedAccount: masked,
                windowTitles: pendingTitles,
                title: L("Tokei · Antigravity 预计重置"),
                body: L("%@ 的 %@ 已到预计重置时间，请切回账号确认。", masked, windowsText),
                dedupeKeys: pendingKeys
            )
            notices.append(notice)
        }

        if dirty {
            saveNotifiedRecordsLocked(records)
        }
        lock.unlock()

        for notice in notices {
            deliver(notice)
        }
        return notices
    }

    private func loadNotifiedRecordsLocked(nowEpoch: Int) -> [String: Int] {
        let raw: [String: Int]
        if let cached = notifiedCache {
            raw = cached
        } else if let data = try? Data(contentsOf: stateURL),
                  let state = try? JSONDecoder().decode(PersistedState.self, from: data) {
            raw = state.notified
        } else {
            raw = [:]
        }
        let cutoff = nowEpoch - Self.retentionSeconds
        let pruned = raw.filter { $0.value >= cutoff }
        notifiedCache = pruned
        return pruned
    }

    private func saveNotifiedRecordsLocked(_ records: [String: Int]) {
        notifiedCache = records
        let state = PersistedState(notified: records)
        let dir = stateURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: stateURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: stateURL.path
            )
        } catch {
            fputs("Tokei antigravity recovery notification state write failed: \(error)\n", stderr)
        }
    }
}
