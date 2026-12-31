import CodexBarCore
import Foundation

struct CursorProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .cursor
    let supportsLoginFlow: Bool = true

    func makeRuntime() -> (any ProviderRuntime)? {
        CursorProviderRuntime()
    }

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        // Cursor's source is always its web dashboard (versionDetector: nil), so a Version row could
        // only ever read "not detected" and suggest a detection that never ran (#4769).
        ProviderPresentation(showsVersionInSettings: false) { _ in "web" }
    }

    @MainActor
    func observeSettings(_ settings: SettingsStore) {
        _ = settings.cursorCookieSource
        _ = settings.cursorCookieHeader
        _ = settings.cursorProxyURL
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        !support.requiresManualCookieSource || !context.settings.tokenAccounts(for: context.provider).isEmpty
            || context.settings.cursorCookieSource == .manual
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        if settings.cursorCookieSource != .manual {
            settings.cursorCookieSource = .manual
        }
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            ProviderCookieSourceUI.picker(
                id: "cursor-cookie-source",
                context: context,
                source: \.cursorCookieSource,
                allowsOff: false,
                subtitles: {
                    .init(
                        auto: L("Automatic imports browser cookies or stored sessions."),
                        manual: L("Paste a Cookie header from %@.", "a cursor.com request"),
                        off: L("%@ cookies are disabled.", "Cursor"))
                },
                trailingText: {
                    ProviderCookieRefreshAction.trailingText(
                        provider: .cursor,
                        cookieSource: context.settings.cursorCookieSource,
                        context: context)
                },
                trailingActions: [
                    ProviderCookieRefreshAction.descriptor(
                        provider: .cursor,
                        cookieSource: { context.settings.cursorCookieSource },
                        context: context),
                ]),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        let validationMessage: String?
        do {
            _ = try CursorProxyConfiguration.parse(context.settings.cursorProxyURL)
            validationMessage = nil
        } catch {
            validationMessage = error.localizedDescription
        }
        return [
            ProviderSettingsFieldDescriptor(
                id: "cursor-proxy-url",
                title: "Proxy URL",
                subtitle: "Optional. Routes Cursor API requests through an HTTP, HTTPS, or SOCKS5 proxy. " +
                    "Can also be set via CURSOR_PROXY_URL.",
                footerText: validationMessage,
                kind: .plain,
                placeholder: "http://127.0.0.1:17986",
                binding: context.binding(\.cursorProxyURL),
                actions: [],
                isVisible: nil),
        ]
    }

    @MainActor
    func runLoginFlow(context: ProviderLoginContext) async -> Bool {
        await context.controller.runCursorLoginFlow()
    }

    @MainActor
    func appendUsageMenuEntries(context: ProviderMenuUsageContext, entries: inout [ProviderMenuEntry]) {
        guard context.settings.showOptionalCreditsAndExtraUsage,
              let cost = context.snapshot?.providerCost,
              cost.currencyCode != "Quota"
        else { return }
        let used = UsageFormatter.convertedCostString(
            cost.used,
            preferredCurrency: context.settings.preferredCurrencyCode,
            providerCurrency: cost.currencyCode)
        if cost.limit > 0 {
            let limitStr = UsageFormatter.convertedCostString(
                cost.limit,
                preferredCurrency: context.settings.preferredCurrencyCode,
                providerCurrency: cost.currencyCode)
            entries.append(.text(String(format: L("cursor_on_demand_with_limit"), used, limitStr), .primary))
        } else {
            entries.append(.text(String(format: L("cursor_on_demand"), used), .primary))
        }
    }
}
