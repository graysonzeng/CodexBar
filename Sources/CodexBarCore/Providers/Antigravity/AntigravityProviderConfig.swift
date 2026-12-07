#if canImport(CFNetwork)
import CFNetwork
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension ProviderConfig {
    public var antigravityAdditionalProfileHomes: [String]? {
        get { self.extensionValue(forKey: "antigravityAdditionalProfileHomes") }
        set { self.setExtensionValue(newValue, forKey: "antigravityAdditionalProfileHomes") }
    }

    public var antigravityPrioritizeExhaustedQuotas: Bool? {
        get { self.extensionValue(forKey: "antigravityPrioritizeExhaustedQuotas") }
        set { self.setExtensionValue(newValue, forKey: "antigravityPrioritizeExhaustedQuotas") }
    }

    public var antigravityProxyURL: String? {
        get { self.extensionValue(forKey: "antigravityProxyURL") }
        set { self.setExtensionValue(newValue, forKey: "antigravityProxyURL") }
    }

    public var sanitizedAntigravityProxyURL: String? {
        SettingsValue.cleaned(self.antigravityProxyURL)
    }
}

public enum AntigravityProxyError: LocalizedError, Sendable, Equatable {
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Invalid Antigravity proxy URL. Use http://, https://, socks5://, or socks5h:// with a host " +
                "(for example, http://127.0.0.1:17985)."
        }
    }
}

public struct AntigravityProxyConfiguration: Sendable, Equatable {
    public enum Scheme: String, Sendable, Equatable {
        case http
        case https
        case socks5
        case socks5h

        public var defaultPort: Int {
            switch self {
            case .http: 80
            case .https: 443
            case .socks5, .socks5h: 1080
            }
        }
    }

    public static let environmentKey = "ANTIGRAVITY_PROXY_URL"
    public static let defaultNoProxyEntries = ["127.0.0.1", "localhost", "::1"]
    private static let proxyEnvironmentKeys = [
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "http_proxy",
        "https_proxy",
        "all_proxy",
    ]

    public let scheme: Scheme
    public let host: String
    public let port: Int
    public let urlString: String

    public static func parse(_ raw: String?) throws -> Self? {
        guard let trimmed = SettingsValue.cleaned(raw) else { return nil }
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F }),
              let schemeSeparator = trimmed.range(of: "://")
        else {
            throw AntigravityProxyError.invalidURL
        }

        let afterScheme = trimmed[schemeSeparator.upperBound...]
        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme
            .endIndex
        let authority = afterScheme[..<authorityEnd]
        let hostPort = authority.lastIndex(of: "@")
            .map { authority[authority.index(after: $0)...] } ?? authority
        guard !hostPort.hasSuffix(":") else {
            throw AntigravityProxyError.invalidURL
        }

        guard var components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(),
              let scheme = Scheme(rawValue: rawScheme),
              let rawHost = components.host,
              components.path.isEmpty || components.path == "/",
              components.query == nil,
              components.fragment == nil
        else {
            throw AntigravityProxyError.invalidURL
        }

        let host: String = if rawHost.hasPrefix("["), rawHost.hasSuffix("]") {
            String(rawHost.dropFirst().dropLast())
        } else {
            rawHost
        }
        guard !host.isEmpty else {
            throw AntigravityProxyError.invalidURL
        }

        let resolvedPort: Int
        if let port = components.port {
            guard (1...65535).contains(port) else {
                throw AntigravityProxyError.invalidURL
            }
            resolvedPort = port
        } else {
            resolvedPort = scheme.defaultPort
        }

        components.scheme = scheme.rawValue
        if components.path == "/" {
            components.path = ""
        }
        guard let urlString = components.string, !urlString.isEmpty, components.url != nil else {
            throw AntigravityProxyError.invalidURL
        }
        return Self(scheme: scheme, host: host, port: resolvedPort, urlString: urlString)
    }

    public static func resolve(
        configValue: String? = nil,
        from environment: [String: String]) throws -> Self?
    {
        if let configured = SettingsValue.cleaned(configValue) {
            return try self.parse(configured)
        }
        return try Self.parse(environment[Self.environmentKey])
    }

    public static func redactedForDump(_ raw: String) -> String? {
        guard let trimmed = SettingsValue.cleaned(raw) else { return nil }
        if let components = URLComponents(string: trimmed),
           components.user != nil || components.password != nil
        {
            return "[REDACTED]"
        }
        if trimmed.contains("@") {
            return "[REDACTED]"
        }
        return nil
    }

    public static func mergedNoProxyValue(from environment: [String: String]) -> String {
        var entries: [String] = []
        var seen: Set<String> = []
        for raw in [environment["NO_PROXY"], environment["no_proxy"]].compactMap(\.self) {
            for part in raw.split(separator: ",") {
                let entry = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty else { continue }
                if seen.insert(entry.lowercased()).inserted {
                    entries.append(entry)
                }
            }
        }
        for required in Self.defaultNoProxyEntries where seen.insert(required.lowercased()).inserted {
            entries.append(required)
        }
        return entries.joined(separator: ",")
    }

    public func applyingToEnvironment(_ environment: [String: String]) -> [String: String] {
        var updated = environment
        updated.removeValue(forKey: Self.environmentKey)
        for key in Self.proxyEnvironmentKeys {
            updated[key] = self.urlString
        }
        let noProxy = Self.mergedNoProxyValue(from: updated)
        updated["NO_PROXY"] = noProxy
        updated["no_proxy"] = noProxy
        return updated
    }

    #if canImport(CFNetwork)
    public var connectionProxyDictionary: [AnyHashable: Any] {
        var dictionary: [AnyHashable: Any] = [
            kCFNetworkProxiesExceptionsList as String: Self.defaultNoProxyEntries,
        ]
        switch self.scheme {
        case .http, .https:
            dictionary[kCFNetworkProxiesHTTPEnable as String] = 1
            dictionary[kCFNetworkProxiesHTTPProxy as String] = self.host
            dictionary[kCFNetworkProxiesHTTPPort as String] = self.port
            dictionary[kCFNetworkProxiesHTTPSEnable as String] = 1
            dictionary[kCFNetworkProxiesHTTPSProxy as String] = self.host
            dictionary[kCFNetworkProxiesHTTPSPort as String] = self.port
        case .socks5, .socks5h:
            dictionary[kCFNetworkProxiesSOCKSEnable as String] = 1
            dictionary[kCFNetworkProxiesSOCKSProxy as String] = self.host
            dictionary[kCFNetworkProxiesSOCKSPort as String] = self.port
        }
        return dictionary
    }
    #endif

    public static func makeSessionConfiguration(
        configValue: String? = nil,
        from environment: [String: String]) throws -> URLSessionConfiguration
    {
        if let proxy = try resolve(configValue: configValue, from: environment) {
            return proxy.makeURLSessionConfiguration()
        }
        return ProviderHTTPClient.defaultConfiguration()
    }

    public func makeURLSessionConfiguration(base: URLSessionConfiguration? = nil) -> URLSessionConfiguration {
        let resolvedBase = base ?? ProviderHTTPClient.defaultConfiguration()
        let configuration = (resolvedBase.copy() as? URLSessionConfiguration) ?? resolvedBase
        #if canImport(CFNetwork)
        configuration.connectionProxyDictionary = self.connectionProxyDictionary
        #endif
        return configuration
    }

    public func makeURLSession(base: URLSessionConfiguration? = nil) -> URLSession {
        ProviderHTTPClient.redirectGuardedSession(
            configuration: self.makeURLSessionConfiguration(base: base))
    }
}
