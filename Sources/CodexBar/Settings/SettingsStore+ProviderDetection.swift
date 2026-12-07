import AppKit
import CodexBarCore
import Foundation

enum ProviderDetectionPolicy {
    struct Signals: Equatable, Sendable {
        let codexCLIInstalled: Bool
        let claudeCLIInstalled: Bool
        let claudeDesktopInstalled: Bool
        let geminiCLIInstalled: Bool
        let geminiConfigured: Bool
        let antigravityCLIInstalled: Bool
        let antigravityRunning: Bool
        let antigravityLoggedIn: Bool
    }

    static func enabledProviders(signals: Signals) -> Set<UsageProvider> {
        // Provider-specific by design: first-run detection probes these four concrete CLI/app credential sources.
        var enabled: Set<UsageProvider> = []
        if signals.codexCLIInstalled {
            enabled.insert(.codex)
        }
        if signals.claudeCLIInstalled || signals.claudeDesktopInstalled {
            enabled.insert(.claude)
        }
        if signals.geminiCLIInstalled, signals.geminiConfigured {
            enabled.insert(.gemini)
        }
        if signals.antigravityCLIInstalled || signals.antigravityRunning || signals.antigravityLoggedIn {
            enabled.insert(.antigravity)
        }

        // Keep the historical Codex default when no usable provider source is found.
        if enabled.isEmpty {
            enabled.insert(.codex)
        }
        return enabled
    }
}

@MainActor
struct ProviderDetectionProbe {
    let captureLoginShellPath: (@escaping @Sendable ([String]?) -> Void) -> Void
    let environment: [String: String]
    let loginPATH: () -> [String]?
    let commandV: (String, String?, TimeInterval, FileManager) -> String?
    let aliasResolver: (String, String?, TimeInterval, FileManager, String) -> String?
    let fileManager: FileManager
    let homeDirectory: URL
    let isClaudeDesktopInstalled: () -> Bool
    let isAntigravityRunning: () async -> Bool

    static var live: Self {
        Self(
            captureLoginShellPath: { onFinish in
                LoginShellPathCache.shared.captureOnce { paths in
                    onFinish(paths)
                }
            },
            environment: ProcessInfo.processInfo.environment,
            loginPATH: { LoginShellPathCache.shared.current },
            commandV: ShellCommandLocator.commandV,
            aliasResolver: ShellCommandLocator.resolveAlias,
            fileManager: .default,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
            isClaudeDesktopInstalled: {
                NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
            },
            isAntigravityRunning: { await AntigravityStatusProbe.isRunning() })
    }
}

extension SettingsStore {
    private var providerDetectionProbe: ProviderDetectionProbe {
        #if DEBUG
        return self._test_providerDetectionProbe ?? .live
        #else
        return .live
        #endif
    }

    @discardableResult
    func runInitialProviderDetectionIfNeeded(force: Bool = false) -> Task<Void, Never>? {
        guard force || !self.providerDetectionCompleted else { return nil }
        self.providerDetectionGeneration &+= 1
        let expectedGeneration = self.providerDetectionGeneration
        let captureLoginShellPath = self.providerDetectionProbe.captureLoginShellPath
        return Task { @MainActor [weak self] in
            await withCheckedContinuation { continuation in
                captureLoginShellPath { _ in
                    continuation.resume()
                }
            }
            await self?.applyProviderDetection(force: force, expectedGeneration: expectedGeneration)
        }
    }

    func applyProviderDetection(force: Bool = false) async {
        guard force || !self.providerDetectionCompleted else { return }
        self.providerDetectionGeneration &+= 1
        await self.applyProviderDetection(force: force, expectedGeneration: self.providerDetectionGeneration)
    }

    private func applyProviderDetection(force: Bool, expectedGeneration: UInt64) async {
        guard expectedGeneration == self.providerDetectionGeneration,
              force || !self.providerDetectionCompleted
        else { return }
        let probe = self.providerDetectionProbe
        let fileManager = probe.fileManager
        let environment = probe.environment
        let loginPATH = probe.loginPATH()
        let home = probe.homeDirectory.path
        // Provider-specific by design: detection reads each provider's installed app, CLI, or credential artifact.
        let codexCLIInstalled = BinaryLocator.resolveCodexBinary(
            env: environment,
            loginPATH: loginPATH,
            commandV: probe.commandV,
            aliasResolver: probe.aliasResolver,
            fileManager: fileManager,
            home: home) != nil
        let claudeCLIInstalled = BinaryLocator.resolveClaudeBinary(
            env: environment,
            loginPATH: loginPATH,
            commandV: probe.commandV,
            aliasResolver: probe.aliasResolver,
            fileManager: fileManager,
            home: home) != nil
        let claudeDesktopInstalled = probe.isClaudeDesktopInstalled()
        let geminiCLIInstalled = BinaryLocator.resolveGeminiBinary(
            env: environment,
            loginPATH: loginPATH,
            commandV: probe.commandV,
            aliasResolver: probe.aliasResolver,
            fileManager: fileManager,
            home: home) != nil
        let geminiConfigured = fileManager.fileExists(
            atPath: probe.homeDirectory
                .appendingPathComponent(".gemini/oauth_creds.json").path)
        let antigravityCLIInstalled = BinaryLocator.resolveAntigravityBinary(
            env: environment,
            loginPATH: loginPATH,
            commandV: probe.commandV,
            aliasResolver: probe.aliasResolver,
            fileManager: fileManager,
            home: home) != nil
        let antigravityRunning = await probe.isAntigravityRunning()
        guard expectedGeneration == self.providerDetectionGeneration,
              force || !self.providerDetectionCompleted
        else { return }
        let antigravityLoggedIn = fileManager.fileExists(
            atPath: self.antigravityOAuthCredentialsStore.fileURL.path)
        let logger = CodexBarLog.logger(LogCategories.providerDetection)

        let enabledProviders = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: codexCLIInstalled,
            claudeCLIInstalled: claudeCLIInstalled,
            claudeDesktopInstalled: claudeDesktopInstalled,
            geminiCLIInstalled: geminiCLIInstalled,
            geminiConfigured: geminiConfigured,
            antigravityCLIInstalled: antigravityCLIInstalled,
            antigravityRunning: antigravityRunning,
            antigravityLoggedIn: antigravityLoggedIn))

        logger.info(
            "Provider detection results",
            metadata: [
                "codexCLIInstalled": codexCLIInstalled ? "1" : "0",
                "claudeCLIInstalled": claudeCLIInstalled ? "1" : "0",
                "claudeDesktopInstalled": claudeDesktopInstalled ? "1" : "0",
                "geminiCLIInstalled": geminiCLIInstalled ? "1" : "0",
                "geminiConfigured": geminiConfigured ? "1" : "0",
                "antigravityCLIInstalled": antigravityCLIInstalled ? "1" : "0",
                "antigravityRunning": antigravityRunning ? "1" : "0",
                "antigravityLoggedIn": antigravityLoggedIn ? "1" : "0",
            ])
        logger.info(
            "Provider detection enablement",
            metadata: [
                "codex": enabledProviders.contains(.codex) ? "1" : "0",
                "claude": enabledProviders.contains(.claude) ? "1" : "0",
                "gemini": enabledProviders.contains(.gemini) ? "1" : "0",
                "antigravity": enabledProviders.contains(.antigravity) ? "1" : "0",
            ])

        self.updateProviderConfig(provider: .codex) { entry in
            entry.enabled = enabledProviders.contains(.codex)
        }
        self.updateProviderConfig(provider: .claude) { entry in
            entry.enabled = enabledProviders.contains(.claude)
        }
        self.updateProviderConfig(provider: .gemini) { entry in
            entry.enabled = enabledProviders.contains(.gemini)
        }
        self.updateProviderConfig(provider: .antigravity) { entry in
            entry.enabled = enabledProviders.contains(.antigravity)
        }
        self.providerDetectionCompleted = true
        logger.info("Provider detection completed")
    }
}
