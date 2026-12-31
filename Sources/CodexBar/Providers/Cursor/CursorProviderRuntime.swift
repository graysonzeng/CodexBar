import CodexBarCore
import Foundation

#if os(macOS)
import Darwin

@MainActor
final class CursorProviderRuntime: ProviderRuntime {
    let id: UsageProvider = .cursor
    private let dbPath: String?
    private let throttleInterval: TimeInterval
    private let fingerprintReader: (@Sendable () -> CursorAppAuthFingerprintState)?
    private var watcher: CursorAppAuthWatcher?
    private var eventTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var rejectedPinnedBrowserEntry: CookieHeaderCache.Entry?

    nonisolated init(
        dbPath: String? = nil,
        throttleInterval: TimeInterval = 2.0,
        fingerprintReader: (@Sendable () -> CursorAppAuthFingerprintState)? = nil)
    {
        self.dbPath = dbPath
        self.throttleInterval = throttleInterval
        self.fingerprintReader = fingerprintReader
    }

    func start(context: ProviderRuntimeContext) {
        self.reconcileWatcher(context: context)
    }

    func settingsDidChange(context: ProviderRuntimeContext) {
        self.reconcileWatcher(context: context)
    }

    func stop(context _: ProviderRuntimeContext) {
        self.watcher?.stop()
        self.watcher = nil
        self.eventTask?.cancel()
        self.eventTask = nil
        self.refreshTask?.cancel()
        self.refreshTask = nil
        self.rejectedPinnedBrowserEntry = nil
    }

    func providerDidFail(context: ProviderRuntimeContext, provider: UsageProvider, error: Error) {
        guard provider == .cursor,
              context.settings.cursorCookieSource == .auto,
              self.watcher != nil
        else { return }
        if case CursorStatusProbeError.notLoggedIn = error,
           let entry = CookieHeaderCache.load(provider: .cursor),
           entry.sourceLabel != CursorStatusProbe.appAuthSourceLabel,
           entry.authenticationFailurePolicy == .stopFallback
        {
            self.rejectedPinnedBrowserEntry = entry
        }
    }

    func providerDidRefresh(context _: ProviderRuntimeContext, provider: UsageProvider) {
        guard provider == .cursor else { return }
        self.rejectedPinnedBrowserEntry = nil
    }

    private func reconcileWatcher(context: ProviderRuntimeContext) {
        guard context.store.isEnabled(.cursor), context.settings.cursorCookieSource == .auto,
              !SettingsStore.isRunningTests || self.dbPath != nil
        else {
            self.stop(context: context)
            return
        }
        guard self.watcher == nil else { return }
        let path = self.dbPath ?? CursorAppAuthStore.resolveDefaultDBPath()
        let reader = self.fingerprintReader ?? { CursorAppAuthStore(dbPath: path).accessTokenFingerprintState() }
        let (stream, continuation) = AsyncStream<CursorAppAuthFingerprintState>.makeStream()
        self.eventTask = Task { @MainActor [weak self] in
            for await state in stream {
                guard !Task.isCancelled else { return }
                self?.authDidChange(state, context: context)
            }
        }
        let watcher = CursorAppAuthWatcher(
            dbPath: path,
            throttleInterval: self.throttleInterval,
            fingerprintReader: reader,
            onChange: { continuation.yield($0) })
        self.watcher = watcher
        watcher.start()
    }

    private func authDidChange(
        _ newState: CursorAppAuthFingerprintState,
        context: ProviderRuntimeContext)
    {
        guard context.store.isEnabled(.cursor),
              context.settings.cursorCookieSource == .auto else { return }
        let cachedEntry = CookieHeaderCache.load(provider: .cursor)
        let isPinnedBrowser = cachedEntry != nil &&
            cachedEntry?.sourceLabel != CursorStatusProbe.appAuthSourceLabel &&
            cachedEntry?.authenticationFailurePolicy == .stopFallback
        if isPinnedBrowser {
            guard case .present = newState,
                  let rejectedEntry = self.rejectedPinnedBrowserEntry,
                  cachedEntry == rejectedEntry
            else { return }
            guard CookieHeaderCache.clearIfCurrent(provider: .cursor, expected: rejectedEntry) else { return }
            self.rejectedPinnedBrowserEntry = nil
        }
        self.refreshTask?.cancel()
        self.refreshTask = Task { @MainActor in
            guard !Task.isCancelled,
                  context.store.isEnabled(.cursor), context.settings.cursorCookieSource == .auto else { return }
            await ProviderInteractionContext.$current.withValue(.background) {
                await context.store.refreshProvider(.cursor)
            }
            guard !Task.isCancelled,
                  context.store.isEnabled(.cursor), context.settings.cursorCookieSource == .auto,
                  context.store.error(for: .cursor) == nil else { return }
            if context.settings.isCostUsageEffectivelyEnabled(for: .cursor),
               context.store.tokenError(for: .cursor) != nil || context.store.tokenSnapshot(for: .cursor) == nil
            {
                await ProviderInteractionContext.$current.withValue(.background) {
                    await context.store.refreshTokenUsageNow(for: .cursor, force: false)
                }
            }
        }
    }

    deinit {
        self.watcher?.stop()
        self.eventTask?.cancel()
        self.refreshTask?.cancel()
    }
}

/// All mutable watcher state is confined to queue; only start/stop cross the boundary.
private final class CursorAppAuthWatcher: @unchecked Sendable {
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private struct Watch {
        let identity: Identity
        let source: DispatchSourceFileSystemObject
    }

    private let queue = DispatchQueue(label: "com.steipete.codexbar.cursor-auth", qos: .utility)
    private let dbPath: String
    private let throttleInterval: TimeInterval
    private let fingerprintReader: @Sendable () -> CursorAppAuthFingerprintState
    private let onChange: @Sendable (CursorAppAuthFingerprintState) -> Void
    private var watches: [String: Watch] = [:]
    private var lastState: CursorAppAuthFingerprintState?
    private var timerScheduled = false
    private var stopped = false

    init(
        dbPath: String,
        throttleInterval: TimeInterval,
        fingerprintReader: @escaping @Sendable () -> CursorAppAuthFingerprintState,
        onChange: @escaping @Sendable (CursorAppAuthFingerprintState) -> Void)
    {
        self.dbPath = dbPath
        self.throttleInterval = throttleInterval
        self.fingerprintReader = fingerprintReader
        self.onChange = onChange
    }

    func start() {
        self.queue.async {
            guard !self.stopped else { return }
            self.rearm()
            let state = self.fingerprintReader()
            if state != .unavailable { self.lastState = state }
        }
    }

    func stop() {
        self.queue.async {
            self.stopped = true
            for watch in self.watches.values {
                watch.source.cancel()
            }
            self.watches.removeAll()
        }
    }

    private func rearm() {
        var directory = URL(fileURLWithPath: self.dbPath).deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        while directory.path != "/" {
            if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
               isDirectory.boolValue { break }
            directory.deleteLastPathComponent()
        }
        var identities: [String: Identity] = [:]
        for path in [directory.path, self.dbPath, self.dbPath + "-wal"] {
            var info = stat()
            if stat(path, &info) == 0 {
                identities[path] = Identity(device: info.st_dev, inode: info.st_ino)
            }
        }
        for (path, watch) in self.watches where identities[path] != watch.identity {
            watch.source.cancel()
            self.watches.removeValue(forKey: path)
        }
        for path in identities.keys where self.watches[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            var info = stat()
            guard fstat(fd, &info) == 0 else {
                close(fd)
                continue
            }
            let identity = Identity(device: info.st_dev, inode: info.st_ino)
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .attrib, .rename, .delete],
                queue: self.queue)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard let self, !self.stopped,
                      let watch = self.watches[path], watch.identity == identity else { return }
                self.rearm()
                self.scheduleCheck()
            }
            self.watches[path] = Watch(identity: identity, source: source)
            source.resume()
        }
    }

    private func scheduleCheck() {
        guard !self.timerScheduled else { return }
        self.timerScheduled = true
        self.queue.asyncAfter(deadline: .now() + self.throttleInterval) { [weak self] in
            guard let self, !self.stopped else { return }
            self.timerScheduled = false
            self.checkFingerprint()
        }
    }

    private func checkFingerprint() {
        // Descendants may have appeared between the directory event and arming its new ancestor watch.
        self.rearm()
        let state = self.fingerprintReader()
        guard state != .unavailable, state != self.lastState else { return }
        self.lastState = state
        self.onChange(state)
    }
}
#else
@MainActor
final class CursorProviderRuntime: ProviderRuntime {
    let id: UsageProvider = .cursor
    nonisolated init() {}
}
#endif
