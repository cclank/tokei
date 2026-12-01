import Foundation
import Darwin

private enum TestFailure: Error {
    case assertion(String)
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure.assertion(message) }
}

@main
struct ProviderCredentialStoreCheck {
    static func main() throws {
        let first = "tokei-provider-test-" + UUID().uuidString
        let second = first + "-updated"
        ProviderCredentialStore.purgeTestItems()
        defer {
            ProviderCredentialStore.purgeTestItems()
            ProviderCredentialStore.destroyTestKeychain()
        }

        for name in ["SUB2API", "ZAI", "MINIMAX", "ZED"] {
            setenv("TOKEI_\(name)_QUOTA", "0", 1)
        }
        for provider in [ProviderSecret.sub2api, .zai, .minimax] {
            try expect(ProviderCredentialStore.setToken(first, for: provider),
                       "initial save failed for " + provider.rawValue)
            try expect(ProviderCredentialStore.token(for: provider) == first,
                       "initial read failed for " + provider.rawValue)
            try expect(ProviderCredentialStore.environmentOverrides().isEmpty,
                       "disabled providers must not read or export their saved credentials")
            setenv("TOKEI_\(provider.rawValue.uppercased())_QUOTA", "1", 1)
            try expect(ProviderCredentialStore.environmentOverrides().values.contains(first),
                       "enabled provider should reuse its saved credential")
            setenv("TOKEI_\(provider.rawValue.uppercased())_QUOTA", "0", 1)
            try expect(ProviderCredentialStore.setToken(second, for: provider),
                       "update failed for " + provider.rawValue)
            try expect(ProviderCredentialStore.token(for: provider) == second,
                       "updated read failed for " + provider.rawValue)
            try expect(ProviderCredentialStore.setToken("", for: provider),
                       "delete failed for " + provider.rawValue)
            try expect(ProviderCredentialStore.token(for: provider) == nil,
                       "deleted item is still readable for " + provider.rawValue)
        }

        try expect(ProviderCredentialStore.setToken(first, for: .openCodeGo), "Go key save failed")
        setenv("TOKEI_OPENCODE_GO_QUOTA", "1", 1)
        let config = ProviderCredentialStore.providerConfigURL
        for setting in ["{}", #"{"opencode_go_quota_enabled":false}"#, #"{"opencode_go_quota_enabled":1}"#] {
            try Data(setting.utf8).write(to: config, options: .atomic)
            try expect(ProviderCredentialStore.environmentOverrides().isEmpty,
                       "Go key must require explicit consent in the app config")
        }
        try Data(#"{"opencode_go_quota_enabled":true}"#.utf8).write(to: config, options: .atomic)
        try expect(ProviderCredentialStore.environmentOverrides()[ProviderCredentialStore.openCodeGoEnvironmentKey] == first,
                   "Go key must be available after explicit consent")
        ProviderCredentialStore.simulateLockedSystemKeychain = true
        try expect(ProviderCredentialStore.environmentOverrides()[ProviderCredentialStore.openCodeGoEnvironmentKey] == first,
                   "an unrelated locked system keychain must not block the saved Go key")
        try expect(ProviderCredentialStore.environmentOverrides(includeOpenCodeGo: false).isEmpty,
                   "non-quota commands must omit the Go key")
        try expect(ProviderCredentialStore.setToken("", for: .openCodeGo), "Go key clear failed")
        try expect(ProviderCredentialStore.environmentOverrides().isEmpty,
                   "clearing the override allows OpenCode credential discovery")
        ProviderCredentialStore.simulateLockedSystemKeychain = false
        try expect(ProviderCredentialStore.setToken(first, for: .openCodeGo), "Go key restore failed")
        ProviderCredentialStore.simulateLockedOpenCodeGoKeychain = true
        try expect(ProviderCredentialStore.environmentOverrides()[ProviderCredentialStore.openCodeGoEnvironmentKey] == "",
                   "a locked Go override must stop the collector from switching accounts")

        print("provider credential keychain checks passed")
    }
}
