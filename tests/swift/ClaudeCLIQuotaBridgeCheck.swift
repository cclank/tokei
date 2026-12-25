import Foundation

private enum TestFailure: Error {
    case assertion(String)
}

@main
struct ClaudeCLIQuotaBridgeCheck {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-claude-cli-quota-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try testSuccessAndCache(root: root)
        try testResetForcesRefresh(root: root)
        try testBackgroundRefresh(root: root)
        try testPrivacyAndExpiredResponse(root: root)
        try testExhaustedQuotaSleepsUntilReset(root: root)
        try testFailureKeepsSnapshotAndBacksOff(root: root)
        try testRateLimitHonorsRetryAfter(root: root)
        try testExpiredCredentialIsRejected(root: root)
        try testRequestHeaders()
        print("claude cli quota bridge checks passed")
    }

    private static func testSuccessAndCache(root: URL) throws {
        let cache = root.appendingPathComponent("success.json")
        let now = 1_800_000_000
        let token = "test-access-token-never-persist"
        let credential = ClaudeCLIQuotaBridge.Credential(
            accessToken: token,
            expiresAtMilliseconds: Int64(now + 3600) * 1000
        )
        var credentialReads = 0
        var requests = 0
        var receivedToken: String?
        let first = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: {
                credentialReads += 1
                return credential
            },
            requester: { tokenValue in
                requests += 1
                receivedToken = tokenValue
                return .success(payload(now: now, q5: 12.5, q7: 34, qf: 56))
            }
        )
        try expect(number(first?["q5"]) == 12.5, "five-hour quota should be parsed")
        try expect(number(first?["q7"]) == 34, "weekly quota should be parsed")
        try expect(number(first?["qf"]) == 56, "Fable quota should be parsed")
        try expect(receivedToken == token, "request must use the access token in memory")

        let second = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 60,
            cacheURL: cache,
            credentialLoader: {
                credentialReads += 1
                return credential
            },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        try expect(number(second?["q7"]) == 34, "fresh cache should be reused")
        try expect(credentialReads == 1, "fresh cache should avoid another Keychain read")
        try expect(requests == 1, "fresh cache should avoid another network request")

        let cacheText = try String(contentsOf: cache, encoding: .utf8)
        try expect(!cacheText.contains(token), "cache must not contain the access token")
        let mode = try FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions]
        try expect((mode as? NSNumber)?.intValue == 0o600, "quota cache must be owner-only")
    }

    private static func testResetForcesRefresh(root: URL) throws {
        let cache = root.appendingPathComponent("reset.json")
        let now = 1_800_100_000
        let credential = validCredential(now: now)
        var requests = 0
        let firstPayload = payload(now: now, q5: 90, q7: 20, qf: nil, resetOffset: 20)
        let secondPayload = payload(now: now, q5: 2, q7: 20, qf: nil, resetOffset: 3600)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(firstPayload)
            }
        )
        let refreshed = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 21,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(secondPayload)
            }
        )
        try expect(number(refreshed?["q5"]) == 2, "a reached reset must bypass the TTL")
        try expect(requests == 2, "reset should trigger one immediate refresh")
    }

    private static func testBackgroundRefresh(root: URL) throws {
        let cache = root.appendingPathComponent("slow.json")
        let now = 1_800_110_000
        var old = payload(now: now, q5: 5, q7: 52, qf: nil)
        old["five_hour"] = payload(now: now, q5: 5, q7: 52, qf: nil, resetOffset: 20)["five_hour"]
        _ = ClaudeCLIQuotaBridge.fetchQuota(nowEpoch: now, cacheURL: cache,
            credentialLoader: { validCredential(now: now) }, requester: { _ in .success(old) })
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let extra = DispatchSemaphore(value: 0)
        let first = ClaudeCLIQuotaBridge.cachedQuota(nowEpoch: now + 21, cacheURL: cache,
            enabled: { true }, credentialLoader: { validCredential(now: now) }, requester: { _ in
                started.signal()
                guard release.wait(timeout: .now() + 5) == .success else { return .failure }
                return .success(payload(now: now + 21, q5: 8, q7: 53, qf: nil))
            })
        try expect(started.wait(timeout: .now() + 2) == .success, "refresh never started")
        try expect(first?["q5_stale"] as? Bool == true, "expired 5h must be marked stale")
        try expect(first?["q7_stale"] as? Bool == false, "weekly quota must remain usable")
        func poll() -> [String: Any]? {
            ClaudeCLIQuotaBridge.cachedQuota(nowEpoch: now + 22, cacheURL: cache,
                enabled: { true }, credentialLoader: { extra.signal(); return nil }, requester: { _ in .failure })
        }
        for _ in 0..<10 {
            try expect(number(poll()?["q7"]) == 52, "reads should not wait for a slow response")
        }
        release.signal()
        let deadline = Date().addingTimeInterval(3)
        while number(poll()?["q5"]) != 8, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        try expect(number(poll()?["q7"]) == 53, "the new snapshot should be visible on the next poll")
        try expect(extra.wait(timeout: .now()) == .timedOut, "coalesce concurrent refreshes")
    }

    private static func testPrivacyAndExpiredResponse(root: URL) throws {
        let cache = root.appendingPathComponent("privacy.json")
        let now = 1_800_120_000
        var allowed = true
        var calls = 0
        func read(_ offset: Int, revoke: Bool) -> [String: Any]? {
            ClaudeCLIQuotaBridge.fetchQuota(nowEpoch: now + offset, cacheURL: cache,
                credentialLoader: { validCredential(now: now) }, requester: { _ in
                    calls += 1
                    if revoke { allowed = false }
                    return .success(payload(now: now, q5: 5, q7: 50, qf: nil, resetOffset: 20))
                }, enabled: { allowed })
        }
        try expect(read(0, revoke: true) == nil && !FileManager.default.fileExists(atPath: cache.path),
                   "revocation during a request must discard the response")
        allowed = true
        _ = read(21, revoke: false)
        try expect(read(30, revoke: false)?["q5_stale"] as? Bool == true && calls == 2,
                   "a stale server response must not cause a request on every poll")
        let disabled = ClaudeCLIQuotaBridge.cachedQuota(nowEpoch: now + 500, cacheURL: cache,
            enabled: { false }, credentialLoader: { fatalError("disabled credential access") },
            requester: { _ in fatalError("disabled request") })
        try expect(disabled == nil, "disabled quota must not return cached data")
    }

    private static func testExhaustedQuotaSleepsUntilReset(root: URL) throws {
        let cache = root.appendingPathComponent("exhausted.json")
        let now = 1_800_150_000
        let credential = validCredential(now: now)
        var requests = 0
        let exhaustedPayload = payload(now: now, q5: 100, q7: 50, qf: nil, resetOffset: 3600)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(exhaustedPayload)
            }
        )
        try expect(requests == 1, "initial fetch should make request")

        let sleeping = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 600,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        try expect(number(sleeping?["q5"]) == 100, "exhausted cache should be reused")
        try expect(sleeping?["q5_stale"] as? Bool == false, "reused exhausted cache must not look stale")
        try expect(requests == 1, "exhausted quota must slow down polling before reset")

        let stillSleeping = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 3000,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        try expect(requests == 1, "exhausted quota must keep sleeping past the stale interval")
        try expect(stillSleeping?["q5_stale"] as? Bool == false, "sleeping snapshot must not look stale")
        try expect(stillSleeping?["q7_stale"] as? Bool == false, "sleeping snapshot must not look stale")

        let longCache = root.appendingPathComponent("exhausted-long.json")
        let weekPayload = payload(now: now, q5: 40, q7: 100, qf: nil, resetOffset: 86400)
        for (offset, expected) in [(0, 1), (3000, 1), (3700, 2), (7000, 2)] {
            _ = ClaudeCLIQuotaBridge.fetchQuota(
                nowEpoch: now + offset,
                cacheURL: longCache,
                credentialLoader: { validCredential(now: now + offset) },
                requester: { _ in
                    requests += 1
                    return .success(weekPayload)
                }
            )
            try expect(requests - 1 == expected, "exhausted quota must be rechecked hourly")
        }
        requests = 1

        let freshPayload = payload(now: now + 3601, q5: 10, q7: 50, qf: nil, resetOffset: 3600)
        let renewedCredential = validCredential(now: now + 3601)
        let resetRefreshed = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 3601,
            cacheURL: cache,
            credentialLoader: { renewedCredential },
            requester: { _ in
                requests += 1
                return .success(freshPayload)
            }
        )
        try expect(number(resetRefreshed?["q5"]) == 10, "reset should trigger fresh request")
        try expect(requests == 2, "must query once reset is reached")
    }

    private static func testFailureKeepsSnapshotAndBacksOff(root: URL) throws {
        let cache = root.appendingPathComponent("failure.json")
        let now = 1_800_200_000
        let credential = validCredential(now: now)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in .success(payload(now: now, q5: 7, q7: 19, qf: nil)) }
        )

        var failedRequests = 0
        let fallback = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 301,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                failedRequests += 1
                return .failure
            }
        )
        let backedOff = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 310,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                failedRequests += 1
                return .failure
            }
        )
        try expect(number(fallback?["q7"]) == 19, "a failed request must retain prior quota")
        try expect(number(backedOff?["q7"]) == 19, "backoff must retain prior quota")
        try expect(failedRequests == 1, "failed requests should be backed off for five minutes")
    }

    private static func testRateLimitHonorsRetryAfter(root: URL) throws {
        let cache = root.appendingPathComponent("rate-limit.json")
        let now = 1_800_250_000
        let credential = validCredential(now: now)
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in .success(payload(now: now, q5: 8, q7: 21, qf: nil)) }
        )

        var requests = 0
        let retryAfter = now + 1_200
        _ = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 301,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .rateLimited(retryAfter: retryAfter)
            }
        )
        let blocked = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now + 900,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .failure
            }
        )
        let refreshed = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: retryAfter + 1,
            cacheURL: cache,
            credentialLoader: { credential },
            requester: { _ in
                requests += 1
                return .success(payload(now: now, q5: 3, q7: 9, qf: nil))
            }
        )
        try expect(number(blocked?["q7"]) == 21, "rate limiting must retain prior quota")
        try expect(number(refreshed?["q7"]) == 9, "request should resume after Retry-After")
        try expect(requests == 2, "Retry-After should suppress intermediate requests")
    }

    private static func testExpiredCredentialIsRejected(root: URL) throws {
        let cache = root.appendingPathComponent("expired.json")
        let now = 1_800_300_000
        var requests = 0
        let result = ClaudeCLIQuotaBridge.fetchQuota(
            nowEpoch: now,
            cacheURL: cache,
            credentialLoader: {
                ClaudeCLIQuotaBridge.Credential(
                    accessToken: "expired",
                    expiresAtMilliseconds: Int64(now - 1) * 1000
                )
            },
            requester: { _ in
                requests += 1
                return .success(payload(now: now, q5: 1, q7: 1, qf: nil))
            }
        )
        try expect(result == nil, "expired credentials should not produce quota")
        try expect(requests == 0, "expired credentials should not reach the network")
    }

    private static func testRequestHeaders() throws {
        let config = ClaudeCLIQuotaBridge.quotaSessionConfiguration()
        try expect(config.timeoutIntervalForRequest >= 12 &&
                   config.timeoutIntervalForResource >= config.timeoutIntervalForRequest &&
                   config.timeoutIntervalForResource <= 20, "bound slow network requests")
        try expect(config.httpCookieStorage == nil && !config.httpShouldSetCookies &&
                   config.urlCache == nil && config.urlCredentialStorage == nil,
                   "quota requests must not reuse cookies, credentials, or response storage")
        let request = ClaudeCLIQuotaBridge.makeRequest(
            accessToken: "header-test-token",
            claudeVersion: "2.1.258 (Claude Code)"
        )
        try expect(
            request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20",
            "OAuth usage request must include the current beta header"
        )
        try expect(
            request.value(forHTTPHeaderField: "User-Agent") == "claude-code/2.1.258",
            "OAuth usage request should identify the installed Claude Code version"
        )
        let fallback = ClaudeCLIQuotaBridge.makeRequest(
            accessToken: "header-test-token",
            claudeVersion: "invalid version"
        )
        try expect(
            fallback.value(forHTTPHeaderField: "User-Agent") == "claude-code/2.1.0",
            "invalid or missing versions should use the conservative fallback"
        )
        try expect(
            ClaudeCLIQuotaBridge.retryAfterEpoch("120", nowEpoch: 1_800_000_000) == 1_800_000_120,
            "Retry-After seconds should be parsed"
        )
    }

    private static func validCredential(now: Int) -> ClaudeCLIQuotaBridge.Credential {
        ClaudeCLIQuotaBridge.Credential(
            accessToken: "valid-test-token",
            expiresAtMilliseconds: Int64(now + 3600) * 1000
        )
    }

    private static func payload(
        now: Int,
        q5: Double,
        q7: Double,
        qf: Double?,
        resetOffset: Int = 3600
    ) -> [String: Any] {
        let reset = ISO8601DateFormatter().string(
            from: Date(timeIntervalSince1970: TimeInterval(now + resetOffset))
        )
        var limits: [[String: Any]] = []
        if let qf {
            limits.append([
                "kind": "weekly_scoped",
                "percent": qf,
                "resets_at": reset,
                "scope": ["model": ["display_name": "Fable"]],
            ])
        }
        return [
            "five_hour": ["utilization": q5, "resets_at": reset],
            "seven_day": ["utilization": q7, "resets_at": reset],
            "limits": limits,
        ]
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func expect(
        _ condition: @autoclosure () throws -> Bool,
        _ message: String
    ) throws {
        if try !condition() {
            throw TestFailure.assertion(message)
        }
    }
}
