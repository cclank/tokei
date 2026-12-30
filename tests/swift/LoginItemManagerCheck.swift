import Foundation
import ServiceManagement

private enum TestFailure: Error {
    case assertion(String)
}

private final class FakeLoginItemService: LoginItemServicing, @unchecked Sendable {
    let diagnosticName = "fake"
    private let lock = NSLock()
    private var didReadInBackground: (@Sendable () -> Void)?
    private var storedStatus: SMAppService.Status
    private(set) var readCount = 0
    var status: SMAppService.Status {
        precondition(!Thread.isMainThread, "a login item read can re-enter the main run loop")
        lock.lock()
        readCount += 1
        let snapshot = storedStatus
        let firstRead = didReadInBackground
        didReadInBackground = nil
        lock.unlock()
        firstRead?()
        return snapshot
    }
    var registerCount = 0
    var unregisterCount = 0

    init(status: SMAppService.Status, didReadInBackground: (@Sendable () -> Void)? = nil) {
        self.didReadInBackground = didReadInBackground
        self.storedStatus = status
    }

    func changeExternally(to status: SMAppService.Status) {
        lock.lock()
        defer { lock.unlock() }
        storedStatus = status
    }

    func register() throws {
        precondition(!Thread.isMainThread)
        lock.lock()
        defer { lock.unlock() }
        registerCount += 1
        storedStatus = .enabled
    }

    func unregister() throws {
        precondition(!Thread.isMainThread)
        lock.lock()
        defer { lock.unlock() }
        unregisterCount += 1
        storedStatus = .notRegistered
    }
}

@main
struct LoginItemManagerCheck {
    @MainActor
    static func main() async throws {
        // 断言的是中文输出，不能随跑测试那台机器的系统语言变化。
        L10n.forcedLanguage = .zh
        let suiteName = "com.tokei.tests.login-item.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestFailure.assertion("could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let home = URL(fileURLWithPath: "/Users/fixture")
        for path in ["/Applications/Tokei.app", "/Users/fixture/Applications/Tokei.app"] {
            try expect(LoginItemManager.isInstalled(URL(fileURLWithPath: path), home: home), "installed: \(path)")
        }
        for path in ["/Volumes/Tokei/Tokei.app", "/Applications/Tokei Test.app", "/tmp/Tokei.app"] {
            try expect(!LoginItemManager.isInstalled(URL(fileURLWithPath: path), home: home), "skip: \(path)")
        }
        let fresh = FakeLoginItemService(status: .notRegistered)
        let initial = LoginItemManager(defaults: defaults) { fresh }
        await initial.configureAtLaunch()
        await initial.configureAtLaunch()
        try expect(initial.enabled && fresh.registerCount == 1, "register on first launch without visiting settings")
        fresh.changeExternally(to: .notRegistered)
        let afterRemoval = LoginItemManager(defaults: defaults) { fresh }
        await afterRemoval.configureAtLaunch()
        await afterRemoval.refreshInBackground()
        try expect(!afterRemoval.enabled && fresh.registerCount == 1, "honor removal in System Settings after relaunch")

        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(false, forKey: LoginItemManager.requestedDefaultsKey)
        let optedOut = FakeLoginItemService(status: .notRegistered)
        let migrated = LoginItemManager(defaults: defaults) { optedOut }
        await migrated.configureAtLaunch()
        try expect(!migrated.enabled && optedOut.registerCount == 0, "preserve opt-out on upgrade")
        defaults.removePersistentDomain(forName: suiteName)

        let service = FakeLoginItemService(status: .notRegistered)
        let manager = LoginItemManager(defaults: defaults) {
            precondition(!Thread.isMainThread, "selecting a login backend can itself query ServiceManagement")
            return service
        }
        try expect(service.readCount == 0, "constructing the settings view must not query the login item")
        await manager.refreshInBackground()
        try expect(service.readCount == 1 && service.registerCount == 0, "no registration without intent")
        await manager.setEnabled(true)
        try expect(service.registerCount == 1, "enable should register once")
        try expect(manager.enabled, "registered service should be enabled")
        try expect(defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "enable intent should persist")

        await manager.setEnabled(false)
        try expect(service.unregisterCount == 1, "disable should unregister once")
        try expect(!manager.enabled, "unregistered service should be disabled")
        try expect(!defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "disable intent should persist")

        service.changeExternally(to: .enabled)
        await manager.refreshInBackground()
        try expect(manager.enabled && defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "reopening settings should observe external login item changes")

        defaults.removeObject(forKey: LoginItemManager.initialSetupKey)
        defaults.set(true, forKey: LoginItemManager.requestedDefaultsKey)
        let staleService = FakeLoginItemService(status: .notRegistered)
        let repaired = LoginItemManager(defaults: defaults) { staleService }
        try expect(staleService.registerCount == 0 && staleService.readCount == 0,
                   "initialization must not run launchctl even with saved intent")
        await repaired.refreshInBackground()
        try expect(staleService.registerCount == 0, "settings alone cannot install a login item")
        await repaired.configureAtLaunch()
        try expect(staleService.registerCount == 1,
                   "saved intent should repair a missing registration")
        try expect(repaired.enabled, "repaired registration should be enabled")

        staleService.changeExternally(to: .notRegistered)
        await repaired.refreshInBackground()
        try expect(!repaired.enabled && staleService.registerCount == 1, "repair only on first refresh")

        let approval = FakeLoginItemService(status: .requiresApproval)
        defaults.removePersistentDomain(forName: suiteName)
        let awaitingApproval = LoginItemManager(defaults: defaults) { approval }
        await awaitingApproval.configureAtLaunch()
        await awaitingApproval.refreshInBackground()
        try expect(awaitingApproval.enabled && awaitingApproval.requiresApproval && approval.registerCount == 0,
                   "do not register again while awaiting approval")

        // Pause the settings read after it observed "enabled". A toggle must win.
        let readStarted = DispatchSemaphore(value: 0)
        let releaseRead = DispatchSemaphore(value: 0)
        let blocking = FakeLoginItemService(status: .enabled) {
            readStarted.signal()
            _ = releaseRead.wait(timeout: .now() + 5)
        }
        let racing = LoginItemManager(defaults: defaults) { blocking }
        let pending = Task { await racing.refreshInBackground() }
        let started = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: readStarted.wait(timeout: .now() + 3) == .success)
            }
        }
        try expect(started, "passive status read should run in the background")
        await racing.refreshInBackground()
        let disable = Task { await racing.setEnabled(false) }
        let deadline = Date().addingTimeInterval(2)
        while !racing.isChanging && Date() < deadline { await Task.yield() }
        let startedChange = racing.isChanging
        releaseRead.signal()
        await pending.value
        await disable.value
        try expect(startedChange && blocking.unregisterCount == 1, "disable must queue behind the pending read")
        try expect(!racing.enabled && !defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "an older settings read must not restore a disabled login item")

        let appURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("Tokei-\(UUID().uuidString).app")
        let plistURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("LaunchAgents-\(UUID().uuidString)/\(LaunchAgentLoginItemService.label).plist")
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: appURL)
            try? FileManager.default.removeItem(at: plistURL.deletingLastPathComponent())
        }
        var loaded = false
        var forced = false
        let launchAgent = LaunchAgentLoginItemService(
            applicationURL: appURL,
            plistURL: plistURL,
            commandRunner: { arguments in
                switch arguments.first {
                case "print": return (loaded ? 0 : 1, "")
                case "bootstrap": loaded = true; return (0, "")
                case "bootout": loaded = false; forced = true; return (0, "")
                case "enable": forced = true; return (0, "")
                default: return (0, "")
                }
            }
        )
        try expect(launchAgent.status == .notRegistered, "missing plist should be unregistered")
        try launchAgent.registerByDefault()
        try expect(!forced, "automatic setup must not force-enable or unload an existing job")
        try expect(launchAgent.status == .enabled, "loaded launch agent should be enabled")
        let plistData = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(
            from: plistData, options: [], format: nil
        ) as? [String: Any]
        let arguments = plist?["ProgramArguments"] as? [String]
        try expect(arguments == ["/usr/bin/open", appURL.path],
                   "launch agent should open the exact app path")
        try launchAgent.unregister()
        try expect(!FileManager.default.fileExists(atPath: plistURL.path),
                   "unregister should remove the plist")
        try launchAgent.register()
        try expect(launchAgent.status == .enabled, "explicit registration should still work")
        try launchAgent.unregister()

        print("login item manager checks passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool,
                               _ message: String) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
