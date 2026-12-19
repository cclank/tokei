import Foundation
import ServiceManagement

private enum TestFailure: Error {
    case assertion(String)
}

private final class FakeLoginItemService: LoginItemServicing, @unchecked Sendable {
    let diagnosticName = "fake"
    private let lock = NSLock()
    private let didReadInBackground: (@Sendable () -> Void)?
    private var storedStatus: SMAppService.Status
    var status: SMAppService.Status {
        lock.lock()
        let snapshot = storedStatus
        lock.unlock()
        if !Thread.isMainThread { didReadInBackground?() }
        return snapshot
    }
    var registerCount = 0
    var unregisterCount = 0

    init(status: SMAppService.Status, didReadInBackground: (@Sendable () -> Void)? = nil) {
        self.didReadInBackground = didReadInBackground
        self.storedStatus = status
    }

    func register() throws {
        lock.lock()
        defer { lock.unlock() }
        registerCount += 1
        storedStatus = .enabled
    }

    func unregister() throws {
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

        let service = FakeLoginItemService(status: .notRegistered)
        let manager = LoginItemManager(defaults: defaults) { service }
        manager.setEnabled(true)
        try expect(service.registerCount == 1, "enable should register once")
        try expect(manager.enabled, "registered service should be enabled")
        try expect(defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "enable intent should persist")

        manager.setEnabled(false)
        try expect(service.unregisterCount == 1, "disable should unregister once")
        try expect(!manager.enabled, "unregistered service should be disabled")
        try expect(!defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "disable intent should persist")

        try service.register()
        await manager.refreshInBackground()
        try expect(manager.enabled && defaults.bool(forKey: LoginItemManager.requestedDefaultsKey),
                   "reopening settings should observe external login item changes")

        defaults.set(true, forKey: LoginItemManager.requestedDefaultsKey)
        let staleService = FakeLoginItemService(status: .notRegistered)
        let repaired = LoginItemManager(defaults: defaults) { staleService }
        try expect(staleService.registerCount == 1,
                   "saved intent should repair a missing registration")
        try expect(repaired.enabled, "repaired registration should be enabled")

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
        racing.setEnabled(false)
        releaseRead.signal()
        await pending.value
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
        let launchAgent = LaunchAgentLoginItemService(
            applicationURL: appURL,
            plistURL: plistURL,
            commandRunner: { arguments in
                switch arguments.first {
                case "print": return (loaded ? 0 : 1, "")
                case "bootstrap": loaded = true; return (0, "")
                case "bootout": loaded = false; return (0, "")
                default: return (0, "")
                }
            }
        )
        try expect(launchAgent.status == .notRegistered, "missing plist should be unregistered")
        try launchAgent.register()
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

        print("login item manager checks passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool,
                               _ message: String) throws {
        if !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
