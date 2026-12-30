import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI

@MainActor
@Suite(.serialized)
struct CLIProxyAPIMenuCardAndCLITests {
    @Test
    func `menu card replaces generic lanes with per-provider 5h and weekly metrics with pace and markers`() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let snapshot = Self.mixedSnapshot(now: now)
        let model = try Self.makeMenuCardModel(
            snapshot: snapshot,
            now: now,
            quotaWarningThresholds: [.session: [50, 20], .weekly: [60, 25]],
            workDaysPerWeek: 5)

        #expect(model.placeholder == nil)
        #expect(model.metrics.map(\.id) == [
            "cliproxyapi-codex-5h",
            "cliproxyapi-codex-weekly",
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
            "cliproxyapi-grok-weekly",
        ])
        #expect(model.metrics.map(\.title) == [
            "Codex 5-hour",
            "Codex weekly",
            "Claude 5-hour",
            "Claude weekly",
            "Grok weekly",
        ])

        for id in ["cliproxyapi-codex-5h", "cliproxyapi-claude-5h"] {
            let metric = try #require(model.metrics.first { $0.id == id })
            #expect(metric.warningMarkerPercents == [50, 20])
            #expect(metric.workdayMarkerPercents.isEmpty)
            #expect(metric.pacePercent != nil)
            #expect(metric.detailLeftText != nil)
            #expect(metric.detailRightText != nil)
            #expect(metric.detailIsPaceDerived)
        }

        for id in ["cliproxyapi-codex-weekly", "cliproxyapi-claude-weekly", "cliproxyapi-grok-weekly"] {
            let metric = try #require(model.metrics.first { $0.id == id })
            #expect(metric.warningMarkerPercents == [60, 25])
            #expect(metric.workdayMarkerPercents == [20, 40, 60, 80])
            #expect(metric.pacePercent != nil)
            #expect(metric.detailLeftText != nil)
            #expect(metric.detailRightText != nil)
            #expect(metric.detailIsPaceDerived)
        }

        let paceHidden = try Self.makeMenuCardModel(
            snapshot: snapshot,
            now: now,
            quotaWarningThresholds: [.session: [50, 20], .weekly: [60, 25]],
            workDaysPerWeek: 5,
            paceVisible: false)
        for metric in paceHidden.metrics {
            #expect(metric.pacePercent == nil)
            #expect(metric.detailLeftText == nil)
            #expect(metric.detailRightText == nil)
        }
        let codexWeeklyHiddenPace = try #require(paceHidden.metrics.first { $0.id == "cliproxyapi-codex-weekly" })
        #expect(codexWeeklyHiddenPace.warningMarkerPercents == [60, 25])
        #expect(codexWeeklyHiddenPace.workdayMarkerPercents == [20, 40, 60, 80])
    }

    @Test
    func `menu card renders Grok-only weekly snapshot cleanly without placeholder`() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let grokWeekly = RateWindow(
            usedPercent: 15,
            windowMinutes: 7 * 24 * 60,
            resetsAt: now.addingTimeInterval(3.5 * 24 * 3600),
            resetDescription: nil)
        let snapshot = UsageSnapshot(
            primary: nil,
            secondary: grokWeekly,
            extraRateWindows: [
                NamedRateWindow(
                    id: "cliproxyapi-grok-weekly",
                    title: "Grok weekly",
                    window: grokWeekly),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: UsageProvider.cliproxyapi.instanceID,
                accountEmail: nil,
                accountOrganization: "1 account",
                loginMethod: "cliproxy-api"))

        let model = try Self.makeMenuCardModel(
            snapshot: snapshot,
            now: now,
            quotaWarningThresholds: [.session: [50, 20], .weekly: [50, 20]],
            workDaysPerWeek: 5)

        #expect(model.placeholder == nil)
        #expect(model.hasUsageContent)
        #expect(model.metrics.map(\.id) == ["cliproxyapi-grok-weekly"])
        let metric = try #require(model.metrics.first)
        #expect(metric.title == "Grok weekly")
        #expect(metric.percent == 85)
        #expect(metric.warningMarkerPercents == [50, 20])
        #expect(metric.workdayMarkerPercents == [20, 40, 60, 80])
        #expect(metric.pacePercent != nil)
        #expect(metric.detailLeftText != nil)
        #expect(metric.detailRightText != nil)
    }

    @Test
    func `menu card falls back to primary and secondary when extra rate windows are empty`() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        for extras: [NamedRateWindow]? in [nil, []] {
            let snapshot = UsageSnapshot(
                primary: RateWindow(
                    usedPercent: 40,
                    windowMinutes: 5 * 60,
                    resetsAt: now.addingTimeInterval(2 * 3600),
                    resetDescription: nil),
                secondary: RateWindow(
                    usedPercent: 20,
                    windowMinutes: 7 * 24 * 60,
                    resetsAt: now.addingTimeInterval(4 * 24 * 3600),
                    resetDescription: nil),
                extraRateWindows: extras,
                updatedAt: now)

            let model = try Self.makeMenuCardModel(snapshot: snapshot, now: now)
            #expect(model.metrics.map(\.id) == ["primary", "secondary"])
        }
    }

    @Test
    func `menu descriptor, CLI renderer, and dashboard replace generic lanes with per-provider windows`() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let snapshot = Self.mixedSnapshot(now: now)
        let settings = testSettingsStore(
            suiteName: "CLIProxyAPIMenuCardAndCLITests-descriptor",
            userDefaults: InMemoryUserDefaults())
        settings.statusChecksEnabled = false
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        store._setSnapshotForTesting(snapshot, provider: .cliproxyapi)

        let descriptor = MenuDescriptor.build(
            provider: .cliproxyapi,
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updateReady: false,
            includeContextualActions: false,
            now: now)
        let lines = Self.textLines(from: descriptor)
        for expected in [
            "Codex 5-hour:",
            "Codex weekly:",
            "Claude 5-hour:",
            "Claude weekly:",
            "Grok weekly:",
        ] {
            #expect(lines.contains { $0.hasPrefix(expected) }, "Missing \(expected) in \(lines)")
        }
        #expect(!lines.contains { $0.hasPrefix("Session:") })
        #expect(!lines.contains { $0.hasPrefix("Weekly:") })

        CodexBarLocalizationOverride.$appLanguage.withValue("zh-Hans") {
            let zhDescriptor = MenuDescriptor.build(
                provider: .cliproxyapi,
                store: store,
                settings: settings,
                account: AccountInfo(email: nil, plan: nil),
                updateReady: false,
                includeContextualActions: false,
                now: now)
            let zhLines = Self.textLines(from: zhDescriptor)
            for expected in ["Codex 5 小时:", "Codex 每周:", "Claude 5 小时:", "Claude 每周:", "Grok 每周:"] {
                #expect(zhLines.contains { $0.hasPrefix(expected) }, "Missing \(expected) in \(zhLines)")
            }
            #expect(!zhLines.contains { $0.hasPrefix("会话:") || $0.hasPrefix("每周:") })
        }

        let cliText = CLIRenderer.renderText(
            provider: .cliproxyapi,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(
                header: "CLIProxyAPI",
                status: nil,
                useColor: false,
                resetStyle: .countdown),
            now: now)
        for expected in ["Codex 5-hour:", "Codex weekly:", "Claude 5-hour:", "Claude weekly:", "Grok weekly:"] {
            #expect(cliText.contains(expected), "Missing \(expected) in CLI text:\n\(cliText)")
        }
        #expect(!cliText.contains("Session:"))
        #expect(!cliText.contains("Weekly:"))

        let cardMetrics = CLIRenderer.collectCardMetrics(
            provider: .cliproxyapi,
            snapshot: snapshot,
            resetStyle: .countdown,
            now: now)
        #expect(cardMetrics.map(\.label) == [
            "Codex 5-hour",
            "Codex weekly",
            "Claude 5-hour",
            "Claude weekly",
            "Grok weekly",
        ])

        let dashboardWindows = try Self.dashboardWindows(for: snapshot, now: now)
        #expect(dashboardWindows.map { $0["kind"] as? String } == [
            "cliproxyapi-codex-5h",
            "cliproxyapi-codex-weekly",
            "cliproxyapi-claude-5h",
            "cliproxyapi-claude-weekly",
            "cliproxyapi-grok-weekly",
        ])
        #expect(dashboardWindows.map { $0["label"] as? String } == [
            "Codex 5-hour",
            "Codex weekly",
            "Claude 5-hour",
            "Claude weekly",
            "Grok weekly",
        ])

        let fallbackSnapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 30, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 10, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            extraRateWindows: nil,
            updatedAt: now)
        let fallbackMetrics = CLIRenderer.collectCardMetrics(
            provider: .cliproxyapi,
            snapshot: fallbackSnapshot,
            resetStyle: .countdown,
            now: now)
        #expect(fallbackMetrics.map(\.label) == ["Session", "Weekly"])
        let fallbackDashboard = try Self.dashboardWindows(for: fallbackSnapshot, now: now)
        #expect(fallbackDashboard.map { $0["label"] as? String } == ["Session", "Weekly"])
    }

    @Test
    func `zh-Hans and zh-Hant localizations cover CLIProxyAPI quota titles and Claude settings copy`() throws {
        let settings = testSettingsStore(
            suiteName: "CLIProxyAPIMenuCardAndCLITests-settings",
            userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let context = ProviderSettingsContext(
            provider: .cliproxyapi,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in },
            lastAppActiveRunAt: { _ in nil },
            setLastAppActiveRunAt: { _, _ in },
            requestConfirmation: { _ in })
        let authField = try #require(
            CLIProxyAPIProviderImplementation().settingsFields(context: context)
                .first { $0.id == "cliproxyapi-auth-index" })
        #expect(authField.subtitle ==
            "Limit refresh to one credential. Empty scans Codex, Claude, Gemini, Antigravity, and Grok.")

        let scanKey = "Limit refresh to one credential. Empty scans Codex, Claude, Gemini, Antigravity, and Grok."
        let readKey = "Reads Codex, Claude, Gemini, Antigravity, and Grok quota through CLIProxyAPI api-call."

        CodexBarLocalizationOverride.$appLanguage.withValue("zh-Hans") {
            #expect(L("Codex 5-hour") == "Codex 5 小时")
            #expect(L("Codex weekly") == "Codex 每周")
            #expect(L("Claude 5-hour") == "Claude 5 小时")
            #expect(L("Claude weekly") == "Claude 每周")
            #expect(L("Grok weekly") == "Grok 每周")
            #expect(L("Grok monthly") == "Grok 每月")
            #expect(L("Gemini Pro") == "Gemini Pro")
            #expect(L("Gemini Flash") == "Gemini Flash")
            #expect(L("Antigravity Pro") == "Antigravity Pro")
            #expect(L("Antigravity Flash") == "Antigravity Flash")
            #expect(L(scanKey).contains("Claude"))
            #expect(L(scanKey) != scanKey)
            #expect(L(readKey).contains("Claude"))
            #expect(L(readKey) != readKey)
        }

        CodexBarLocalizationOverride.$appLanguage.withValue("zh-Hant") {
            #expect(L("Codex 5-hour") == "Codex 5 小時")
            #expect(L("Codex weekly") == "Codex 每週")
            #expect(L("Claude 5-hour") == "Claude 5 小時")
            #expect(L("Claude weekly") == "Claude 每週")
            #expect(L("Grok weekly") == "Grok 每週")
            #expect(L("Grok monthly") == "Grok 每月")
            #expect(L(scanKey).contains("Claude"))
            #expect(L(scanKey) != scanKey)
            #expect(L(readKey).contains("Claude"))
            #expect(L(readKey) != readKey)
        }
    }

    private static func mixedSnapshot(now: Date) -> UsageSnapshot {
        let codex5h = RateWindow(
            usedPercent: 20,
            windowMinutes: 5 * 60,
            resetsAt: now.addingTimeInterval(2 * 3600),
            resetDescription: nil)
        let codexWeekly = RateWindow(
            usedPercent: 20,
            windowMinutes: 7 * 24 * 60,
            resetsAt: now.addingTimeInterval(3.5 * 24 * 3600),
            resetDescription: nil)
        let claude5h = RateWindow(
            usedPercent: 80,
            windowMinutes: 5 * 60,
            resetsAt: now.addingTimeInterval(2 * 3600),
            resetDescription: nil)
        let claudeWeekly = RateWindow(
            usedPercent: 75,
            windowMinutes: 7 * 24 * 60,
            resetsAt: now.addingTimeInterval(3.5 * 24 * 3600),
            resetDescription: nil)
        let grokWeekly = RateWindow(
            usedPercent: 15,
            windowMinutes: 7 * 24 * 60,
            resetsAt: now.addingTimeInterval(3.5 * 24 * 3600),
            resetDescription: nil)
        return UsageSnapshot(
            primary: claude5h,
            secondary: claudeWeekly,
            extraRateWindows: [
                NamedRateWindow(id: "cliproxyapi-codex-5h", title: "Codex 5-hour", window: codex5h),
                NamedRateWindow(id: "cliproxyapi-codex-weekly", title: "Codex weekly", window: codexWeekly),
                NamedRateWindow(id: "cliproxyapi-claude-5h", title: "Claude 5-hour", window: claude5h),
                NamedRateWindow(id: "cliproxyapi-claude-weekly", title: "Claude weekly", window: claudeWeekly),
                NamedRateWindow(id: "cliproxyapi-grok-weekly", title: "Grok weekly", window: grokWeekly),
            ],
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: UsageProvider.cliproxyapi.instanceID,
                accountEmail: nil,
                accountOrganization: "3 accounts",
                loginMethod: "cliproxy-api"))
    }

    private static func makeMenuCardModel(
        snapshot: UsageSnapshot,
        now: Date,
        quotaWarningThresholds: [QuotaWarningWindow: [Int]] = [:],
        workDaysPerWeek: Int? = nil,
        paceVisible: Bool = true) throws -> UsageMenuCardView.Model
    {
        let metadata = try #require(ProviderDefaults.metadata[.cliproxyapi])
        return UsageMenuCardView.Model.make(.init(
            provider: .cliproxyapi,
            metadata: metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            quotaWarningThresholds: quotaWarningThresholds,
            workDaysPerWeek: workDaysPerWeek,
            paceVisible: paceVisible,
            now: now))
    }

    private static func textLines(from descriptor: MenuDescriptor) -> [String] {
        descriptor.sections.flatMap(\.entries).compactMap { entry -> String? in
            guard case let .text(text, _) = entry else { return nil }
            return text
        }
    }

    private static func dashboardWindows(for usage: UsageSnapshot, now: Date) throws -> [[String: Any]] {
        let payload = ProviderPayload(
            provider: .cliproxyapi,
            account: nil,
            version: nil,
            source: "cliproxy-api",
            status: nil,
            usage: usage,
            credits: nil,
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil)
        let snapshot = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: [payload],
            costPayloads: [],
            config: CodexBarConfig(providers: [ProviderConfig(id: .cliproxyapi, enabled: true)]),
            identityMode: .redacted,
            generatedAt: now,
            refreshInterval: 60,
            codexBarVersion: nil)
        let json = try #require(CodexBarCLI.encodeJSON(snapshot, pretty: false))
        let data = try #require(json.data(using: .utf8))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let provider = try #require((object["providers"] as? [[String: Any]])?.first)
        return try #require(provider["windows"] as? [[String: Any]])
    }
}
