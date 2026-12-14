import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension ProviderConfig {
    public var cursorProxyURL: String? {
        get { self.extensionValue(forKey: "cursorProxyURL") }
        set { self.setExtensionValue(newValue, forKey: "cursorProxyURL") }
    }

    public var sanitizedCursorProxyURL: String? {
        SettingsValue.cleaned(self.cursorProxyURL)
    }
}

public enum CursorProxyError: LocalizedError, Sendable, Equatable {
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Invalid Cursor proxy URL. Use http://, https://, socks5://, or socks5h:// with a host " +
                "(for example, http://127.0.0.1:17986)."
        }
    }
}

public enum CursorProxyConfiguration {
    public static let environmentKey = "CURSOR_PROXY_URL"

    public static func parse(_ raw: String?) throws -> AntigravityProxyConfiguration? {
        do {
            return try AntigravityProxyConfiguration.parse(raw)
        } catch AntigravityProxyError.invalidURL {
            throw CursorProxyError.invalidURL
        }
    }

    public static func resolve(
        configValue: String? = nil,
        from environment: [String: String] = ProcessInfo.processInfo
            .environment) throws -> AntigravityProxyConfiguration?
    {
        try self.parse(SettingsValue.cleaned(configValue) ?? environment[self.environmentKey])
    }

    public static func withTransport<T>(
        configValue: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        _ operation: (any ProviderHTTPTransport) async throws -> T) async throws -> T
    {
        if let proxy = try resolve(configValue: configValue, from: environment) {
            #if os(Linux)
            let session = proxy.makeURLSession(base: CursorStatusProbe.isolatedHTTPConfiguration())
            #else
            let session = proxy.makeURLSession()
            #endif
            defer { session.finishTasksAndInvalidate() }
            return try await operation(ProviderHTTPClient(session: session))
        }
        #if os(Linux)
        return try await operation(CursorStatusProbe.httpClient)
        #else
        return try await operation(ProviderHTTPClient.shared)
        #endif
    }
}

public struct CursorProviderSettings: ProviderCookieSettings {
    public let cookieSource: ProviderCookieSource
    public let manualCookieHeader: String?

    public init(cookieSource: ProviderCookieSource, manualCookieHeader: String?) {
        self.cookieSource = cookieSource
        self.manualCookieHeader = manualCookieHeader
    }
}

public enum CursorProviderSettingsKey: ProviderSettingsSectionKey {
    public static let providerID = ProviderInstanceID.cursor
    public typealias Section = CursorProviderSettings
}

extension ProviderSettingsSnapshot {
    public typealias CursorProviderSettings = CodexBarCore.CursorProviderSettings
    public var cursor: CursorProviderSettings? {
        self[CursorProviderSettingsKey.self]
    }

    public static func make(cursor: CursorProviderSettings?) -> Self {
        self.make(cursor, for: CursorProviderSettingsKey.self)
    }
}

extension ProviderSettingsSnapshotContribution {
    public static func cursor(_ section: CursorProviderSettings) -> Self {
        Self(section, for: CursorProviderSettingsKey.self)
    }
}
