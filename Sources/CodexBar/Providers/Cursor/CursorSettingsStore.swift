import CodexBarCore
import Foundation

extension SettingsStore {
    var cursorCookieHeader: String {
        get { self[providerConfig: .cursor, field: .cookieHeader] }
        set { self[providerConfig: .cursor, field: .cookieHeader] = newValue }
    }

    var cursorCookieSource: ProviderCookieSource {
        get { self.resolvedCookieSource(provider: .cursor, fallback: .auto) }
        set { self.setCookieSource(newValue, provider: .cursor) }
    }

    var cursorProxyURL: String {
        get { self.configSnapshot.providerConfig(for: .cursor)?.sanitizedCursorProxyURL ?? "" }
        set {
            let trimmed = SettingsValue.cleaned(newValue)
            self.updateProviderConfig(provider: .cursor) { $0.cursorProxyURL = trimmed }
            self.logProviderModeChange(
                provider: .cursor,
                field: "proxyURL",
                value: trimmed == nil ? "none" : "configured")
        }
    }
}
