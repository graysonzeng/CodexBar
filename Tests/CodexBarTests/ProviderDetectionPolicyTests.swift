import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct ProviderDetectionPolicyTests {
    @Test
    func `fresh install detects Codex and Claude Desktop without unconfigured Gemini`() {
        let enabled = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: true,
            claudeCLIInstalled: false,
            claudeDesktopInstalled: true,
            geminiCLIInstalled: true,
            geminiConfigured: false,
            antigravityCLIInstalled: false,
            antigravityRunning: false,
            antigravityLoggedIn: false))

        #expect(enabled == [.codex, .claude])
    }

    @Test
    func `configured Gemini CLI is detected`() {
        let enabled = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: false,
            claudeCLIInstalled: false,
            claudeDesktopInstalled: false,
            geminiCLIInstalled: true,
            geminiConfigured: true,
            antigravityCLIInstalled: false,
            antigravityRunning: false,
            antigravityLoggedIn: false))

        #expect(enabled == [.gemini])
    }

    @Test
    func `installed Antigravity CLI enables Antigravity without running process or OAuth file`() {
        let enabled = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: false,
            claudeCLIInstalled: false,
            claudeDesktopInstalled: false,
            geminiCLIInstalled: false,
            geminiConfigured: false,
            antigravityCLIInstalled: true,
            antigravityRunning: false,
            antigravityLoggedIn: false))

        #expect(enabled == [.antigravity])
    }

    @Test
    func `running Antigravity or saved OAuth still enables Antigravity`() {
        let runningEnabled = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: false,
            claudeCLIInstalled: false,
            claudeDesktopInstalled: false,
            geminiCLIInstalled: false,
            geminiConfigured: false,
            antigravityCLIInstalled: false,
            antigravityRunning: true,
            antigravityLoggedIn: false))
        let oauthEnabled = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: false,
            claudeCLIInstalled: false,
            claudeDesktopInstalled: false,
            geminiCLIInstalled: false,
            geminiConfigured: false,
            antigravityCLIInstalled: false,
            antigravityRunning: false,
            antigravityLoggedIn: true))

        #expect(runningEnabled == [.antigravity])
        #expect(oauthEnabled == [.antigravity])
    }

    @Test
    func `Codex remains the fallback when no provider source is available`() {
        let enabled = ProviderDetectionPolicy.enabledProviders(signals: .init(
            codexCLIInstalled: false,
            claudeCLIInstalled: false,
            claudeDesktopInstalled: false,
            geminiCLIInstalled: false,
            geminiConfigured: false,
            antigravityCLIInstalled: false,
            antigravityRunning: false,
            antigravityLoggedIn: false))

        #expect(enabled == [.codex])
    }
}

@MainActor
struct SettingsStoreProviderDetectionTests {
    @Test
    func `rerunProviderDetection re-applies detection when already completed`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-rerun", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-rerun",
            home: home,
            providerDetectionCompleted: true,
            initialEnabled: [.codex])

        var captureCalls = 0
        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [
                home.appendingPathComponent(".local/bin/agy").path,
                "/opt/homebrew/bin/claude",
            ],
            onCaptureLoginShellPath: { captureCalls += 1 })

        let task = settings.rerunProviderDetection()
        #expect(task != nil)
        await task?.value

        #expect(captureCalls == 1)
        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == true)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
        #expect(settings.config.providerConfig(for: .gemini)?.enabled == false)
    }

    @Test
    func `runInitialProviderDetectionIfNeeded with force updates enabled providers when already completed`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-force", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-force",
            home: home,
            providerDetectionCompleted: true,
            initialEnabled: [.codex])

        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path])

        let task = settings.runInitialProviderDetectionIfNeeded(force: true)
        #expect(task != nil)
        await task?.value

        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .gemini)?.enabled == false)
    }

    @Test
    func `default runInitialProviderDetectionIfNeeded remains one-shot after completion`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-oneshot", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-oneshot",
            home: home,
            providerDetectionCompleted: true,
            initialEnabled: [.codex])

        var captureCalls = 0
        var antigravityProbeCalls = 0
        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            onCaptureLoginShellPath: { captureCalls += 1 },
            isAntigravityRunning: {
                antigravityProbeCalls += 1
                return true
            })

        let task = settings.runInitialProviderDetectionIfNeeded()
        #expect(task == nil)
        await settings.applyProviderDetection()

        #expect(captureCalls == 0)
        #expect(antigravityProbeCalls == 0)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == true)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == false)
    }

    @Test
    func `initial detection enables Antigravity when agy binary is installed without running process or OAuth file`()
        async
    {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-agy-cli", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-agy-cli",
            home: home,
            providerDetectionCompleted: false,
            initialEnabled: [])

        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            existingFiles: [],
            isAntigravityRunning: { false })

        let task = settings.runInitialProviderDetectionIfNeeded()
        #expect(task != nil)
        await task?.value

        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .gemini)?.enabled == false)
    }

    @Test
    func `initial detection reads Antigravity OAuth file from injected credentials store`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-agy-oauth", isDirectory: true)
        let oauthFile = home.appendingPathComponent(".codexbar/antigravity/oauth_creds.json")
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-agy-oauth",
            home: home,
            providerDetectionCompleted: false,
            initialEnabled: [])

        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [],
            existingFiles: [oauthFile.path],
            isAntigravityRunning: { false })

        await settings.applyProviderDetection()

        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
    }

    @Test
    func `unusable ANTIGRAVITY_CLI_PATH override disables agy auto-detection`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-agy-override", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-agy-override",
            home: home,
            providerDetectionCompleted: false,
            initialEnabled: [])

        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            environment: ["ANTIGRAVITY_CLI_PATH": "/missing/agy"],
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            existingFiles: [],
            isAntigravityRunning: { false })

        await settings.applyProviderDetection()

        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == false)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == true)
    }

    @Test
    func `overlapping rerunProviderDetection lets newer run win and preserves unrelated providers`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-overlap", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-overlap",
            home: home,
            providerDetectionCompleted: true,
            initialEnabled: [.codex, .cursor])

        let run1Gate = AsyncBoolGate()
        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: ["/opt/homebrew/bin/claude"],
            isAntigravityRunning: { await run1Gate.wait() })

        let run1 = settings.rerunProviderDetection()
        #expect(run1 != nil)
        await run1Gate.waitUntilEntered()

        // No-op force: false calls while completed must not invalidate the in-flight forced rerun.
        #expect(settings.runInitialProviderDetectionIfNeeded() == nil)
        await settings.applyProviderDetection()

        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            isAntigravityRunning: { false })

        let run2 = settings.rerunProviderDetection()
        #expect(run2 != nil)
        await run2?.value

        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .cursor)?.enabled == true)

        run1Gate.resume(returning: false)
        await run1?.value

        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
        #expect(settings.config.providerConfig(for: .cursor)?.enabled == true)
    }

    @Test
    func `noop non-forced detection after completion does not cancel an in-flight rerun`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-noop-inflight", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-noop-inflight",
            home: home,
            providerDetectionCompleted: true,
            initialEnabled: [.codex])

        let runGate = AsyncBoolGate()
        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            isAntigravityRunning: { await runGate.wait() })

        let rerunTask = settings.rerunProviderDetection()
        #expect(rerunTask != nil)
        await runGate.waitUntilEntered()

        #expect(settings.runInitialProviderDetectionIfNeeded() == nil)
        await settings.applyProviderDetection()

        runGate.resume(returning: false)
        await rerunTask?.value

        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
    }

    @Test
    func `in-flight initial detection superseded by rerunProviderDetection does not prematurely complete or clobber`()
        async
    {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-supersede", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-supersede",
            home: home,
            providerDetectionCompleted: false,
            initialEnabled: [.cursor])

        let startupGate = AsyncBoolGate()
        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: ["/opt/homebrew/bin/claude"],
            isAntigravityRunning: { await startupGate.wait() })

        let startupTask = settings.runInitialProviderDetectionIfNeeded()
        #expect(startupTask != nil)
        await startupGate.waitUntilEntered()

        let rerunGate = AsyncBoolGate()
        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            isAntigravityRunning: { await rerunGate.wait() })

        let rerunTask = settings.rerunProviderDetection()
        #expect(rerunTask != nil)
        await rerunGate.waitUntilEntered()

        startupGate.resume(returning: false)
        await startupTask?.value

        #expect(settings.providerDetectionCompleted == false)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .cursor)?.enabled == true)

        rerunGate.resume(returning: false)
        await rerunTask?.value

        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .codex)?.enabled == false)
        #expect(settings.config.providerConfig(for: .cursor)?.enabled == true)
    }

    @Test
    func `superseded detection waiting on login shell capture skips duplicate probing`() async {
        let home = URL(fileURLWithPath: "/synthetic/provider-detection-capture-supersede", isDirectory: true)
        let settings = self.makeSettingsStore(
            suiteName: "ProviderDetection-capture-supersede",
            home: home,
            providerDetectionCompleted: false,
            initialEnabled: [.cursor])

        var deferredCaptureCallback: (@Sendable ([String]?) -> Void)?
        var startupProbeCalls = 0
        var startupTask: Task<Void, Never>?
        await withCheckedContinuation { enteredContinuation in
            settings._test_providerDetectionProbe = ProviderDetectionProbe(
                captureLoginShellPath: { onFinish in
                    deferredCaptureCallback = onFinish
                    enteredContinuation.resume()
                },
                environment: [:],
                loginPATH: { nil },
                commandV: { _, _, _, _ in nil },
                aliasResolver: { _, _, _, _, _ in nil },
                fileManager: ProviderDetectionMockFileManager(
                    executables: ["/opt/homebrew/bin/claude"],
                    existingFiles: []),
                homeDirectory: home,
                isClaudeDesktopInstalled: { false },
                isAntigravityRunning: {
                    startupProbeCalls += 1
                    return false
                })

            startupTask = settings.runInitialProviderDetectionIfNeeded()
        }
        #expect(startupTask != nil)

        settings._test_providerDetectionProbe = self.makeProbe(
            home: home,
            executables: [home.appendingPathComponent(".local/bin/agy").path],
            isAntigravityRunning: { false })

        let rerunTask = settings.rerunProviderDetection()
        #expect(rerunTask != nil)
        await rerunTask?.value

        deferredCaptureCallback?(nil)
        await startupTask?.value

        #expect(startupProbeCalls == 0)
        #expect(settings.providerDetectionCompleted)
        #expect(settings.config.providerConfig(for: .antigravity)?.enabled == true)
        #expect(settings.config.providerConfig(for: .claude)?.enabled == false)
        #expect(settings.config.providerConfig(for: .cursor)?.enabled == true)
    }

    private func makeSettingsStore(
        suiteName: String,
        home: URL,
        providerDetectionCompleted: Bool,
        initialEnabled: Set<UsageProvider>) -> SettingsStore
    {
        let defaults = InMemoryUserDefaults(values: [
            "providerDetectionCompleted": providerDetectionCompleted,
        ])
        let configStore = testConfigStore(suiteName: "\(suiteName)-\(UUID().uuidString)")
        var config = testConfigWithAllProvidersDisabled()
        for provider in initialEnabled {
            var entry = config.providerConfig(for: provider.instanceID) ?? ProviderConfig(id: provider.instanceID)
            entry.enabled = true
            config.setProviderConfig(entry)
        }
        try? configStore.save(config)
        let oauthURL = home.appendingPathComponent(".codexbar/antigravity/oauth_creds.json")
        return SettingsStore(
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
            antigravityOAuthCredentialsStore: AntigravityOAuthCredentialsStore(fileURL: oauthURL),
            performInitialProviderDetection: false)
    }

    private func makeProbe(
        home: URL,
        environment: [String: String] = [:],
        executables: Set<String> = [],
        existingFiles: Set<String> = [],
        onCaptureLoginShellPath: (@MainActor () -> Void)? = nil,
        isClaudeDesktopInstalled: Bool = false,
        isAntigravityRunning: @escaping () async -> Bool = { false }) -> ProviderDetectionProbe
    {
        let fileManager = ProviderDetectionMockFileManager(
            executables: executables,
            existingFiles: existingFiles)
        return ProviderDetectionProbe(
            captureLoginShellPath: { onFinish in
                onCaptureLoginShellPath?()
                onFinish(nil)
            },
            environment: environment,
            loginPATH: { nil },
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: fileManager,
            homeDirectory: home,
            isClaudeDesktopInstalled: { isClaudeDesktopInstalled },
            isAntigravityRunning: isAntigravityRunning)
    }
}

private final class ProviderDetectionMockFileManager: FileManager {
    private let executables: Set<String>
    private let existingFiles: Set<String>

    init(executables: Set<String>, existingFiles: Set<String>) {
        self.executables = executables
        self.existingFiles = existingFiles
    }

    override func isExecutableFile(atPath path: String) -> Bool {
        self.executables.contains(path)
    }

    override func fileExists(atPath path: String) -> Bool {
        self.existingFiles.contains(path)
    }
}

@MainActor
private final class AsyncBoolGate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var hasEntered = false

    func wait() async -> Bool {
        self.hasEntered = true
        self.enteredContinuation?.resume()
        self.enteredContinuation = nil
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilEntered() async {
        guard !self.hasEntered else { return }
        await withCheckedContinuation { continuation in
            self.enteredContinuation = continuation
        }
    }

    func resume(returning value: Bool) {
        self.continuation?.resume(returning: value)
        self.continuation = nil
    }
}
