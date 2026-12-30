import CodexBarCore
import Foundation
import Testing

struct CLIProxyAPIUsageFetcherTests {
    @Test
    func `management URL accepts root or already-versioned bases`() throws {
        #expect(
            try CLIProxyAPIManagementClient.managementURL(
                baseURL: #require(URL(string: "http://127.0.0.1:8317")),
                path: "auth-files")?
                .absoluteString == "http://127.0.0.1:8317/v0/management/auth-files")
        #expect(
            try CLIProxyAPIManagementClient.managementURL(
                baseURL: #require(URL(string: "http://127.0.0.1:8317/v0/management")),
                path: "api-call")?
                .absoluteString == "http://127.0.0.1:8317/v0/management/api-call")
    }

    @Test
    func `settings default to loopback and require a management key`() throws {
        #expect(CLIProxyAPISettingsReader.apiKey(environment: [:]) == nil)
        #expect(CLIProxyAPISettingsReader.baseURL(environment: [:]) == CLIProxyAPISettingsReader.defaultBaseURL)
        #expect(throws: CLIProxyAPISettingsError.missingManagementKey) {
            try CLIProxyAPISettingsReader.resolve(environment: [:])
        }
        let settings = try CLIProxyAPISettingsReader.resolve(environment: [
            "CLIPROXYAPI_MANAGEMENT_KEY": "secret",
            "CLIPROXYAPI_AUTH_INDEX": "idx-1",
        ])
        #expect(settings.managementKey == "secret")
        #expect(settings.authIndex == "idx-1")
        #expect(settings.baseURL == CLIProxyAPISettingsReader.defaultBaseURL)
    }

    @Test
    func `aggregates Codex Antigravity and Grok quota from management api-call`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(for: request)
        }
        let settings = try CLIProxyAPISettings(
            baseURL: #require(URL(string: "http://127.0.0.1:8317")),
            managementKey: "secret",
            authIndex: nil)
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: settings,
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(snapshot.identity?.providerID == UsageProvider.cliproxyapi.instanceID)
        #expect(snapshot.identity?.accountOrganization == "3 accounts")
        #expect(snapshot.primary?.usedPercent == 40)
        #expect(snapshot.primary?.windowMinutes == 5 * 60)
        #expect(snapshot.secondary?.usedPercent == 25)
        #expect(snapshot.secondary?.windowMinutes == 7 * 24 * 60)
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-codex-5h",
            "cliproxyapi-codex-weekly",
            "cliproxyapi-grok-weekly",
            "cliproxyapi-antigravity-pro",
            "cliproxyapi-antigravity-flash",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Codex 5-hour",
            "Codex weekly",
            "Grok weekly",
            "Antigravity Pro",
            "Antigravity Flash",
        ])
        let usedPercents = try #require(snapshot.extraRateWindows?.map(\.window.usedPercent))
        let expectedPercents: [Double] = [40, 10, 25, 80, 10]
        #expect(usedPercents.count == expectedPercents.count)
        for (actual, expected) in zip(usedPercents, expectedPercents) {
            #expect(abs(actual - expected) < 0.0001)
        }
        #expect(snapshot.extraRateWindows?.map(\.window.windowMinutes) == [
            5 * 60,
            7 * 24 * 60,
            7 * 24 * 60,
            24 * 60,
            24 * 60,
        ])
    }

    @Test
    func `auth_index filter keeps a single credential`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(for: request)
        }
        let settings = try CLIProxyAPISettings(
            baseURL: #require(URL(string: "http://127.0.0.1:8317")),
            managementKey: "secret",
            authIndex: "idx-codex")
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: settings,
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(snapshot.identity?.accountEmail == "codex@example.com")
        #expect(snapshot.primary?.usedPercent == 40)
        #expect(snapshot.primary?.windowMinutes == 5 * 60)
        #expect(snapshot.secondary?.usedPercent == 10)
        #expect(snapshot.secondary?.windowMinutes == 7 * 24 * 60)
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-codex-5h",
            "cliproxyapi-codex-weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Codex 5-hour",
            "Codex weekly",
        ])
    }

    @Test
    func `codex weekly-only response does not promote weekly into primary`() async throws {
        let transport = Self.scriptedTransport(
            authFiles: """
            {
              "files": [
                {
                  "auth_index": "idx-codex-weekly",
                  "type": "codex",
                  "provider": "codex",
                  "email": "weekly@example.com",
                  "disabled": false
                }
              ]
            }
            """,
            log: CLIProxyAPICallLog())
        { _ in
            try Self.apiCallJSON("""
            {
              "plan_type": "plus",
              "rate_limit": {
                "primary_window": {
                  "used_percent": 42,
                  "reset_at": 1800500000,
                  "limit_window_seconds": 604800
                }
              }
            }
            """)
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 42)
        #expect(snapshot.secondary?.windowMinutes == 7 * 24 * 60)
        #expect(snapshot.extraRateWindows?.map(\.id) == ["cliproxyapi-codex-weekly"])
        #expect(snapshot.extraRateWindows?.map(\.title) == ["Codex weekly"])
    }

    @Test
    func `maps xAI auth files onto Grok weekly credits`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(for: request)
        }
        let settings = try CLIProxyAPISettings(
            baseURL: #require(URL(string: "http://127.0.0.1:8317")),
            managementKey: "secret",
            authIndex: "idx-grok")
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: settings,
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(snapshot.identity?.accountEmail == "grok@example.com")
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 25)
        #expect(snapshot.secondary?.windowMinutes == 7 * 24 * 60)
        #expect(snapshot.extraRateWindows?.map(\.id) == ["cliproxyapi-grok-weekly"])
        #expect(snapshot.extraRateWindows?.map(\.title) == ["Grok weekly"])
        #expect(snapshot.extraRateWindows?.first?.window.usedPercent == 25)
        #expect(snapshot.extraRateWindows?.first?.window.windowMinutes == 7 * 24 * 60)
    }

    @Test
    func `maps Grok monthly period into monthly extra window`() async throws {
        let now = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let start = formatter.string(from: now.addingTimeInterval(-2 * 86400))
        let end = formatter.string(from: now.addingTimeInterval(29 * 86400))
        let transport = Self.scriptedTransport(
            authFiles: """
            {
              "files": [
                {
                  "auth_index": "idx-grok-monthly",
                  "type": "grok",
                  "provider": "xai",
                  "email": "grok-monthly@example.com",
                  "disabled": false
                }
              ]
            }
            """,
            log: CLIProxyAPICallLog())
        { _ in
            try Self.apiCallJSON("""
            {
              "config": {
                "creditUsagePercent": 33,
                "currentPeriod": {
                  "type": "USAGE_PERIOD_TYPE_MONTHLY",
                  "start": "\(start)",
                  "end": "\(end)"
                }
              }
            }
            """)
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: transport,
            updatedAt: now)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.primary?.usedPercent == 33)
        #expect(snapshot.primary?.windowMinutes == 31 * 24 * 60)
        #expect(snapshot.extraRateWindows?.map(\.id) == ["cliproxyapi-grok-monthly"])
        #expect(snapshot.extraRateWindows?.map(\.title) == ["Grok monthly"])
        #expect(snapshot.extraRateWindows?.first?.window.windowMinutes == 31 * 24 * 60)
    }

    @Test
    func `descriptor exposes extra windows icon fallback and card flags`() {
        let descriptor = CLIProxyAPIProviderDescriptor.descriptor
        #expect(
            descriptor.metadata.creditsHint
                == "Reads Codex, Claude, Gemini, Antigravity, and Grok quota through CLIProxyAPI api-call.")
        #expect(descriptor.menuBarMetrics.namedExtras["cliproxyapi-codex-5h"] == "Codex 5-hour")
        #expect(descriptor.menuBarMetrics.namedExtras["cliproxyapi-codex-weekly"] == "Codex weekly")
        #expect(descriptor.menuBarMetrics.namedExtras["cliproxyapi-claude-5h"] == "Claude 5-hour")
        #expect(descriptor.menuBarMetrics.namedExtras["cliproxyapi-claude-weekly"] == "Claude weekly")
        #expect(descriptor.menuBarMetrics.namedExtras["cliproxyapi-grok-weekly"] == "Grok weekly")
        #expect(descriptor.presentation.menuCard.ignoresObservedQuotaResetBoundaries)
        #expect(descriptor.presentation.menuCard.replacesPrimaryAndSecondaryWithExtraRateWindows)
        #expect(descriptor.presentation.menuCard.showsExtraRateWindowPace)
        #expect(descriptor.presentation.menuCard.showsExtraRateWindowMarkers)

        let weekly = RateWindow(usedPercent: 25, windowMinutes: 7 * 24 * 60, resetsAt: nil, resetDescription: nil)
        let extra = NamedRateWindow(id: "cliproxyapi-grok-weekly", title: "Grok weekly", window: weekly)
        let weeklyOnly = UsageSnapshot(
            primary: nil,
            secondary: weekly,
            extraRateWindows: [extra],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(descriptor.presentation.extraRateWindows(snapshot: weeklyOnly) == [extra])
        let iconPair = descriptor.presentation.iconWindows(
            context: ProviderIconWindowContext(
                snapshot: weeklyOnly,
                secondaryOverrideWindowID: nil,
                now: Date(timeIntervalSince1970: 1_700_000_000)))
        #expect(iconPair.primary == weekly)
        #expect(iconPair.secondary == nil)
    }

    @Test
    func `maps Claude five-hour and weekly resets from the wrapped oauth usage call`() async throws {
        let log = CLIProxyAPICallLog()
        let managementKey = "mgmt-key-9f3a"
        let transport = Self.scriptedTransport(
            authFiles: Self.claudeOnlyAuthFiles,
            log: log)
        { call in
            guard Self.isClaudeUsageURL(call.url) else {
                return #"{"status_code":404,"body":"missing"}"#
            }
            return try Self.apiCallJSON(Self.claudeUsageJSON(
                sessionPercent: 37,
                weeklyPercent: 12,
                sessionReset: "2026-08-19T05:00:00Z",
                weeklyReset: "2026-08-25T00:00:00Z"))
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil, managementKey: managementKey),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

        let call = try #require(log.snapshot.first)
        #expect(log.snapshot.count == 1)
        #expect(call.requestMethod == "POST")
        #expect(call.requestURL.hasSuffix("/v0/management/api-call"))
        #expect(call.requestURL.contains("api.anthropic.com") == false)
        #expect(call.managementAuthorization == "Bearer \(managementKey)")
        #expect(call.authIndex == "idx-claude")
        #expect(call.method == "GET")
        let upstream = try #require(URL(string: call.url))
        #expect(upstream.scheme == "https")
        #expect(upstream.host == "api.anthropic.com")
        #expect(upstream.path == "/api/oauth/usage")
        #expect(call.headers["Authorization"] == "Bearer $TOKEN$")
        #expect(call.headers["anthropic-beta"] == "oauth-2025-04-20")
        #expect(call.rawBody.contains(managementKey) == false)

        #expect(snapshot.identity?.providerID == UsageProvider.cliproxyapi.instanceID)
        #expect(snapshot.identity?.accountEmail == "claude@example.com")
        #expect(snapshot.identity?.accountOrganization == "1 account")
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Claude 5-hour",
            "Claude weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.window.usedPercent) == [37, 12])
        #expect(snapshot.extraRateWindows?.map(\.window.windowMinutes) == [5 * 60, 7 * 24 * 60])
        #expect(snapshot.primary?.usedPercent == 37)
        #expect(snapshot.primary?.windowMinutes == 5 * 60)
        #expect(snapshot.primary?.resetsAt == Self.internetDate("2026-08-19T05:00:00Z"))
        #expect(snapshot.primary?.isSyntheticPlaceholder == false)
        #expect(snapshot.secondary?.usedPercent == 12)
        #expect(snapshot.secondary?.windowMinutes == 7 * 24 * 60)
        #expect(snapshot.secondary?.resetsAt == Self.internetDate("2026-08-25T00:00:00Z"))
        #expect(snapshot.secondary?.isSyntheticPlaceholder == false)
    }

    @Test
    func `maps Claude seven_day_oauth_apps fallback and anthropic alias`() async throws {
        let log = CLIProxyAPICallLog()
        let transport = Self.scriptedTransport(
            authFiles: """
            {
              "files": [
                {
                  "auth_index": "idx-anthropic",
                  "type": "oauth",
                  "provider": "anthropic",
                  "email": "anthropic@example.com",
                  "disabled": false
                }
              ]
            }
            """,
            log: log)
        { call in
            guard Self.isClaudeUsageURL(call.url) else {
                return #"{"status_code":404,"body":"missing"}"#
            }
            return try Self.apiCallJSON("""
            {
              "five_hour": { "utilization": 105, "resets_at": "2026-08-19T05:00:00.250Z" },
              "seven_day_oauth_apps": { "utilization": 48, "resets_at": "2026-08-25T00:00:00Z" }
            }
            """)
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(log.snapshot.map(\.authIndex) == ["idx-anthropic"])
        #expect(snapshot.primary?.usedPercent == 100)
        #expect(snapshot.primary?.resetsAt != nil)
        #expect(snapshot.secondary?.usedPercent == 48)
        #expect(snapshot.secondary?.resetsAt == Self.internetDate("2026-08-25T00:00:00Z"))
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.window.usedPercent) == [100, 48])
    }

    @Test
    func `sorts mixed Claude and Codex accounts and keeps the highest windows`() async throws {
        let log = CLIProxyAPICallLog()
        let transport = Self.scriptedTransport(
            authFiles: Self.mixedClaudeCodexAuthFiles,
            log: log)
        { call in
            if Self.isClaudeUsageURL(call.url) {
                return try Self.apiCallJSON(Self.claudeUsageJSON(
                    sessionPercent: 20,
                    weeklyPercent: 80,
                    sessionReset: "2026-08-19T05:00:00Z",
                    weeklyReset: "2026-08-25T00:00:00Z"))
            }
            if call.url.contains("chatgpt.com") {
                return try Self.apiCallJSON(Self.mixedCodexUsageJSON)
            }
            return #"{"status_code":404,"body":"missing"}"#
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(log.snapshot.map(\.authIndex) == ["idx-claude", "idx-codex"])
        #expect(snapshot.identity?.accountEmail == nil)
        #expect(snapshot.identity?.accountOrganization == "2 accounts")
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-codex-5h",
            "cliproxyapi-codex-weekly",
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Codex 5-hour",
            "Codex weekly",
            "Claude 5-hour",
            "Claude weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.window.usedPercent) == [55, 10, 20, 80])
        #expect(snapshot.extraRateWindows?.map(\.window.windowMinutes) == [
            5 * 60,
            7 * 24 * 60,
            5 * 60,
            7 * 24 * 60,
        ])
        #expect(snapshot.primary?.usedPercent == 55)
        #expect(snapshot.secondary?.usedPercent == 80)
        #expect(snapshot.secondary?.windowMinutes == 7 * 24 * 60)
    }

    @Test
    func `recognizes Claude by type or provider aggregates multiple accounts and skips disabled auth`() async throws {
        let log = CLIProxyAPICallLog()
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: Self.claudeIdentityTransport(log: log),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(log.snapshot.map(\.authIndex) == ["idx-provider", "idx-type"])
        #expect(log.snapshot.allSatisfy { Self.isClaudeUsageURL($0.url) })
        #expect(snapshot.identity?.accountOrganization == "2 accounts")
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Claude 5-hour",
            "Claude weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.window.usedPercent) == [34, 61])
        #expect(snapshot.primary?.usedPercent == 34)
        #expect(snapshot.secondary?.usedPercent == 61)
        #expect(snapshot.extraRateWindows?.contains { $0.window.usedPercent == 99 } == false)
    }

    @Test
    func `rejects refresh when all auth files are disabled`() async throws {
        let log = CLIProxyAPICallLog()
        let transport = Self.scriptedTransport(
            authFiles: """
            {
              "files": [
                {
                  "auth_index": "idx-disabled-1",
                  "type": "claude",
                  "provider": "claude",
                  "email": "disabled@example.com",
                  "disabled": true
                }
              ]
            }
            """,
            log: log)
        { _ in
            try Self.apiCallJSON(Self.claudeUsageJSON(
                sessionPercent: 10,
                weeklyPercent: 10,
                sessionReset: "2026-08-19T05:00:00Z",
                weeklyReset: "2026-08-25T00:00:00Z"))
        }
        await #expect(throws: CLIProxyAPIError.self) {
            try await CLIProxyAPIUsageFetcher.fetchUsage(
                settings: Self.settings(authIndex: nil),
                transport: transport,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
        #expect(log.snapshot.isEmpty)
    }

    @Test
    func `breaks equal-usage ties deterministically by earliest reset time`() async throws {
        let transport = Self.scriptedTransport(
            authFiles: """
            {
              "files": [
                {
                  "auth_index": "idx-later",
                  "type": "claude",
                  "provider": "claude",
                  "email": "a@example.com",
                  "disabled": false
                },
                {
                  "auth_index": "idx-earlier",
                  "type": "claude",
                  "provider": "claude",
                  "email": "b@example.com",
                  "disabled": false
                }
              ]
            }
            """,
            log: CLIProxyAPICallLog())
        { call in
            if call.authIndex == "idx-later" {
                return try Self.apiCallJSON(Self.claudeUsageJSON(
                    sessionPercent: 50,
                    weeklyPercent: 30,
                    sessionReset: "2026-08-19T08:00:00Z",
                    weeklyReset: "2026-08-27T00:00:00Z"))
            }
            return try Self.apiCallJSON(Self.claudeUsageJSON(
                sessionPercent: 50,
                weeklyPercent: 30,
                sessionReset: "2026-08-19T05:00:00Z",
                weeklyReset: "2026-08-25T00:00:00Z"))
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(snapshot.primary?.resetsAt == Self.internetDate("2026-08-19T05:00:00Z"))
        #expect(snapshot.secondary?.resetsAt == Self.internetDate("2026-08-25T00:00:00Z"))
        #expect(snapshot.extraRateWindows?.first?.window.resetsAt == Self.internetDate("2026-08-19T05:00:00Z"))
        #expect(snapshot.extraRateWindows?.last?.window.resetsAt == Self.internetDate("2026-08-25T00:00:00Z"))
    }

    @Test
    func `auth_index selects an enabled Claude credential and rejects a disabled one`() async throws {
        let selected = CLIProxyAPICallLog()
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: "idx-type"),
            transport: Self.claudeIdentityTransport(log: selected),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(selected.snapshot.map(\.authIndex) == ["idx-type"])
        #expect(snapshot.identity?.accountEmail == "type-claude@example.com")
        #expect(snapshot.identity?.accountOrganization == "1 account")
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
        ])
        #expect(snapshot.primary?.usedPercent == 21)
        #expect(snapshot.secondary?.usedPercent == 61)

        let disabled = CLIProxyAPICallLog()
        await #expect(throws: CLIProxyAPIError.self) {
            try await CLIProxyAPIUsageFetcher.fetchUsage(
                settings: Self.settings(authIndex: "idx-disabled"),
                transport: Self.claudeIdentityTransport(log: disabled),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
        #expect(disabled.snapshot.isEmpty)
    }

    @Test
    func `Claude upstream rejection does not become zero usage`() async throws {
        let transport = Self.scriptedTransport(
            authFiles: Self.claudeOnlyAuthFiles,
            log: CLIProxyAPICallLog())
        { _ in
            #"{"status_code":401,"body":"rejected"}"#
        }
        await #expect(throws: CLIProxyAPIError.self) {
            try await CLIProxyAPIUsageFetcher.fetchUsage(
                settings: Self.settings(authIndex: nil),
                transport: transport,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
    }

    @Test
    func `Claude upstream rejection keeps a successful Codex account`() async throws {
        let transport = Self.scriptedTransport(
            authFiles: Self.mixedClaudeCodexAuthFiles,
            log: CLIProxyAPICallLog())
        { call in
            if Self.isClaudeUsageURL(call.url) {
                return #"{"status_code":401,"body":"rejected"}"#
            }
            if call.url.contains("chatgpt.com") {
                return try Self.apiCallJSON(Self.mixedCodexUsageJSON)
            }
            return #"{"status_code":404,"body":"missing"}"#
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: nil),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(snapshot.identity?.accountEmail == "codex@example.com")
        #expect(snapshot.identity?.accountOrganization == "1 account")
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-codex-5h",
            "cliproxyapi-codex-weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Codex 5-hour",
            "Codex weekly",
        ])
        #expect(snapshot.extraRateWindows?.map(\.window.usedPercent) == [55, 10])
        #expect(snapshot.primary?.usedPercent == 55)
        #expect(snapshot.secondary?.usedPercent == 10)
        #expect(snapshot.primary?.usedPercent != 0)
    }

    @Test
    func `antigravity-only falls back to daily quota for primary and keeps secondary nil`() async throws {
        let transport = ProviderHTTPTransportHandler { request in
            try Self.response(for: request)
        }
        let snapshot = try await CLIProxyAPIUsageFetcher.fetchUsage(
            settings: Self.settings(authIndex: "idx-ag"),
            transport: transport,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(snapshot.primary?.usedPercent == 80)
        #expect(snapshot.primary?.windowMinutes == 24 * 60)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "cliproxyapi-antigravity-pro",
            "cliproxyapi-antigravity-flash",
        ])
        #expect(snapshot.extraRateWindows?.map(\.title) == [
            "Antigravity Pro",
            "Antigravity Flash",
        ])
    }
}

extension CLIProxyAPIUsageFetcherTests {
    private static func response(for request: URLRequest) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let path = url.path
        if path.hasSuffix("/auth-files") {
            return try self.http(Self.authFilesJSON)
        }
        if path.hasSuffix("/api-call") {
            let body = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if body.contains("chatgpt.com") {
                return try self.http(Self.apiCallJSON(Self.codexUsageJSON))
            }
            if body.contains("cli-chat-proxy.grok.com") {
                return try self.http(Self.apiCallJSON(Self.grokCreditsJSON))
            }
            if body.contains("retrieveUserQuota") {
                return try self.http(Self.apiCallJSON(Self.geminiQuotaJSON))
            }
            if body.contains("loadCodeAssist") {
                return try self.http(Self.apiCallJSON(#"{"cloudaicompanionProject":"proj-1"}"#))
            }
            return try self.http(#"{"status_code":404,"body":"missing"}"#)
        }
        throw URLError(.badURL)
    }

    private static func http(_ json: String, status: Int = 200) throws -> (Data, URLResponse) {
        let url = try #require(URL(string: "http://127.0.0.1:8317/v0/management/x"))
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        return (Data(json.utf8), response)
    }

    private static func apiCallJSON(_ upstream: String) throws -> String {
        let payload: [String: Any] = ["status_code": 200, "body": upstream]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try #require(String(bytes: data, encoding: .utf8))
    }

    private static let authFilesJSON = """
    {
      "files": [
        {
          "auth_index": "idx-codex",
          "type": "codex",
          "provider": "codex",
          "email": "codex@example.com",
          "disabled": false,
          "id_token": { "chatgpt_account_id": "acct-1", "plan_type": "plus" }
        },
        {
          "auth_index": "idx-ag",
          "type": "antigravity",
          "provider": "antigravity",
          "email": "ag@example.com",
          "disabled": false
        },
        {
          "auth_index": "idx-grok",
          "type": "xai",
          "provider": "xai",
          "email": "grok@example.com",
          "disabled": false
        },
        {
          "auth_index": "idx-copilot",
          "type": "github-copilot",
          "provider": "github-copilot",
          "email": "skip@example.com",
          "disabled": false
        }
      ]
    }
    """

    private static let codexUsageJSON = """
    {
      "plan_type": "plus",
      "rate_limit": {
        "primary_window": {
          "used_percent": 40,
          "reset_at": 1800000000,
          "limit_window_seconds": 18000
        },
        "secondary_window": {
          "used_percent": 10,
          "reset_at": 1800500000,
          "limit_window_seconds": 604800
        }
      }
    }
    """

    private static let grokCreditsJSON = """
    {
      "config": {
        "creditUsagePercent": 25,
        "currentPeriod": {
          "type": "USAGE_PERIOD_TYPE_WEEKLY",
          "end": "2026-08-25T00:00:00Z"
        }
      }
    }
    """

    private static let geminiQuotaJSON = """
    {
      "buckets": [
        { "modelId": "gemini-3-pro", "remainingFraction": 0.2, "resetTime": "2026-08-19T00:00:00Z" },
        { "modelId": "gemini-3-flash", "remainingFraction": 0.9, "resetTime": "2026-08-19T12:00:00Z" }
      ]
    }
    """

    private final class CLIProxyAPICallLog: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [CLIProxyAPICall] = []

        func append(_ call: CLIProxyAPICall) {
            self.lock.lock()
            self.calls.append(call)
            self.lock.unlock()
        }

        var snapshot: [CLIProxyAPICall] {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.calls
        }
    }

    private struct CLIProxyAPICall: Sendable {
        let requestURL: String
        let requestMethod: String
        let managementAuthorization: String?
        let authIndex: String
        let method: String
        let url: String
        let headers: [String: String]
        let rawBody: String
    }

    private static func settings(
        authIndex: String?,
        managementKey: String = "mgmt-key-9f3a") throws -> CLIProxyAPISettings
    {
        try CLIProxyAPISettings(
            baseURL: #require(URL(string: "http://127.0.0.1:8317")),
            managementKey: managementKey,
            authIndex: authIndex)
    }

    private static func internetDate(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    private static func isClaudeUsageURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw) else { return false }
        return url.scheme == "https" && url.host == "api.anthropic.com" && url.path == "/api/oauth/usage"
    }

    private static func scriptedTransport(
        authFiles: String,
        log: CLIProxyAPICallLog,
        apiCall: @escaping @Sendable (CLIProxyAPICall) throws -> String) -> ProviderHTTPTransportHandler
    {
        ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            if url.path.hasSuffix("/auth-files") {
                return try Self.http(authFiles)
            }
            if url.path.hasSuffix("/api-call") {
                let call = try Self.decodeAPICall(request)
                log.append(call)
                return try Self.http(apiCall(call))
            }
            throw URLError(.badURL)
        }
    }

    private static func claudeIdentityTransport(log: CLIProxyAPICallLog) -> ProviderHTTPTransportHandler {
        self.scriptedTransport(authFiles: self.claudeIdentityAuthFiles, log: log) { call in
            guard Self.isClaudeUsageURL(call.url) else {
                return #"{"status_code":404,"body":"missing"}"#
            }
            let payload = switch call.authIndex {
            case "idx-provider":
                Self.claudeUsageJSON(
                    sessionPercent: 34,
                    weeklyPercent: 8,
                    sessionReset: "2026-08-19T05:00:00Z",
                    weeklyReset: "2026-08-25T00:00:00Z")
            case "idx-type":
                Self.claudeUsageJSON(
                    sessionPercent: 21,
                    weeklyPercent: 61,
                    sessionReset: "2026-08-19T06:00:00Z",
                    weeklyReset: "2026-08-26T00:00:00Z")
            default:
                Self.claudeUsageJSON(
                    sessionPercent: 99,
                    weeklyPercent: 99,
                    sessionReset: "2026-08-19T07:00:00Z",
                    weeklyReset: "2026-08-27T00:00:00Z")
            }
            return try Self.apiCallJSON(payload)
        }
    }

    private static func decodeAPICall(_ request: URLRequest) throws -> CLIProxyAPICall {
        let data = try #require(request.httpBody)
        let parsed = try JSONSerialization.jsonObject(with: data)
        let object = try #require(parsed as? [String: Any])
        let headerObject = try #require(object["header"] as? [String: Any])
        var headers: [String: String] = [:]
        for (key, value) in headerObject {
            headers[key] = try #require(value as? String)
        }
        return try CLIProxyAPICall(
            requestURL: #require(request.url?.absoluteString),
            requestMethod: request.httpMethod ?? "",
            managementAuthorization: request.value(forHTTPHeaderField: "Authorization"),
            authIndex: #require(object["auth_index"] as? String),
            method: #require(object["method"] as? String),
            url: #require(object["url"] as? String),
            headers: headers,
            rawBody: #require(String(bytes: data, encoding: .utf8)))
    }

    private static func claudeUsageJSON(
        sessionPercent: Double,
        weeklyPercent: Double,
        sessionReset: String,
        weeklyReset: String) -> String
    {
        """
        {
          "five_hour": { "utilization": \(sessionPercent), "resets_at": "\(sessionReset)" },
          "seven_day": { "utilization": \(weeklyPercent), "resets_at": "\(weeklyReset)" }
        }
        """
    }

    private static let claudeOnlyAuthFiles = """
    {
      "files": [
        {
          "auth_index": "idx-claude",
          "type": "claude",
          "provider": "claude",
          "email": "claude@example.com",
          "disabled": false
        }
      ]
    }
    """

    private static let claudeIdentityAuthFiles = """
    {
      "files": [
        {
          "auth_index": "idx-type",
          "type": "claude",
          "provider": "custom",
          "email": "type-claude@example.com",
          "disabled": false
        },
        {
          "auth_index": "idx-provider",
          "type": "oauth",
          "provider": "claude",
          "email": "provider-claude@example.com",
          "disabled": false
        },
        {
          "auth_index": "idx-disabled",
          "type": "claude",
          "provider": "claude",
          "email": "disabled-claude@example.com",
          "disabled": true
        }
      ]
    }
    """

    private static let mixedClaudeCodexAuthFiles = """
    {
      "files": [
        {
          "auth_index": "idx-codex",
          "type": "codex",
          "provider": "codex",
          "email": "codex@example.com",
          "disabled": false
        },
        {
          "auth_index": "idx-claude",
          "type": "claude",
          "provider": "claude",
          "email": "claude@example.com",
          "disabled": false
        }
      ]
    }
    """

    private static let mixedCodexUsageJSON = """
    {
      "plan_type": "plus",
      "rate_limit": {
        "primary_window": {
          "used_percent": 55,
          "reset_at": 1800000000,
          "limit_window_seconds": 18000
        },
        "secondary_window": {
          "used_percent": 10,
          "reset_at": 1800500000,
          "limit_window_seconds": 604800
        }
      }
    }
    """
}
