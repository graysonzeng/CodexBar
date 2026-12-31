import Foundation
import SQLite3
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
@Suite(.serialized)
struct CursorProviderRuntimeTests {
    @Test
    func `WAL token changes refresh in background without restarting the watcher`() async throws {
        try await self.withFixture { fixture in
            let before = CursorAppAuthStore(dbPath: fixture.path).accessTokenFingerprintState()
            try fixture.write("chat/message", value: "unrelated")
            #expect(CursorAppAuthStore(dbPath: fixture.path).accessTokenFingerprintState() == before)
            try await Self.until { fixture.reads.value > 1 }
            await Self.settle()
            #expect(fixture.interactions.isEmpty)

            try fixture.write("cursorAuth/accessToken", value: "renewed-token")
            fixture.runtime.start(context: fixture.context)
            fixture.runtime.settingsDidChange(context: fixture.context)
            #expect(CursorAppAuthStore(dbPath: fixture.path).accessTokenFingerprintState() != before)
            try await Self.until { fixture.interactions.count == 1 }
            #expect(fixture.interactions == [.background])
            fixture.runtime.start(context: fixture.context)
            fixture.runtime.settingsDidChange(context: fixture.context)
            await Self.settle()
            #expect(fixture.interactions.count == 1)
        }
    }

    @Test
    func `continuous WAL writes cannot starve the fixed window`() async throws {
        try await self.withFixture { fixture in
            try fixture.write("cursorAuth/accessToken", value: "renewed-token")
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while fixture.interactions.isEmpty, ContinuousClock.now < deadline {
                try fixture.write("chat/message", value: UUID().uuidString)
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(fixture.interactions == [.background])
        }
    }

    @Test(arguments: [
        CursorStatusProbeError?.none,
        .networkError("HTTP 403"),
        .costRequestForbidden,
        .appSessionExpired,
    ])
    func `healthy or transiently failing pinned browser stays selected`(error: CursorStatusProbeError?) async throws {
        try await self.withFixture { fixture in
            let pinned = try fixture.pinBrowser("healthy")
            if let error {
                fixture.runtime.providerDidFail(context: fixture.context, provider: .cursor, error: error)
            }
            let reads = fixture.reads.value
            try fixture.write("cursorAuth/accessToken", value: "new-app-token")
            try await Self.until { fixture.reads.value > reads }
            await Self.settle()
            #expect(CookieHeaderCache.load(provider: .cursor) == pinned)
            #expect(fixture.interactions.isEmpty)
        }
    }

    @Test
    func `rejected pinned browser recovers only on a present local token`() async throws {
        try await self.withFixture { fixture in
            let pinned = try fixture.pinBrowser("expired")
            fixture.runtime.providerDidFail(
                context: fixture.context,
                provider: .cursor,
                error: CursorStatusProbeError.notLoggedIn)
            var reads = fixture.reads.value
            try fixture.execute("DELETE FROM ItemTable WHERE key = 'cursorAuth/accessToken'")
            try await Self.until { fixture.reads.value > reads }
            await Self.settle()
            #expect(CookieHeaderCache.load(provider: .cursor) == pinned)
            #expect(fixture.interactions.isEmpty)

            reads = fixture.reads.value
            try fixture.write("cursorAuth/accessToken", value: "signed-in-again")
            try await Self.until { fixture.reads.value > reads && fixture.interactions.count == 1 }
            #expect(CookieHeaderCache.load(provider: .cursor) == nil)
            #expect(fixture.interactions == [.background])
        }
    }

    @Test
    func `conditional clear preserves a concurrently replaced browser login`() async throws {
        try await self.withFixture { fixture in
            _ = try fixture.pinBrowser("expired")
            fixture.runtime.providerDidFail(
                context: fixture.context,
                provider: .cursor,
                error: CursorStatusProbeError.notLoggedIn)
            let replacement = try fixture.pinBrowser("new-login")
            // Even before providerDidRefresh runs, a Cursor.app update must not clear the newly committed login.
            let reads = fixture.reads.value
            try fixture.write("cursorAuth/accessToken", value: "renewed-token")
            try await Self.until { fixture.reads.value > reads }
            await Self.settle()
            #expect(CookieHeaderCache.load(provider: .cursor) == replacement)
            #expect(fixture.interactions.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func `disabling or manual mode cancels pending checks and subsequent writes`(manual: Bool) async throws {
        try await self.withFixture { fixture in
            try fixture.write("cursorAuth/accessToken", value: "pending-token")
            if manual {
                fixture.settings.cursorCookieSource = .manual
            } else {
                let metadata = try #require(ProviderRegistry.shared.metadata[.cursor])
                fixture.settings.setProviderEnabled(provider: .cursor, metadata: metadata, enabled: false)
            }
            fixture.runtime.settingsDidChange(context: fixture.context)
            try fixture.write("cursorAuth/accessToken", value: "ignored-token")
            await Self.settle()
            #expect(fixture.interactions.isEmpty)
        }
    }

    @Test
    func `unavailable reads preserve baseline and later readable changes recover`() async throws {
        let state = LockIsolated(CursorAppAuthFingerprintState.unavailable)
        let reader: @Sendable () -> CursorAppAuthFingerprintState = { state.value }
        try await self.withFixture(reader: reader) { fixture in
            state.setValue(.present("first-readable"))
            try fixture.write("chat/message", value: "event")
            try await Self.until { fixture.interactions.count == 1 }
            var reads = fixture.reads.value
            state.setValue(.unavailable)
            try fixture.write("chat/message", value: "busy")
            try await Self.until { fixture.reads.value > reads }
            await Self.settle()
            #expect(fixture.interactions.count == 1)
            reads = fixture.reads.value
            state.setValue(.present("first-readable"))
            try fixture.write("chat/message", value: "readable-again")
            try await Self.until { fixture.reads.value > reads }
            await Self.settle()
            #expect(fixture.interactions.count == 1)
            state.setValue(.absent)
            try fixture.write("chat/message", value: "sign-out")
            try await Self.until { fixture.interactions.count == 2 }
        }
    }

    @Test
    func `missing directories and replaced databases are rearmed`() async throws {
        try await self.withFixture(start: false) { fixture in
            let nested = fixture.directory.appendingPathComponent("new/User/globalStorage/state.vscdb")
            let reads = LockIsolated(0)
            let path = nested.path
            let runtime = CursorProviderRuntime(dbPath: path, throttleInterval: 0.05, fingerprintReader: {
                let state = CursorAppAuthStore(dbPath: path).accessTokenFingerprintState()
                reads.setValue(reads.value + 1)
                return state
            })
            runtime.start(context: fixture.context)
            defer { runtime.stop(context: fixture.context) }
            try await Self.until { reads.value > 0 }
            try FileManager.default.createDirectory(
                at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: fixture.path, toPath: nested.path)
            var db: OpaquePointer?
            try #require(sqlite3_open(nested.path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            try #require(sqlite3_exec(
                db,
                "PRAGMA journal_mode=DELETE; UPDATE ItemTable SET value = 'created'",
                nil,
                nil,
                nil) == SQLITE_OK)
            try await Self.until { fixture.interactions.count == 1 }
            try #require(sqlite3_close(db) == SQLITE_OK)
            db = nil
            let replacement = nested.deletingLastPathComponent().appendingPathComponent("replacement")
            try FileManager.default.copyItem(at: nested, to: replacement)
            let beforeReplacement = reads.value
            try FileManager.default.removeItem(at: nested)
            try FileManager.default.moveItem(at: replacement, to: nested)
            try await Self.until { reads.value > beforeReplacement }
            var updated: OpaquePointer?
            try #require(sqlite3_open(nested.path, &updated) == SQLITE_OK)
            defer { sqlite3_close(updated) }
            try #require(sqlite3_exec(
                updated,
                "UPDATE ItemTable SET value = 'replaced' WHERE key = 'cursorAuth/accessToken'",
                nil,
                nil,
                nil) == SQLITE_OK)
            try await Self.until { fixture.interactions.count == 2 }
        }
    }

    @Test
    func `default test guard prevents watching the real Cursor database`() async throws {
        let reads = LockIsolated(0)
        try await self.withFixture(start: false) { fixture in
            let guarded = CursorProviderRuntime(fingerprintReader: {
                reads.setValue(reads.value + 1)
                return .present("must-not-read")
            })
            guarded.start(context: fixture.context)
            guarded.settingsDidChange(context: fixture.context)
            defer { guarded.stop(context: fixture.context) }
            await Self.settle()
            #expect(reads.value == 0)
            #expect(fixture.interactions.isEmpty)
        }
    }

    @Test
    func `manual mode auth failure does not mark a cached pinned browser session rejected`() async throws {
        try await self.withFixture { fixture in
            let pinned = try fixture.pinBrowser("healthy-pinned")
            fixture.settings.cursorCookieSource = .manual
            fixture.runtime.settingsDidChange(context: fixture.context)
            fixture.runtime.providerDidFail(
                context: fixture.context,
                provider: .cursor,
                error: CursorStatusProbeError.notLoggedIn)

            fixture.settings.cursorCookieSource = .auto
            fixture.runtime.settingsDidChange(context: fixture.context)
            let reads = fixture.reads.value
            try fixture.write("cursorAuth/accessToken", value: "renewed-token")
            try await Self.until { fixture.reads.value > reads }
            await Self.settle()
            #expect(CookieHeaderCache.load(provider: .cursor) == pinned)
            #expect(fixture.interactions.isEmpty)
        }
    }

    private func withFixture(
        start: Bool = true,
        reader: (@Sendable () -> CursorAppAuthFingerprintState)? = nil,
        operation: (Fixture) async throws -> Void) async throws
    {
        let fixture = try Fixture(reader: reader)
        defer { fixture.close() }
        try await KeychainCacheStore.withServiceOverrideForTesting("cursor-runtime-\(UUID())") {
            try await KeychainCacheStore.withImplicitTestStoreForTesting {
                try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(
                    fixture.directory.appendingPathComponent("legacy"))
                {
                    if start {
                        fixture.runtime.start(context: fixture.context)
                        fixture.runtime.settingsDidChange(context: fixture.context)
                        try await Self.until { fixture.reads.value > 0 }
                    }
                    defer { fixture.runtime.stop(context: fixture.context) }
                    try await operation(fixture)
                }
            }
        }
    }

    private static func until(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool) async throws
    {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private static func settle() async {
        try? await Task.sleep(for: .milliseconds(180))
    }

    @MainActor
    private final class Fixture {
        let directory: URL
        let path: String
        let settings: SettingsStore
        let store: UsageStore
        let runtime: CursorProviderRuntime
        let reads = LockIsolated(0)
        var interactions: [ProviderInteraction] = []
        private let database: OpaquePointer

        var context: ProviderRuntimeContext {
            ProviderRuntimeContext(provider: .cursor, settings: self.settings, store: self.store)
        }

        init(reader: (@Sendable () -> CursorAppAuthFingerprintState)?) throws {
            self.directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            self.path = self.directory.appendingPathComponent("state.vscdb").path
            var database: OpaquePointer?
            try #require(sqlite3_open(self.path, &database) == SQLITE_OK)
            self.database = try #require(database)
            try #require(sqlite3_exec(
                database,
                """
                PRAGMA journal_mode=WAL;
                CREATE TABLE ItemTable(key TEXT PRIMARY KEY, value TEXT);
                INSERT INTO ItemTable VALUES('cursorAuth/accessToken', 'initial-token');
                PRAGMA wal_checkpoint(TRUNCATE);
                """,
                nil,
                nil,
                nil) == SQLITE_OK)
            self.settings = testSettingsStore(
                suiteName: "CursorProviderRuntimeTests",
                userDefaults: InMemoryUserDefaults(),
                config: testConfigWithAllProvidersDisabled())
            let metadata = try #require(ProviderRegistry.shared.metadata[.cursor])
            self.settings.setProviderEnabled(provider: .cursor, metadata: metadata, enabled: true)
            self.settings.cursorCookieSource = .auto
            self.settings.costUsageEnabled = false
            self.store = UsageStore(
                fetcher: UsageFetcher(environment: [:]),
                browserDetection: BrowserDetection(cacheTTL: 0),
                settings: self.settings,
                startupBehavior: .testing,
                environmentBase: [:])
            let path = self.path
            let reads = self.reads
            self.runtime = CursorProviderRuntime(dbPath: path, throttleInterval: 0.05, fingerprintReader: {
                let state = reader?() ?? CursorAppAuthStore(dbPath: path).accessTokenFingerprintState()
                reads.setValue(reads.value + 1)
                return state
            })
            self.store._test_providerRefreshOverride = { [weak self] provider in
                #expect(provider == .cursor)
                self?.interactions.append(ProviderInteractionContext.current)
            }
        }

        func write(_ key: String, value: String) throws {
            var statement: OpaquePointer?
            try #require(sqlite3_prepare_v2(
                self.database, "INSERT OR REPLACE INTO ItemTable VALUES(?, ?)", -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            try #require(sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK)
            try #require(sqlite3_bind_text(statement, 2, value, -1, transient) == SQLITE_OK)
            try #require(sqlite3_step(statement) == SQLITE_DONE)
        }

        func execute(_ sql: String) throws {
            try #require(sqlite3_exec(self.database, sql, nil, nil, nil) == SQLITE_OK)
        }

        func pinBrowser(_ value: String) throws -> CookieHeaderCache.Entry {
            try #require(CookieHeaderCache.storeResult(
                provider: .cursor,
                cookieHeader: "WorkosCursorSessionToken=\(value)",
                sourceLabel: "Test Browser",
                authenticationFailurePolicy: .stopFallback))
            return try #require(CookieHeaderCache.load(provider: .cursor))
        }

        func close() {
            self.store._test_providerRefreshOverride = nil
            sqlite3_close(self.database)
            try? FileManager.default.removeItem(at: self.directory)
        }
    }
}
