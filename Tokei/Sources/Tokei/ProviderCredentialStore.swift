import Foundation
import Darwin
import LocalAuthentication
import Security

enum ProviderSecret: String {
    case sub2api
    case zai
    case minimax
    case openCodeGo = "opencode_go"
}

enum ProviderCredentialStore {
#if TOKEI_PROVIDER_CREDENTIAL_STORE_TEST
    // The test binary is compiled with a separate service so its round-trip
    // checks can never touch a user's real provider credentials.
    private static let service = "com.tokei.app.provider-api-key.test." + UUID().uuidString
    private static let testKeychainURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("tokei-provider-" + UUID().uuidString + ".keychain-db")
    static let providerConfigURL = testKeychainURL.deletingPathExtension().appendingPathExtension("json")
    static var simulateLockedOpenCodeGoKeychain = false
    static var simulateLockedSystemKeychain = false
    private static let testKeychain: SecKeychain = {
        let password = Data("tokei-provider-test".utf8)
        var keychain: SecKeychain?
        let status = testKeychainURL.path.withCString { path in
            password.withUnsafeBytes { bytes in
                SecKeychainCreate(
                    path,
                    UInt32(password.count),
                    bytes.baseAddress,
                    false,
                    nil,
                    &keychain
                )
            }
        }
        guard status == errSecSuccess, let keychain else {
            fatalError("Unable to create isolated provider test keychain: \(status)")
        }
        return keychain
    }()
#else
    // v2 avoids inaccessible items created by older ad-hoc builds whose ACL is
    // tied to a one-off code hash. Do not probe the old service: macOS can block
    // indefinitely while decrypting those items even when UI is disabled.
    private static let service = "com.tokei.app.provider-api-key.v2"
    private static let providerConfigURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".tokei/config.json")
#endif
    private static let interactionLock = NSLock()
    private static let clearedMarker = "__TOKEI_PROVIDER_CLEARED_V1__"
    static let openCodeGoEnvironmentKey = "TOKEI_OPENCODE_GO_API_KEY"

#if TOKEI_PROVIDER_CREDENTIAL_STORE_TEST
    static func purgeTestItems() {
        for provider in [ProviderSecret.sub2api, .zai, .minimax, .openCodeGo] {
            var query = baseQuery(for: provider, service: service)
            applyNoUI(to: &query)
            _ = withoutKeychainUI { SecItemDelete(query as CFDictionary) }
        }
    }

    static func destroyTestKeychain() {
        _ = SecKeychainDelete(testKeychain)
        try? FileManager.default.removeItem(at: testKeychainURL)
        try? FileManager.default.removeItem(at: providerConfigURL)
    }

#endif

    private enum TokenLookup {
        case missing
        case cleared
        case unavailable
        case value(String)
    }

    static func runIfRequested() -> Bool {
        if CommandLine.arguments.contains("--zed-authorize") {
            let ok = zedCredentials(allowInteraction: true) != nil
            print(ok ? "ok" : "unavailable")
            exit(ok ? 0 : 2)
        }
        if CommandLine.arguments.contains("--zed-verify") {
            let ok = zedCredentials() != nil
            print(ok ? "ok" : "unavailable")
            exit(ok ? 0 : 2)
        }
        return false
    }

    static func token(for provider: ProviderSecret) -> String? {
        switch tokenLookup(for: provider, service: service) {
        case .value(let value): return value
        case .cleared, .missing, .unavailable: return nil
        }
    }

    private static func tokenLookup(
        for provider: ProviderSecret,
        service: String
    ) -> TokenLookup {
        var query = baseQuery(for: provider, service: service)
        if provider == .openCodeGo {
            guard let keychains = openCodeGoSearchList() else { return .unavailable }
            query[kSecMatchSearchList as String] = keychains
        }
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        applyNoUI(to: &query)
        var result: AnyObject?
        let status = withoutKeychainUI { SecItemCopyMatching(query as CFDictionary, &result) }
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess,
              let data = result as? Data,
              let rawValue = String(data: data, encoding: .utf8) else { return .unavailable }
        if rawValue == clearedMarker { return .cleared }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
              !value.isEmpty else { return .cleared }
        return .value(value)
    }

    private static func openCodeGoSearchList() -> [SecKeychain]? {
        var keychains: [SecKeychain]
        var defaultKeychain: SecKeychain?
        var systemKeychain: SecKeychain?
#if TOKEI_PROVIDER_CREDENTIAL_STORE_TEST
        if simulateLockedOpenCodeGoKeychain { return nil }
        keychains = [testKeychain]
        defaultKeychain = testKeychain
        if simulateLockedSystemKeychain {
            guard SecKeychainCopyDomainDefault(.system, &systemKeychain) == errSecSuccess,
                  let systemKeychain else { return nil }
            keychains.append(systemKeychain)
        }
#else
        var searchList: CFArray?
        guard SecKeychainCopySearchList(&searchList) == errSecSuccess,
              let searchKeychains = searchList as? [SecKeychain] else { return nil }
        keychains = searchKeychains
        if SecKeychainCopyDefault(&defaultKeychain) == errSecSuccess {
            _ = SecKeychainCopyDomainDefault(.system, &systemKeychain)
        }
#endif
        // Go keys are added to the default store. Exclude the system store
        // when it is unrelated, both from the lock check and the actual query.
        if let systemKeychain, let defaultKeychain, !CFEqual(systemKeychain, defaultKeychain) {
            keychains.removeAll { CFEqual($0, systemKeychain) }
        }
        guard !keychains.isEmpty else { return nil }
        let unlocked = keychains.allSatisfy { keychain in
#if TOKEI_PROVIDER_CREDENTIAL_STORE_TEST
            if let systemKeychain, CFEqual(systemKeychain, keychain) { return false }
#endif
            var status: SecKeychainStatus = 0
            return SecKeychainGetStatus(keychain, &status) == errSecSuccess &&
                (status & SecKeychainStatus(kSecUnlockStateStatus)) != 0
        }
        return unlocked ? keychains : nil
    }

    @discardableResult
    static func setToken(_ token: String, for provider: ProviderSecret) -> Bool {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .openCodeGo, !value.isEmpty, openCodeGoCredentialPayload(value) == nil {
            return false
        }
        if value.isEmpty {
            let currentStatus = writeTokenData(
                Data(clearedMarker.utf8),
                for: provider, service: service, createIfMissing: true
            )
            return currentStatus == errSecSuccess
        }
        return writeTokenData(
            Data(value.utf8), for: provider, service: service, createIfMissing: true
        ) == errSecSuccess
    }

    static func openCodeGoCredentialPayload(_ token: String) -> Data? {
        // Keep the entire JSON message within one atomic pipe write.
        guard token.utf8.count <= Int(PIPE_BUF),
              let data = try? JSONEncoder().encode([openCodeGoEnvironmentKey: token]),
              data.count <= Int(PIPE_BUF) else { return nil }
        return data
    }

    private static func writeTokenData(
        _ data: Data,
        for provider: ProviderSecret,
        service: String,
        createIfMissing: Bool
    ) -> OSStatus {
        var query = baseQuery(for: provider, service: service)
        applyNoUI(to: &query)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess || !createIfMissing { return status }
        guard status == errSecItemNotFound else { return status }
        var item = baseQuery(for: provider, service: service)
        targetTestKeychainForAdd(&item)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        applyNoUI(to: &item)
        return SecItemAdd(item as CFDictionary, nil)
    }

    static func environmentOverrides(includeOpenCodeGo: Bool = true) -> [String: String] {
        var result: [String: String] = [:]
        if providerQuotaEnabled("sub2api"), let token = token(for: .sub2api) {
            result["SUB2API_API_KEY"] = token
        }
        if providerQuotaEnabled("zai"), let token = token(for: .zai) {
            result["Z_AI_API_KEY"] = token
        }
        if providerQuotaEnabled("minimax"), let token = token(for: .minimax) {
            result["TOKEI_MINIMAX_API_KEY"] = token
        }
        if includeOpenCodeGo, openCodeGoQuotaEnabled {
            switch tokenLookup(for: .openCodeGo, service: service) {
            case .value(let token): result[openCodeGoEnvironmentKey] = token
            case .unavailable: result[openCodeGoEnvironmentKey] = ""
            case .cleared, .missing: break
            }
        }
        if providerQuotaEnabled("zed"), let credentials = zedCredentials() {
            result["TOKEI_ZED_USER_ID"] = credentials.userID
            result["TOKEI_ZED_ACCESS_TOKEN"] = credentials.accessToken
        }
        return result
    }

    static var openCodeGoQuotaEnabled: Bool {
        providerQuotaEnabled(ProviderSecret.openCodeGo.rawValue)
    }

    private static func baseQuery(
        for provider: ProviderSecret,
        service: String
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
#if TOKEI_PROVIDER_CREDENTIAL_STORE_TEST
        query[kSecMatchSearchList as String] = [testKeychain]
#endif
        return query
    }

    private static func targetTestKeychainForAdd(_ item: inout [String: Any]) {
#if TOKEI_PROVIDER_CREDENTIAL_STORE_TEST
        item.removeValue(forKey: kSecMatchSearchList as String)
        item[kSecUseKeychain as String] = testKeychain
#endif
    }

    private static func providerQuotaEnabled(_ provider: String) -> Bool {
        let openCodeGo = provider == ProviderSecret.openCodeGo.rawValue
        if !openCodeGo {
            let envKey = "TOKEI_\(provider.uppercased())_QUOTA"
            if ProcessInfo.processInfo.environment[envKey] == "1" { return true }
            if ProcessInfo.processInfo.environment[envKey] == "0" { return false }
        }
        guard let data = try? Data(contentsOf: providerConfigURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        let setting = object["\(provider)_quota_enabled"]
        if openCodeGo {
            // NSNumber also bridges 1 to Bool. Require the explicit JSON consent value.
            guard let consent = setting as? NSNumber,
                  CFGetTypeID(consent) == CFBooleanGetTypeID() else { return false }
            return consent.boolValue
        }
        return setting as? Bool ?? false
    }

    private struct ZedSettings: Decodable {
        var credentialsURL: String?
        var serverURL: String?

        enum CodingKeys: String, CodingKey {
            case credentialsURL = "credentials_url"
            case serverURL = "server_url"
        }
    }

    private static func zedCredentials(
        allowInteraction: Bool = false
    ) -> (userID: String, accessToken: String)? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/zed/settings.json")
        let settings = (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode(ZedSettings.self, from: $0) }
        let credentialsURL = settings?.credentialsURL?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let serverURL = settings?.serverURL?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let serviceURL = [credentialsURL, serverURL, "https://zed.dev"]
            .compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            .first ?? "https://zed.dev"

        if let credentials = queryZedCredentials(
            itemClass: kSecClassInternetPassword,
            attribute: kSecAttrServer,
            value: serviceURL,
            allowInteraction: allowInteraction
        ) {
            return credentials
        }
        return queryZedCredentials(
            itemClass: kSecClassGenericPassword,
            attribute: kSecAttrService,
            value: serviceURL,
            allowInteraction: allowInteraction
        )
    }

    private static func queryZedCredentials(
        itemClass: CFTypeRef,
        attribute: CFString,
        value: String,
        allowInteraction: Bool
    ) -> (userID: String, accessToken: String)? {
        var query: [String: Any] = [
            kSecClass as String: itemClass,
            attribute as String: value,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
        ]
        if !allowInteraction {
            applyNoUI(to: &query)
        }
        var result: AnyObject?
        let status: OSStatus
        if allowInteraction {
            status = SecItemCopyMatching(query as CFDictionary, &result)
        } else {
            status = withoutKeychainUI {
                SecItemCopyMatching(query as CFDictionary, &result)
            }
        }
        guard status == errSecSuccess,
              let item = result as? [String: Any],
              let userID = item[kSecAttrAccount as String] as? String,
              let data = item[kSecValueData as String] as? Data,
              let accessToken = String(data: data, encoding: .utf8),
              !userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !accessToken.isEmpty else { return nil }
        return (userID, accessToken)
    }

    private static func withoutKeychainUI(_ body: () -> OSStatus) -> OSStatus {
        interactionLock.lock()
        defer { interactionLock.unlock() }
        var interactionAllowed: DarwinBoolean = false
        guard SecKeychainGetUserInteractionAllowed(&interactionAllowed) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
            return errSecInteractionNotAllowed
        }
        defer {
            _ = SecKeychainSetUserInteractionAllowed(interactionAllowed.boolValue)
        }
        return body()
    }

    private static let uiFailPolicy: String = {
        let path = "/System/Library/Frameworks/Security.framework/Security"
        guard let handle = dlopen(path, RTLD_NOW) else { return "u_AuthUIF" }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "kSecUseAuthenticationUIFail") else {
            return "u_AuthUIF"
        }
        return symbol.assumingMemoryBound(to: CFString?.self).pointee as String? ?? "u_AuthUIF"
    }()

    private static func applyNoUI(to query: inout [String: Any]) {
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        query[kSecUseAuthenticationUI as String] = uiFailPolicy as CFString
    }
}
