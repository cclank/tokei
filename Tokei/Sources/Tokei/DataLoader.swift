import Foundation
import Darwin
import CZstd
import TokeiUpdateSecurity

final class DataLoader {
    struct ScriptResult {
        var stdoutData: Data
        var stderr: String
        var exitCode: Int32
        var elapsed: TimeInterval
        var timedOut: Bool
    }

    static var scriptPath: String = {
        let userScript = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/usage.30s.py").path
        if let bundled = Bundle.main.resourcePath {
            let bundledScript = (bundled as NSString).appendingPathComponent("usage.30s.py")
            if FileManager.default.fileExists(atPath: bundledScript) {
                syncToUserDir(from: bundled)
                // App 与采集逻辑随同一个安装包运行。用户目录的脚本供独立 CLI 使用，
                // 可能由其他版本安装包写入，不能用它替换当前 App 的采集逻辑。
                return bundledScript
            }
        }
        return userScript
    }()

    private static let lastUsageURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/last_usage.json")
    private static let lastUsageLock = NSLock()

    private static func syncToUserDir(from resourceDir: String) {
        let dest = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tokei")
        CollectorScriptInstaller.sync(
            resourceDir: resourceDir,
            userDir: dest,
            bundledRelease: Updater.releaseTag
        )
    }

    // 首次全量定位 /usage，之后只检查变化项并复用最近一次有效候选。
    private struct ClaudeCacheRecord {
        let path: String
        let modified: TimeInterval
        let size: Int

        var url: URL { URL(fileURLWithPath: path) }

        var signature: String {
            "\(path)|\(modified.bitPattern)|\(size)"
        }
    }

    private struct ClaudeQuotaCandidate: Codable, Equatable {
        var path: String
        var modified: TimeInterval
        var size: Int
    }

    private struct ClaudeQuotaSnapshot: Codable, Equatable {
        var q5: Double?
        var q5Reset: Int?
        var q7: Double?
        var q7Reset: Int?
        var qf: Double?
        var qfReset: Int?
        var updated: Int
    }

    private struct ClaudeQuotaState: Codable, Equatable {
        var version = 3
        var candidate: ClaudeQuotaCandidate?
        var snapshot: ClaudeQuotaSnapshot?
        var scanModified: TimeInterval = -1
        var scanBoundary: [String] = []
        var lastFullScan = 0
    }

    private static let claudeQuotaStaleTTL = 30 * 60
    private static let claudeExhaustedQuotaStaleTTL = 2 * 60 * 60
    private static let claudeQuotaFullScanInterval = 6 * 60 * 60
    private static let claudeQuotaRetryScanInterval = 5 * 60
    private static let claudeCacheFileLimit = 16 * 1024 * 1024
    /// 修改时间晚于「现在 + 5 分钟」的缓存文件不可信（实机见过 2037 年的残留）：
    /// 记成水位线后真正的新文件永远比它旧，增量扫描就此失效。这类文件当作还不存在，
    /// 不解析也不参与水位线；与采集器的 _CLAUDE_QUOTA_FUTURE_SKEW 同一口径。
    private static let claudeQuotaFutureSkew: TimeInterval = 5 * 60
    private static let claudeQuotaScanLock = NSLock()
    private static let zstdMagic = Data([0x28, 0xb5, 0x2f, 0xfd])
    private static let deepSeekPreparationLock = NSLock()
    private static let deepSeekMaxDecompressedSize = 2 * 1024 * 1024 * 1024

    private struct DeepSeekSourceSignature: Codable, Equatable {
        var modified: TimeInterval
        var size: Int
    }

    private static var claudeQuotaStateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/claude_quota_swift_cache.json")
    }

    private static var claudeCLIQuotaEnabled: Bool {
        UserDefaults.standard.object(forKey: "claudeCLIQuotaEnabled") as? Bool ?? false
    }

    private static func claudeCacheRecords() -> [ClaudeCacheRecord] {
        let cacheDir: URL
        if let configured = ProcessInfo.processInfo.environment["TOKEI_CLAUDE_CACHE_DIR"],
           !configured.isEmpty {
            cacheDir = URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath)
        } else {
            cacheDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Claude/Cache/Cache_Data")
        }
        // 缓存目录里有两万多个文件，每次刷新都要列一遍。逐个建 URL、读资源属性、解析软链接要
        // 好几百毫秒，是 App 空闲时 CPU 的大头；这里目录只解析一次，文件用 lstat 读修改时间和大小。
        // 时间按 Foundation 的换算方式（先减到 2001 年参考时间再加纳秒）算，和以前读出的值逐位
        // 一致，已存的额度状态签名照样对得上。
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: cacheDir.path) else {
            return []
        }
        let directory = cacheDir.resolvingSymlinksInPath().path
        var records: [ClaudeCacheRecord] = []
        records.reserveCapacity(names.count)
        for name in names where name.hasSuffix("_0") && !name.hasPrefix(".") {
            var path = directory + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                guard stat(path, &info) == 0 else { continue }
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else { continue }
            let modified = Date(timeIntervalSinceReferenceDate: Double(info.st_mtimespec.tv_sec)
                                - 978_307_200 + Double(info.st_mtimespec.tv_nsec) * 1.0e-9)
            records.append(ClaudeCacheRecord(path: path, modified: modified.timeIntervalSince1970,
                                             size: Int(info.st_size)))
        }
        return records.sorted {
            if $0.modified == $1.modified { return $0.path > $1.path }
            return $0.modified > $1.modified
        }
    }

    private static func loadClaudeQuotaState() -> ClaudeQuotaState {
        guard let data = try? Data(contentsOf: claudeQuotaStateURL),
              let state = try? JSONDecoder().decode(ClaudeQuotaState.self, from: data),
              state.version == 3 else { return ClaudeQuotaState() }
        return state
    }

    private static func saveClaudeQuotaState(_ state: ClaudeQuotaState) {
        let directory = claudeQuotaStateURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: claudeQuotaStateURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: claudeQuotaStateURL.path
            )
        } catch {
            fputs("Tokei Claude quota cache write failed: \(error)\n", stderr)
        }
    }

    private static func parseClaudeQuota(_ record: ClaudeCacheRecord) -> ClaudeQuotaSnapshot? {
        guard record.size > 0, record.size <= claudeCacheFileLimit,
              let data = try? Data(contentsOf: record.url, options: .mappedIfSafe) else { return nil }
        let organization = Data("organizations/".utf8)
        let usage = Data("/usage".utf8)
        guard data.range(of: organization) != nil,
              data.range(of: usage) != nil,
              let magicRange = data.range(of: zstdMagic) else { return nil }
        let compressed = Data(data[magicRange.lowerBound...])
        guard let decompressed = zstdDecompress(compressed),
              let json = try? JSONSerialization.jsonObject(with: decompressed) as? [String: Any]
        else { return nil }
        let fiveHour = json["five_hour"] as? [String: Any] ?? [:]
        let sevenDay = json["seven_day"] as? [String: Any] ?? [:]
        let fableLimit = (json["limits"] as? [[String: Any]])?.first { limit in
            guard limit["kind"] as? String == "weekly_scoped",
                  let scope = limit["scope"] as? [String: Any],
                  let model = scope["model"] as? [String: Any],
                  let displayName = model["display_name"] as? String
            else { return false }
            return displayName.caseInsensitiveCompare("Fable") == .orderedSame
        } ?? [:]
        let q5 = (fiveHour["utilization"] as? NSNumber)?.doubleValue
        let q7 = (sevenDay["utilization"] as? NSNumber)?.doubleValue
        let qf = (fableLimit["percent"] as? NSNumber)?.doubleValue
        guard q5 != nil || q7 != nil || qf != nil else { return nil }
        return ClaudeQuotaSnapshot(
            q5: q5,
            q5Reset: isoToEpoch(fiveHour["resets_at"] as? String),
            q7: q7,
            q7Reset: isoToEpoch(sevenDay["resets_at"] as? String),
            qf: qf,
            qfReset: isoToEpoch(fableLimit["resets_at"] as? String),
            updated: Int(record.modified)
        )
    }

    private static func claudeQuotaDictionary(
        _ snapshot: ClaudeQuotaSnapshot,
        now: Int
    ) -> [String: Any] {
        var result: [String: Any] = ["q_updated": snapshot.updated]
        if let q5 = snapshot.q5 { result["q5"] = q5 }
        if let reset = snapshot.q5Reset { result["q5_reset"] = reset }
        if let q7 = snapshot.q7 { result["q7"] = q7 }
        if let reset = snapshot.q7Reset { result["q7_reset"] = reset }
        if let qf = snapshot.qf { result["qf"] = qf }
        if let reset = snapshot.qfReset { result["qf_reset"] = reset }
        let age = now - snapshot.updated
        let sourceStale = age > claudeQuotaStaleTTL || age < -300
        result["q5_stale"] = snapshot.q5 != nil &&
            (sourceStale || (snapshot.q5Reset.map { $0 <= now } ?? false))
        result["q7_stale"] = snapshot.q7 != nil &&
            (sourceStale || (snapshot.q7Reset.map { $0 <= now } ?? false))
        result["qf_stale"] = snapshot.qf != nil &&
            (sourceStale || (snapshot.qfReset.map { $0 <= now } ?? false))
        return result
    }

    /// 缓存目录里两万多个文件，扫一遍要几百毫秒；一次刷新要用两遍，面板开着时 10 秒刷新一次。
    /// 而这份额度要等 Claude 桌面版自己去刷新才会变（几分钟一次），所以 60 秒内直接复用上次的结果。
    private static let claudeQuotaScanReuse: TimeInterval = 60
    private static var lastClaudeQuotaScan: (at: Date, result: ClaudeQuotaSnapshot?)?

    static func scanClaudeQuota(now: Date = Date()) -> [String: Any]? {
        // Cache the expensive Desktop directory scan only. The CLI may have
        // finished in the meantime, or a 5h window may just have rolled over.
        let desktopQuota = scanClaudeDesktopQuota(now: now).map {
            claudeQuotaDictionary($0, now: Int(now.timeIntervalSince1970))
        }
        guard !hasFreshClaudeCoreQuota(desktopQuota),
              let cliQuota = ClaudeCLIQuotaBridge.cachedQuota(now: now, enabled: { claudeCLIQuotaEnabled }) else {
            return desktopQuota
        }
        guard let desktopQuota else { return cliQuota }
        let desktopUpdated = intValue(desktopQuota["q_updated"]) ?? 0
        let cliUpdated = intValue(cliQuota["q_updated"]) ?? 0
        return cliUpdated >= desktopUpdated ? cliQuota : desktopQuota
    }

    private static func scanClaudeDesktopQuota(now: Date) -> ClaudeQuotaSnapshot? {
        claudeQuotaScanLock.lock()
        defer { claudeQuotaScanLock.unlock() }
        if let last = lastClaudeQuotaScan {
            let age = now.timeIntervalSince(last.at)
            if age >= 0 && age < claudeQuotaScanReuse { return last.result }
        }
        let result = scanClaudeQuotaNow(now: now)
        lastClaudeQuotaScan = (now, result)
        return result
    }

    private static func scanClaudeQuotaNow(now: Date) -> ClaudeQuotaSnapshot? {
        let nowEpoch = Int(now.timeIntervalSince1970)
        let horizon = now.timeIntervalSince1970 + claudeQuotaFutureSkew
        let records = claudeCacheRecords().filter { $0.modified <= horizon }
        var recordsByPath: [String: ClaudeCacheRecord] = [:]
        for record in records { recordsByPath[record.path] = record }
        let original = loadClaudeQuotaState()
        var state = original
        let initialScan = state.scanModified < 0
        let boundary = Set(state.scanBoundary)
        let changed = records.filter {
            $0.modified > state.scanModified ||
                ($0.modified == state.scanModified && !boundary.contains($0.signature))
        }
        var inspected = Set<String>()
        var selected: (ClaudeCacheRecord, ClaudeQuotaSnapshot)?

        func inspect(_ record: ClaudeCacheRecord) -> (ClaudeCacheRecord, ClaudeQuotaSnapshot)? {
            inspected.insert(record.path)
            guard let snapshot = parseClaudeQuota(record) else { return nil }
            return (record, snapshot)
        }

        for record in changed {
            if let value = inspect(record) {
                selected = value
                break
            }
        }

        var candidateInvalid = false
        let candidateRecord = state.candidate.flatMap { recordsByPath[$0.path] }
        if selected == nil, let candidate = state.candidate {
            if let record = candidateRecord {
                let changedCandidate = record.modified != candidate.modified || record.size != candidate.size
                if changedCandidate {
                    if !inspected.contains(record.path) {
                        selected = inspect(record)
                    }
                    candidateInvalid = selected == nil
                }
            } else {
                candidateInvalid = true
            }
        }

        return finishClaudeQuotaScan(
            records: records,
            original: original,
            state: &state,
            selected: &selected,
            inspected: &inspected,
            candidateInvalid: candidateInvalid,
            initialScan: initialScan,
            nowEpoch: nowEpoch
        )
    }

    private static func hasFreshClaudeCoreQuota(_ quota: [String: Any]?) -> Bool {
        guard let quota else { return false }
        return numberValue(quota["q5"]) != nil && quota["q5_stale"] as? Bool != true &&
            numberValue(quota["q7"]) != nil && quota["q7_stale"] as? Bool != true
    }

    private static func finishClaudeQuotaScan(
        records: [ClaudeCacheRecord],
        original: ClaudeQuotaState,
        state: inout ClaudeQuotaState,
        selected: inout (ClaudeCacheRecord, ClaudeQuotaSnapshot)?,
        inspected: inout Set<String>,
        candidateInvalid: Bool,
        initialScan: Bool,
        nowEpoch: Int
    ) -> ClaudeQuotaSnapshot? {
        if initialScan { state.lastFullScan = nowEpoch }
        let retryInterval = state.snapshot == nil
            ? claudeQuotaRetryScanInterval
            : claudeQuotaFullScanInterval
        let needsFullScan = candidateInvalid || nowEpoch - state.lastFullScan >= retryInterval
        if selected == nil && needsFullScan {
            for record in records where !inspected.contains(record.path) {
                inspected.insert(record.path)
                if let snapshot = parseClaudeQuota(record) {
                    selected = (record, snapshot)
                    break
                }
            }
            state.lastFullScan = nowEpoch
        }

        if let (record, snapshot) = selected {
            state.candidate = ClaudeQuotaCandidate(
                path: record.path,
                modified: record.modified,
                size: record.size
            )
            state.snapshot = snapshot
        } else if candidateInvalid {
            state.candidate = nil
        }

        if let newest = records.first {
            state.scanModified = newest.modified
            state.scanBoundary = records.prefix { $0.modified == newest.modified }.map(\.signature)
        } else {
            state.scanModified = 0
            state.scanBoundary = []
        }
        if state != original { saveClaudeQuotaState(state) }
        return state.snapshot
    }

    private static func zstdDecompress(_ src: Data) -> Data? {
        let bufSize = src.count
        let frameSize = src.withUnsafeBytes { ptr -> Int in
            ZSTD_findFrameCompressedSize(ptr.baseAddress, bufSize)
        }
        guard ZSTD_isError(frameSize) == 0 else { return nil }
        let bound = src.withUnsafeBytes { ptr -> UInt64 in
            ZSTD_getFrameContentSize(ptr.baseAddress, frameSize)
        }
        let dstSize = (bound == ZSTD_CONTENTSIZE_ERROR || bound == ZSTD_CONTENTSIZE_UNKNOWN)
            ? max(frameSize * 20, 4096)
            : Int(bound)
        var dst = [UInt8](repeating: 0, count: dstSize)
        let ret = src.withUnsafeBytes { srcPtr -> Int in
            ZSTD_decompress(&dst, dstSize, srcPtr.baseAddress, frameSize)
        }
        guard ZSTD_isError(ret) == 0 else { return nil }
        return Data(dst.prefix(ret))
    }

    private static func zstdDecompressFrames(_ src: Data) -> Data? {
        guard !src.isEmpty else { return Data() }
        var output = Data()
        var offset = 0
        let succeeded = src.withUnsafeBytes { srcPtr -> Bool in
            guard let base = srcPtr.baseAddress else { return false }
            while offset < src.count {
                let frame = base.advanced(by: offset)
                let remaining = src.count - offset
                let frameSize = ZSTD_findFrameCompressedSize(frame, remaining)
                guard ZSTD_isError(frameSize) == 0, frameSize > 0, frameSize <= remaining else {
                    return false
                }
                let contentSize = ZSTD_getFrameContentSize(frame, frameSize)
                let destinationSize: Int
                if contentSize == ZSTD_CONTENTSIZE_ERROR {
                    return false
                } else if contentSize == ZSTD_CONTENTSIZE_UNKNOWN {
                    destinationSize = min(max(frameSize * 64, 64 * 1024), 64 * 1024 * 1024)
                } else {
                    guard contentSize <= UInt64(deepSeekMaxDecompressedSize) else { return false }
                    destinationSize = max(Int(contentSize), 1)
                }
                guard output.count <= deepSeekMaxDecompressedSize - destinationSize else { return false }
                var destination = [UInt8](repeating: 0, count: destinationSize)
                let written = ZSTD_decompress(&destination, destinationSize, frame, frameSize)
                guard ZSTD_isError(written) == 0 else { return false }
                output.append(contentsOf: destination.prefix(written))
                offset += frameSize
            }
            return offset == src.count
        }
        return succeeded ? output : nil
    }

    private static var deepSeekCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tokei/cache/dsh-sessions", isDirectory: true)
    }

    @discardableResult
    private static func prepareDeepSeekHarnessSessions() -> URL {
        deepSeekPreparationLock.lock()
        defer { deepSeekPreparationLock.unlock() }

        let fm = FileManager.default
        let sourceRoot: URL
        if let configured = ProcessInfo.processInfo.environment["TOKEI_DSH_DIR"],
           !configured.isEmpty {
            sourceRoot = URL(fileURLWithPath: NSString(string: configured).expandingTildeInPath,
                             isDirectory: true).standardizedFileURL
        } else {
            sourceRoot = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".dsh/sessions", isDirectory: true).standardizedFileURL
        }
        let outputRoot = deepSeekCacheURL
        try? fm.createDirectory(at: outputRoot, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let manifestURL = outputRoot.appendingPathComponent("manifest.json")
        let decoder = JSONDecoder()
        let oldManifest = (try? Data(contentsOf: manifestURL)).flatMap {
            try? decoder.decode([String: DeepSeekSourceSignature].self, from: $0)
        } ?? [:]

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: sourceRoot, includingPropertiesForKeys: Array(keys),
                                             options: [.skipsHiddenFiles]) else {
            return outputRoot
        }
        var manifest: [String: DeepSeekSourceSignature] = [:]
        let sourcePrefix = sourceRoot.path.hasSuffix("/") ? sourceRoot.path : sourceRoot.path + "/"
        for case let source as URL in enumerator {
            guard source.path.hasSuffix(".jsonl.zstd"),
                  source.standardizedFileURL.path.hasPrefix(sourcePrefix),
                  let values = try? source.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate,
                  let size = values.fileSize else { continue }
            let relative = String(source.standardizedFileURL.path.dropFirst(sourcePrefix.count))
            let outputRelative = String(relative.dropLast(".zstd".count))
            let output = outputRoot.appendingPathComponent(outputRelative).standardizedFileURL
            guard output.path.hasPrefix(outputRoot.path + "/") else { continue }
            let signature = DeepSeekSourceSignature(modified: modified.timeIntervalSince1970, size: size)
            if oldManifest[relative] == signature, fm.fileExists(atPath: output.path) {
                manifest[relative] = signature
                continue
            }
            guard let compressed = try? Data(contentsOf: source, options: .mappedIfSafe),
                  let decompressed = zstdDecompressFrames(compressed) else {
                continue
            }
            do {
                try fm.createDirectory(at: output.deletingLastPathComponent(),
                                       withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try decompressed.write(to: output, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
                manifest[relative] = signature
            } catch {
                continue
            }
        }

        for relative in oldManifest.keys where manifest[relative] == nil {
            let outputRelative = String(relative.dropLast(".zstd".count))
            let output = outputRoot.appendingPathComponent(outputRelative).standardizedFileURL
            if output.path.hasPrefix(outputRoot.path + "/") {
                try? fm.removeItem(at: output)
            }
        }
        if manifest != oldManifest, let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: manifestURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifestURL.path)
        }
        return outputRoot
    }

    private static func isoToEpoch(_ s: String?) -> Int? {
        guard let s = s else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: s) { return Int(d.timeIntervalSince1970) }
        fmt.formatOptions = [.withInternetDateTime]
        if let d = fmt.date(from: s) { return Int(d.timeIntervalSince1970) }
        return nil
    }

    static func loadSync() -> Usage? { runScript() }

    /// Keep only the local ledger totals needed by the reminder across a cold launch.
    /// Shared snapshots and unrelated collector metadata never supply this hint.
    static func usageObject(from data: Data, local: Bool,
                            liveBill: ((QoderIdeBilling) -> Void)? = nil) throws -> [String: Any]? {
        guard var raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // A cold launch may follow an account switch or opt-out. Keep member
        // bills out of the startup preview and decode them separately so that
        // a malformed optional bill cannot hide the device's token counts.
        if var qoder = raw["qoder"] as? [String: Any], let billing = qoder.removeValue(forKey: "billing") {
            raw["qoder"] = qoder
            if local, let liveBill, let object = billing as? [String: Any],
               let bytes = try? JSONSerialization.data(withJSONObject: object),
               let bill = try? JSONDecoder().decode(QoderIdeBilling.self, from: bytes) {
                liveBill(bill)
            }
        }
        let estimate = raw.removeValue(forKey: "_annual_estimate") as? [String: Any]
        for key in raw.keys where key.hasPrefix("_") { raw.removeValue(forKey: key) }
        if local, let estimate {
            raw["_annual_estimate"] = estimate.filter {
                ["year", "cost", "cost_cny"].contains($0.key) && $0.value is NSNumber
            }
        }
        return raw
    }

    static func loadCachedUsage() -> Usage? {
        var candidates = [lastUsageURL]
        if let config = SyncManager.loadConfig() {
            let deviceID = SyncManager.normalizedDeviceID(config.device_id)
            let isSafeDeviceID = !deviceID.isEmpty && deviceID != "." && deviceID != ".." &&
                deviceID.count <= 128 && !deviceID.unicodeScalars.contains {
                    $0.value < 32 || $0.value == 47 || $0.value == 92 || $0.value == 0
                }
            if isSafeDeviceID {
                candidates.append(
                    URL(fileURLWithPath: SyncManager.resolvedSyncDir(config), isDirectory: true)
                        .appendingPathComponent(deviceID)
                        .appendingPathExtension("json")
                )
            }
        }

        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  var raw = try? usageObject(from: data, local: url == lastUsageURL)
            else { continue }
            if var claude = raw["claude"] as? [String: Any] {
                normalizeClaudeQuota(&claude)
                raw["claude"] = claude
            }
            guard let cleaned = try? JSONSerialization.data(withJSONObject: raw),
                  var usage = try? Usage.decode(from: cleaned)
            else { continue }
            if url != lastUsageURL { usage.opencode.quota = nil }
            if url != lastUsageURL || !UserDefaults.standard.bool(forKey: AntigravityRecoveryNotifier.historyKey) {
                usage.antigravity.other_accounts = []
            }
            return usage
        }
        return nil
    }

    static func load(
        forceAntigravityQuota: Bool = false,
        onAntigravity: @escaping (ProviderQuotaStat) -> Void = { _ in },
        _ completion: @escaping (Usage?) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            var args = ["--json", "--no-sync-snapshot", "--stream-antigravity"]
            if forceAntigravityQuota {
                args.append("--force-antigravity-quota")
            }
            let usage = runScript(args: args) { pipe in
                UsageRefreshOutput.read(from: pipe) { data in
                    guard let quota = try? JSONDecoder().decode(ProviderQuotaStat.self, from: data),
                          quota.available, quota.accounts?.isEmpty == false else { return }
                    DispatchQueue.main.async { onAntigravity(quota) }
                }
            }
            DispatchQueue.main.async { completion(usage) }
        }
    }

    static func runScript(args: [String] = ["--json", "--no-sync-snapshot"],
                          readOutput: ((FileHandle) -> Data)? = nil) -> Usage? {
        // Large first-time indexes may need several minutes; cached UI remains available.
        let result = runScriptRaw(args: args, timeout: 600, readOutput: readOutput)
        guard !result.timedOut, result.exitCode == 0 else {
            fputs("Tokei script failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
            return nil
        }
        let data = result.stdoutData
        do {
            var bill: QoderIdeBilling?
            guard var raw = try usageObject(from: data, local: args.contains("--no-sync-snapshot"),
                                            liveBill: { bill = $0 }) else { return nil }
            if var claude = raw["claude"] as? [String: Any] {
                let scriptHasQuota = numberValue(claude["q5"]) != nil ||
                    numberValue(claude["q7"]) != nil ||
                    numberValue(claude["qf"]) != nil
                let scriptUpdated = intValue(claude["q_updated"]) ?? 0
                if let nativeQuota = scanClaudeQuota() {
                    let nativeHasQuota = numberValue(nativeQuota["q5"]) != nil ||
                        numberValue(nativeQuota["q7"]) != nil ||
                        numberValue(nativeQuota["qf"]) != nil
                    let nativeUpdated = intValue(nativeQuota["q_updated"]) ?? 0
                    if nativeHasQuota && (!scriptHasQuota || nativeUpdated >= scriptUpdated) {
                        for key in [
                            "q5", "q5_reset", "q7", "q7_reset", "qf", "qf_reset",
                            "q_updated", "q5_stale", "q7_stale", "qf_stale",
                        ] {
                            if let value = nativeQuota[key] {
                                claude[key] = value
                            } else {
                                claude.removeValue(forKey: key)
                            }
                        }
                    }
                }
                normalizeClaudeQuota(&claude)
                raw["claude"] = claude
            }
            let cleaned = try JSONSerialization.data(withJSONObject: raw)
            var usage = try Usage.decode(from: cleaned)
            if let bill { usage.qoder.billing = bill }
            persistCachedUsage(cleaned)
            return usage
        } catch {
            fputs("Tokei decode error: \(error)\n", stderr)
            return nil
        }
    }

    private static func persistCachedUsage(_ data: Data) {
        lastUsageLock.lock()
        defer { lastUsageLock.unlock() }
        do {
            try FileManager.default.createDirectory(
                at: lastUsageURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: lastUsageURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: lastUsageURL.path
            )
        } catch {
            fputs("Tokei usage cache write failed: \(error)\n", stderr)
        }
    }

    static func clearAntigravityHistory() {
        DispatchQueue.global(qos: .utility).async {
            removeAntigravityAccountFromCachedUsage(nil)
            _ = runScriptRaw(args: ["--clear-antigravity-history"], timeout: 10)
        }
    }

    static func removeAntigravityAccount(_ account: String, completion: ((Bool) -> Void)? = nil) {
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async { completion?(false) }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            removeAntigravityAccountFromCachedUsage(trimmed.lowercased())
            let key = AntigravityRecoveryNotifier.accountKey(trimmed)
            let result = runScriptRaw(args: ["--remove-antigravity-account", key], timeout: 15)
            let ok = !result.timedOut && result.exitCode == 0
            if !ok {
                fputs("Tokei remove antigravity account failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
            }
            DispatchQueue.main.async { completion?(ok) }
        }
    }

    private static func removeAntigravityAccountFromCachedUsage(_ lowercasedAccount: String?) {
        lastUsageLock.lock()
        defer { lastUsageLock.unlock() }
        guard let data = try? Data(contentsOf: lastUsageURL),
              var raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var antigravity = raw["antigravity"] as? [String: Any],
              let others = antigravity["other_accounts"] as? [[String: Any]] else { return }
        let filtered = others.filter { item in
            let acct = (item["account"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return lowercasedAccount != nil && acct != lowercasedAccount
        }
        guard filtered.count != others.count else { return }
        antigravity["other_accounts"] = filtered
        raw["antigravity"] = antigravity
        if let updated = try? JSONSerialization.data(withJSONObject: raw) {
            try? updated.write(to: lastUsageURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: lastUsageURL.path
            )
        }
    }

    private static func numberValue(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }

    private static func normalizeClaudeQuota(_ claude: inout [String: Any]) {
        let now = Int(Date().timeIntervalSince1970)
        let updated = intValue(claude["q_updated"]) ?? 0
        let age = now - updated
        // 5h 或周额度用尽后，CLI 额度桥放慢到每小时查一次，
        // 过期线跟着放宽到两小时，否则耗尽期间会一直显示过期。
        let exhausted = [("q5", "q5_reset"), ("q7", "q7_reset")].contains { valueKey, resetKey in
            (numberValue(claude[valueKey]) ?? 0) >= 100 && (intValue(claude[resetKey]) ?? 0) > now
        }
        let staleAfter = exhausted ? claudeExhaustedQuotaStaleTTL : claudeQuotaStaleTTL
        let sourceStale = updated <= 0 || age > staleAfter || age < -300
        for (valueKey, resetKey, staleKey) in [
            ("q5", "q5_reset", "q5_stale"),
            ("q7", "q7_reset", "q7_stale"),
            ("qf", "qf_reset", "qf_stale"),
        ] {
            guard numberValue(claude[valueKey]) != nil else {
                claude.removeValue(forKey: staleKey)
                continue
            }
            let resetExpired = intValue(claude[resetKey]).map { $0 <= now } ?? false
            claude[staleKey] = sourceStale || resetExpired
        }
    }

    private static func nativeClaudeQuotaJSON() -> String? {
        guard let quota = scanClaudeQuota(),
              JSONSerialization.isValidJSONObject(quota),
              let data = try? JSONSerialization.data(
                  withJSONObject: quota,
                  options: [.sortedKeys]
              )
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func writeSyncSnapshot(_ completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = runScriptRaw(args: ["--write-sync", "--local-only"], timeout: 120)
            let ok = !result.timedOut && result.exitCode == 0
            if !ok {
                fputs("Tokei sync snapshot failed: exit=\(result.exitCode) timeout=\(result.timedOut)\n", stderr)
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private static let pythonPath: String = {
        for p in ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] {
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return "/usr/bin/env"
    }()

    /// 以 __main__ 身份导入采集器，字节码缓存放到 ~/.tokei/cache/pycache。直接运行
    /// `python3 usage.30s.py` 时 Python 不缓存主脚本，每轮刷新都要把七十多万字节的脚本重新编译一遍。
    /// 缓存目录在 App 包外面，不会写进 Contents/Resources 破坏签名，所以环境里即使设了
    /// PYTHONDONTWRITEBYTECODE 也照样写；不支持 pycache_prefix 的老 Python（3.8 以前）干脆不写缓存。
    private static let scriptLauncherPython = """
    import importlib.util
    import os
    import sys

    script_path = sys.argv[1]
    sys.argv = sys.argv[1:]
    if sys.version_info >= (3, 8):
        sys.pycache_prefix = os.path.join(os.path.expanduser("~"), ".tokei", "cache", "pycache")
        sys.dont_write_bytecode = False
    else:
        sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("__main__", script_path)
    if spec is None or spec.loader is None:
        raise SystemExit(1)
    module = importlib.util.module_from_spec(spec)
    sys.modules["__main__"] = module
    spec.loader.exec_module(module)
    """

    /// 这段脚本以模块方式导入 App 包里的采集器。不关掉字节码缓存的话，Python 会把
    /// __pycache__ 写进 Contents/Resources，App 签名随即失效
    /// （codesign: a sealed resource is missing or invalid）。
    private static let syncSnapshotPython = """
    import importlib.util
    import os
    import sys

    sys.dont_write_bytecode = True
    script_path, device_id, sync_dir, claude_quota = sys.argv[1:5]
    if claude_quota:
        os.environ["TOKEI_CLAUDE_QUOTA_JSON"] = claude_quota
    spec = importlib.util.spec_from_file_location("tokei_usage_sync", script_path)
    if spec is None or spec.loader is None:
        raise SystemExit(1)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    module._load_tokei_config = lambda: {
        "device_id": device_id,
        "sync_dir": sync_dir,
    }
    raise SystemExit(module.write_sync_snapshot(local_only=True))
    """

    static func syncSnapshotCommand(deviceID: String, syncDir: String) -> SyncCommand {
        let claudeQuota = nativeClaudeQuotaJSON() ?? ""
        if pythonPath == "/usr/bin/env" {
            return SyncCommand(
                executable: "/usr/bin/env",
                arguments: [
                    "python3", "-I", "-B", "-c", syncSnapshotPython,
                    scriptPath, deviceID, syncDir, claudeQuota,
                ],
                supervisorExecutable: "/usr/bin/env",
                supervisorArguments: ["python3"]
            )
        }
        return SyncCommand(
            executable: pythonPath,
            arguments: [
                "-I", "-B", "-c", syncSnapshotPython,
                scriptPath, deviceID, syncDir, claudeQuota,
            ],
            supervisorExecutable: pythonPath
        )
    }

    private static let watchdog = DispatchQueue(label: "com.tokei.collector.timeout", qos: .utility)

    static func runScriptRaw(args: [String] = ["--json", "--no-sync-snapshot"], timeout: TimeInterval = 8,
                             readOutput: ((FileHandle) -> Data)? = nil) -> ScriptResult {
        let proc = Process()
        if pythonPath == "/usr/bin/env" {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = ["python3", "-c", scriptLauncherPython, scriptPath] + args
        } else {
            proc.executableURL = URL(fileURLWithPath: pythonPath)
            proc.arguments = ["-c", scriptLauncherPython, scriptPath] + args
        }
        var environment = ProcessInfo.processInfo.environment
        let yearReview = args.first == "--dashboard" &&
            (args.count == 3 || (args.count == 4 && args.last == "--separate-cursor")) &&
            args[1] == "--period" && args[2].utf8.count == 4 && args[2].utf8.allSatisfy { (48...57).contains($0) }
        let liveJSON = args.contains("--json") &&
            args.allSatisfy { $0 == "--json" || $0 == "--no-sync-snapshot" || $0 == "--stream-antigravity"
                || $0 == "--force-antigravity-quota" }
        let historyOnly = args.first == "--remove-antigravity-account" || args.first == "--clear-antigravity-history"
        let ledgerOnly = args.contains("--date-range") || yearReview || historyOnly
        if ledgerOnly {
            // The date picker and year review only read local history. No credential helpers or quota queries.
            environment = environment.filter { ["HOME", "PATH", "LANG", "LC_ALL", "TMPDIR"].contains($0.key) }
            environment["TOKEI_AUTO_PRICING"] = "0"
        } else {
            let deepSeekSessions = prepareDeepSeekHarnessSessions()
            environment["TOKEI_DSH_DECOMPRESSED_DIR"] = deepSeekSessions.path
            let grokBotHelper = liveJSON ? GrokBotHelperManager.resolvedHelperURL()?.path : nil
            environment["TOKEI_GROK_BOT_HELPER"] = grokBotHelper
            environment["TOKEI_GROK_BOT_HELPER_BLOCKED"] =
                grokBotHelper == nil || GrokBotHelperManager.isBackgroundAccessBlocked ? "1" : "0"
            if liveJSON, let json = nativeClaudeQuotaJSON() {
                environment["TOKEI_CLAUDE_QUOTA_JSON"] = json
            } else {
                environment.removeValue(forKey: "TOKEI_CLAUDE_QUOTA_JSON")
            }
        }
        let localOnly = ledgerOnly || args.contains("--local-only")
        environment.removeValue(forKey: "TOKEI_OPENCODE_GO_API_KEY")
        environment.removeValue(forKey: "TOKEI_OPENCODE_GO_QUOTA")
        environment.removeValue(forKey: "TOKEI_OPENCODE_GO_REQUIRES_OVERRIDE")
        environment.removeValue(forKey: "TOKEI_PROVIDER_KEYS_STDIN")
        if !liveJSON {
            environment["TOKEI_OPENCODE_GO_QUOTA"] = "0"
        }
        // Do not pass the provider keyring to other modes or through the process environment.
        var keys = [String: String]()
        for name in ["SUB2API_API_KEY", "Z_AI_API_KEY", "TOKEI_MINIMAX_API_KEY",
                     "TOKEI_ZED_USER_ID", "TOKEI_ZED_ACCESS_TOKEN"] {
            if let value = environment.removeValue(forKey: name), liveJSON { keys[name] = value }
        }
        var input: (Pipe, Data)?
        if !localOnly && liveJSON {
            keys.merge(ProviderCredentialStore.environmentOverrides()) { _, stored in stored }
            if !keys.isEmpty, let data = try? JSONEncoder().encode(keys), data.count <= 64 * 1024 {
                let pipe = Pipe()
                input = (pipe, data)
                proc.standardInput = pipe
                environment["TOKEI_HOST"] = "macos"
                environment["TOKEI_PROVIDER_KEYS_STDIN"] = "1"
            }
            environment["TOKEI_ANTIGRAVITY_HISTORY"] = UserDefaults.standard.bool(
                forKey: AntigravityRecoveryNotifier.historyKey) ? "1" : "0"
        }
        proc.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let started = Date()
        do {
            try proc.run()
        } catch {
            return ScriptResult(stdoutData: Data(), stderr: error.localizedDescription, exitCode: -1,
                                elapsed: Date().timeIntervalSince(started), timedOut: false)
        }

        if let (pipe, data) = input {
            let writer = pipe.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .utility).async {
                defer { try? writer.close() }
                try? writer.write(contentsOf: data)
            }
        }
        var timedOut = false
        let killer = DispatchWorkItem {
            if proc.isRunning {
                timedOut = true
                proc.terminate()
            }
        }
        watchdog.asyncAfter(deadline: .now() + timeout, execute: killer)

        let output = CollectorPipeReader.read(stdout: outPipe.fileHandleForReading,
                                              stderr: errPipe.fileHandleForReading, readOutput: readOutput)
        proc.waitUntilExit()
        killer.cancel()
        let didTimeOut = watchdog.sync { timedOut }

        return ScriptResult(stdoutData: output.stdout,
                            stderr: String(data: output.stderr, encoding: .utf8) ?? "",
                            exitCode: proc.terminationStatus,
                            elapsed: Date().timeIntervalSince(started),
                            timedOut: didTimeOut)
    }
}
