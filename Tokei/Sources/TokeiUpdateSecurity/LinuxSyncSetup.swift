import Foundation

/// Build the copyable Linux setup from the same reviewed programs as a source installation.
/// The private Git repository is only ever a data destination.
public struct LinuxSyncSetup: Sendable {
    private let installer: String
    private let runner: String
    private let digest: String

    public init?(resources: URL?) {
        guard let resources,
              let installer = try? String(contentsOf: resources.appendingPathComponent("linux-install.sh"),
                                          encoding: .utf8),
              let runner = try? String(contentsOf: resources.appendingPathComponent("tokei-sync.sh"),
                                       encoding: .utf8),
              !installer.isEmpty, !runner.isEmpty,
              !installer.components(separatedBy: .newlines).contains("TOKEI_INSTALL_END"),
              !runner.components(separatedBy: .newlines).contains("TOKEI_SYNC_END"),
              let digest = try? UpdateSecurity.sha256(of: resources.appendingPathComponent("usage.30s.py"))
        else { return nil }
        self.installer = installer
        self.runner = runner
        self.digest = digest
    }

    // Credentials, shell metacharacters, multiple URLs and local file paths must never be copied.
    public static func shareableRemote(_ remote: String) -> Bool {
        let host = #"[A-Za-z0-9][A-Za-z0-9.-]*"#
        let pattern = #"\A(?:git@"# + host + #":|(?:https://|ssh://(?:git@)?)"# + host
            + #"(?::[0-9]{1,5})?/)[A-Za-z0-9._/-]+\z"#
        return remote.utf8.count <= 2048 && remote.range(of: pattern, options: .regularExpression) != nil
    }

    public func command(remote: String) -> String? {
        guard Self.shareableRemote(remote) else { return nil }
        // Only ask the public server for the collector. Do not send the repository address,
        // follow redirects, or touch the installed copy before matching this app's SHA-256.
        return #"""
        (
        set -eu
        umask 077
        work=$(mktemp -d)
        trap 'rm -f -- "$work/install.sh" "$work/usage.30s.py" "$work/scripts/tokei-sync.sh"; rmdir -- "$work/scripts" "$work"' EXIT
        mkdir "$work/scripts"
        cat > "$work/install.sh" <<'TOKEI_INSTALL_END'
        \#(installer)
        TOKEI_INSTALL_END
        cat > "$work/scripts/tokei-sync.sh" <<'TOKEI_SYNC_END'
        \#(runner)
        TOKEI_SYNC_END
        verify_collector() {
          [ -f "$1" ] && [ ! -L "$1" ] && [ "$(sha256sum < "$1" | cut -d' ' -f1)" = '\#(digest)' ]
        }
        if verify_collector "$HOME/.tokei/usage.30s.py"; then
          cp "$HOME/.tokei/usage.30s.py" "$work/usage.30s.py"
        else
          status=$(curl -q --proto '=https' --fail --silent --show-error --max-time 60 \
            --max-filesize 8388608 --output "$work/usage.30s.py" --write-out '%{http_code}' \
            https://dl.lanshuagent.com/tokei/usage.30s.py)
          [ "$status" = 200 ] || exit 1
        fi
        verify_collector "$work/usage.30s.py" || {
          echo "Tokei 采集器校验失败。请更新 Mac 客户端或使用同一版本的源码安装。" >&2
          exit 1
        }
        bash "$work/install.sh" --no-initial-sync --repo \#(ShellEscaping.singleQuoted(remote))
        )
        """#
    }
}
