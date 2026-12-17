import Foundation

/// Fetches the running agent's usage and decides when (DESIGN §9.7). One per pill, for
/// its selected session's agent; the reports and fetch timing are shared app-wide, so two
/// pills on the same account never fetch twice.
final class UsageMonitor {
    enum Trigger { case poll, event }

    /// What to show: a report, or nil with a reason (nil reason: still loading).
    var onChange: ((UsageReport?, String?) -> Void)?

    static let tickInterval: TimeInterval = 60
    static let pollInterval: TimeInterval = 5 * 60
    static let failureRetry: TimeInterval = 5 * 60
    static let unavailableRetry: TimeInterval = 10 * 60

    private struct Source {
        var report: UsageReport?
        var failure: String?
        var nextAllowed = Date.distantPast
        var inFlight = false
    }

    /// Keyed by harness and executable prefix, so two Codex profiles with different
    /// `CODEX_HOME`s don't share an account's numbers.
    private static var sources: [String: Source] = [:]
    /// Every pill's monitor, so a fetch's result shows wherever that account is shown.
    private static let monitors = NSHashTable<UsageMonitor>.weakObjects()
    private var sourceKey: String { Self.sourceKey(harness, command) }

    private static func sourceKey(_ harness: Harness, _ command: String) -> String {
        "\(harness)|\(StatusHooks.executablePrefix(command))"
    }
    private var timer: Timer?
    private(set) var harness: Harness
    /// The running command (Codex is asked through it, so `CODEX_HOME=…` applies).
    private var command: String
    private(set) var enabled: Bool
    /// The model the agent last called (Antigravity's hook reports it); picks the ring's
    /// window (DESIGN §9.12).
    private var agentModel: String?

    init(command: String, enabled: Bool) {
        self.command = command
        harness = Harness(command: command)
        self.enabled = enabled
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Self.monitors.add(self)
    }

    isolated deinit {
        timer?.invalidate()
    }

    static func supports(_ harness: Harness) -> Bool {
        harness == .claude || harness == .codex || harness == .antigravity
    }

    /// True when the current agent has usage to show and Show Usage is on.
    var isActive: Bool { enabled && Self.supports(harness) }

    func start() {
        publish()
        refresh(.event)
    }

    func setCommand(_ command: String) {
        guard command != self.command else { return }  // e.g. switching between two Claude sessions
        self.command = command
        harness = Harness(command: command)
        agentModel = nil
        publish()
        refresh(.event)
    }

    func setAgentModel(_ model: String?) {
        guard model != agentModel else { return }
        agentModel = model
        publish()
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if enabled {
            // Turning it back on retries a silent agy (DESIGN §9.12).
            for key in Self.sources.keys where Self.sources[key]?.nextAllowed == .distantFuture {
                Self.sources[key]?.nextAllowed = .distantPast
            }
        }
        publish()
        if enabled { refresh(.event) }
    }

    private func tick() {
        publish()  // countdowns and staleness
        refresh(.poll)
    }

    /// Fetches for the current harness unless it's too soon (DESIGN §9.7). `command` is
    /// another session's agent (its turn ended); its result is cached for when it's shown.
    func refresh(_ trigger: Trigger, command other: String? = nil) {
        let command = other ?? command
        let harness = Harness(command: command)
        guard enabled, Self.supports(harness) else { return }
        let key = Self.sourceKey(harness, command)
        var source = Self.sources[key] ?? Source()
        let now = Date()
        guard !source.inFlight, now >= source.nextAllowed else { return }
        if trigger == .poll, let report = source.report, !report.isStale(at: now),
           now.timeIntervalSince(report.fetchedAt) < Self.pollInterval { return }
        source.inFlight = true
        Self.sources[key] = source

        Task {
            // Every source runs its CLI and blocks, so never on the main actor.
            let result = await Task.detached { () -> Result<UsageReport, Error> in
                do {
                    switch harness {
                    case .claude: return .success(try ClaudeUsage.fetch(command: command))
                    case .codex: return .success(try CodexUsage.fetch(command: command))
                    case .antigravity: return .success(try AntigravityUsage.fetch(command: command))
                    case .opencode, .shell, .web, .other: throw UsageError.failed("no usage source")
                    }
                } catch { return .failure(error) }
            }.value
            Self.finished(key, harness, result)
        }
    }

    /// Not tied to the monitor that asked: its pill may have closed meanwhile.
    private static func finished(_ key: String, _ harness: Harness, _ result: Result<UsageReport, Error>) {
        var source = sources[key] ?? Source()
        source.inFlight = false
        let now = Date()
        switch result {
        case .success(let report):
            source.report = report
            source.failure = nil
            source.nextAllowed = now.addingTimeInterval(harness == .claude ? 120 : 60)
            appLog("usage: \(harness.displayName) \(report.summary)")
        case .failure(let error):
            if case UsageError.signedOut = error {
                source.nextAllowed = now.addingTimeInterval(60)  // cheap check, no prompt: a sign-in shows soon
            } else if case UsageError.unavailable = error {
                source.nextAllowed = now.addingTimeInterval(unavailableRetry)  // e.g. an API-key login
            } else if case UsageError.noAnswer = error {
                source.nextAllowed = .distantFuture  // an expired agy login could open the browser again
            } else {
                source.nextAllowed = now.addingTimeInterval(failureRetry)
            }
            source.failure = "\(error)"
            appLog("usage: \(harness.displayName) failed: \(error)")
        }
        sources[key] = source
        for monitor in monitors.allObjects where monitor.sourceKey == key { monitor.publish() }
    }

    private func publish() {
        guard isActive else {
            onChange?(nil, nil)
            return
        }
        let source = Self.sources[sourceKey]
        if var report = source?.report?.current() {
            report.ring = report.ringWindow(forModel: agentModel)
            onChange?(report, nil)
        } else if let source, !source.inFlight, source.report != nil, source.failure == nil {
            onChange?(nil, "no current usage reported")  // fetched, but every window has reset
        } else {
            onChange?(nil, source?.failure)
        }
    }
}
