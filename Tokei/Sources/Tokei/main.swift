import AppKit
import SwiftUI
import Combine
import os
import GrokBotBridge
import ServiceManagement

final class Store: ObservableObject {
    private(set) var usageRevision: UInt64 = 0
    @Published var usage: Usage? { didSet { usageRevision &+= 1 } }
    let antigravityUpdates = AntigravityRefreshState()
    @Published var localUsage: Usage?
    @Published var allDevicesUsage: Usage?
    @Published var lastUpdated: String = L("加载中…")
    @Published var loadError: String?
    @Published var peers: [PeerDevice] = []
    @Published var syncing = false
    @Published var syncStatus = ""
    @Published var syncSucceeded: Bool?
    @Published var syncDetail = ""
    @Published var syncFailStreak = 0
    @Published var peerLoadIssues: [PeerLoadIssue] = []
    // popover 的视图树启动时建好后就不再释放,面板关上也还活着。
    // 动画类视图得靠这个标志判断自己是不是真的能被看见。
    @Published var popoverVisible = false
    /// 正在跑刷新。空态卡片靠它区分「这个区间真没用量」和「还没刷出来」——
    /// 两者长得一模一样，但一个是结论，一个只是还没轮到。
    @Published var isRefreshing = false
    @Published var antigravityClockNow = Date()

    lazy var syncManager = SyncManager()
    let quotaHistory: QuotaHistoryStore
    let antigravityNotifier: AntigravityRecoveryNotifier
    private let offline: Bool
    let keepAwake = KeepAwake()
    let sitReminder = SitReminder()
    var autoSyncTimer: Timer?
    private var autoSyncStartupWorkItem: DispatchWorkItem?
    private var removedAntigravityAccounts: [String: Date] = [:]

    @AppStorage("showAllDevices") var showAllDevices = true
    @AppStorage("syncEnabled") var syncEnabled = false

    private var retryCount = 0
    private var refreshInFlight = false { didSet { isRefreshing = refreshInFlight } }
    private var refreshPending = false
    private var forceAntigravityQuotaRefreshPending = false
    private var dashboardPrewarmStarted = false
    private var quotaDetailPrewarmPending = false
    /// 上一次刷新开跑的时刻。调度按它算间隔，所以「面板打开顺手刷的那次」
    /// 也算数，不会开完面板立刻又被定时器刷一遍。
    private(set) var lastRefreshStartedAt = Date.distantPast
    /// 上一次刷新实际耗时。间隔要按它退避——扫描在数据量大的机器上可能十几秒，
    /// 固定 10 秒会让刷新首尾相接，还会和自己抢扫描缓存的文件锁，越刷越慢。
    private(set) var lastRefreshDuration: TimeInterval = 0

    init(offline: Bool = false) {
        self.offline = offline
        quotaHistory = offline ? QuotaHistoryStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("tokei-shot-\(UUID().uuidString)/quota_history.json")
        ) : .shared
        antigravityNotifier = offline
            ? AntigravityRecoveryNotifier(
                stateURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("tokei-shot-\(UUID().uuidString)/antigravity_notifications.json"),
                defaults: UserDefaults(suiteName: "com.tokei.offline-shot.\(UUID().uuidString)")!,
                deliver: { _ in }
            )
            : AntigravityRecoveryNotifier()
    }

    func applyDisplayMode(updateStatusTitle: Bool = true) {
        usage = (syncEnabled && showAllDevices) ? (allDevicesUsage ?? localUsage) : localUsage
        if updateStatusTitle {
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    func primeCachedUsage() {
        guard !offline, usage == nil else { return }
        let includePeers = syncEnabled
        let config = syncManager.config
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let local = DataLoader.loadCachedUsage() else { return }
            let report = includePeers ? SyncManager.loadPeers(config: config)
                : PeerLoadReport(peers: [], issues: [])
            let merged = report.peers.isEmpty ? local : SyncManager.merge(local: local, peers: report.peers)
            DispatchQueue.main.async {
                // A live refresh or a change of sync directory may have won the race.
                guard let self, self.usage == nil else { return }
                self.localUsage = local
                if self.syncEnabled && self.syncManager.config == config && includePeers {
                    self.peers = report.peers
                    self.peerLoadIssues = report.issues
                    self.allDevicesUsage = merged
                } else {
                    self.allDevicesUsage = local
                }
                self.applyDisplayMode()
                self.lastUpdated = L("缓存数据 · 后台更新中")
            }
        }
    }

    func refreshForPanel() {
        if refreshInFlight {
            quotaDetailPrewarmPending = true
        } else if Date().timeIntervalSince(lastRefreshStartedAt) >= AppDelegate.visibleRefreshInterval {
            refresh(prewarmQuotaDetail: true)
        } else {
            QuotaDetailRepository.shared.load()
        }
    }

    func refresh(forceAntigravityQuota: Bool = false, prewarmQuotaDetail: Bool = false) {
        guard !offline else { return }
        quotaDetailPrewarmPending = quotaDetailPrewarmPending || prewarmQuotaDetail
        if refreshInFlight {
            refreshPending = true
            forceAntigravityQuotaRefreshPending = forceAntigravityQuotaRefreshPending || forceAntigravityQuota
            return
        }
        refreshInFlight = true
        performRefresh(forceAntigravityQuota: forceAntigravityQuota)
    }

    /// 打开额度曲线页时立刻取数。
    ///
    /// 原本在主刷新进行中会改为「等刷新完再说」，可那个延后链路有两个漏口：
    /// prewarmQuotaDetailIfReady 见到还有排队的刷新就直接返回，而刷新失败的分支
    /// 压根不会走到它。面板开着时刷新变密之后，这两个口子叠起来足以让页面一天
    /// 都不取一次数，只对着上次的缓存。
    ///
    /// 取数本身很便宜——脚本会复用 60 秒内的 last_usage.json，实测 3 秒出头，
    /// 而且 QuotaDetailRepository 自己有 refreshing 门闩挡重入，不需要外面再挡一层。
    func loadQuotaDetail() {
        guard !offline else { return }
        QuotaDetailRepository.shared.load(force: true)
    }

    private func performRefresh(forceAntigravityQuota: Bool = false) {
        lastRefreshStartedAt = Date()
        let startedAt = lastRefreshStartedAt
        DataLoader.load(forceAntigravityQuota: forceAntigravityQuota, onAntigravity: { [weak self] quota in
            self?.antigravityUpdates.quota = quota
        }) { [weak self] u in
            guard let self = self else { return }
            guard let local = u else {
                self.antigravityUpdates.markStale()
                let hadPendingRefresh = self.refreshPending
                let willRetry = self.usage == nil && self.retryCount < 3
                if willRetry {
                    self.retryCount += 1
                    self.lastUpdated = L("加载中…(%@)", self.retryCount)
                    if !hadPendingRefresh {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.refresh() }
                    }
                } else if self.usage == nil {
                    self.loadError = L("读取用量失败")
                    self.lastUpdated = L("加载失败")
                } else {
                    self.loadError = nil
                    self.lastUpdated = L("缓存数据 · 等待刷新")
                }
                (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
                if !willRetry { self.prewarmQuotaDetailIfReady() }
                self.finishRefresh()
                return
            }
            var filteredLocal = local
            if !filteredLocal.antigravity.other_accounts.isEmpty &&
                !UserDefaults.standard.bool(forKey: AntigravityRecoveryNotifier.historyKey) {
                filteredLocal.antigravity.other_accounts.removeAll()
                DataLoader.clearAntigravityHistory()
            }
            if !self.removedAntigravityAccounts.isEmpty {
                filteredLocal.antigravity.other_accounts.removeAll { snapshot in
                    guard let removedAt = self.removedAntigravityAccounts[snapshot.id] else { return false }
                    return startedAt <= removedAt
                }
                self.removedAntigravityAccounts = self.removedAntigravityAccounts.filter { _, removedAt in
                    startedAt <= removedAt
                }
            }
            self.prepareRefreshedUsage(filteredLocal, startedAt: startedAt)
        }
    }

    private func prepareRefreshedUsage(_ local: Usage, startedAt: Date) {
        guard syncEnabled else {
            publishRefreshedUsage(local, allDevices: local,
                report: PeerLoadReport(peers: [], issues: []), startedAt: startedAt)
            return
        }
        let config = syncManager.config
        // 同步中仍优先使用上一份完整的 peer 快照；首次无缓存时也会读盘。
        let cachedReport = syncing && !peers.isEmpty
            ? PeerLoadReport(peers: peers, issues: peerLoadIssues) : nil
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let report = cachedReport ?? SyncManager.loadPeers(config: config)
            let allDevices = report.peers.isEmpty ? local : SyncManager.merge(local: local, peers: report.peers)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 设置可能在后台读取期间变化，避免旧目录的快照覆盖当前范围。
                guard self.syncEnabled, self.syncManager.config == config else {
                    self.prepareRefreshedUsage(local, startedAt: startedAt)
                    return
                }
                self.publishRefreshedUsage(local, allDevices: allDevices, report: report, startedAt: startedAt)
            }
        }
    }

    private func publishRefreshedUsage(
        _ local: Usage, allDevices: Usage, report: PeerLoadReport, startedAt: Date
    ) {
        lastRefreshDuration = Date().timeIntervalSince(startedAt)
        retryCount = 0
        loadError = nil
        if antigravityUpdates.quota != nil { antigravityUpdates.quota = nil }
        localUsage = local
        peers = report.peers
        peerLoadIssues = report.issues
        allDevicesUsage = allDevices
        DashboardRepository.shared.sourceDidRefresh()
        recordQuotaHistory(local, claudeQuotaSource: allDevices)
        applyDisplayMode(updateStatusTitle: false)
        checkAntigravityRecoveryNotifications()
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        lastUpdated = L("更新 %@", formatter.string(from: Date()))
        (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        if !refreshPending && !dashboardPrewarmStarted {
            dashboardPrewarmStarted = true
            DashboardRepository.shared.load(.all)
        }
        prewarmQuotaDetailIfReady()
        finishRefresh()
    }

    private func prewarmQuotaDetailIfReady() {
        // 不再要求「没有排队中的刷新」：面板开着时刷新很密，那个条件几乎总为真，
        // 预热就一直轮空。重入由 QuotaDetailRepository 自己的门闩挡。
        guard quotaDetailPrewarmPending, popoverVisible else { return }
        quotaDetailPrewarmPending = false
        QuotaDetailRepository.shared.load(force: true)
    }

    private func finishRefresh() {
        if refreshPending {
            let forceAntigravity = forceAntigravityQuotaRefreshPending
            refreshPending = false
            forceAntigravityQuotaRefreshPending = false
            performRefresh(forceAntigravityQuota: forceAntigravity)
        } else {
            refreshInFlight = false
        }
    }

    /// Codex 额度和模型 token 统计只用本机；Claude 额度本机读不到时，由其他设备合并进来，
    /// 所以三个 Claude 额度取合并后的值（没开同步或没有 peer 时，两者相同）。
    private func recordQuotaHistory(_ usage: Usage, claudeQuotaSource: Usage) {
        let claudeRange = usage.claude.ranges.get(.today)
        let codexRange = usage.codex.ranges.get(.today)
        let claudeModels = claudeRange.models.reduce(into: [String: Int]()) { totals, model in
            guard model.name != "合成" else { return } // l10n-ignore
            totals[model.name, default: 0] += model.in + model.out + model.cr + model.cw
        }
        let codexModels = codexRange.models.reduce(into: [String: Int]()) { totals, model in
            totals[model.name, default: 0] +=
                model.in + model.out + model.cr + model.cw
        }
        quotaHistory.record(QuotaCapture(
            claudeFiveHourRemaining: claudeQuotaSource.claude.q5_stale == true
                ? nil : claudeQuotaSource.claude.q5.map { 100 - $0 },
            claudeWeekRemaining: claudeQuotaSource.claude.q7_stale == true
                ? nil : claudeQuotaSource.claude.q7.map { 100 - $0 },
            claudeFableWeekRemaining: claudeQuotaSource.claude.qf_stale == true
                ? nil : claudeQuotaSource.claude.qf.map { 100 - $0 },
            codexWeekRemaining: usage.codex.pw_stale == true
                ? nil : usage.codex.pw.map { 100 - $0 },
            codexReadingAt: usage.codex.q_updated,
            codexWeekResetAt: usage.codex.rw,
            claudeModelTotals: claudeModels,
            codexModelTotals: codexModels,
            antigravityRemaining: usage.antigravity.antigravityHistory()
        ))
    }

    func doSync() {
        guard !offline else { return }
        guard syncEnabled, !syncing else { return }
        guard syncManager.config != nil else {
            syncStatus = L("同步配置不可用")
            syncSucceeded = false
            syncDetail = L("请先完成多设备同步配置")
            return
        }
        syncing = true
        syncStatus = L("正在同步")
        syncSucceeded = nil
        syncDetail = ""
        syncManager.synchronize(makeSnapshotCommand: DataLoader.syncSnapshotCommand) { [weak self] result in
            guard let self else { return }
            self.syncing = false
            self.syncDetail = L10n.syncOutput(result.output)
            if result.succeeded {
                self.syncSucceeded = true
                self.syncFailStreak = 0
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm"
                self.syncStatus = L("已同步 %@", formatter.string(from: Date()))
                self.refresh()
            } else if result.code == .busy {
                self.syncSucceeded = nil
                self.syncStatus = L("同步任务已在运行")
            } else {
                self.syncSucceeded = false
                self.syncFailStreak += 1
                self.syncStatus = self.syncFailStreak > 1
                    ? L("同步失败（连续 %@ 次）", self.syncFailStreak)
                    : L("同步失败")
            }
            (NSApp.delegate as? AppDelegate)?.updateStatusTitle()
        }
    }

    func checkAntigravityRecoveryNotifications(now: Date = Date()) {
        guard !offline else { return }
        let accounts = localUsage?.antigravity.other_accounts ?? []
        guard !accounts.isEmpty else { return }
        if popoverVisible && now.timeIntervalSince(antigravityClockNow) >= 60 {
            antigravityClockNow = now
        }
        if antigravityNotifier.enabled {
            antigravityNotifier.process(otherAccounts: accounts, now: now)
        }
    }

    func clearAntigravityHistory() {
        guard !offline else { return }
        localUsage?.antigravity.other_accounts.removeAll()
        allDevicesUsage?.antigravity.other_accounts.removeAll()
        usage?.antigravity.other_accounts.removeAll()
        DataLoader.clearAntigravityHistory()
    }

    func removeAntigravityAccount(_ account: String) {
        let key = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        removedAntigravityAccounts[key] = Date()
        localUsage?.antigravity.other_accounts.removeAll { $0.id == key }
        allDevicesUsage?.antigravity.other_accounts.removeAll { $0.id == key }
        usage?.antigravity.other_accounts.removeAll { $0.id == key }
        DataLoader.removeAntigravityAccount(account) { [weak self] _ in
            self?.refresh()
        }
    }

    func startAutoSync(minutes: Int) {
        guard !offline else { return }
        guard syncEnabled else { stopAutoSync(); return }
        let interval = TimeInterval(minutes) * 60
        if let timer = autoSyncTimer, timer.isValid, timer.timeInterval == interval { return }
        stopAutoSync()
        autoSyncTimer = Timer.scheduledTimer(withTimeInterval: interval,
                                             repeats: true) { [weak self] _ in self?.doSync() }
        let startupWorkItem = DispatchWorkItem { [weak self] in
            self?.autoSyncStartupWorkItem = nil
            self?.doSync()
        }
        autoSyncStartupWorkItem = startupWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: startupWorkItem)
    }

    func stopAutoSync() {
        autoSyncStartupWorkItem?.cancel()
        autoSyncStartupWorkItem = nil
        autoSyncTimer?.invalidate()
        autoSyncTimer = nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = Store()
    let panelLayout = PanelLayoutContext()
    var statusItem: NSStatusItem!
    var popover = NSPopover()
    private var annualPanel: AnnualReviewPanel?
    private var startsInReview = startWithAnnualReview
    /// 每次右键现建，跟随当前界面语言。
    var statusMenu: NSMenu {
        let menu = NSMenu()
        let quitItem = NSMenuItem(title: L("退出"), action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        return menu
    }
    var timer: Timer?
    /// 面板关着时按 30 秒刷；开着时用户正盯着看，30 秒的空窗会让人以为统计坏了，
    /// 所以加密到 10 秒。关上就退回去，免得白白每 10 秒拉起一次 Python。
    static let idleRefreshInterval: TimeInterval = 30
    static let visibleRefreshInterval: TimeInterval = 10
    var globalMouseMonitor: Any?
    weak var popoverAnchorButton: NSStatusBarButton?
    private let popoverAnchor = PopoverAnchor()
    private var anchorWindowObservers: [NSObjectProtocol] = []
    private var anchorSpaceObserver: NSObjectProtocol?
    private var lastAntigravityCheckAt = Date.distantPast
    private var menuBarCycleObserver: AnyCancellable?
    private var measurementObservers = Set<AnyCancellable>()
    private var tallestCardRange: RangeKey = .year
    private var cardsMeasurement: (revision: UInt64, ceiling: CGFloat, size: CGSize)?


    // 菜单栏额度颜色(与面板 Theme.claude/codex/grok 一致)。
    static let claudeColor = NSColor(red: 0.92, green: 0.52, blue: 0.40, alpha: 1)
    static let codexColor  = NSColor(red: 0.42, green: 0.68, blue: 0.98, alpha: 1)
    static let grokColor   = NSColor(red: 0.65, green: 0.68, blue: 0.75, alpha: 1)
    static let kimicodeColor = NSColor(red: 0.20, green: 0.78, blue: 0.66, alpha: 1)

    func applicationDidFinishLaunching(_ note: Notification) {
        // macOS 26 上用可变宽度初始化时，状态栏项偶发在按钮拿到标题、图标之前就被压没，
        // 进程在跑、菜单栏却看不到图标（issue #8，用户在 26.5 上复现并验证了这套处理）。
        // 先按正方形占位并显式设为可见；拿到内容后 fitStatusItemWidth 再按内容定宽。
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.isVisible = true
        if let b = statusItem.button {
            b.action = #selector(handleStatusItemClick(_:))
            b.target = self
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateStatusTitle()
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.isVisible = true
            self?.updateStatusTitle()
        }
        NotificationCenter.default.addObserver(
            forName: L10n.languageDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            // 菜单栏标题与「更新于」这类状态文字是按旧语言写好的，换语言后重来一遍。
            self?.updateStatusTitle()
            self?.store.refresh()
        }
        menuBarCycleObserver = QuotaDetailRepository.shared.$payload
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard MenuBarContent.current == .tokens, MenuBarTokenPeriod.current == .cycle else { return }
                self?.updateStatusTitle()
            }

        if startsInReview {
            // The direct preview returns to the dashboard on its first Back.
            panelLayout.pageDidChange(PanelView.initialMode.rawValue, width: panelLayout.contentSize.width)
        }
        let host = NSHostingController(rootView: PanelView(
            store: store,
            layout: panelLayout,
            onOpenReview: { [weak self] year in self?.presentAnnualReview(year) }
        ))
        // 页面切换只改变固定画布内部内容，禁止 preferredContentSize 驱动
        // NSPopover 在全屏 Space 中重新选择屏幕和锚点。
        host.sizingOptions = []
        popover.contentViewController = host
        // SwiftUI 的 colorScheme 不会改变 AppKit 绘制的箭头；外壳也跟随深色面板。
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentSize = panelLayout.contentSize
        panelLayout.onPageWidthChange = { [weak self] in
            // 等这一轮视图更新结束再动弹窗。
            DispatchQueue.main.async { self?.refitPanelForPage() }
        }
        popover.behavior = .applicationDefined
        // SwiftUI 页面切换本身已有动画。禁用 NSPopover 的尺寸动画，避免 AppKit
        // 在外接显示器的全屏 Space 中按错误屏幕重新计算锚点。
        popover.animates = false
        popover.delegate = self

        // 启动时先把 Qoder IDE / Grok / 千问办公额度开关落盘到 config.json,
        // 确保随后的 refresh() 触发的 Python 扫描能读到正确配置。
        PanelView.syncQoderIdeConfigOnLaunch()
        PanelView.syncGrokLiveQuotaConfigOnLaunch()
        PanelView.syncQwenWorkQuotaConfigOnLaunch()
        let museEnabled = UserDefaults.standard.bool(forKey: "showMuse")
        SyncManager.setMuseEnabled(museEnabled)
        let doubaoQuotaEnabled = UserDefaults.standard.bool(forKey: DoubaoWorkQuotaBridge.defaultsKey)
        SyncManager.setDoubaoWorkQuotaEnabled(doubaoQuotaEnabled)
        DoubaoWorkQuotaBridge.shared.configure(enabled: doubaoQuotaEnabled)
        NotificationCenter.default.addObserver(forName: DoubaoWorkQuotaBridge.changed,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.store.refresh()
        }
        PanelView.syncProviderQuotaConfigOnLaunch()
        if var syncConfig = store.syncManager.config {
            let interval = SyncManager.normalizedSyncInterval(syncConfig.sync_interval)
            if syncConfig.sync_interval != interval {
                syncConfig.sync_interval = interval
                store.syncManager.saveConfig(syncConfig)
            }
            if store.syncEnabled && syncConfig.auto_sync == true {
                store.startAutoSync(minutes: interval)
            }
        }
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.cardsMeasurement = nil }
            .store(in: &measurementObservers)
        // Re-evaluate local calendar boundaries even if the panel stays open
        // overnight. Invalidate the next measurement without moving the popover.
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.cardsMeasurement = nil
                    self?.store.objectWillChange.send()
                }
                .store(in: &measurementObservers)
        }
        QuotaDetailRepository.shared.$payload.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.cardsMeasurement = nil }
            .store(in: &measurementObservers)
        store.antigravityUpdates.$quota.dropFirst()
            .sink { [weak self] _ in self?.cardsMeasurement = nil }
            .store(in: &measurementObservers)
        store.primeCachedUsage()
        store.refresh()
        store.sitReminder.updateRunning()
        if !Updater.isLocalBuild, LoginItemManager.isInstalled(Bundle.main.bundleURL) {
            Task { @MainActor in await LoginItemManager.shared.configureAtLaunch() }
        }
        Updater.shared.checkForUpdate()
        ActivityReporter.shared.reportLaunchIfNeeded(appVersion: Updater.releaseTag)
        autoFetchPricing()
        // 用 .common 模式而不是 Timer.scheduledTimer 的默认 .default：
        // 后者在你滚动或拖动面板时 runloop 进入 .eventTracking，定时器直接停摆——
        // 越是盯着面板翻看越不更新。这里每 2 秒空转一次，到点了才真去刷。
        let tick = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let now = Date()
            if now.timeIntervalSince(self.lastAntigravityCheckAt) >= 15 {
                self.lastAntigravityCheckAt = now
                self.store.checkAntigravityRecoveryNotifications(now: now)
            }
            // 想要的节奏，再按上次耗时退避：一次刷新至少要留出同样长的空闲，
            // 否则扫描慢的机器上刷新会连成一片。快的机器不受影响。
            let wanted = self.store.popoverVisible
                ? Self.visibleRefreshInterval : Self.idleRefreshInterval
            let due = max(wanted, self.store.lastRefreshDuration * 2)
            guard !self.store.isRefreshing, Date().timeIntervalSince(self.store.lastRefreshStartedAt) >= due else { return }
            self.store.refresh()
        }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        Timer.scheduledTimer(withTimeInterval: Updater.automaticCheckInterval, repeats: true) { _ in
            Updater.shared.checkForUpdate()
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, self.popover.isShown else { return }
            if let popoverWindow = self.popover.contentViewController?.view.window,
               popoverWindow == event.window { return }
            // Recent macOS hosts status items in a system process, so a click on our own
            // icon also arrives here. Closing on that mouse-down makes the mouse-up in
            // handleStatusItemClick see a closed panel and reopen it, so the icon could
            // never hide the panel. Leave clicks on the icon to handleStatusItemClick.
            let point = event.window?.convertPoint(toScreen: event.locationInWindow)
                ?? event.locationInWindow
            if let button = self.statusItem?.button,
               PopoverAnchor.statusItem(button, contains: point) { return }
            self.popover.close()
        }

        if CommandLine.arguments.contains("--autoshow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.togglePopover()
            }
        }
        if CommandLine.arguments.contains("--doubaowork-connect") {
            DispatchQueue.main.async { DoubaoWorkQuotaBridge.shared.connect() }
        }
    }

    func updateStatusTitle() {
        guard let b = statusItem?.button else { return }
        let style = MenuBarStyle.current
        let density = MenuBarDensity.current
        var metrics: [MenuBarMetric] = []
        var fallbackIcon = false

        if let u = store.usage {
            if MenuBarContent.current == .tokens {
                if MenuBarTokenPeriod.current == .cycle,
                   MenuBarTokenSource.allCases.contains(where: { $0.isEnabled }) {
                    // 与曲线页共用缓存和 30 秒去重；不开面板也更新，不另跑扫描器。
                    QuotaDetailRepository.shared.load()
                }
                metrics = MenuBarTokenSource.metrics(
                    in: u, period: .current, detail: QuotaDetailRepository.shared.payload,
                    allDevices: store.syncEnabled && store.showAllDevices,
                    mergeAntigravityWeeks: store.syncManager.config?.sync_antigravity_weekly == true
                )
            } else {
                // Quota and token modes keep their units when data is unavailable.
                metrics = MenuBarQuotaSource.metrics(in: u)
            }
            fallbackIcon = metrics.isEmpty
        } else {
            metrics.append(.init(kind: .total, value: "…"))
        }
        let presentation = MenuBarTitleRenderer.render(
            style: style,
            density: density,
            keepAwake: store.keepAwake.active,
            metrics: metrics,
            fallbackIcon: fallbackIcon
        )
        let displayedMetrics = MenuBarTitleRenderer.metricsForDisplay(metrics, density: density)
        b.image = presentation.image
        b.imageScaling = .scaleNone
        b.imagePosition = presentation.image == nil
            ? .noImage
            : (presentation.title.length == 0 ? .imageOnly : .imageLeading)
        if store.syncFailStreak >= 3 {
            let warned = NSMutableAttributedString(attributedString: presentation.title)
            warned.append(NSAttributedString(
                string: (warned.length > 0 ? " " : "") + "⚠",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.systemOrange,
                    .baselineOffset: 1,
                ]))
            b.attributedTitle = warned
        } else {
            b.attributedTitle = presentation.title
        }
        b.contentTintColor = nil
        fitStatusItemWidth(b)
        var summaryParts = displayedMetrics.map(\.accessibilitySummary)
        if store.keepAwake.active {
            summaryParts.insert(L("保持唤醒已开启"), at: 0)
        }
        if store.syncFailStreak >= 3 {
            summaryParts.insert(L("多设备同步已连续失败 %@ 次，请打开设置查看", store.syncFailStreak), at: 0)
        }
        let summary = summaryParts.joined(separator: " · ")
        let accessibility = summary.isEmpty ? "Tokei" : "Tokei · \(summary)"
        b.setAccessibilityLabel(accessibility)
    }

    private func fitStatusItemWidth(_ button: NSStatusBarButton) {
        button.invalidateIntrinsicContentSize()
        let compactWidth = ceil(button.intrinsicContentSize.width) + 4
        statusItem.length = max(NSStatusBar.system.thickness, compactWidth)
        // 菜单栏图标是唯一入口，每次定宽都确认一次可见（issue #8）。
        statusItem.isVisible = true
    }

    /// 独立透明窗口提供稳定锚点，菜单栏自动收起时面板继续留在原位。
    /// 按钮宽度变化仍跟随横向位置；切换 Space 或原屏幕被移除时关闭面板。
    private func followAnchorWindow(of button: NSStatusBarButton) {
        stopFollowingAnchorWindow()
        guard let window = button.window else { return }
        anchorWindowObservers = [NSWindow.didMoveNotification, NSWindow.didResizeNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak self, weak button] _ in
                guard let self, let button, self.popover.isShown else { return }
                self.popoverAnchor.update(from: button)
            }
        }
        anchorWindowObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.popover.isShown, let frame = self.popoverAnchor.screenFrame,
                  !NSScreen.screens.contains(where: { $0.frame == frame }) else { return }
            self.popover.performClose(nil)
        })
        anchorSpaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.popover.performClose(nil)
        }
    }

    private func stopFollowingAnchorWindow() {
        anchorWindowObservers.forEach(NotificationCenter.default.removeObserver)
        anchorWindowObservers = []
        if let anchorSpaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(anchorSpaceObserver)
            self.anchorSpaceObserver = nil
        }
    }

    /// 已经在运行时，再从访达、启动台或 Spotlight 打开 Tokei 就直接唤出面板。
    /// 菜单栏图标被挤掉或系统没显示出来时（issue #8），这是唯一还能进来的入口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.isVisible = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.resumeAnnualReview() { return }
            guard !self.popover.isShown,
                  let button = self.statusItem?.button, button.window != nil else { return }
            self.popoverAnchorButton = button
            self.togglePopover(anchorButton: button)
        }
        return false
    }

    func autoFetchPricing() {
        let pricingURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/pricing.json")
        if let attributes = try? FileManager.default.attributesOfItem(atPath: pricingURL.path),
           let modifiedAt = attributes[.modificationDate] as? Date,
           Date().timeIntervalSince(modifiedAt) < 24 * 3600 {
            return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // This launch path uses the manual updater, so honor the collector's opt-out here.
            let env = ProcessInfo.processInfo.environment
            if ["0", "false", "off"].contains(env["TOKEI_AUTO_PRICING"]?.lowercased() ?? "") { return }
            let configURL = pricingURL.deletingLastPathComponent().appendingPathComponent("config.json")
            if let data = try? Data(contentsOf: configURL),
               let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               config["auto_pricing_enabled"] as? Bool == false { return }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", DataLoader.scriptPath, "--update-prices"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.async { self?.store.refresh() }
        }
    }

    @MainActor @objc func handleStatusItemClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp,
           let event = NSApp.currentEvent {
            if popover.isShown { popover.performClose(nil) }
            NSMenu.popUpContextMenu(statusMenu, with: event, for: sender)
            return
        }
        popoverAnchorButton = sender
        togglePopover(anchorButton: sender)
    }

    @objc func quitApp() {
        NSApp.terminate(nil)
    }

    @MainActor @objc func togglePopover() {
        guard let b = statusItem.button else { return }
        popoverAnchorButton = b
        togglePopover(anchorButton: b)
    }

    // A menu-bar app has no Dock window to switch back to after pasting.
    // Keep the current reader, including its page, artwork and paused playback.
    @MainActor private func resumeAnnualReview() -> Bool {
        guard let annualPanel else { return false }
        annualPanel.present()
        return true
    }

    // Never resize or move the menu-bar anchor for an animated page. The
    // existing popover keeps its tab, scroll position and screen for Back.
    @MainActor private func presentAnnualReview(_ year: Int) {
        if resumeAnnualReview() { return }
        guard let screen = popover.contentViewController?.view.window?.screen
                ?? popoverAnchorButton?.window?.screen ?? NSScreen.main else { return }
        let panel = AnnualReviewPanel(on: screen, year: year, store: store) { [weak self] back in
            guard let self else { return }
            self.annualPanel = nil
            if back && !self.popover.isShown { self.togglePopover() }
        }
        annualPanel = panel
        if popover.isShown { popover.performClose(nil) }
        panel.present()
    }

    @MainActor private func togglePopover(anchorButton b: NSStatusBarButton) {
        if resumeAnnualReview() { return }
        if startsInReview {
            startsInReview = false
            presentAnnualReview(WrappedStory.year())
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            guard popoverAnchor.update(from: b), let anchorView = popoverAnchor.view else { return }
            store.refreshForPanel()
            updatePanelLayout(for: b)
            popover.contentSize = panelLayout.contentSize
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            followAnchorWindow(of: b)
        }
    }

    /// 换到宽度不同的页面（issue #105）：卡片不超过两张时首页是窄版，进设置、额度曲线
    /// 要更宽，固定画布会把内容裁掉。按新页面重新量，再像打开时一样挂到菜单栏按钮下显示。
    ///
    /// 只有 PanelLayoutContext 判断宽度真的变了才会走到这里；切页签、刷新数据、宽版用户
    /// 换页都不经过这里，画布照旧固定，不会重新挑选屏幕和锚点（issue #97）。
    @MainActor private func refitPanelForPage() {
        guard popover.isShown, let button = popoverAnchorButton ?? statusItem.button,
              let anchorView = popoverAnchor.view else { return }
        updatePanelLayout(for: button)
        popover.contentSize = panelLayout.contentSize
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        followAnchorWindow(of: button)
    }

    @MainActor private func updatePanelLayout(for button: NSStatusBarButton) {
        let ceiling = PanelPlacement.maximumHeight(
            anchorVisibleFrame: button.window?.screen?.visibleFrame,
            fallbackVisibleFrame: NSScreen.screens.first?.visibleFrame)
        panelLayout.update(
            fitting: measuredPanelSize(ceiling: ceiling),
            anchorVisibleFrame: button.window?.screen?.visibleFrame,
            fallbackVisibleFrame: NSScreen.screens.first?.visibleFrame
        )
    }

    /// 量一次面板内容的自然尺寸。
    ///
    /// 用一个一次性的 host 渲染 `scrollable: false` 的同一个视图——那个分支不套
    /// 滚动视图、也不把自己钉到 layout 的尺寸上，所以报出来的就是内容本身要多大。
    /// 直接问正在显示的 host 是问不出来的：它被固定画布钉死，只会回答画布的尺寸。
    ///
    /// 打开前和切换到不同宽度的页面时测量。
    @MainActor private func measuredPanelSize(ceiling: CGFloat) -> CGSize {
        // 按面板当前停留的页面量：关掉时停在设置页，重开时也得按设置页的宽度来（issue #105）。
        let cacheable = panelLayout.page == PanelView.PanelMode.cards.rawValue && store.usage != nil
        if cacheable, let saved = cardsMeasurement, saved.revision == store.usageRevision,
           saved.size.height < saved.ceiling || saved.size.height >= ceiling {
            // Either every range was measured, or a known range already fills this screen.
            return saved.size
        }
        let mode = PanelView.PanelMode(rawValue: panelLayout.page) ?? .cards
        let log = PanelPlacement.sizingLog
        let interval = log.beginInterval("Measure panel", id: log.makeSignpostID(),
                                         "page=\(mode.rawValue, privacy: .public) ceiling=\(Double(ceiling))")
        defer { log.endInterval("Measure panel", interval) }
        if mode == .settings {
            // Every category shares the same scroll viewport. Avoid building
            // settings controls or reading preferences for a size probe.
            return CGSize(width: PanelView.settingsWidth, height: min(680, ceiling))
        }
        if mode != .cards {
            return PanelPlacement.measure([RangeKey.today], ceiling: ceiling) { range in
                PanelView(store: store, layout: panelLayout, scrollable: false, measuring: range, mode: mode)
            }
        }
        // Previous measurements only determine probe order. Every tab still competes on a taller screen.
        let ranges = cacheable ? [tallestCardRange] + RangeKey.displayCases.reversed().filter { $0 != tallestCardRange }
                               : [.today]
        let best = PanelPlacement.measureCards(ranges, ceiling: ceiling, onTaller: { range in
            if cacheable { self.tallestCardRange = range }
        }) { range, probe in
            PanelView(store: store, layout: panelLayout, scrollable: false, measuring: range, mode: mode,
                      gridMeasurementCeiling: ceiling, cardPrefixProbe: probe)
        }
        if cacheable && best != .zero {
            cardsMeasurement = (store.usageRevision, ceiling, best)
        }
        return best
    }

    func popoverDidShow(_ notification: Notification) {
        store.popoverVisible = true
        if store.localUsage?.antigravity.other_accounts.isEmpty == false {
            store.antigravityClockNow = Date()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        store.popoverVisible = false
        stopFollowingAnchorWindow()
        popoverAnchor.close()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.quotaHistory.flushPendingWrites()
    }
}

// 离屏截图模式:Tokei --shot /path/out.png
// 加 --usage /path/usage.json 时直接渲染这份数据，不跑采集器——用来看过期、空态这类
// 平时不好凑出来的状态。
enum Shot {
    static var range: RangeKey {
        guard let index = CommandLine.arguments.firstIndex(of: "--range"),
              CommandLine.arguments.indices.contains(index + 1) else { return .today }
        return RangeKey(rawValue: CommandLine.arguments[index + 1]) ?? .today
    }

    static var isOffline: Bool {
        CommandLine.arguments.contains("--usage") &&
            (CommandLine.arguments.contains("--shot") || CommandLine.arguments.contains("--share-shot"))
    }

    private final class OfflineLoginItemService: LoginItemServicing {
        var status: SMAppService.Status { .notRegistered }
        var diagnosticName: String { "offline-shot" }
        func register() throws {}
        func unregister() throws {}
    }

    @MainActor static let offlineLoginItem = LoginItemManager(
        defaults: UserDefaults(suiteName: "com.tokei.offline-shot.\(UUID().uuidString)")!,
        makeService: { OfflineLoginItemService() }
    )

    static func loadUsage() -> Usage? {
        if let idx = CommandLine.arguments.firstIndex(of: "--usage") {
            guard CommandLine.arguments.count > idx + 1,
                  !CommandLine.arguments[idx + 1].hasPrefix("--") else {
                fputs("Tokei --usage: missing fixture path\n", stderr)
                return nil
            }
            let url = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
            do {
                return try Usage.decode(from: Data(contentsOf: url))
            } catch {
                fputs("Tokei --usage: \(error)\n", stderr)
                return nil
            }
        }
        let sem = DispatchSemaphore(value: 0)
        var usage: Usage?
        DispatchQueue.global().async { usage = DataLoader.loadSync(); sem.signal() }
        sem.wait()
        return usage
    }

    static func run(path: String) {
        _ = NSApplication.shared
        guard let usage = loadUsage() else { exit(1) }
        OffscreenRender.suppressTips = true
        defer { OffscreenRender.suppressTips = false }
        MainActor.assumeIsolated {
            let store = Store(offline: isOffline)
            store.usage = usage
            store.lastUpdated = L("预览")
            let category = isOffline && PanelView.initialMode == .settings
                ? CommandLine.arguments.firstIndex(of: "--settings-tab").flatMap { i in
                    CommandLine.arguments.indices.contains(i + 1)
                        ? SettingsCategory(rawValue: CommandLine.arguments[i + 1]) : nil
                } : nil
            let content = PanelView(store: store, scrollable: false, initialRange: range,
                                    initialSettingsCategory: category ?? .general)
                .background(Color(red: 0.22, green: 0.23, blue: 0.26))
            if isOffline, PanelView.initialMode == .settings {
                // ImageRenderer draws a placeholder for NSControl-backed pickers and switches.
                let controller = NSHostingController(rootView: content.fixedSize(horizontal: false, vertical: true))
                controller.sizingOptions = []
                let proposal = CGSize(width: PanelView.settingsWidth, height: 8000)
                let height = controller.sizeThatFits(in: proposal).height
                let size = NSSize(width: PanelView.settingsWidth, height: ceil(height))
                let host = controller.view
                host.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                host.layoutSubtreeIfNeeded()
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                        pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                    fputs("No settings render target at \(host.bounds.size)\n", stderr)
                    exit(1)
                }
                rep.size = host.bounds.size
                host.cacheDisplay(in: host.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:]),
                      (try? png.write(to: URL(fileURLWithPath: path))) != nil else {
                    fputs("Could not write settings preview\n", stderr)
                    exit(1)
                }
                return
            }
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            if let cg = renderer.cgImage {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        exit(0)
    }
}

// PR / 文档用单工具分享图（与卡片「复制此工具用量图」同一路径，避免 --shot 整面板截图）。
enum ShareShot {
    static func run(path: String) {
        _ = NSApplication.shared
        guard let usage = Shot.loadUsage() else { exit(1) }
        guard let toolIdx = CommandLine.arguments.firstIndex(of: "--tool"),
              CommandLine.arguments.count > toolIdx + 1 else {
            fputs("Tokei --share-shot: missing --tool <id>\n", stderr)
            exit(1)
        }
        let toolID = CommandLine.arguments[toolIdx + 1]
        let range = Shot.range
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        MainActor.assumeIsolated {
            guard let line = UsageSummaryBuilder.line(
                forToolID: toolID, usage: usage, range: range, visibility: .allVisible
            ) else {
                fputs("Tokei --share-shot: no usage for tool \(toolID)\n", stderr)
                exit(1)
            }
            guard let png = UsageShareImage.pngData(
                line: line, range: range, updated: L("更新于 %@", stamp)
            ) else {
                fputs("Tokei --share-shot: render failed\n", stderr)
                exit(1)
            }
            do {
                try png.write(to: URL(fileURLWithPath: path))
            } catch {
                fputs("Tokei --share-shot: \(error)\n", stderr)
                exit(1)
            }
        }
        exit(0)
    }
}

// 品牌 Logo(用于 app icon / 通知图标):珊瑚渐变 squircle + 白色知度符号。
struct LogoView: View {
    var body: some View {
        ZStack {
            ZStack {
                RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .fill(LinearGradient(colors: [
                        Color(red: 0.97, green: 0.64, blue: 0.50),
                        Color(red: 0.90, green: 0.46, blue: 0.37),
                        Color(red: 0.82, green: 0.38, blue: 0.33)],
                        startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 185, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.28), .clear],
                        startPoint: .top, endPoint: .center))
                Image(systemName: "timer")
                    .font(.system(size: 440, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.20), radius: 22, y: 10)
            }
            .frame(width: 824, height: 824)
            .shadow(color: .black.opacity(0.28), radius: 34, y: 20)
        }
        .frame(width: 1024, height: 1024)
    }
}

enum Icon {
    static func run(path: String) {
        _ = NSApplication.shared
        MainActor.assumeIsolated {
            let r = ImageRenderer(content: LogoView())
            r.scale = 1
            if let cg = r.cgImage {
                let rep = NSBitmapImageRep(cgImage: cg)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        exit(0)
    }
}

if GrokBotHelperManager.runIfRequested() {
    exit(0)
}

if GrokBotQuotaBridge.runIfRequested() {
    exit(0)
}

if ProviderCredentialStore.runIfRequested() {
    exit(0)
}

if LoginItemCommandLine.runIfRequested() {
    exit(0)
}

if let idx = CommandLine.arguments.firstIndex(of: "--make-icon") {
    let out = CommandLine.arguments.count > idx + 1
        ? CommandLine.arguments[idx + 1] : "/tmp/tokei_icon.png"
    Icon.run(path: out)
}

if let idx = CommandLine.arguments.firstIndex(of: "--lang"),
   CommandLine.arguments.count > idx + 1 {
    // 离屏截图检查各语言排版用：Tokei --lang en --shot /tmp/en.png
    let language = CommandLine.arguments[idx + 1]
    L10n.forcedLanguage = AppLanguage(rawValue: language) ?? AppLanguage.matching(language)
}

if let idx = CommandLine.arguments.firstIndex(of: "--wrapped-story-shot") {
    guard CommandLine.arguments.count > idx + 2 else {
        fputs("Tokei --wrapped-story-shot <payload.json> <folder> [--year N] [--format story|feed] "
              + "[--hide-projects] [--hide-costs] [--closed]\n", stderr)
        exit(64)
    }
    WrappedStoryShot.run(payloadPath: CommandLine.arguments[idx + 1], folder: CommandLine.arguments[idx + 2])
}

private var startWithAnnualReview = false
if let idx = CommandLine.arguments.firstIndex(of: "--mode"),
   CommandLine.arguments.count > idx + 1 {
    let modes: [String: PanelView.PanelMode] = [
        "cards": .cards, "settings": .settings, "dashboard": .dashboard,
        "quota": .quotaHistory, "projects": .projects,
    ]
    let mode = CommandLine.arguments[idx + 1]
    startWithAnnualReview = mode == "story"
    PanelView.initialMode = startWithAnnualReview ? .dashboard : modes[mode] ?? .cards
}

// 只读 fixture 只能用于卡片/额度离屏截图，不进入常规应用启动路径。
let offlineShot = Shot.isOffline
QuotaDetailRepository.fixtureMode = offlineShot
if let idx = CommandLine.arguments.firstIndex(of: "--quota-detail-json") {
    guard offlineShot, CommandLine.arguments.contains("--shot"),
          CommandLine.arguments.count > idx + 1,
          !CommandLine.arguments[idx + 1].hasPrefix("--"),
          PanelView.initialMode == .cards || PanelView.initialMode == .quotaHistory else {
        fputs("Tokei --quota-detail-json requires --usage <file> --shot <file> and cards/quota mode\n", stderr)
        exit(64)
    }
    let url = URL(fileURLWithPath: CommandLine.arguments[idx + 1])
    do {
        _ = try JSONDecoder().decode(QuotaDetailPayload.self, from: Data(contentsOf: url))
        QuotaDetailRepository.fixtureURL = url
    } catch {
        fputs("Tokei --quota-detail-json: \(error)\n", stderr)
        exit(65)
    }
}

if CommandLine.arguments.contains("--expand-models") {
    PanelView.expandModelsForShot = true
}

if let idx = CommandLine.arguments.firstIndex(of: "--share-shot") {
    let out = CommandLine.arguments.count > idx + 1
        ? CommandLine.arguments[idx + 1] : "/tmp/tokei_share.png"
    ShareShot.run(path: out)
}

if let idx = CommandLine.arguments.firstIndex(of: "--shot") {
    let out = CommandLine.arguments.count > idx + 1
        ? CommandLine.arguments[idx + 1] : "/tmp/tokei_shot.png"
    Shot.run(path: out)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
