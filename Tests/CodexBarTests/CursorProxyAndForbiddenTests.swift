import CFNetwork
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct CursorProxyAndForbiddenTests {
    @Test(arguments: [
        ("http://proxy.example:17986", AntigravityProxyConfiguration.Scheme.http, 17986),
        ("https://proxy.example", .https, 443),
        ("socks5://proxy.example", .socks5, 1080),
        ("socks5h://proxy.example:1081", .socks5h, 1081),
    ])
    func `Cursor accepts supported proxy schemes and ports`(
        raw: String,
        scheme: AntigravityProxyConfiguration.Scheme,
        port: Int) throws
    {
        let proxy = try #require(try CursorProxyConfiguration.parse(raw))
        #expect(proxy.scheme == scheme)
        #expect(proxy.host == "proxy.example")
        #expect(proxy.port == port)
    }

    @Test(arguments: [
        "ftp://proxy.example", "http://proxy.example/path", "http://proxy example", "http://", "http://proxy.example:0",
    ])
    func `Cursor rejects malformed proxy URLs with its own error`(raw: String) {
        #expect(throws: CursorProxyError.invalidURL) { _ = try CursorProxyConfiguration.parse(raw) }
    }

    @Test
    func `configured proxy takes precedence over the environment even if invalid`() throws {
        let environment = ["CURSOR_PROXY_URL": "socks5://env.example"]
        #expect(try CursorProxyConfiguration.resolve(configValue: "  HTTP://cfg.example/  ", from: environment)?
            .urlString == "http://cfg.example")
        #expect(try CursorProxyConfiguration.resolve(configValue: " \t", from: environment)?.host == "env.example")
        #expect(try CursorProxyConfiguration.resolve(from: [:]) == nil)
        #expect(throws: CursorProxyError.invalidURL) {
            _ = try CursorProxyConfiguration.resolve(configValue: "bad", from: environment)
        }
    }

    @Test
    func `proxy config normalizes and round trips and masks credentials in dumps`() throws {
        var entry = ProviderConfig(id: .cursor, enabled: true)
        entry.cursorProxyURL = "  HTTP://user:password@proxy.example:17986/  "
        let normalized = CodexBarConfig(providers: [entry]).normalized()
        let decoded = try CodexBarConfig.decode(from: normalized.encodedData())
        let decodedEntry = try #require(decoded.providerConfig(for: .cursor))
        let expected = "http://user:password@proxy.example:17986"
        #expect(decodedEntry.cursorProxyURL == expected)
        #expect(CodexBarConfigValidator.validate(decoded).isEmpty)
        #expect(decoded.sanitizedForDump().providerConfig(for: .cursor)?.cursorProxyURL == "[REDACTED]")
        #expect(decoded.sanitizedForDump(showSecrets: true).providerConfig(for: .cursor)?.cursorProxyURL == expected)

        let environment = ProviderEnvironmentResolver.resolve(
            base: ["CURSOR_PROXY_URL": "http://env.example"],
            provider: .cursor,
            config: decodedEntry,
            selectedAccount: nil)
        #expect(environment["CURSOR_PROXY_URL"] == expected)
        #expect(CodexBarCLI.costEnvironment(for: .cursor, config: decoded)["CURSOR_PROXY_URL"] == expected)

        entry.cursorProxyURL = "  ftp://proxy.example  "
        let invalid = CodexBarConfig(providers: [entry]).normalized()
        #expect(invalid.providerConfig(for: .cursor)?.cursorProxyURL == "ftp://proxy.example")
        #expect(CodexBarConfigValidator.validate(invalid).contains {
            $0.severity == .error && $0.provider == .cursor && $0.field == "cursorProxyURL" &&
                $0.code == "invalid_proxy_url"
        })
    }

    @Test
    func `proxy transport rejects invalid configuration and applies the configured proxy`() async throws {
        await #expect(throws: CursorProxyError.invalidURL) {
            try await CursorProxyConfiguration.withTransport(environment: ["CURSOR_PROXY_URL": "invalid"]) { _ in
                Issue.record("Invalid proxy must fail before invoking the transport operation")
            }
        }
        try await CursorProxyConfiguration.withTransport(
            configValue: "http://proxy.example:17986",
            environment: [:])
        { transport in
            let client = try #require(transport as? ProviderHTTPClient)
            let proxy = try #require(client.session.configuration.connectionProxyDictionary)
            #expect(proxy[kCFNetworkProxiesHTTPProxy as String] as? String == "proxy.example")
            #expect(proxy[kCFNetworkProxiesHTTPSPort as String] as? Int == 17986)
        }
    }

    private enum ForbiddenResponse: CaseIterable {
        case plain, vercel, cloudflare, json

        var headers: [String: String] {
            switch self {
            case .vercel: ["x-vercel-mitigated": "challenge"]
            case .cloudflare: ["cf-mitigated": "Challenge"]
            case .plain, .json: [:]
            }
        }

        var body: String {
            switch self {
            case .vercel: #"{"error":{"code":"challenge"}}"#
            case .json: #"{"error":{"code":"ChAlLeNgE"}}"#
            case .cloudflare, .plain: "<html>Forbidden</html>"
            }
        }
    }

    @Test(arguments: ForbiddenResponse.allCases)
    private func `HTTP 403 preserves both cached and stored sessions`(response: ForbiddenResponse) async throws {
        try await Self.withSessions { probe in
            let expected = response == .plain
                ? "HTTP 403"
                : "HTTP 403 (blocked by security challenge; check network or proxy)"
            let transport = Self.transport(status: 403, headers: response.headers, body: response.body)
            let statusProbe = probe(transport)
            let cached = try #require(CookieHeaderCache.load(provider: .cursor))
            for useCached in [true, false] {
                if !useCached { CookieHeaderCache.clear(provider: .cursor) }
                let error = await #expect(throws: CursorStatusProbeError.self) {
                    try await statusProbe.fetch(allowAppAuthFallback: false)
                }
                guard case let .networkError(message) = error else {
                    Issue.record("Expected HTTP 403 network error, got \(String(describing: error))")
                    return
                }
                #expect(message == expected)
                #expect(CookieHeaderCache.load(provider: .cursor) == (useCached ? cached : nil))
                #expect(await statusProbe.sessionStore.getCookies().map(\.value) == ["stored"])
            }
        }
    }

    @Test
    func `HTTP 401 rejects manual cookies and clears stale cached and stored sessions`() async throws {
        try await Self.withSessions { probe in
            let statusProbe = probe(Self.transport(status: 401))
            let manualError = await #expect(throws: CursorStatusProbeError.self) {
                try await statusProbe.fetch(cookieHeaderOverride: "auth=manual")
            }
            guard case .notLoggedIn = manualError else {
                Issue.record("Expected HTTP 401 to reject the manual session")
                return
            }
            let fallbackError = await #expect(throws: CursorStatusProbeError.self) {
                try await statusProbe.fetch(allowAppAuthFallback: false)
            }
            guard case .noSessionCookie = fallbackError else {
                Issue.record("Expected HTTP 401 to exhaust rejected cached and stored sessions")
                return
            }
            #expect(CookieHeaderCache.load(provider: .cursor) == nil)
            #expect(await statusProbe.sessionStore.getCookies().isEmpty)
        }
    }

    @Test(arguments: ["https://api.workos.com/user_management/authorize?client_id=test", "//AUTHENTICATOR.cursor.sh/"])
    func `HTTP 307 sign-in redirects reject quota and cost sessions`(location: String) async throws {
        try await Self.withSessions { probe in
            let statusProbe = probe(Self.transport(status: 307, headers: ["Location": location]))
            do {
                _ = try await statusProbe.fetch(cookieHeaderOverride: "auth=manual")
                Issue.record("Expected rejected quota session")
            } catch CursorStatusProbeError.notLoggedIn {}
            do {
                _ = try await statusProbe.fetchCostReport(since: nil, until: nil, cookieHeaderOverride: "auth=manual")
                Issue.record("Expected rejected cost session")
            } catch CursorStatusProbeError.notLoggedIn {}

            do {
                _ = try await statusProbe.fetchCostReport(since: nil, until: nil, allowAppAuthFallback: false)
                Issue.record("Expected exhausted sessions")
            } catch CursorStatusProbeError.noSessionCookie {}
            #expect(CookieHeaderCache.load(provider: .cursor) == nil)
        }
    }

    @Test
    func `unrelated HTTP 307 cost redirect preserves the cached session`() async throws {
        try await Self.withSessions { probe in
            let cached = try #require(CookieHeaderCache.load(provider: .cursor))
            let headers = ["Location": "https://api.workos.com.example/"]
            let statusProbe = probe(Self.transport(status: 307, headers: headers))
            do {
                _ = try await statusProbe.fetchCostReport(since: nil, until: nil, allowAppAuthFallback: false)
                Issue.record("Expected a network error")
            } catch let CursorStatusProbeError.networkError(message) {
                #expect(message == "HTTP 307")
            }
            #expect(CookieHeaderCache.load(provider: .cursor) == cached)
        }
    }

    private static func transport(status: Int, headers: [String: String] = [:], body: String = "{}")
        -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return (Data(body.utf8), response)
        }
    }

    private static func withSessions(
        _ operation: ((any ProviderHTTPTransport) -> CursorStatusProbe) async throws -> Void) async throws
    {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("cursor-proxy-test-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = CursorSessionStore(fileURL: home.appendingPathComponent("session.json"))
        let cookie = try #require(HTTPCookie(properties: [
            .domain: "cursor.test", .path: "/", .name: "auth", .value: "stored",
        ]))
        await store.setCookies([cookie])
        let baseURL = try #require(URL(string: "https://cursor.test"))
        try await KeychainCacheStore.withServiceOverrideForTesting("cursor-proxy-\(UUID())") {
            try await KeychainCacheStore.withImplicitTestStoreForTesting {
                try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(home) {
                    try #require(CookieHeaderCache.storeResult(
                        provider: .cursor, cookieHeader: "auth=cached", sourceLabel: "Fixture"))
                    defer { CookieHeaderCache.clear(provider: .cursor) }
                    try await operation { transport in
                        CursorStatusProbe(
                            baseURL: baseURL,
                            browserDetection: BrowserDetection(cacheTTL: 0),
                            browserCookieImportOrder: [],
                            urlSession: transport,
                            appAuthStore: CursorAppAuthSessionProviderStub(session: nil),
                            sessionStore: store,
                            conditionalMutationCoordinator: .init())
                    }
                }
            }
        }
    }

    @Test
    @MainActor
    func `Cursor settings edit and persist the proxy while validating its value`() throws {
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(
            suiteName: "CursorProxyAndForbiddenTests",
            userDefaults: defaults,
            config: testConfigWithAllProvidersDisabled(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        defer {
            settings.configPersistTask?.cancel()
            settings.configFileWatcher?.stop()
        }
        settings.providerDetectionCompleted = true
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        let context = ProviderSettingsContext(
            provider: .cursor,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in },
            lastAppActiveRunAt: { _ in nil },
            setLastAppActiveRunAt: { _, _ in },
            requestConfirmation: { _ in })
        let implementation = CursorProviderImplementation()
        let field = try #require(implementation.settingsFields(context: context).first { $0.id == "cursor-proxy-url" })
        #expect(field.title == "Proxy URL")
        #expect(field.placeholder == "http://127.0.0.1:17986")
        #expect(field.footerText == nil)

        field.binding.wrappedValue = "  HTTP://proxy.example/  "
        #expect(field.binding.wrappedValue == "http://proxy.example")
        #expect(try settings.configStore.load()?.providerConfig(for: .cursor)?.cursorProxyURL == "http://proxy.example")
        #expect(implementation.settingsFields(context: context).first?.footerText == nil)

        field.binding.wrappedValue = "not a proxy"
        #expect(implementation.settingsFields(context: context).first?.footerText ==
            CursorProxyError.invalidURL.errorDescription)
        field.binding.wrappedValue = "  "
        #expect(try settings.configStore.load()?.providerConfig(for: .cursor)?.cursorProxyURL == nil)
        #expect(defaults.object(forKey: AppGroupSupport.migrationVersionKey) == nil)
        #expect(SettingsStore.sharedDefaults == nil)
    }

    @Test
    func `invalid Cursor proxy surfaces even when local cost history is available`() async throws {
        let cache = try CursorJSONTestFixtures.Cache()
        defer { cache.remove() }
        try cache.write(CursorJSONTestFixtures.document([CursorJSONTestFixtures.event()]))
        await CursorLocalCSVReader.$cacheHomeForTesting.withValue(cache.home) {
            await #expect(throws: CursorProxyError.invalidURL) {
                try await CostUsageFetcher().loadTokenResult(
                    provider: .cursor,
                    environment: ["CURSOR_PROXY_URL": "invalid"],
                    now: CursorJSONTestFixtures.now,
                    allowPricingRefresh: false,
                    includePiSessions: false,
                    bypassScannerDebounce: true,
                    calendar: CursorJSONTestFixtures.calendar)
            }
        }
    }

    @Test
    @MainActor
    func `UsageStore token cost projects configured cursorProxyURL over environment`() async throws {
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(
            suiteName: "CursorProxyAndForbiddenTests",
            userDefaults: defaults,
            config: testConfigWithAllProvidersDisabled(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        defer {
            settings.configPersistTask?.cancel()
            settings.configFileWatcher?.stop()
        }
        settings.providerDetectionCompleted = true
        settings.cursorProxyURL = "invalid"
        let cache = try CursorJSONTestFixtures.Cache()
        defer { cache.remove() }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: ["CURSOR_PROXY_URL": "http://127.0.0.1:1"])
        await CursorLocalCSVReader.$cacheHomeForTesting.withValue(cache.home) {
            await #expect(throws: CursorProxyError.invalidURL) {
                _ = try await store.loadTokenUsageSnapshot(
                    provider: .cursor,
                    force: false,
                    now: CursorJSONTestFixtures.now,
                    codexHomePath: nil,
                    historyDays: 30,
                    cursorCookieHeaderOverride: "auth=test",
                    includePiSessions: false)
            }
        }
    }
}
