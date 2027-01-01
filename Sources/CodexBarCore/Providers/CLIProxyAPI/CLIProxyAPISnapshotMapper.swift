import Foundation

enum CLIProxyAPISnapshotMapper {
    private static let sessionWindowMinutes = 5 * 60
    private static let weeklyWindowMinutes = 7 * 24 * 60
    private static let dailyWindowMinutes = 24 * 60

    /// Provider-specific by design: CLIProxyAPI groups upstream Codex, Claude, Grok, Gemini, and Antigravity
    /// auth kinds.
    private static let displayOrder: [CLIProxyAPIAuthKind] = [
        .codex,
        .claude,
        .grok,
        .gemini,
        .antigravity,
    ]

    static func usageSnapshot(
        accounts: [CLIProxyAPIAccountUsage],
        updatedAt: Date) -> UsageSnapshot?
    {
        guard !accounts.isEmpty else { return nil }

        var extras: [NamedRateWindow] = []
        for kind in Self.displayOrder {
            let kindAccounts = accounts.filter { $0.auth.kind == kind }
            guard !kindAccounts.isEmpty else { continue }

            if let session = Self.mostConstrained(kindAccounts.compactMap { account in
                account.session.map { ($0, account.auth.authIndex) }
            }) {
                extras.append(NamedRateWindow(
                    id: "cliproxyapi-\(kind.rawValue)-5h",
                    title: "\(kind.displayName) 5-hour",
                    window: session))
            }

            if let weekly = Self.mostConstrained(kindAccounts.compactMap { account in
                account.weekly.map { ($0, account.auth.authIndex) }
            }) {
                extras.append(NamedRateWindow(
                    id: "cliproxyapi-\(kind.rawValue)-weekly",
                    title: "\(kind.displayName) weekly",
                    window: weekly))
            }

            var orderedSlotIDs: [String] = []
            var slotTitles: [String: String] = [:]
            var slotCandidates: [String: [(window: RateWindow, authIndex: String)]] = [:]
            for account in kindAccounts {
                for other in account.otherWindows {
                    if slotTitles[other.slotID] == nil {
                        orderedSlotIDs.append(other.slotID)
                        slotTitles[other.slotID] = other.title
                    }
                    slotCandidates[other.slotID, default: []].append((other.window, account.auth.authIndex))
                }
            }
            for slotID in orderedSlotIDs {
                guard let title = slotTitles[slotID],
                      let candidates = slotCandidates[slotID],
                      let window = Self.mostConstrained(candidates)
                else { continue }
                extras.append(NamedRateWindow(
                    id: "cliproxyapi-\(kind.rawValue)-\(slotID)",
                    title: title,
                    window: window))
            }
        }

        let sessionRollup = Self.mostConstrained(accounts.compactMap { account in
            account.session.map { ($0, account.auth.authIndex) }
        })
        let weeklyRollup = Self.mostConstrained(accounts.compactMap { account in
            account.weekly.map { ($0, account.auth.authIndex) }
        })
        let otherRollup = Self.mostConstrained(accounts.flatMap { account in
            account.otherWindows.map { ($0.window, account.auth.authIndex) }
        })
        let primary = sessionRollup ?? (weeklyRollup == nil ? otherRollup : nil)
        let secondary = weeklyRollup

        let emails = accounts.compactMap(\.auth.email)
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            extraRateWindows: extras.isEmpty ? nil : extras,
            updatedAt: updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: UsageProvider.cliproxyapi.instanceID,
                accountEmail: emails.count == 1 ? emails.first : nil,
                accountOrganization: "\(accounts.count) account\(accounts.count == 1 ? "" : "s")",
                loginMethod: "cliproxy-api"))
            .scoped(to: .cliproxyapi)
    }

    static func accountUsage(
        auth: CLIProxyAPIResolvedAuth,
        codex: CodexUsageResponse) -> CLIProxyAPIAccountUsage?
    {
        let primary = self.codexWindow(codex.rateLimit?.primaryWindow)
        let secondary = self.codexWindow(codex.rateLimit?.secondaryWindow)
        let normalized = CodexRateWindowNormalizer.normalize(primary: primary, secondary: secondary)
        guard normalized.primary != nil || normalized.secondary != nil else { return nil }
        return CLIProxyAPIAccountUsage(
            auth: auth,
            session: normalized.primary,
            weekly: normalized.secondary,
            otherWindows: [])
    }

    static func accountUsage(
        auth: CLIProxyAPIResolvedAuth,
        claude: CLIProxyAPIClaudeUsageResponse) -> CLIProxyAPIAccountUsage?
    {
        let session = self.claudeWindow(claude.fiveHour, windowMinutes: Self.sessionWindowMinutes)
        let weekly = self.claudeWindow(claude.sevenDay, windowMinutes: Self.weeklyWindowMinutes)
            ?? self.claudeWindow(claude.sevenDayOAuthApps, windowMinutes: Self.weeklyWindowMinutes)
        guard session != nil || weekly != nil else { return nil }
        return CLIProxyAPIAccountUsage(
            auth: auth,
            session: session,
            weekly: weekly,
            otherWindows: [])
    }

    static func accountUsage(
        auth: CLIProxyAPIResolvedAuth,
        gemini: CLIProxyAPIGeminiQuotaResponse) -> CLIProxyAPIAccountUsage?
    {
        let modelBuckets = self.reduceByModel(gemini.buckets)
        let proBucket = self.lowestBucket(matching: "pro", from: modelBuckets)
        let flashBucket = self.lowestBucket(matching: "flash", from: modelBuckets)
        let displayName = auth.kind.displayName

        var otherWindows: [CLIProxyAPILabeledWindow] = []
        if let proWindow = self.geminiWindow(proBucket) {
            otherWindows.append(CLIProxyAPILabeledWindow(
                slotID: "pro",
                title: "\(displayName) Pro",
                window: proWindow))
        }
        if let flashWindow = self.geminiWindow(flashBucket) {
            otherWindows.append(CLIProxyAPILabeledWindow(
                slotID: "flash",
                title: "\(displayName) Flash",
                window: flashWindow))
        }
        if otherWindows.isEmpty {
            let fallback = modelBuckets.min { $0.remainingFraction < $1.remainingFraction }
            if let fallbackWindow = self.geminiWindow(fallback) {
                otherWindows.append(CLIProxyAPILabeledWindow(
                    slotID: "quota",
                    title: displayName,
                    window: fallbackWindow))
            }
        }
        guard !otherWindows.isEmpty else { return nil }
        return CLIProxyAPIAccountUsage(
            auth: auth,
            session: nil,
            weekly: nil,
            otherWindows: otherWindows)
    }

    static func accountUsage(
        auth: CLIProxyAPIResolvedAuth,
        grok: GrokWebBillingSnapshot) -> CLIProxyAPIAccountUsage?
    {
        guard let usedPercent = grok.usedPercent, usedPercent.isFinite else { return nil }
        let clamped = max(0, min(100, usedPercent))
        let resetDescription = grok.resetsAt.map { UsageFormatter.resetDescription(from: $0) }
        if let windowMinutes = grok.windowMinutes, windowMinutes > Self.weeklyWindowMinutes {
            let window = RateWindow(
                usedPercent: clamped,
                windowMinutes: windowMinutes,
                resetsAt: grok.resetsAt,
                resetDescription: resetDescription)
            return CLIProxyAPIAccountUsage(
                auth: auth,
                session: nil,
                weekly: nil,
                otherWindows: [
                    CLIProxyAPILabeledWindow(
                        slotID: "monthly",
                        title: "\(auth.kind.displayName) monthly",
                        window: window),
                ])
        }
        let window = RateWindow(
            usedPercent: clamped,
            windowMinutes: grok.windowMinutes ?? Self.weeklyWindowMinutes,
            resetsAt: grok.resetsAt,
            resetDescription: resetDescription)
        return CLIProxyAPIAccountUsage(
            auth: auth,
            session: nil,
            weekly: window,
            otherWindows: [])
    }

    private static func mostConstrained(
        _ candidates: [(window: RateWindow, authIndex: String)]) -> RateWindow?
    {
        candidates.min(by: self.isMoreConstrained)?.window
    }

    private static func isMoreConstrained(
        _ lhs: (window: RateWindow, authIndex: String),
        than rhs: (window: RateWindow, authIndex: String)) -> Bool
    {
        if lhs.window.usedPercent != rhs.window.usedPercent {
            return lhs.window.usedPercent > rhs.window.usedPercent
        }
        switch (lhs.window.resetsAt, rhs.window.resetsAt) {
        case let (.some(lhsReset), .some(rhsReset)) where lhsReset != rhsReset:
            return lhsReset < rhsReset
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            return lhs.authIndex < rhs.authIndex
        }
    }

    private static func codexWindow(_ window: CodexUsageResponse.WindowSnapshot?) -> RateWindow? {
        guard let window else { return nil }
        let resetDate = Date(timeIntervalSince1970: TimeInterval(window.resetAt))
        return RateWindow(
            usedPercent: Double(window.usedPercent),
            windowMinutes: window.limitWindowSeconds / 60,
            resetsAt: resetDate,
            resetDescription: UsageFormatter.resetDescription(from: resetDate))
    }

    private static func claudeWindow(
        _ window: CLIProxyAPIClaudeUsageWindow?,
        windowMinutes: Int) -> RateWindow?
    {
        guard let window, let utilization = window.utilization, utilization.isFinite else { return nil }
        let usedPercent = max(0, min(100, utilization))
        return RateWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: window.resetsAt,
            resetDescription: window.resetsAt.map { UsageFormatter.resetDescription(from: $0) },
            isSyntheticPlaceholder: false)
    }

    private static func geminiWindow(_ bucket: CLIProxyAPIGeminiQuotaBucket?) -> RateWindow? {
        guard let bucket else { return nil }
        let usedPercent = max(0, min(100, (1 - bucket.remainingFraction) * 100))
        return RateWindow(
            usedPercent: usedPercent,
            windowMinutes: Self.dailyWindowMinutes,
            resetsAt: bucket.resetTime,
            resetDescription: bucket.resetTime.map { UsageFormatter.resetDescription(from: $0) })
    }

    private static func reduceByModel(_ buckets: [CLIProxyAPIGeminiQuotaBucket]) -> [CLIProxyAPIGeminiQuotaBucket] {
        var byModel: [String: CLIProxyAPIGeminiQuotaBucket] = [:]
        for bucket in buckets {
            guard !bucket.modelID.isEmpty else { continue }
            if let existing = byModel[bucket.modelID], existing.remainingFraction <= bucket.remainingFraction {
                continue
            }
            byModel[bucket.modelID] = bucket
        }
        return Array(byModel.values)
    }

    private static func lowestBucket(
        matching token: String,
        from buckets: [CLIProxyAPIGeminiQuotaBucket]) -> CLIProxyAPIGeminiQuotaBucket?
    {
        buckets
            .filter { $0.modelID.localizedCaseInsensitiveContains(token) }
            .min { $0.remainingFraction < $1.remainingFraction }
    }
}

struct CLIProxyAPILabeledWindow: Sendable, Equatable {
    let slotID: String
    let title: String
    let window: RateWindow
}

struct CLIProxyAPIAccountUsage: Sendable {
    let auth: CLIProxyAPIResolvedAuth
    let session: RateWindow?
    let weekly: RateWindow?
    let otherWindows: [CLIProxyAPILabeledWindow]
}
