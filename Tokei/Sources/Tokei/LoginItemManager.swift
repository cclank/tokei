import Combine
import Darwin
import Foundation
import ServiceManagement

protocol LoginItemServicing: AnyObject {
    var status: SMAppService.Status { get }
    var diagnosticName: String { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemServicing {
    var diagnosticName: String { "serviceManagement" }
}

private enum LaunchAgentLoginItemError: LocalizedError {
    case invalidApplication
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidApplication:
            return L("找不到 Tokei.app，请将应用移到“应用程序”后重试")
        case .commandFailed(let message):
            return message.isEmpty ? L("系统未能加载登录项") : L("系统未能加载登录项：%@", message)
        }
    }
}

final class LaunchAgentLoginItemService: LoginItemServicing {
    typealias CommandResult = (status: Int32, output: String)
    typealias CommandRunner = ([String]) -> CommandResult

    static let label = "com.tokei.app.login"

    let diagnosticName = "launchAgent"
    let applicationURL: URL
    let plistURL: URL

    private let commandRunner: CommandRunner
    private let fileManager: FileManager
    private var domain: String { "gui/\(getuid())" }
    private var serviceTarget: String { "\(domain)/\(Self.label)" }

    init(applicationURL: URL = Bundle.main.bundleURL,
         plistURL: URL? = nil,
         fileManager: FileManager = .default,
         commandRunner: @escaping CommandRunner = LaunchAgentLoginItemService.runLaunchctl) {
        self.applicationURL = applicationURL.standardizedFileURL
        self.fileManager = fileManager
        self.plistURL = plistURL ?? fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
        self.commandRunner = commandRunner
    }

    var hasConfiguration: Bool {
        fileManager.fileExists(atPath: plistURL.path)
    }

    var status: SMAppService.Status {
        guard configurationMatchesCurrentApplication() else { return .notRegistered }
        return commandRunner(["print", serviceTarget]).status == 0 ? .enabled : .requiresApproval
    }

    func register() throws {
        guard applicationURL.pathExtension == "app",
              fileManager.fileExists(atPath: applicationURL.path) else {
            throw LaunchAgentLoginItemError.invalidApplication
        }

        let data = try PropertyListSerialization.data(
            fromPropertyList: configuration(),
            format: .xml,
            options: 0
        )
        try fileManager.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: plistURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: plistURL.path)

        _ = commandRunner(["bootout", serviceTarget])
        _ = commandRunner(["enable", serviceTarget])
        let result = commandRunner(["bootstrap", domain, plistURL.path])
        guard result.status == 0 else {
            throw LaunchAgentLoginItemError.commandFailed(result.output)
        }
    }

    func unregister() throws {
        _ = commandRunner(["bootout", serviceTarget])
        if fileManager.fileExists(atPath: plistURL.path) {
            try fileManager.removeItem(at: plistURL)
        }
    }

    private func configuration() -> [String: Any] {
        [
            "Label": Self.label,
            "ProgramArguments": ["/usr/bin/open", applicationURL.path],
            "RunAtLoad": true,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
    }

    private func configurationMatchesCurrentApplication() -> Bool {
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              ) as? [String: Any],
              plist["Label"] as? String == Self.label,
              let arguments = plist["ProgramArguments"] as? [String] else {
            return false
        }
        return arguments == ["/usr/bin/open", applicationURL.path]
    }

    private static func runLaunchctl(arguments: [String]) -> CommandResult {
        runCommand(executableURL: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments)
    }

    static func runCommand(executableURL: URL, arguments: [String]) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            // Drain while the child is running: waiting first can fill the pipe
            // and deadlock both startup and the settings view on the main thread.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (process.terminationStatus, output)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}

enum LoginItemServiceFactory {
    static func selectBackend() -> @Sendable () -> LoginItemServicing {
        if LaunchAgentLoginItemService().hasConfiguration || SMAppService.mainApp.status == .notFound {
            return { LaunchAgentLoginItemService() }
        }
        return { SMAppService.mainApp }
    }
}

private enum LoginItemManagerError: LocalizedError {
    case applicationNotFound

    var errorDescription: String? {
        switch self {
        case .applicationNotFound:
            return L("找不到可注册的 Tokei.app，请将应用移到“应用程序”后重试")
        }
    }
}

@MainActor
final class LoginItemManager: ObservableObject {
    static let shared = LoginItemManager(defaults: .standard, makeService: LoginItemServiceFactory.selectBackend())
    nonisolated static let requestedDefaultsKey = "launchAtLoginRequested"

    @Published private(set) var enabled = false
    @Published private(set) var requiresApproval = false
    @Published private(set) var errorMessage: String?

    private let makeService: @Sendable () -> LoginItemServicing
    private let defaults: UserDefaults
    private var pendingStatusRead: UUID?

    init(defaults: UserDefaults, makeService: @escaping @Sendable () -> LoginItemServicing) {
        self.makeService = makeService
        self.defaults = defaults
        repairRegistrationIfNeeded()
    }

    // Reading a LaunchAgent's status can wait for launchctl. Keep this passive
    // settings check off the UI thread and discard it if the user changes the setting.
    func refreshInBackground() async {
        guard pendingStatusRead == nil else { return }
        let ticket = UUID()
        pendingStatusRead = ticket
        let status = await Task.detached(priority: .utility) { [makeService] in
            makeService().status
        }.value
        guard pendingStatusRead == ticket else { return }
        apply(status)
    }

    private func apply(_ status: SMAppService.Status) {
        pendingStatusRead = nil
        let isEnabled = status == .enabled || status == .requiresApproval
        if enabled != isEnabled { enabled = isEnabled }
        let needsApproval = status == .requiresApproval
        if requiresApproval != needsApproval { requiresApproval = needsApproval }
        if isEnabled {
            if !defaults.bool(forKey: Self.requestedDefaultsKey) {
                defaults.set(true, forKey: Self.requestedDefaultsKey)
            }
            if status == .enabled && errorMessage != nil { errorMessage = nil }
        } else if status == .notFound, defaults.bool(forKey: Self.requestedDefaultsKey) {
            let message = LoginItemManagerError.applicationNotFound.localizedDescription
            if errorMessage != message { errorMessage = message }
        }
    }

    func setEnabled(_ shouldEnable: Bool) {
        let service = makeService()
        errorMessage = nil
        defaults.set(shouldEnable, forKey: Self.requestedDefaultsKey)
        do {
            switch (shouldEnable, service.status) {
            case (true, .notRegistered):
                try service.register()
            case (true, .notFound):
                throw LoginItemManagerError.applicationNotFound
            case (false, .enabled), (false, .requiresApproval):
                try service.unregister()
            default:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        apply(service.status)
        scheduleRefresh()
    }

    @discardableResult
    func repairRegistrationIfNeeded() -> Bool {
        let service = makeService()
        let status = service.status
        guard defaults.bool(forKey: Self.requestedDefaultsKey), status == .notRegistered else {
            apply(status)
            return false
        }
        do {
            try service.register()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        apply(service.status)
        scheduleRefresh()
        return enabled
    }

    func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func scheduleRefresh() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            await self?.refreshInBackground()
        }
    }
}

enum LoginItemCommandLine {
    private static let commands = [
        "--login-item-status",
        "--login-item-register",
        "--login-item-unregister",
    ]

    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        guard let command = commands.first(where: arguments.contains) else { return false }
        let makeService = LoginItemServiceFactory.selectBackend()
        let service = makeService()
        let defaults = UserDefaults.standard
        let outputPath = argumentValue(after: "--login-item-output", in: arguments)

        do {
            switch command {
            case "--login-item-register":
                defaults.set(true, forKey: LoginItemManager.requestedDefaultsKey)
                if service.status != .enabled && service.status != .requiresApproval {
                    try service.register()
                }
            case "--login-item-unregister":
                defaults.set(false, forKey: LoginItemManager.requestedDefaultsKey)
                if service.status == .enabled || service.status == .requiresApproval {
                    try service.unregister()
                }
            default:
                break
            }
            emit(service: service, error: nil, outputPath: outputPath)
        } catch {
            emit(service: service, error: error.localizedDescription, outputPath: outputPath)
        }
        return true
    }

    private static func argumentValue(after name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }

    private static func emit(service: LoginItemServicing, error: String?, outputPath: String?) {
        let status = "\(service.diagnosticName):\(statusName(service.status))"
        let value = error.map { "\(status)\nerror=\($0)" } ?? status
        print(value)
        if let outputPath {
            try? value.write(toFile: outputPath, atomically: true, encoding: .utf8)
        }
    }

    private static func statusName(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }
}
