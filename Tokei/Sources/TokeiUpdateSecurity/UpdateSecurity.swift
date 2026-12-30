import CryptoKit
import Foundation

public struct UpdateRelease: Equatable, Sendable {
    public let tag: String
    public let downloadURL: URL
    public let sha256: String

    public init(tag: String, downloadURL: URL, sha256: String) {
        self.tag = tag
        self.downloadURL = downloadURL
        self.sha256 = sha256
    }
}

public struct UpdateWorkspace: Equatable, Sendable {
    public let identifier: String
    public let rootURL: URL
    public let dmgURL: URL
    public let mountURL: URL
    public let scriptURL: URL

    public func backupURL(for appURL: URL) -> URL {
        appURL.deletingLastPathComponent().appendingPathComponent(
            "\(appURL.lastPathComponent).tokei-backup-\(identifier)"
        )
    }
}

public enum UpdateInstaller {
    public static func createWorkspace(
        in baseDirectory: URL = FileManager.default.temporaryDirectory,
        fileManager: FileManager = .default
    ) throws -> UpdateWorkspace {
        let identifier = UUID().uuidString.lowercased()
        let rootURL = baseDirectory.appendingPathComponent(
            "tokei-update-\(identifier)", isDirectory: true
        )
        try fileManager.createDirectory(
            at: rootURL,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return UpdateWorkspace(
            identifier: identifier,
            rootURL: rootURL,
            dmgURL: rootURL.appendingPathComponent("Tokei.dmg"),
            mountURL: rootURL.appendingPathComponent("mount", isDirectory: true),
            scriptURL: rootURL.appendingPathComponent("install.sh")
        )
    }

    public static let script = """
    #!/bin/bash
    set -u

    if [ "$#" -ne 6 ] || [ -z "$6" ]; then
        exit 2
    fi

    DMG_PATH="$1"
    MOUNT_DIR="$2"
    APP_PATH="$3"
    WORK_DIR="$4"
    BACKUP_PATH="$5"
    EXPECTED_VERSION="$6"
    MOUNTED=0
    OLD_MOVED=0

    cleanup() {
        if [ "$MOUNTED" -eq 1 ]; then
            /usr/bin/hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || true
            MOUNTED=0
        fi
        /bin/rm -rf "$WORK_DIR"
    }

    restore() {
        if [ "$OLD_MOVED" -eq 1 ]; then
            /bin/rm -rf "$APP_PATH"
            /bin/mv "$BACKUP_PATH" "$APP_PATH" >/dev/null 2>&1 || true
            OLD_MOVED=0
        fi
    }

    validate_app() {
        local candidate="$1"
        local plist="$candidate/Contents/Info.plist"
        local executable
        local bundle_id
        local version

        [ -f "$plist" ] || return 1
        bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null) || return 1
        [ "$bundle_id" = "com.tokei.app" ] || return 1
        version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null) || return 1
        [ "$version" = "$EXPECTED_VERSION" ] || return 1
        executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist" 2>/dev/null) || return 1
        [ "$executable" = "Tokei" ] || return 1
        [ -f "$candidate/Contents/MacOS/$executable" ] || return 1
        [ -x "$candidate/Contents/MacOS/$executable" ] || return 1
        /usr/bin/codesign --verify --deep --strict "$candidate" >/dev/null 2>&1 || return 1
    }

    fail() {
        restore
        cleanup
        /usr/bin/open -n "$APP_PATH" >/dev/null 2>&1 || true
        exit 1
    }

    trap fail HUP INT TERM

    /bin/sleep 1
    [ -f "$DMG_PATH" ] || fail
    [ -d "$APP_PATH" ] || fail
    /bin/mkdir -p "$MOUNT_DIR" || fail
    /usr/bin/hdiutil attach "$DMG_PATH" -nobrowse -quiet -readonly -mountpoint "$MOUNT_DIR" || fail
    MOUNTED=1
    validate_app "$MOUNT_DIR/Tokei.app" || fail
    [ ! -e "$BACKUP_PATH" ] || /bin/rm -rf "$BACKUP_PATH" || fail
    /bin/mv "$APP_PATH" "$BACKUP_PATH" || fail
    OLD_MOVED=1
    /bin/cp -R "$MOUNT_DIR/Tokei.app" "$APP_PATH" || fail
    /usr/bin/xattr -cr "$APP_PATH" >/dev/null 2>&1 || true
    validate_app "$APP_PATH" || fail
    if ! /usr/bin/hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1; then
        /bin/sleep 1
        /usr/bin/hdiutil detach "$MOUNT_DIR" -quiet -force >/dev/null 2>&1 || fail
    fi
    MOUNTED=0
    /usr/bin/open -n "$APP_PATH" >/dev/null 2>&1 || fail
    /bin/rm -rf "$BACKUP_PATH" || fail
    OLD_MOVED=0
    cleanup
    exit 0
    """
}

public enum ShellEscaping {
    public static func singleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public enum UpdateSecurity {
    private static let metadataHosts: Set<String> = [
        "api.github.com",
        "dl.lanshuagent.com",
    ]
    private static let downloadSourceHosts: Set<String> = [
        "dl.lanshuagent.com",
        "github.com",
    ]
    private static let downloadRedirectHosts: Set<String> = [
        "release-assets.githubusercontent.com",
    ]

    public static func releaseTag(from json: [String: Any]) -> String? {
        guard let raw = (json["tag_name"] ?? json["version"]) as? String else { return nil }
        let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return tag.isEmpty ? nil : tag
    }

    public static func isNewerVersion(_ remote: String, than local: String) -> Bool {
        guard let remoteParts = versionParts(remote),
              let localParts = versionParts(local) else {
            return false
        }
        for index in 0..<max(remoteParts.count, localParts.count) {
            let remotePart = index < remoteParts.count ? remoteParts[index] : 0
            let localPart = index < localParts.count ? localParts[index] : 0
            if remotePart != localPart { return remotePart > localPart }
        }
        return false
    }

    public static func newestRelease(
        in releases: [UpdateRelease],
        newerThan localVersion: String
    ) -> UpdateRelease? {
        releases.reduce(nil) { current, candidate in
            guard isNewerVersion(candidate.tag, than: localVersion) else { return current }
            guard let current else { return candidate }
            return isNewerVersion(candidate.tag, than: current.tag) ? candidate : current
        }
    }

    public enum Resolution: Equatable {
        case unreachable, incomplete, current, available(UpdateRelease)
    }

    /// Both feeds advertise full installers. Never take a partial step when a
    /// newer tag is known, or accept two different artifacts for the same tag.
    public static func resolve(
        _ feeds: [[String: Any]], newerThan local: String, previouslyOffered: UpdateRelease?
    ) -> Resolution {
        let stable = feeds.filter { $0["draft"] as? Bool != true && $0["prerelease"] as? Bool != true }
        let tags = stable.compactMap(releaseTag).filter { versionParts($0) != nil }
        guard !tags.isEmpty else { return .unreachable }
        let releases = stable.compactMap(validatedRelease)
        guard let best = newestRelease(in: releases, newerThan: local) else {
            return previouslyOffered != nil || tags.contains { isNewerVersion($0, than: local) }
                ? .incomplete : .current
        }
        guard !tags.contains(where: { isNewerVersion($0, than: best.tag) }) else { return .incomplete }
        var candidates = releases
        if let previouslyOffered { candidates.append(previouslyOffered) }
        for other in candidates {
            if isNewerVersion(other.tag, than: best.tag) { return .incomplete }
            if !isNewerVersion(best.tag, than: other.tag) && other.sha256 != best.sha256 {
                return .incomplete
            }
        }
        return .available(best)
    }

    public static func validatedRelease(from json: [String: Any]) -> UpdateRelease? {
        guard let tag = releaseTag(from: json), versionParts(tag) != nil,
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true else { return nil }

        let urlString: String?
        let digestString: String?
        if let assets = json["assets"] as? [[String: Any]],
           let asset = assets.first(where: isDMGAsset) {
            urlString = asset["browser_download_url"] as? String
            digestString = (asset["digest"] ?? asset["sha256"]) as? String
        } else {
            urlString = (json["download_url"] ?? json["url"]) as? String
            digestString = (json["sha256"] ?? json["digest"]) as? String
        }

        guard let rawURL = urlString,
              let url = URL(string: rawURL),
              isAllowedDownloadSourceURL(url),
              url.pathExtension.lowercased() == "dmg",
              let digest = normalizedSHA256(digestString) else {
            return nil
        }
        return UpdateRelease(tag: tag, downloadURL: url, sha256: digest)
    }

    public static func isAllowedMetadataURL(_ url: URL) -> Bool {
        guard isAllowedHTTPSURL(url, hosts: metadataHosts) else { return false }
        switch url.host?.lowercased() {
        case "api.github.com": return url.path == "/repos/cclank/tokei/releases/latest"
        case "dl.lanshuagent.com": return url.path == "/tokei/latest.json"
        default: return false
        }
    }

    public static func isAllowedDownloadSourceURL(_ url: URL) -> Bool {
        guard isAllowedHTTPSURL(url, hosts: downloadSourceHosts),
              url.pathExtension.lowercased() == "dmg" else { return false }
        let parts = url.pathComponents
        switch url.host?.lowercased() {
        case "dl.lanshuagent.com":
            return parts.count == 3 && parts[1] == "tokei"
        case "github.com":
            return parts.count == 7 && parts[1...4] == ["cclank", "tokei", "releases", "download"]
                && versionParts(parts[5]) != nil
        default: return false
        }
    }

    public static func isAllowedDownloadResponseURL(_ url: URL) -> Bool {
        isAllowedDownloadSourceURL(url) || isAllowedHTTPSURL(url, hosts: downloadRedirectHosts)
    }

    public static func normalizedSHA256(_ raw: String?) -> String? {
        guard var digest = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }
        if digest.hasPrefix("sha256:") {
            digest.removeFirst("sha256:".count)
        }
        guard digest.utf8.count == 64,
              digest.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (97...102).contains(byte)
              }) else {
            return nil
        }
        return digest
    }

    public static func sha256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isDMGAsset(_ asset: [String: Any]) -> Bool {
        if let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg") {
            return true
        }
        guard let rawURL = asset["browser_download_url"] as? String,
              let url = URL(string: rawURL) else {
            return false
        }
        return url.pathExtension.lowercased() == "dmg"
    }

    private static func versionParts(_ raw: String) -> [Int]? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("v") { value.removeFirst() }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        let numbers = components.compactMap { Int($0) }
        return numbers.count == components.count ? numbers : nil
    }

    private static func isAllowedHTTPSURL(_ url: URL, hosts: Set<String>) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              hosts.contains(host),
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              components.port == nil || components.port == 443 else {
            return false
        }
        return true
    }
}
