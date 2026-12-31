import Foundation
import AppKit
import TokeiUpdateSecurity

final class Updater: NSObject, ObservableObject, URLSessionDownloadDelegate {
    enum State: Equatable {
        case idle, checking, upToDate, available(String, URL, String), downloading(Double), installing, failed(String)
        static func == (lhs: State, rhs: State) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.checking, .checking), (.upToDate, .upToDate), (.installing, .installing): return true
            case (.available(let a, _, _), .available(let b, _, _)): return a == b
            case (.downloading(let a), .downloading(let b)): return a == b
            case (.failed(let a), .failed(let b)): return a == b
            default: return false
            }
        }
    }

    static let releaseTag = "v1.0.69"
    static let isLocalBuild = Bundle.main.object(forInfoDictionaryKey: "TokeiLocalBuild") as? Bool ?? false
    static let automaticCheckInterval: TimeInterval = 6 * 3600
    @Published var state: State = .idle

    private let apiURLs = [
        URL(string: "https://dl.lanshuagent.com/tokei/latest.json")!,
        URL(string: "https://api.github.com/repos/cclank/tokei/releases/latest")!,
    ]
    private var downloadTask: URLSessionDownloadTask?
    private var offered: UpdateRelease?
    private var pendingChecks = 0
    private var feeds: [Int: [String: Any]] = [:]
    private var installAfterCheck = false
    private(set) var lastCheckUserInitiated = false
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    static let shared = Updater()

    /// 自动检查（启动、定时）跳过本地验证包：它可能含有尚未发布的修复，不能被线上旧代码悄悄替换。
    /// 用户在设置里手动点「检查更新」时照常检查；查到新版也要再点一次「升级」才会安装。
    func checkForUpdate(userInitiated: Bool = false) {
        guard userInitiated || !Self.isLocalBuild else { return }
        switch state {
        case .idle, .upToDate, .failed, .available: break
        case .checking, .downloading, .installing: return
        }
        guard pendingChecks == 0 else { return }
        lastCheckUserInitiated = userInitiated
        // Keep a visible offer clickable while the timer refreshes it.
        if case .available = state, !userInitiated {
            startCheck()
            return
        }
        state = .checking
        startCheck()
    }

    func performUpdate() {
        guard !Self.isLocalBuild || lastCheckUserInitiated else { return }
        guard case .available = state, offered != nil, downloadTask == nil else { return }
        // The app may have shown this offer for days. Join an in-flight check
        // or ask both feeds again before starting exactly one full download.
        lastCheckUserInitiated = true
        installAfterCheck = true
        state = .checking
        if pendingChecks == 0 { startCheck() }
    }

    private func startCheck() {
        feeds.removeAll()
        pendingChecks = apiURLs.count
        for (index, apiURL) in apiURLs.enumerated() {
            guard UpdateSecurity.isAllowedMetadataURL(apiURL) else {
                finishRequest()
                continue
            }
            var req = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            // The URLSession delegate queue serializes both completions on main.
            session.dataTask(with: req) { [weak self] data, response, error in
                guard let self else { return }
                defer { self.finishRequest() }
                guard error == nil, let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let responseURL = http.url,
                      UpdateSecurity.isAllowedMetadataURL(responseURL),
                      let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return }
                self.feeds[index] = json
            }.resume()
        }
    }

    private func finishRequest() {
        pendingChecks -= 1
        guard pendingChecks == 0 else { return }
        let shouldInstall = installAfterCheck
        installAfterCheck = false
        // Preserve mirror preference for identical releases regardless of race order.
        let sources = apiURLs.indices.compactMap { feeds[$0] }
        feeds.removeAll()
        switch UpdateSecurity.resolve(sources, newerThan: Self.releaseTag, previouslyOffered: offered) {
        case .available(let release):
            offered = release
            if shouldInstall {
                state = .downloading(0)
                downloadTask = session.downloadTask(with: release.downloadURL)
                downloadTask?.resume()
            } else {
                state = .available(release.tag, release.downloadURL, release.sha256)
            }
        case .current:
            setTransientState(.upToDate, delay: 3)
        case .incomplete, .unreachable:
            if case .available = state { return } // Background refresh failed, keep the button.
            let message = sources.isEmpty ? L("网络不可用") : L("更新信息不完整")
            setTransientState(.failed(message), delay: 5)
        }
    }

    private func setTransientState(_ nextState: State, delay: TimeInterval) {
        state = nextState
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if self.state == nextState { self.state = .idle }
        }
    }

    // MARK: - URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard downloadTask === self.downloadTask else { return }
        let progress = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        state = .downloading(progress)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard downloadTask === self.downloadTask else { return }
        guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200,
              let finalURL = http.url,
              UpdateSecurity.isAllowedDownloadResponseURL(finalURL) else {
            failDownload(L("更新地址不受信任"))
            return
        }
        guard let release = offered else {
            failDownload(L("更新包缺少校验信息"))
            return
        }
        let actualSHA256: String
        do {
            actualSHA256 = try UpdateSecurity.sha256(of: location)
        } catch {
            failDownload(L("更新包校验失败"))
            return
        }
        guard actualSHA256 == release.sha256 else {
            failDownload(L("更新包校验失败"))
            return
        }

        let workspace: UpdateWorkspace
        do {
            workspace = try UpdateInstaller.createWorkspace()
        } catch {
            failDownload(L("创建更新目录失败"))
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: workspace.dmgURL)
        } catch {
            try? FileManager.default.removeItem(at: workspace.rootURL)
            failDownload(L("准备更新文件失败"))
            return
        }
        self.downloadTask = nil
        install(workspace: workspace, tag: release.tag)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let redirectURL = request.url else {
            completionHandler(nil)
            return
        }
        let isDownload = task.taskIdentifier == downloadTask?.taskIdentifier
        let isAllowed = isDownload
            ? UpdateSecurity.isAllowedDownloadResponseURL(redirectURL)
            : UpdateSecurity.isAllowedMetadataURL(redirectURL)
        if !isAllowed, isDownload {
            failDownload(L("更新地址不受信任"))
        }
        completionHandler(isAllowed ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task.taskIdentifier == downloadTask?.taskIdentifier else { return }
        if let error = error {
            downloadTask = nil
            if case .failed = state { return }
            state = .failed(error.localizedDescription)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                if case .failed = self?.state { self?.state = .idle }
            }
        }
    }

    private func failDownload(_ message: String) {
        downloadTask = nil
        state = .failed(message)
    }

    // MARK: - Install

    private func install(workspace: UpdateWorkspace, tag: String) {
        state = .installing
        let appURL = Bundle.main.bundleURL
        let backupURL = workspace.backupURL(for: appURL)
        do {
            try UpdateInstaller.script.write(
                to: workspace.scriptURL,
                atomically: true,
                encoding: .utf8
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: workspace.scriptURL.path
            )
        } catch {
            try? FileManager.default.removeItem(at: workspace.rootURL)
            state = .failed(L("准备安装脚本失败"))
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [
            workspace.scriptURL.path,
            workspace.dmgURL.path,
            workspace.mountURL.path,
            appURL.path,
            workspace.rootURL.path,
            backupURL.path,
            tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag,
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            try? FileManager.default.removeItem(at: workspace.rootURL)
            state = .failed(L("启动安装程序失败"))
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApp.terminate(nil)
        }
    }
}
