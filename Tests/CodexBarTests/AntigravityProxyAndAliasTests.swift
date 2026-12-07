#if canImport(CFNetwork)
import CFNetwork
#endif
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

struct AntigravityProxyAndAliasTests {
    // MARK: - Goal 1: agy CLI alias

    @Test(arguments: ["agy", "AGY", "antigravity"])
    func `CLI provider selection accepts agy alias`(argument: String) throws {
        let selection = try #require(ProviderSelection(argument: argument))
        #expect(selection.asList == [.antigravity])

        let sourceSelection = try CodexBarCLI.configSourceSelection(provider: argument, source: "cli")
        #expect(sourceSelection.provider == .antigravity)
        #expect(sourceSelection.source == .cli)
    }

    // MARK: - Goal 2: proxy parsing, validation, normalization & config persistence

    @Test(arguments: [
        (
            "http://127.0.0.1:17985",
            AntigravityProxyConfiguration.Scheme.http,
            "127.0.0.1",
            17985,
            "http://127.0.0.1:17985"),
        ("  HTTP://127.0.0.1:17985/  ", .http, "127.0.0.1", 17985, "http://127.0.0.1:17985"),
        ("https://proxy.example:8443", .https, "proxy.example", 8443, "https://proxy.example:8443"),
        ("socks5://127.0.0.1:17985", .socks5, "127.0.0.1", 17985, "socks5://127.0.0.1:17985"),
        ("socks5h://127.0.0.1:17985", .socks5h, "127.0.0.1", 17985, "socks5h://127.0.0.1:17985"),
        ("http://[::1]:17985", .http, "::1", 17985, "http://[::1]:17985"),
        ("http://proxy.example", .http, "proxy.example", 80, "http://proxy.example"),
        ("https://proxy.example", .https, "proxy.example", 443, "https://proxy.example"),
        ("socks5://127.0.0.1", .socks5, "127.0.0.1", 1080, "socks5://127.0.0.1"),
    ])
    func `proxy parser accepts valid HTTP HTTPS and SOCKS5 URLs`(
        raw: String,
        scheme: AntigravityProxyConfiguration.Scheme,
        host: String,
        port: Int,
        normalized: String) throws
    {
        let parsed = try #require(try AntigravityProxyConfiguration.parse(raw))
        #expect(parsed.scheme == scheme)
        #expect(parsed.host == host)
        #expect(parsed.port == port)
        #expect(parsed.urlString == normalized)
    }

    @Test(arguments: [nil, "", "   ", "\t\n"])
    func `proxy parser treats empty and whitespace inputs as nil`(raw: String?) throws {
        #expect(try AntigravityProxyConfiguration.parse(raw) == nil)
    }

    @Test(arguments: [
        "127.0.0.1:17985",
        "localhost:17985",
        "ftp://127.0.0.1:21",
        "http://",
        "http:///path",
        "http://[]:17985",
        "http:127.0.0.1:17985",
        "http://127.0.0.1:",
        "http://127.0.0.1:0",
        "http://127.0.0.1:70000",
        "http://127.0.0.1:abc",
        "http://127.0.0.1:17985/extra",
        "http://127.0.0.1:17985?foo=bar",
        "http://127.0.0.1:17985#frag",
        "http://127.0.0.1:17985\nextra",
        "http://127.0.0.1:17985 extra",
    ])
    func `proxy parser rejects malformed URLs`(raw: String) {
        #expect(throws: AntigravityProxyError.invalidURL) {
            _ = try AntigravityProxyConfiguration.parse(raw)
        }
    }

    @Test
    func `config validator normalizer and dump redaction handle antigravity proxy URL`() throws {
        var providerConfig = ProviderConfig(id: .antigravity, enabled: true)
        providerConfig.antigravityProxyURL = "  HTTP://127.0.0.1:17985/  "
        let validConfig = CodexBarConfig(providers: [providerConfig]).normalized()
        let normalizedEntry = try #require(validConfig.providerConfig(for: .antigravity))
        #expect(normalizedEntry.antigravityProxyURL == "http://127.0.0.1:17985")
        #expect(CodexBarConfigValidator.validate(validConfig).isEmpty)

        // Round-trip persistence in config JSON.
        let encoded = try validConfig.encodedData()
        let decoded = try CodexBarConfig.decode(from: encoded)
        #expect(decoded.providerConfig(for: .antigravity)?.antigravityProxyURL == "http://127.0.0.1:17985")
        #expect(decoded.sanitizedForDump().providerConfig(for: .antigravity)?.antigravityProxyURL
            == "http://127.0.0.1:17985")

        // Proxy URL with credentials is redacted in sanitized config dumps.
        var secretProxyEntry = ProviderConfig(id: .antigravity, enabled: true)
        secretProxyEntry.antigravityProxyURL = "http://user:pass@127.0.0.1:17985"
        let secretConfig = CodexBarConfig(providers: [secretProxyEntry])
        #expect(secretConfig.sanitizedForDump().providerConfig(for: .antigravity)?.antigravityProxyURL == "[REDACTED]")
        #expect(secretConfig.sanitizedForDump(showSecrets: true)
            .providerConfig(for: .antigravity)?.antigravityProxyURL == "http://user:pass@127.0.0.1:17985")

        // Whitespace-only normalizes to nil.
        var whitespaceEntry = ProviderConfig(id: .antigravity, enabled: true)
        whitespaceEntry.antigravityProxyURL = "   "
        let cleaned = CodexBarConfig(providers: [whitespaceEntry]).normalized()
        #expect(cleaned.providerConfig(for: .antigravity)?.antigravityProxyURL == nil)

        // Malformed URL survives normalization and is rejected by validator.
        var invalidEntry = ProviderConfig(id: .antigravity, enabled: true)
        invalidEntry.antigravityProxyURL = "ftp://127.0.0.1:21"
        let invalidConfig = CodexBarConfig(providers: [invalidEntry]).normalized()
        let issues = CodexBarConfigValidator.validate(invalidConfig)
        #expect(issues.contains { issue in
            issue.severity == .error &&
                issue.provider == .antigravity &&
                issue.field == "antigravityProxyURL" &&
                issue.code == "invalid_proxy_url"
        })
    }

    @Test
    func `environment resolver projects configured proxy over environment fallback`() {
        var config = ProviderConfig(id: .antigravity, enabled: true)
        config.antigravityProxyURL = "http://127.0.0.1:17985"

        let withConfig = ProviderEnvironmentResolver.resolve(
            base: [AntigravityProxyConfiguration.environmentKey: "socks5://127.0.0.1:9999"],
            provider: .antigravity,
            config: config,
            selectedAccount: nil)
        #expect(withConfig[AntigravityProxyConfiguration.environmentKey] == "http://127.0.0.1:17985")

        let withoutConfig = ProviderEnvironmentResolver.resolve(
            base: [AntigravityProxyConfiguration.environmentKey: "socks5://127.0.0.1:9999"],
            provider: .antigravity,
            config: ProviderConfig(id: .antigravity, enabled: true),
            selectedAccount: nil)
        #expect(withoutConfig[AntigravityProxyConfiguration.environmentKey] == "socks5://127.0.0.1:9999")
    }

    // MARK: - Goal 2a: CLI childEnvironment & scoped print propagation

    @Test
    func `child environment injects configured proxy and merges NO_PROXY entries`() {
        let child = AntigravityCLIHTTPSFetchStrategy.childEnvironment([
            "PATH": "/usr/bin:/bin",
            AntigravityProxyConfiguration.environmentKey: "http://127.0.0.1:17985",
            "NO_PROXY": "corp.internal, localhost",
            "no_proxy": "10.0.0.0/8,LOCALHOST",
        ])

        for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            #expect(child[key] == "http://127.0.0.1:17985")
        }
        #expect(child["NO_PROXY"] == "corp.internal,localhost,10.0.0.0/8,127.0.0.1,::1")
        #expect(child["no_proxy"] == "corp.internal,localhost,10.0.0.0/8,127.0.0.1,::1")
        #expect(child[AntigravityProxyConfiguration.environmentKey] == nil)
    }

    @Test
    func `scoped child environment inherits configured proxy and loopback NO_PROXY`() {
        let home = URL(fileURLWithPath: "/scoped/home", isDirectory: true)
        let child = AntigravityScopedAgyStaging.childEnvironment(
            from: [
                "PATH": "/usr/bin:/bin",
                "NO_PROXY": "internal.example",
                AntigravityProxyConfiguration.environmentKey: "socks5://127.0.0.1:17985",
            ],
            home: home)

        for key in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            #expect(child[key] == "socks5://127.0.0.1:17985")
        }
        #expect(child["NO_PROXY"] == "internal.example,127.0.0.1,localhost,::1")
        #expect(child["no_proxy"] == "internal.example,127.0.0.1,localhost,::1")
        #expect(child[AntigravityProxyConfiguration.environmentKey] == nil)
        #expect(child["SSH_TTY"] == "codexbar-scoped")
    }

    @Test
    func `ambient print subprocess inherits configured proxy and rejects invalid proxy before spawn`() async throws {
        let fixture = try Self.makePrintFixture(body: """
        [ "$HTTP_PROXY" = 'http://127.0.0.1:17985' ] || exit 20
        [ "$HTTPS_PROXY" = 'http://127.0.0.1:17985' ] || exit 21
        [ "$ALL_PROXY" = 'http://127.0.0.1:17985' ] || exit 22
        [ "$http_proxy" = 'http://127.0.0.1:17985' ] || exit 23
        [ "$https_proxy" = 'http://127.0.0.1:17985' ] || exit 24
        [ "$all_proxy" = 'http://127.0.0.1:17985' ] || exit 25
        [ "$NO_PROXY" = 'corp.local,127.0.0.1,localhost,::1' ] || exit 26
        [ "$no_proxy" = 'corp.local,127.0.0.1,localhost,::1' ] || exit 27
        [ -z "${ANTIGRAVITY_PROXY_URL+x}" ] || exit 28
        /bin/cat <<'REPORT'
        \(Self.reportJSON())
        REPORT
        """)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        var environment = fixture.environment
        environment[AntigravityProxyConfiguration.environmentKey] = "http://127.0.0.1:17985"
        environment["NO_PROXY"] = "corp.local"

        let result = try await AntigravityCLIHTTPSFetchStrategy().fetchPrintUsage(
            binary: fixture.binary.path,
            environment: environment)
        #expect(abs((result.usage.primary?.usedPercent ?? -1) - 40) < 0.001)

        var badEnvironment = fixture.environment
        badEnvironment[AntigravityProxyConfiguration.environmentKey] = "ftp://127.0.0.1:21"
        await #expect(throws: AntigravityProxyError.invalidURL) {
            try await AntigravityCLIHTTPSFetchStrategy().fetchPrintUsage(
                binary: fixture.binary.path,
                environment: badEnvironment)
        }
    }

    #if os(macOS)
    @Test
    func `scoped print subprocess inherits configured proxy and rejects invalid proxy before spawn`() async throws {
        let fixture = try Self.makePrintFixture(body: """
        [ "$HTTP_PROXY" = 'socks5://127.0.0.1:17985' ] || exit 30
        [ "$HTTPS_PROXY" = 'socks5://127.0.0.1:17985' ] || exit 31
        [ "$ALL_PROXY" = 'socks5://127.0.0.1:17985' ] || exit 32
        [ "$http_proxy" = 'socks5://127.0.0.1:17985' ] || exit 33
        [ "$https_proxy" = 'socks5://127.0.0.1:17985' ] || exit 34
        [ "$all_proxy" = 'socks5://127.0.0.1:17985' ] || exit 35
        [ "$NO_PROXY" = 'corp.local,127.0.0.1,localhost,::1' ] || exit 36
        [ "$no_proxy" = 'corp.local,127.0.0.1,localhost,::1' ] || exit 37
        [ -z "${ANTIGRAVITY_PROXY_URL+x}" ] || exit 38
        /bin/cat <<'REPORT'
        \(Self.reportJSON())
        REPORT
        """)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let credentials = AntigravityOAuthCredentials(
            accessToken: "scoped-access-token",
            refreshToken: "refresh",
            expiryDate: Date().addingTimeInterval(3600),
            email: "scoped@example.com")
        let tokenValue = try AntigravityOAuthCredentialsStore.tokenAccountValue(for: credentials)

        var environment = fixture.environment
        environment[AntigravityOAuthCredentialsStore.environmentCredentialsKey] = tokenValue
        environment[AntigravityProxyConfiguration.environmentKey] = "socks5://127.0.0.1:17985"
        environment["NO_PROXY"] = "corp.local"

        let result = try await AntigravityCLIHTTPSFetchStrategy().fetchScopedPrintUsage(
            binary: fixture.binary.path,
            environment: environment,
            dataLoader: { request in
                let body = try JSONSerialization.data(withJSONObject: ["email": "scoped@example.com"])
                let url = request.url ?? AntigravityOAuthConfig.userInfoURL
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (body, response)
            })
        #expect(result.usage.identity?.accountEmail == "scoped@example.com")

        var badEnvironment = environment
        badEnvironment[AntigravityProxyConfiguration.environmentKey] = "ftp://127.0.0.1:21"
        await #expect(throws: AntigravityProxyError.invalidURL) {
            try await AntigravityCLIHTTPSFetchStrategy().fetchScopedPrintUsage(
                binary: fixture.binary.path,
                environment: badEnvironment)
        }
    }
    #endif

    // MARK: - Goal 2b: URLSession connectionProxyDictionary (OAuth fetcher, login runner, scoped identity)

    #if canImport(CFNetwork)
    @Test
    func `remote fetcher login runner and scoped identity configure HTTP HTTPS and SOCKS5 proxies`() throws {
        let httpConfig = try AntigravityRemoteUsageFetcher.makeSessionConfiguration(
            environment: [AntigravityProxyConfiguration.environmentKey: "http://127.0.0.1:17985"])
        let httpDict = try #require(httpConfig.connectionProxyDictionary)
        #expect(httpDict[kCFNetworkProxiesHTTPEnable as String] as? Int == 1)
        #expect(httpDict[kCFNetworkProxiesHTTPProxy as String] as? String == "127.0.0.1")
        #expect(httpDict[kCFNetworkProxiesHTTPPort as String] as? Int == 17985)
        #expect(httpDict[kCFNetworkProxiesHTTPSEnable as String] as? Int == 1)
        #expect(httpDict[kCFNetworkProxiesHTTPSProxy as String] as? String == "127.0.0.1")
        #expect(httpDict[kCFNetworkProxiesHTTPSPort as String] as? Int == 17985)
        #expect(httpDict[kCFNetworkProxiesExceptionsList as String] as? [String]
            == ["127.0.0.1", "localhost", "::1"])

        let httpsConfig = try AntigravityLoginRunner.makeSessionConfiguration(
            proxyURL: "https://proxy.example:8443",
            environment: [:])
        let httpsDict = try #require(httpsConfig.connectionProxyDictionary)
        #expect(httpsDict[kCFNetworkProxiesHTTPSEnable as String] as? Int == 1)
        #expect(httpsDict[kCFNetworkProxiesHTTPSProxy as String] as? String == "proxy.example")
        #expect(httpsDict[kCFNetworkProxiesHTTPSPort as String] as? Int == 8443)

        for socksURL in ["socks5://127.0.0.1:17985", "socks5h://127.0.0.1:17985"] {
            let socksConfig = try AntigravityLoginRunner.makeSessionConfiguration(
                proxyURL: socksURL,
                environment: [:])
            let socksDict = try #require(socksConfig.connectionProxyDictionary)
            #expect(socksDict[kCFNetworkProxiesSOCKSEnable as String] as? Int == 1)
            #expect(socksDict[kCFNetworkProxiesSOCKSProxy as String] as? String == "127.0.0.1")
            #expect(socksDict[kCFNetworkProxiesSOCKSPort as String] as? Int == 17985)
            #expect(socksDict[kCFNetworkProxiesHTTPEnable as String] == nil)
            #expect(socksDict[kCFNetworkProxiesExceptionsList as String] as? [String]
                == ["127.0.0.1", "localhost", "::1"])
        }

        let proxy = try #require(try AntigravityProxyConfiguration.parse("http://127.0.0.1:17985"))
        let identitySession = AntigravityScopedAgyStaging.identitySession(timeout: 15, proxy: proxy)
        defer { identitySession.invalidateAndCancel() }
        let identityDict = try #require(identitySession.configuration.connectionProxyDictionary)
        #expect(identityDict[kCFNetworkProxiesHTTPSProxy as String] as? String == "127.0.0.1")
        #expect(identityDict[kCFNetworkProxiesHTTPSPort as String] as? Int == 17985)

        let unconfigured = try AntigravityRemoteUsageFetcher.makeSessionConfiguration(environment: [:])
        #expect(unconfigured.connectionProxyDictionary == nil)

        let ipv6Config = try AntigravityRemoteUsageFetcher.makeSessionConfiguration(
            environment: [AntigravityProxyConfiguration.environmentKey: "http://[::1]:17985"])
        let ipv6Dict = try #require(ipv6Config.connectionProxyDictionary)
        #expect(ipv6Dict[kCFNetworkProxiesHTTPProxy as String] as? String == "::1")
        #expect(ipv6Dict[kCFNetworkProxiesHTTPSProxy as String] as? String == "::1")
        #expect(ipv6Dict[kCFNetworkProxiesHTTPPort as String] as? Int == 17985)
    }
    #endif

    @Test
    func `remote fetcher and login runner reject malformed proxy URL cleanly`() async {
        let fetcher = AntigravityRemoteUsageFetcher(
            homeDirectory: "/nonexistent-\(UUID().uuidString)",
            environment: [AntigravityProxyConfiguration.environmentKey: "ftp://127.0.0.1:21"])
        await #expect(throws: AntigravityProxyError.invalidURL) {
            _ = try await fetcher.fetch()
        }

        let loginResult = await AntigravityLoginRunner.run(
            timeout: 1,
            proxyURL: "ftp://127.0.0.1:21",
            environment: [:])
        if case let .failed(message) = loginResult.outcome {
            #expect(message == AntigravityProxyError.invalidURL.errorDescription)
        } else {
            Issue.record("Expected malformed proxy URL to fail login immediately, got \(loginResult.outcome)")
        }
    }

    // MARK: - Goal 2: Settings pane field persistence & validation

    @Test
    @MainActor
    func `antigravity settings expose proxy field with persistence and inline validation`() throws {
        let suite = "AntigravityProxyAndAliasTests-settings-proxy-\(UUID().uuidString)"
        let defaults = InMemoryUserDefaults()
        let configStore = testConfigStore(suiteName: suite, reset: true)
        try configStore.save(testConfigWithAllProvidersDisabled())
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore(),
            codexCookieStore: InMemoryCookieHeaderStore(),
            claudeCookieStore: InMemoryCookieHeaderStore(),
            cursorCookieStore: InMemoryCookieHeaderStore(),
            opencodeCookieStore: InMemoryCookieHeaderStore(),
            factoryCookieStore: InMemoryCookieHeaderStore(),
            minimaxCookieStore: InMemoryMiniMaxCookieStore(),
            minimaxAPITokenStore: InMemoryMiniMaxAPITokenStore(),
            kimiTokenStore: InMemoryKimiTokenStore(),
            augmentCookieStore: InMemoryCookieHeaderStore(),
            ampCookieStore: InMemoryCookieHeaderStore(),
            copilotTokenStore: InMemoryCopilotTokenStore(),
            tokenAccountStore: InMemoryTokenAccountStore(),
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
            provider: .antigravity,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in },
            lastAppActiveRunAt: { _ in nil },
            setLastAppActiveRunAt: { _, _ in },
            requestConfirmation: { _ in })
        let implementation = AntigravityProviderImplementation()

        let initialField = try #require(implementation.settingsFields(context: context).first {
            $0.id == "antigravity-proxy-url"
        })
        #expect(initialField.title == "Proxy URL")
        #expect(initialField.placeholder == "http://127.0.0.1:17985")
        #expect(initialField.binding.wrappedValue.isEmpty)
        #expect(initialField.footerText == nil)

        initialField.binding.wrappedValue = "http://127.0.0.1:17985"
        #expect(settings.antigravityProxyURL == "http://127.0.0.1:17985")
        let persisted = try #require(try testConfigStore(suiteName: suite, reset: false).load())
        #expect(persisted.providerConfig(for: .antigravity)?.antigravityProxyURL == "http://127.0.0.1:17985")
        #expect(implementation.settingsFields(context: context).first?.footerText == nil)

        initialField.binding.wrappedValue = "not-a-proxy"
        #expect(implementation.settingsFields(context: context).first?.footerText
            == AntigravityProxyError.invalidURL.errorDescription)

        initialField.binding.wrappedValue = "   "
        #expect(settings.antigravityProxyURL.isEmpty)
        let cleared = try #require(try testConfigStore(suiteName: suite, reset: false).load())
        #expect(cleared.providerConfig(for: .antigravity)?.antigravityProxyURL == nil)
        #expect(defaults.object(forKey: AppGroupSupport.migrationVersionKey) == nil)
        #expect(SettingsStore.sharedDefaults == nil)
    }

    // MARK: - Goal 3: CLI failure non-masking & prior snapshot preservation

    @Test
    func `real CLI ineligible failure surfaces instead of empty offline snapshot when db files exist`() async throws {
        let fixture = try Self.makePrintFixture(body: """
        echo "Eligibility check failed: account does not support Google ToS" >&2
        exit 1
        """)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let conversations = AntigravityOfflineStore.conversationsDirectory(home: fixture.directory, env: [:])
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: conversations.appendingPathComponent("conv.db").path, contents: Data())

        let pipeline = ProviderFetchPipeline(
            resolveStrategies: { _ in
                [
                    UnavailableProbeStrategy(id: "antigravity.app-local"),
                    AntigravityCLIHTTPSFetchStrategy(),
                    UnavailableProbeStrategy(id: "antigravity.ide-local"),
                    AntigravityOfflineFetchStrategy(),
                ]
            },
            resolveFallbackError: AntigravityProviderDescriptor.resolveFallbackError)

        let context = ProviderFetchContext(
            runtime: .app,
            sourceMode: .auto,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: fixture.environment,
            settings: nil,
            fetcher: UsageFetcher(environment: fixture.environment),
            claudeFetcher: StubClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0))

        let outcome = await pipeline.fetch(context: context, provider: .antigravity)
        #expect(outcome.attempts.last?.strategyID == "antigravity.offline")
        #expect(outcome.attempts.last?.outcome == .skipped)
        do {
            _ = try outcome.result.get()
            Issue.record("Expected ineligible CLI error, not offline fallback success")
        } catch {
            #expect((error as? AntigravityStatusProbeError)
                == .cliReportFailed(.exited(code: 1, reason: .ineligible)))
        }
    }

    @Test
    func `usage store preserves prior snapshot for transient Antigravity CLI network errors only`() {
        #expect(UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityStatusProbeError.cliReportFailed(.exited(code: 1, reason: .network)),
            hadPriorData: true))
        #expect(UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityStatusProbeError.cliReportFailed(.exited(code: 1, reason: .eligibilityNetwork)),
            hadPriorData: true))
        #expect(UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityStatusProbeError.timedOut,
            hadPriorData: true))
        #expect(!UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityStatusProbeError.cliReportFailed(.exited(code: 1, reason: .network)),
            hadPriorData: false))
        #expect(!UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityStatusProbeError.cliReportFailed(.exited(code: 1, reason: .ineligible)),
            hadPriorData: true))
        #expect(!UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityStatusProbeError.authenticationRequired,
            hadPriorData: true))
        #expect(!UsageStore.shouldPreservePriorSnapshot(
            after: AntigravityProxyError.invalidURL,
            hadPriorData: true))
    }

    // MARK: - Helpers

    private static func makePrintFixture(
        body: String,
        version: String = "1.2.2") throws -> (directory: URL, binary: URL, environment: [String: String])
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let binary = directory.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        set -eu
        if [ "${1:-}" = --version ]; then echo "\(version)"; exit 0; fi
        \(body)
        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        return (
            directory,
            binary,
            ["HOME": directory.path, "PATH": "/usr/bin:/bin", "ANTIGRAVITY_CLI_PATH": binary.path])
    }

    private static func reportJSON() throws -> String {
        let report: [String: Any] = [
            "status": "SUCCESS",
            "response": "Synthetic quota report",
            "command": [
                "name": "usage",
                "data": [
                    "groups": [[
                        "name": "Gemini Models",
                        "buckets": [[
                            "id": "gemini-5h",
                            "name": "Five Hour Limit Remaining",
                            "window": "5h",
                            "remaining_fraction": 0.6,
                        ]],
                    ]],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: report)
        return try #require(String(bytes: data, encoding: .utf8))
    }

    private struct UnavailableProbeStrategy: ProviderFetchStrategy {
        let id: String
        let kind: ProviderFetchKind = .localProbe

        func isAvailable(_: ProviderFetchContext) async -> Bool {
            true
        }

        func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
            throw AntigravityStatusProbeError.notRunning
        }

        func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
            true
        }
    }

    private struct StubClaudeFetcher: ClaudeUsageFetching {
        func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
            throw ClaudeUsageError.parseFailed("stub")
        }

        func debugRawProbe(model _: String) async -> String {
            "stub"
        }

        func detectVersion() -> String? {
            nil
        }
    }
}
