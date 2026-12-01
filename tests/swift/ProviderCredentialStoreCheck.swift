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

        setenv("TOKEI_OPENCODE_GO_QUOTA", "1", 1)
        let config = ProviderCredentialStore.providerConfigURL
        for (setting, expected) in [
            ("{}", false), (#"{"opencode_go_quota_enabled":false}"#, false),
            (#"{"opencode_go_quota_enabled":1}"#, false), (#"{"opencode_go_quota_enabled":true}"#, true),
        ] {
            try Data(setting.utf8).write(to: config, options: .atomic)
            try expect(ProviderCredentialStore.openCodeGoQuotaEnabled == expected,
                       "Go lookup requires explicit consent in the app config")
            try expect(ProviderCredentialStore.environmentOverrides().isEmpty,
                       "Go lookup should not export an override")
        }

        print("provider credential keychain checks passed")
    }
}
