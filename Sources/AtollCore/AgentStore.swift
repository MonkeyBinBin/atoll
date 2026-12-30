import Foundation
import Observation

public enum ConnectionState: Equatable, Sendable {
    case connecting
    case connected
    case offline
}

/// A backend the island reads agents from (herdr-core, herdr CLI, cmux…).
public struct AgentSource: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public static let core = AgentSource(id: "core", name: "herdr-core")
    public static let herdrCLI = AgentSource(id: "herdr", name: "herdr CLI")
    public static let cmux = AgentSource(id: "cmux", name: "cmux")
}

/// Connection facts kept per source.
public struct SourceStatus: Equatable, Sendable {
    public var connection: ConnectionState = .connecting
    public var version: String?
    public var compatibilityWarning: String?
    public var lastUpdate: Date?
    public var isStale = false

    public var isLive: Bool { connection == .connected && !isStale }

    public init() {}
}

/// The domain core: turns HerdrClient facts and command results into the agent
/// list and every piece of state the UI shows. The only module with business rules.
@MainActor
@Observable
public final class AgentStore {
    // MARK: Tunables

    public struct Timing: Sendable {
        /// No data at all (heartbeat is every 15 s) for this long → everything Unknown.
        public var staleAfter: TimeInterval = 40
        public var interruptConfirmWindow: TimeInterval = 1.5
        /// After an answered agent leaves Needs you, wait this long before auto-advancing (chained prompts).
        public var autoAdvanceGrace: TimeInterval = 1.5
        public var interruptFeedbackDuration: TimeInterval = 4
        public var launchConfirmWindow: TimeInterval = 30
        public var outputLines: Int = 200
        /// An agent that exited (or whose terminal no longer runs one) leaves the island after this long.
        public var hideEndedAfter: TimeInterval = 15
        /// After entering Needs you (or finishing a turn), wait this long for the screen to settle before
        /// its one read: the waiting preview, or the turn's final message.
        public var previewDelay: TimeInterval = 0.6
        public var previewLines: Int = 80
        /// "No output" checks: each Working agent's screen is fingerprinted this often, reading this many lines,
        /// and never more than this many reads a minute over all agents (intervals stretch instead).
        public var outputCheckInterval: TimeInterval = 120
        public var outputCheckLines: Int = 40
        public var outputChecksPerMinute: Int = 10
        /// Codex reports Idle → Working → Idle as it starts (ticket 41): a first Working beginning this soon
        /// after the status appears, and back to Idle within `startupSettleWithin` of it, is the agent coming
        /// up, not a turn.
        public var startupWorkingWithin: TimeInterval = 3
        public var startupSettleWithin: TimeInterval = 10
        /// Herdr spaces are re-read (`herdr-app ls`) this often while the Herdr app runs: renames and moved
        /// panes have no event.
        public var spaceRefreshInterval: TimeInterval = 15
        /// The launch form waits this long for `herdr-app ls` before falling back to the cached spaces.
        public var launchSpacesTimeout: TimeInterval = 2
        /// While a panel is open its transcript is read again this often (only appended bytes are parsed), so the
        /// conversation follows along even when the source reports no status change.
        public var transcriptPollInterval: TimeInterval = 2
        /// How long reads may find no transcript before the panel falls back to the screen.
        public var transcriptMissGrace: TimeInterval = 6
        public init() {}
    }

    /// Methods this client calls on herdr-core.
    public nonisolated static let requiredMethods = [
        "events.subscribe", "terminal.read", "terminal.send", "terminal.keys", "terminal.interrupt", "templates.list",
    ]
    public nonisolated static let supportedGeneration = 1
    /// Label set by the shell wrapper on agents started from a terminal outside Herdr.
    public nonisolated static let originLabel = "atoll.origin"
    /// Written by the shell wrapper before the rename to Atoll; still read.
    public nonisolated static let legacyOriginLabel = "island.origin"
    public nonisolated static let individualColorCount = 8

    // MARK: Published state

    /// Per-source connection facts, in `sources` order.
    public private(set) var sourceStatus: [AgentSource: SourceStatus] = [:]

    /// Best connection over all sources.
    public var connection: ConnectionState {
        let all = sources.compactMap { sourceStatus[$0]?.connection }
        if all.contains(.connected) { return .connected }
        if all.contains(.connecting) { return .connecting }
        return .offline
    }

    /// The primary source's (herdr-core) version.
    public var coreVersion: String? { sourceStatus[primary]?.version }
    /// Set when the primary core speaks a protocol this client may not understand.
    public var compatibilityWarning: String? { sourceStatus[primary]?.compatibilityWarning }
    /// Last time anything arrived from any source.
    public var lastUpdate: Date? { sourceStatus.values.compactMap(\.lastUpdate).max() }
    /// Every connected source has gone quiet past its deadline.
    public var isStale: Bool {
        let connected = sourceStatus.values.filter { $0.connection == .connected }
        return !connected.isEmpty && connected.allSatisfy(\.isStale)
    }
    public var showUnreportedTerminals = false
    /// Whether the Herdr GUI is running (focus needs it; spaces come from it; launches without it go through core).
    public var herdrAppRunning = false {
        didSet { spaceTracker.appRunning = herdrAppRunning }
    }

    /// Herdr GUI spaces (ticket 42), in Herdr's order; empty while the Herdr app isn't running. Stored here,
    /// written by `spaceTracker` only on a change, so viewers observe it.
    public private(set) var spaces: [HerdrSpace] = []
    /// The last spaces read from the Herdr app, kept across its quits (and app restarts, via `onSpacesCached`)
    /// so a launch without the app can still pick one.
    public var cachedSpaces: [HerdrSpace] {
        get { spaceTracker.cached }
        set { spaceTracker.cached = newValue }
    }
    public var onSpacesCached: (([HerdrSpace]) -> Void)?
    /// Names for spaces made by launches without the app (space id → name), applied once the app shows them.
    public var pendingSpaceNames: [String: String] {
        get { spaceTracker.pendingNames }
        set { spaceTracker.pendingNames = newValue }
    }
    public var onPendingSpaceNamesChanged: (([String: String]) -> Void)?

    /// Visible agents, sorted by priority.
    public private(set) var agents: [Agent] = []

    public private(set) var panel: PanelState?
    public private(set) var sendStates: [String: SendState] = [:]
    public private(set) var keyStates: [String: KeyPressState] = [:]
    /// Answers given from the list or panel (Allow / Deny, a question option), for the current Needs-you episode.
    public private(set) var listAnswers: [String: ListAnswerState] = [:]
    public private(set) var interruptStates: [String: InterruptButtonState] = [:]
    public private(set) var launchState: LaunchState = .idle {
        didSet {
            switch (oldValue, launchState) {
            case (.starting, .launched), (.starting, .unconfirmed): onLaunchFinished?(true)
            case (_, .failed): onLaunchFinished?(false)
            default: break
            }
        }
    }
    /// A launch ended: true when it went out (the agent started, or Herdr took it without confirmation),
    /// false when it failed (worktree, Herdr, or the app not running).
    public var onLaunchFinished: ((_ succeeded: Bool) -> Void)?

    /// Called for every state change of a visible agent caused by a live core event.
    public var onTransition: ((_ agent: Agent, _ from: AgentState?) -> Void)?

    /// One agent's message started another's turn (addresses, as their transcripts name them). Transcripts are only
    /// looked at for this while it is set.
    public var onMessage: (@MainActor (_ from: String, _ to: String) -> Void)? {
        get { messages.onMessage }
        set { messages.onMessage = newValue }
    }

    /// How long an agent may sit in Needs you before one reminder; nil = never remind.
    public var reminderDelay: TimeInterval? {
        didSet {
            guard reminderDelay != oldValue else { return }
            reminders.delay = reminderDelay
            reconcileReminders()
        }
    }
    /// Called once per waiting episode that outlasts `reminderDelay` while its panel is closed.
    public var onReminder: ((_ agent: Agent, _ waited: TimeInterval) -> Void)?

    /// After answering a Needs-you agent from its panel, move on to the next waiting one.
    public var autoAdvance = true {
        didSet { if !autoAdvance { disarmAdvance() } }
    }
    /// The panel's agent was answered and has settled out of Needs you: open this one next.
    public var onAutoAdvance: ((_ next: String) -> Void)?
    /// Same moment, but nobody else is waiting.
    public var onAllClear: (() -> Void)?

    /// Agents whose next finished turn notifies once (armed from the panel). In memory only.
    public private(set) var notifyWhenDone: Set<String> = []
    /// An armed agent finished its turn (Done, Exited, or stopped to Idle); it is now disarmed.
    public var onNotifyWhenDone: ((_ agent: Agent) -> Void)?

    /// A Working agent whose screen hasn't changed this long is marked "No output for …"; nil turns the
    /// checks off entirely.
    public var noOutputThreshold: TimeInterval? = 600 {
        didSet {
            guard noOutputThreshold != oldValue else { return }
            if noOutputThreshold == nil {
                noOutputWatch.removeAll()
                noOutputTimer?.cancel()
                noOutputTimer = nil
            }
            rebuild()
        }
    }

    /// Today's finished turns (ticket 38). In memory only; never written to disk or put in notifications.
    public private(set) var timeline = TodayTimeline()
    /// Off: nothing is collected, and what was collected goes.
    public var timelineEnabled = true {
        didSet {
            guard timelineEnabled != oldValue, !timelineEnabled else { return }
            clearTimeline()
        }
    }
    /// Local days for the timeline (injectable for tests).
    public var calendar = Calendar.autoupdatingCurrent
    /// Empties the timeline at the next local midnight.
    private var midnightTimer: ScheduledAction?

    /// Messages waiting for their agent's turn to end (ticket 34). In memory only.
    public private(set) var queuedMessages: [String: QueuedMessage] = [:]
    /// Notes about a queued message for the open panel's agent; cleared with the panel.
    public private(set) var queueNotices: [String: QueueNotice] = [:]
    /// A queued message went out (Delivered / Agent started / Sent · unconfirmed).
    public var onQueuedSent: ((_ agent: Agent) -> Void)?
    /// A queued message couldn't be sent; never retried, the text goes back to the user.
    public var onQueuedFailed: ((_ address: String, _ text: String) -> Void)?

    /// Computes per-turn change summaries; nil turns the feature off (no git runs at all).
    /// Lists a turn's files and diffs for the panel's changes view; nil = the view is unavailable.
    public var changeInspector: (any ChangeInspecting)?

    public var changeProbe: (any ChangeProbing)? {
        didSet {
            changes.probe = changeProbe
            guard changeProbe == nil, oldValue != nil else { return }
            rebuild()
        }
    }

    /// Groups agents by git working tree to warn when several are active in one; nil = off (no git).
    public var treeProbe: (any WorkingTreeProbing)? {
        didSet {
            guard treeProbe == nil, oldValue != nil else { return }
            treeGeneration += 1
            treeCache.removeAll()
            pendingTrees.removeAll()
            sharedAnnounced.removeAll()
            rebuild()
        }
    }
    /// An agent became active in a working tree another active agent already works in. Once per newcomer
    /// while the tree keeps two or more agents; announced again only after it drops below two.
    public var onSharedTree: ((_ agent: Agent) -> Void)?
    /// The one screen read of a Needs-you episode finished (whatever it found) while the agent still waits.
    public var onWaitingDetails: ((_ agent: Agent) -> Void)?

    // MARK: Internals

    private struct Record {
        var source: AgentSource
        var info: TerminalInfo
        var lastKnownApp: String?
        var order: Int
        var lost = false
        var stateSince: Date?
        var waitingSince: Date?
        var lastStatusChange: Date?
        /// When the agent was first seen ended (Exited, or its status cleared); nil while running.
        var endedSince: Date?
        /// When the status last appeared (from none, or for another app): startup settle counts from here.
        var statusAppearedAt: Date?
        /// A Working has been seen since the status appeared.
        var workedSinceAppeared = false
        /// The current Working began within the startup window: going Idle soon is just starting up.
        var startupWorking = false
    }

    /// Per-agent state of the store's own features (interrupt, list response, acknowledgement) that lives and
    /// dies with the agent's record. The larger features keep theirs in their trackers (`previews`, `finals`,
    /// `reminders`, `changes`); `forget(_:)` clears all of it when the record goes.
    private struct AgentRuntime {
        enum Timer: Hashable {
            case ended, interruptConfirm, interruptFeedback, response
        }

        var timers: [Timer: ScheduledAction] = [:]
        /// Done and opened here; local only, never written back to Herdr.
        var acknowledged = false
        var interruptFeedback: InterruptOutcome?
        /// Episode the list answer belongs to; a "No longer waiting" note outlives it on its own timer.
        var responseEpisode: Date?

        @MainActor func tearDown() {
            timers.values.forEach { $0.cancel() }
        }
    }

    public let sources: [AgentSource]
    private let clients: [AgentSource: HerdrClient]
    /// Launch and the app-level compatibility check belong to the first source (herdr-core).
    private var primary: AgentSource { sources[0] }
    private var client: HerdrClient { clients[primary]! }
    private let scheduler: IslandScheduler
    public let timing: Timing

    private var records: [String: Record] = [:]
    private var colors: [String: Int] = [:]
    private var nextColor = 0
    private var nextOrder = 0
    /// Not observed: timers come and go on every schedule / cancel, and nothing renders from these (what views
    /// show is copied into `agents` by `rebuild`; `isReadingWaitingScreen` is a one-off read with its own
    /// `onWaitingDetails` callback).
    @ObservationIgnored private var runtimes: [String: AgentRuntime] = [:]
    @ObservationIgnored private let previews: WaitingPreviewTracker
    @ObservationIgnored private let finals: FinalMessageTracker
    @ObservationIgnored private let reminders: WaitingReminderTracker
    @ObservationIgnored private let changes = TurnChangeTracker()
    @ObservationIgnored private let messages: MessageTracker
    @ObservationIgnored private lazy var spaceTracker = SpaceTracker(
        client: client,
        scheduler: scheduler,
        refreshInterval: timing.spaceRefreshInterval,
        launchTimeout: timing.launchSpacesTimeout
    )
    private var launching: Set<String> = []
    private var snapshotSeq: [AgentSource: UInt64] = [:]
    private var staleTimers: [AgentSource: ScheduledAction] = [:]
    private var launchTimer: ScheduledAction?
    /// The Needs-you agent the user just acted on from its panel, and the grace timer once it left Needs you.
    private var advanceArmed: String?
    private var advanceTimer: ScheduledAction?
    /// Without a task an agent never goes working; its first status counts as started.
    private var launchHasTask = true
    private var outputRequest = 0
    private var transcriptRequest = 0
    private var transcriptPoll: ScheduledAction?
    /// Since when reads have found no transcript while one is shown (nil: the last one found it).
    private var transcriptMissSince: Date?
    private var transcriptLoading = false
    private var transcriptAgain = false
    /// Reader calls (loads and forgets) run one after another, in the order they were made.
    /// Readable so tests can wait for a read to be handled instead of sleeping.
    private(set) var transcriptChain: Task<Void, Never>?
    /// The app shows the transcript only with Messages only on: off, it isn't read and the panel drops it.
    @ObservationIgnored public var wantsTranscript = true {
        didSet { if wantsTranscript != oldValue { refreshTranscript() } }
    }
    private var noOutputWatch = NoOutputWatch()
    private var noOutputTimer: ScheduledAction?
    /// Working-tree top level per project path ("" = not in a repo). Resolved once per path, never polled.
    private var treeCache: [String: String] = [:]
    private var pendingTrees: Set<String> = []
    private var treeGeneration = 0
    /// Per top level: agents already covered by a shared-tree announcement.
    private var sharedAnnounced: [String: Set<String>] = [:]

    public convenience init(client: HerdrClient, scheduler: IslandScheduler, timing: Timing = Timing()) {
        self.init(clients: [(.core, client)], scheduler: scheduler, timing: timing)
    }

    /// The first client is the primary (herdr-core): it launches agents.
    /// Where transcripts are looked for (tests point it at a temporary home).
    @ObservationIgnored public var transcriptLocator = TranscriptLocator()
    @ObservationIgnored private let transcripts = TranscriptReader()

    public init(clients: [(AgentSource, HerdrClient)], scheduler: IslandScheduler, timing: Timing = Timing()) {
        precondition(!clients.isEmpty)
        sources = clients.map(\.0)
        self.clients = Dictionary(uniqueKeysWithValues: clients)
        self.scheduler = scheduler
        self.timing = timing
        previews = WaitingPreviewTracker(scheduler: scheduler, delay: timing.previewDelay, lines: timing.previewLines)
        finals = FinalMessageTracker(scheduler: scheduler, delay: timing.previewDelay, lines: timing.previewLines)
        reminders = WaitingReminderTracker(scheduler: scheduler)
        messages = MessageTracker(scheduler: scheduler)
        for source in sources { sourceStatus[source] = SourceStatus() }
        wireTrackers()
    }

    private func wireTrackers() {
        let read: @MainActor (String, Int) async -> String? = { [weak self] address, lines in
            guard let client = self?.client(for: address) else { return nil }
            return try? await client.read(terminal: address, lines: lines).text
        }
        previews.read = read
        previews.onChange = { [weak self] in self?.rebuild() }
        previews.onResolved = { [weak self] address, episode in
            guard let self, let agent = self.agent(address), agent.waitingSince == episode else { return }
            self.onWaitingDetails?(agent)
        }
        finals.read = read
        finals.currentState = { [weak self] address in self?.agent(address)?.state }
        finals.onChange = { [weak self] in self?.rebuild() }
        messages.read = { [weak self] address, since in
            guard let self, let agent = self.agent(address) else { return [] }
            return await self.transcripts.prompts(tool: agent.tool, hint: agent.session, cwd: agent.projectPath,
                                                  locator: self.transcriptLocator, since: since)
        }
        reminders.isStillWaiting = { [weak self] address, episode in
            guard let agent = self?.agent(address) else { return false }
            return agent.state.isNeedsYou && agent.waitingSince == episode
        }
        reminders.onDue = { [weak self] address, episode in
            // The user is already looking at it.
            guard let self, self.panel?.address != address, let agent = self.agent(address) else { return }
            self.onReminder?(agent, self.scheduler.now.timeIntervalSince(episode))
        }
        spaceTracker.onChange = { [weak self] spaces in
            self?.spaces = spaces
            self?.rebuild()
        }
        spaceTracker.onRead = { [weak self] spaces, startedAt in self?.acknowledgeSeenInHerdr(spaces, readStartedAt: startedAt) }
        spaceTracker.onCached = { [weak self] spaces in self?.onSpacesCached?(spaces) }
        spaceTracker.onPendingNamesChange = { [weak self] names in self?.onPendingSpaceNamesChanged?(names) }
        spaceTracker.terminals = { [weak self] in
            guard let self else { return [] }
            return self.records.values.filter { $0.source == self.primary }.sorted { $0.order < $1.order }.map(\.info)
        }
        spaceTracker.liveSpaceIDs = { [weak self] in
            guard let self else { return [] }
            return Set(self.records.values.filter { $0.source == self.primary && $0.info.state == "live" }
                .compactMap { $0.info.labels[HerdrLabels.space] })
        }
        spaceTracker.snapshotArrived = { [weak self] in
            guard let self else { return false }
            return self.snapshotSeq[self.primary] != nil
        }
        changes.onChange = { [weak self] in self?.rebuild() }
        changes.sharesTree = { [weak self] address, toplevel in
            guard let self else { return false }
            return self.agents.contains {
                let tree = self.treeCache[$0.projectPath].flatMap { $0.isEmpty ? nil : $0 } ?? self.changes.toplevel(for: $0.address)
                return $0.address != address && $0.state != .exited && tree == toplevel
            }
        }
    }

    public func start() {
        for source in sources {
            clients[source]?.start { [weak self] update in self?.handle(update, from: source) }
        }
    }

    /// Stops every source (child processes, sockets). Call on quit.
    public func stop() {
        for source in sources { clients[source]?.stop() }
    }

    public func reconnect() {
        for source in sources {
            sourceStatus[source]?.connection = .connecting
            clients[source]?.reconnect()
        }
    }

    public func isLive(_ source: AgentSource) -> Bool { sourceStatus[source]?.isLive ?? false }

    /// The source an agent comes from.
    public func source(of address: String) -> AgentSource? { records[address]?.source }

    private func client(for address: String) -> HerdrClient {
        records[address].flatMap { clients[$0.source] } ?? client
    }

    public func setShowUnreportedTerminals(_ value: Bool) {
        showUnreportedTerminals = value
        rebuild()
    }

    /// Data is live from at least one source.
    public var isLive: Bool { sourceStatus.values.contains(where: \.isLive) }

    public func agent(_ address: String) -> Agent? {
        agents.first { $0.address == address }
    }

    /// Needs-you agents, earliest waiting first.
    public var earliestWaitingAgent: Agent? {
        agents.filter { $0.state.isNeedsYou }.min { ($0.waitingSince ?? .distantFuture) < ($1.waitingSince ?? .distantFuture) }
    }

    public var waitingCount: Int { agents.filter { $0.state.isNeedsYou }.count }

    /// The earliest-waiting Needs-you agent other than `address`.
    public func nextWaitingAgent(excluding address: String?) -> Agent? {
        agents.filter { $0.state.isNeedsYou && $0.address != address }
            .min { ($0.waitingSince ?? .distantFuture) < ($1.waitingSince ?? .distantFuture) }
    }

    // MARK: Client updates

    public func handle(_ update: ClientUpdate) {
        handle(update, from: primary)
    }

    public func handle(_ update: ClientUpdate, from source: AgentSource) {
        guard sourceStatus[source] != nil else { return }
        switch update {
        case .connecting:
            sourceStatus[source]?.connection = .connecting
        case .connected(let hello):
            sourceStatus[source]?.connection = .connected
            sourceStatus[source]?.version = hello.version
            sourceStatus[source]?.compatibilityWarning = source == primary ? Self.compatibilityProblem(hello) : nil
            touch(source)
        case .snapshot(let seq, let terminals):
            if sourceStatus[source]?.connection != .connected { sourceStatus[source]?.connection = .connected }
            applySnapshot(seq: seq, terminals: terminals, from: source)
            touch(source)
        case .event(let seq, let event):
            touch(source)
            if seq <= snapshotSeq[source, default: 0] { return }
            apply(event, from: source)
        case .heartbeat:
            touch(source)
        case .missed:
            // A fresh snapshot follows; events up to its seq will be ignored.
            touch(source)
        case .incompatible(let reason):
            sourceStatus[source]?.compatibilityWarning = reason
            sourceStatus[source]?.connection = .offline
            staleTimers[source]?.cancel()
            staleTimers[source] = nil
            rebuild()
        case .disconnected:
            sourceStatus[source]?.connection = .offline
            staleTimers[source]?.cancel()
            staleTimers[source] = nil
            rebuild()
        }
    }

    public nonisolated static func compatibilityProblem(_ hello: CoreHello) -> String? {
        if hello.generation != supportedGeneration {
            return "herdr-core \(hello.version) speaks protocol generation \(hello.generation); this app supports generation \(supportedGeneration). Update the app or herdr-core."
        }
        let missing = requiredMethods.filter { !hello.methods.contains($0) }
        if !missing.isEmpty {
            return "herdr-core \(hello.version) lacks \(missing.joined(separator: ", ")). Update herdr-core (hc update)."
        }
        return nil
    }

    private func touch(_ source: AgentSource) {
        sourceStatus[source]?.lastUpdate = scheduler.now
        let wasStale = sourceStatus[source]?.isStale ?? false
        sourceStatus[source]?.isStale = false
        staleTimers[source]?.cancel()
        staleTimers[source] = scheduler.schedule(after: timing.staleAfter) { [weak self] in
            guard let self else { return }
            self.sourceStatus[source]?.isStale = true
            self.rebuild()
            self.clients[source]?.reconnect()
        }
        if wasStale { rebuild() }
    }

    /// A source's snapshot replaces only that source's agents.
    private func applySnapshot(seq: UInt64, terminals: [TerminalInfo], from source: AgentSource) {
        snapshotSeq[source] = seq
        let now = scheduler.now
        var fresh = records.filter { $0.value.source != source }
        for info in terminals {
            var record = records[info.address].flatMap { $0.source == source ? $0 : nil } ?? newRecord(info, source: source)
            let before = state(of: record)
            record.info = info
            record.lost = false
            if let app = info.status?.app { record.lastKnownApp = app }
            let since = info.statusMs.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            if record.lastStatusChange == nil { record.lastStatusChange = since }
            if before != state(of: record) || record.stateSince == nil {
                // Without a timestamp from the source, the start is unknown (shown blank) rather
                // than "since the app started".
                record.stateSince = info.state == "finished"
                    ? info.finishedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now
                    : since ?? (source == primary ? now : nil)
            }
            if info.status?.state == "blocked" {
                if record.waitingSince == nil { record.waitingSince = since ?? now }
            } else {
                record.waitingSince = nil
            }
            fresh[info.address] = record
        }
        records = fresh
        launching = launching.filter { fresh[$0] != nil }
        rebuild()
    }

    private func newRecord(_ info: TerminalInfo, source: AgentSource) -> Record {
        defer { nextOrder += 1 }
        if colors[info.address] == nil {
            colors[info.address] = nextColor % Self.individualColorCount
            nextColor += 1
        }
        return Record(source: source, info: info, lastKnownApp: info.status?.app, order: nextOrder)
    }

    private func apply(_ event: CoreEvent, from source: AgentSource) {
        let now = scheduler.now
        guard let address = event.terminal else { return }
        if case .created(let info) = event {
            var record = records[address] ?? newRecord(info, source: source)
            record.info = info
            if let app = info.status?.app { record.lastKnownApp = app }
            record.stateSince = now
            record.lastStatusChange = now
            if info.status?.state == "blocked" { record.waitingSince = now }
            records[address] = record
            rebuild()
            return
        }
        guard var record = records[address], record.source == source else { return }
        let before = visibleState(of: record)
        var refreshOutput = false
        var startupSettle = false

        switch event {
        case .created:
            break
        case .status(_, let status, let reported):
            startupSettle = observeStartup(&record, status: status, now: now)
            let wasBlocked = record.info.status?.state == "blocked"
            record.info.status = status
            record.info.reported = record.info.reported || reported || status != nil
            if let app = status?.app { record.lastKnownApp = app }
            record.lastStatusChange = now
            if status?.state == "blocked" {
                if !wasBlocked || record.waitingSince == nil { record.waitingSince = now }
            } else {
                record.waitingSince = nil
            }
            if status?.state != "done" { runtimes[address]?.acknowledged = false }
            refreshOutput = true
        case .turn(_, let turn, _):
            record.info.turn = turn
            record.lastStatusChange = now
            refreshOutput = true
        case .title(_, let title):
            record.info.title = title
        case .labels(_, let labels):
            record.info.labels = labels
        case .foreground(_, let foreground):
            record.info.foreground = foreground
            record.lastStatusChange = now
        case .finished(_, let exitCode, let reason, let finishedMs):
            record.info.state = "finished"
            record.info.status = nil
            record.info.exitCode = exitCode
            record.info.reason = reason
            record.info.finishedMs = finishedMs
            record.waitingSince = nil
        case .removed:
            records[address] = nil
            launching.remove(address)
            if panel?.address == address { closePanel() }
            rebuild()
            return
        case .lost:
            record.lost = true
        case .restarted:
            record.lost = false
        case .other:
            return
        }

        if state(of: record) != stateOfStored(address) { record.stateSince = now }
        records[address] = record

        if launching.contains(address), record.info.status != nil {
            launching.remove(address)
        }
        if case .starting(let pending) = launchState, pending == address,
           let status = record.info.status, status.state == "working" || !launchHasTask {
            launchTimer?.cancel()
            launchState = .launched(terminal: address)
        }

        rebuild()

        if let after = agent(address), after.state != before, isLive(source) {
            // Settling after start-up: reported as a first sighting, so nothing treats it as a finished turn.
            let from = startupSettle ? nil : before
            if startupSettle { changes.discardOpenTurn(address) }
            onTransition?(after, from)
            advanceAfterTransition(after, from: from)
            notifyIfFinished(after, from: from)
            sendQueuedIfFinished(after, from: from)
            changes.track(after, from: from)
            finals.track(after, from: from)
            messages.track(after, from: from)
            trackTimeline(after, from: from)
        }
        if refreshOutput, panel?.address == address {
            refreshPanelOutput()
        }
    }

    /// Follows a status change for start-up settle (ticket 41, Codex only); returns true when it is the
    /// Working → Idle of an agent just coming up.
    private func observeStartup(_ record: inout Record, status: CoreStatus?, now: Date) -> Bool {
        let old = record.info.status
        guard let status, AgentTool.from(app: status.app) == .codex else {
            record.statusAppearedAt = nil
            record.startupWorking = false
            return false
        }
        if old == nil || old?.app != status.app {
            record.statusAppearedAt = now
            record.workedSinceAppeared = false
            record.startupWorking = false
        }
        let wasWorking = old?.state == "working"
        if status.state == "working", !wasWorking {
            let appeared = record.statusAppearedAt
            record.startupWorking = !record.workedSinceAppeared
                && appeared.map { now.timeIntervalSince($0) <= timing.startupWorkingWithin } == true
            record.workedSinceAppeared = true
            return false
        }
        guard status.state != "working" else { return false }
        defer { record.startupWorking = false }
        guard wasWorking, record.startupWorking, status.state == "idle", let appeared = record.statusAppearedAt else { return false }
        return now.timeIntervalSince(appeared) <= timing.startupSettleWithin
    }

    private func stateOfStored(_ address: String) -> AgentState? {
        records[address].map(state(of:))
    }

    /// The state a record maps to, ignoring connection liveness.
    private func state(of record: Record) -> AgentState {
        let info = record.info
        if info.state == "finished" { return .exited }
        if record.lost { return .unknown }
        guard let status = info.status else {
            return launching.contains(info.address) ? .starting : .unknown
        }
        switch status.state {
        case "working": return .working
        case "blocked": return .needsYou(.from(kind: status.kind))
        case "done": return .done
        case "idle": return .idle
        case "error": return .error
        default: return .unknown
        }
    }

    private func visibleState(of record: Record) -> AgentState? {
        agent(record.info.address)?.state
    }

    private func isVisible(_ record: Record) -> Bool {
        if showUnreportedTerminals || launching.contains(record.info.address) { return true }
        guard record.lastKnownApp != nil else { return false }
        guard let ended = record.endedSince, panel?.address != record.info.address else { return true }
        return scheduler.now.timeIntervalSince(ended) < timing.hideEndedAfter
    }

    /// The terminal no longer runs its agent: it exited, or the source cleared its status.
    /// A lost terminal may come back, so it doesn't count.
    private func hasEnded(_ record: Record) -> Bool {
        guard record.lastKnownApp != nil, !launching.contains(record.info.address) else { return false }
        return record.info.state == "finished" || (record.info.status == nil && !record.lost)
    }

    /// Schedules `timer` for an agent, replacing one of the same kind; it forgets itself once it fires.
    private func schedule(
        _ timer: AgentRuntime.Timer, for address: String, after seconds: TimeInterval,
        _ action: @escaping @MainActor () -> Void
    ) {
        runtimes[address, default: AgentRuntime()].timers.removeValue(forKey: timer)?.cancel()
        runtimes[address, default: AgentRuntime()].timers[timer] = scheduler.schedule(after: seconds) { [weak self] in
            self?.runtimes[address]?.timers[timer] = nil
            action()
        }
    }

    private func cancel(_ timer: AgentRuntime.Timer, for address: String) {
        runtimes[address]?.timers.removeValue(forKey: timer)?.cancel()
    }

    /// The one place an agent's per-agent state goes away: for each kind of state, the agents it is held for
    /// whose record is gone. One row per kind, so adding per-agent state means adding one line here. Kept on
    /// purpose: `colors` (an agent's color is fixed for the session), a `.sending` queued message (its send
    /// finishes first, so a failure still reaches `onQueuedFailed`), and `launching` (it names a terminal
    /// before its record exists).
    private func forgetGone() {
        // Published ones are written only for those present, since every write re-renders their viewers.
        func drop(_ held: some Collection<String>, _ remove: (String) -> Void) {
            for address in Array(held) where !isKnown(address) { remove(address) }
        }
        drop(runtimes.keys) { runtimes.removeValue(forKey: $0)?.tearDown() }
        drop(previews.addresses) { previews.remove($0) }
        drop(finals.addresses) { finals.remove($0) }
        drop(messages.addresses) { messages.remove($0) }
        drop(reminders.addresses) { reminders.remove($0) }
        drop(changes.addresses) { changes.remove($0) }
        drop(sendStates.keys) { sendStates[$0] = nil }
        drop(keyStates.keys) { keyStates[$0] = nil }
        drop(listAnswers.keys) { listAnswers[$0] = nil }
        drop(interruptStates.keys) { interruptStates[$0] = nil }
        drop(lastInterruptError.keys) { lastInterruptError[$0] = nil }
        drop(queuedMessages.filter { $0.value.status != .sending }.keys) { queuedMessages[$0] = nil }
        drop(notifyWhenDone) { notifyWhenDone.remove($0) }
        drop(spaceTracker.addresses) { spaceTracker.remove($0) }
    }

    /// Whether the agent is (still) here. Late results check it before writing anything for an agent.
    private func isKnown(_ address: String) -> Bool { records[address] != nil }

    /// Stamps `endedSince` and keeps one timer per ended agent to drop it from the list on time.
    private func reconcileEnded() {
        let now = scheduler.now
        for (address, record) in records {
            if hasEnded(record) {
                guard record.endedSince == nil else { continue }
                // An exit reported with its time (e.g. in a snapshot after a restart) counts from then.
                let since = record.info.state == "finished"
                    ? record.info.finishedMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? now
                    : now
                records[address]?.endedSince = min(since, now)
                let remaining = timing.hideEndedAfter - now.timeIntervalSince(min(since, now))
                if remaining > 0 {
                    schedule(.ended, for: address, after: remaining) { [weak self] in self?.rebuild() }
                } else {
                    cancel(.ended, for: address)
                }
            } else if record.endedSince != nil {
                records[address]?.endedSince = nil
                cancel(.ended, for: address)
            }
        }
    }

    private func rebuild() {
        forgetGone()
        reconcileEnded()
        var spaceByTerminal: [String: HerdrSpace] = [:]
        for space in spaces {
            for terminal in space.terminals where spaceByTerminal[terminal] == nil { spaceByTerminal[terminal] = space }
        }
        var unmapped = false
        var list: [(Agent, Int)] = []
        for record in records.values where isVisible(record) {
            let info = record.info
            var state = state(of: record)
            if !isLive(record.source) { state = .unknown }
            var agent = Agent(
                address: info.address,
                name: info.name,
                tool: .from(app: record.lastKnownApp),
                app: record.lastKnownApp,
                state: state,
                statusMessage: info.status?.msg.flatMap { $0.isEmpty ? nil : $0 },
                projectPath: info.foreground?.cwd ?? info.cwd,
                stateSince: record.stateSince,
                waitingSince: state.isNeedsYou ? record.waitingSince : nil,
                lastStatusChange: record.lastStatusChange,
                colorIndex: colors[info.address] ?? 0,
                acknowledged: state == .done && runtimes[info.address]?.acknowledged == true,
                turn: info.turn,
                title: info.title,
                interruptFeedback: runtimes[info.address]?.interruptFeedback,
                origin: (info.labels[Self.originLabel] ?? info.labels[Self.legacyOriginLabel]).flatMap { $0.isEmpty ? nil : $0 }
            )
            agent.source = record.source
            agent.parent = info.parent
            agent.session = SessionHint(labels: info.labels, pid: info.foreground?.pid)
            if record.source == .core {
                if let space = spaceByTerminal[info.address] {
                    agent.spaceID = space.id
                    agent.spaceName = space.name
                } else if spaceTracker.claimMiss(info.address) {
                    unmapped = true
                }
            }
            agent.changeSummary = changes.summary(for: info.address)
            agent.finalMessage = finals.message(for: info.address)
            if state.isNeedsYou, let since = agent.waitingSince,
               let found = previews.result(for: info.address, episode: since) {
                agent.waitingDialog = found
            }
            list.append((agent, record.order))
        }
        list.sort { lhs, rhs in
            let (a, ao) = lhs
            let (b, bo) = rhs
            if a.state.priority != b.state.priority { return a.state.priority < b.state.priority }
            if a.state.isNeedsYou, b.state.isNeedsYou {
                let aw = a.waitingSince ?? .distantFuture
                let bw = b.waitingSince ?? .distantFuture
                if aw != bw { return aw < bw }
            }
            return ao < bo
        }
        var built = list.map(\.0)
        let newcomers = treeProbe == nil ? [] : markSharedTrees(&built)
        markNoOutput(&built)
        // Every write re-renders all viewers (island, list, panel); most rebuilds change nothing.
        if built != agents { agents = built }
        if unmapped { refreshSpaces() }
        reconcileQueued()
        // Assigned only on a change: most rebuilds don't touch it, and every write re-renders its viewers.
        if !timeline.entries.isEmpty {
            var updated = timeline
            updated.fill(built)
            updated.markGone(built, ended: Set(records.values.filter(hasEnded).map(\.info.address)))
            if updated != timeline { timeline = updated }
        }
        reconcileReminders()
        previews.sync(agents)
        reconcileResponses()
        dropStaleChanges()
        for address in newcomers {
            if let agent = agent(address) { onSharedTree?(agent) }
        }
    }

    // MARK: Herdr spaces

    /// Re-reads the Herdr app's spaces now (then every `spaceRefreshInterval`). A failed read keeps the last ones.
    public func refreshSpaces() { spaceTracker.refresh() }

    /// The spaces a launch can pick: the app's, read now; without the app, the cached ones as herdr-core's
    /// labels have them now (`HerdrLabels.spaces`). A read that fails or takes longer than
    /// `launchSpacesTimeout` gets the cached ones too: the launch form waits on this.
    public func launchSpaces() async -> [HerdrSpace] { await spaceTracker.launchSpaces() }

    // MARK: Waiting preview

    /// The current Needs-you episode's screen read hasn't finished yet (so its preview and keys may still come).
    public func isReadingWaitingScreen(_ address: String) -> Bool {
        previews.isReading(address)
    }

    // MARK: Permission from the list

    /// Answer a permission dialog (Allow / Deny) or a question (one of its options) without typing in the panel. `episode` is the `waitingSince` the user
    /// saw; if the agent has left that dialog since, nothing is sent so the key can't land in the next one.
    public func respond(
        _ choice: ListAnswer, to address: String, episode: Date?,
        completion: (@MainActor (ListAnswerState) -> Void)? = nil
    ) {
        if case .sending = listAnswers[address] { return }
        guard let agent = agent(address), agent.state.isNeedsYou, let episode, agent.waitingSince == episode,
              let key = agent.key(for: choice) else {
            showNoLongerWaiting(address)
            completion?(.noLongerWaiting)
            return
        }
        cancel(.response, for: address)
        runtimes[address, default: AgentRuntime()].responseEpisode = episode
        listAnswers[address] = .sending(choice)
        armAdvance(address)
        Task { [client = client(for: address)] in
            let result: ListAnswerState
            do {
                try await client.keys(terminal: address, keys: [key])
                result = .sent(choice)
            } catch let error as HerdrError {
                result = .failed(choice, error)
            } catch {
                result = .failed(choice, .unavailable(error.localizedDescription))
            }
            if case .failed = result { self.disarmAdvance(address) }
            completion?(result)
            // Never retried. Only shown while the agent is still in the episode it was sent for.
            guard self.runtimes[address]?.responseEpisode == episode else { return }
            self.listAnswers[address] = result
        }
    }

    /// A list response belongs to one Needs-you episode: leaving it drops the response (a "No longer waiting"
    /// note runs out on its own timer).
    private func reconcileResponses() {
        var waiting: [String: Date] = [:]
        for agent in agents where agent.state.isNeedsYou {
            if let since = agent.waitingSince { waiting[agent.address] = since }
        }
        for (address, runtime) in runtimes {
            guard let episode = runtime.responseEpisode, waiting[address] != episode else { continue }
            runtimes[address]?.responseEpisode = nil
            if listAnswers[address] != .noLongerWaiting { listAnswers[address] = nil }
        }
    }

    private func showNoLongerWaiting(_ address: String) {
        // Not an agent here (any more): nothing to show the note on.
        guard isKnown(address) else { return }
        runtimes[address]?.responseEpisode = nil
        listAnswers[address] = .noLongerWaiting
        schedule(.response, for: address, after: timing.interruptFeedbackDuration) { [weak self] in
            guard let self else { return }
            if self.listAnswers[address] == .noLongerWaiting { self.listAnswers[address] = nil }
        }
    }

    // MARK: Shared working tree

    /// Resolves unknown project paths in the background, flags active agents that share a tree,
    /// and returns the agents whose arrival should be announced.
    private func markSharedTrees(_ list: inout [Agent]) -> [String] {
        let paths = Set(list.map(\.projectPath))
        treeCache = treeCache.filter { paths.contains($0.key) }
        if let probe = treeProbe {
            for path in paths where treeCache[path] == nil && !pendingTrees.contains(path) {
                pendingTrees.insert(path)
                let generation = treeGeneration
                Task {
                    let toplevel = await probe.toplevel(in: path)
                    guard generation == self.treeGeneration else { return }
                    self.pendingTrees.remove(path)
                    self.treeCache[path] = toplevel ?? ""
                    self.rebuild()
                }
            }
        }
        var groups: [String: [Int]] = [:]
        for (index, agent) in list.enumerated() where agent.state != .exited {
            guard let toplevel = treeCache[agent.projectPath], !toplevel.isEmpty else { continue }
            groups[toplevel, default: []].append(index)
        }
        var newcomers: [String] = []
        for (toplevel, members) in groups {
            let memberAddresses = Set(members.map { list[$0].address })
            guard members.count >= 2 else {
                sharedAnnounced[toplevel] = nil
                continue
            }
            let active = members.filter { list[$0].state.isActiveInTree }
            guard active.count >= 2 else { continue }
            for index in active {
                list[index].sharedTreeWith = active.filter { $0 != index }.map { list[$0].address }
            }
            let announced = (sharedAnnounced[toplevel] ?? []).intersection(memberAddresses)
            let fresh = active.filter { !announced.contains(list[$0].address) }
            // Point at the one that just started; the others were already working there.
            if let newest = fresh.max(by: { (list[$0].stateSince ?? .distantPast) < (list[$1].stateSince ?? .distantPast) }) {
                newcomers.append(list[newest].address)
            }
            sharedAnnounced[toplevel] = announced.union(active.map { list[$0].address })
        }
        sharedAnnounced = sharedAnnounced.filter { groups[$0.key] != nil }
        return newcomers
    }

    // MARK: Notify when done

    public func toggleNotifyWhenDone(_ address: String) {
        guard isKnown(address) else { return }
        if notifyWhenDone.contains(address) { notifyWhenDone.remove(address) } else { notifyWhenDone.insert(address) }
    }

    /// Error already notifies, so it just disarms the bell; Needs you keeps it armed.
    private func notifyIfFinished(_ agent: Agent, from previous: AgentState?) {
        guard notifyWhenDone.contains(agent.address) else { return }
        if agent.state == .error {
            notifyWhenDone.remove(agent.address)
            return
        }
        guard agent.state.endsTurn(from: previous) else { return }
        notifyWhenDone.remove(agent.address)
        onNotifyWhenDone?(agent)
    }

    // MARK: Queued message

    /// Only a working agent takes a queued message; otherwise the panel sends directly.
    public func canQueue(_ address: String) -> Bool {
        guard let state = agent(address)?.state else { return false }
        return state == .working || state == .starting
    }

    /// Queues `text` for an agent that is working; replaces an earlier one. False when it isn't working
    /// or the text is empty.
    @discardableResult
    public func queue(_ text: String, for address: String) -> Bool {
        guard canQueue(address), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        // A trailing newline would submit an extra empty line.
        var text = text
        while text.last?.isWhitespace == true { text.removeLast() }
        queuedMessages[address] = QueuedMessage(text: text)
        queueNotices[address] = nil
        return true
    }

    public func cancelQueued(_ address: String) {
        guard queuedMessages[address]?.status != .sending else { return }
        queuedMessages[address] = nil
    }

    /// Takes the queued text out to edit it in the reply box (it is no longer queued).
    public func editQueued(_ address: String) -> String? {
        guard let queued = queuedMessages[address], queued.status != .sending else { return nil }
        queuedMessages[address] = nil
        return queued.text
    }

    /// Exited drops the message instead of sending it.
    private func sendQueuedIfFinished(_ agent: Agent, from previous: AgentState?) {
        guard let queued = queuedMessages[agent.address], queued.status == .waiting,
              agent.state != .exited, agent.state.endsTurn(from: previous) else { return }
        deliverQueued(agent.address, text: queued.text)
    }

    /// A held message may go out on the user's say-so, but never into a dialog it would answer.
    public func canSendQueuedNow(_ address: String) -> Bool {
        guard queuedMessages[address]?.status == .held, let agent = agent(address) else { return false }
        return agent.replyMode == .text(force: false)
    }

    public func sendQueuedNow(_ address: String) {
        guard canSendQueuedNow(address), let queued = queuedMessages[address] else { return }
        deliverQueued(address, text: queued.text)
    }

    /// One attempt through the panel's send path; a failure hands the text back instead of retrying.
    private func deliverQueued(_ address: String, text: String) {
        queuedMessages[address]?.status = .sending
        let started = send(text, to: address) { [weak self] state in
            guard let self else { return }
            self.queuedMessages[address] = nil
            if case .failed = state {
                self.onQueuedFailed?(address, text)
            } else if let agent = self.agent(address) {
                self.onQueuedSent?(agent)
            }
        }
        if !started {
            queuedMessages[address] = nil
            queueNotices[address] = .notSent
            onQueuedFailed?(address, text)
        }
    }

    /// State-based upkeep on every rebuild: Error holds a waiting message, Exited drops it (one already being
    /// sent finishes first; a removed agent's goes in `forget`). Sending only ever happens on a live transition, so a turn end
    /// missed while offline isn't caught up.
    private func reconcileQueued() {
        for (address, queued) in queuedMessages where queued.status != .sending {
            let state = agent(address)?.state
            if records[address]?.info.state == "finished" || state == .exited {
                queuedMessages[address] = nil
                if panel?.address == address { queueNotices[address] = .dropped }
            } else if queued.status == .waiting, state == .error {
                queuedMessages[address]?.status = .held
            }
        }
    }

    // MARK: No output

    /// Keeps the watch in step with who is Working, and stamps the ones whose screen sat still too long.
    private func markNoOutput(_ agents: inout [Agent]) {
        guard let threshold = noOutputThreshold else { return }
        noOutputWatch.sync(working: Set(agents.filter { $0.state == .working }.map(\.address)), now: scheduler.now)
        for index in agents.indices {
            agents[index].noOutputSince = noOutputWatch.quietSince(agents[index].address, threshold: threshold)
        }
        scheduleNoOutputTick()
    }

    /// One tick per `60 / outputChecksPerMinute` seconds while anyone is Working; each tick reads at most one
    /// screen, so the per-minute cap holds however many agents work.
    private func scheduleNoOutputTick() {
        guard noOutputTimer == nil, noOutputThreshold != nil, !noOutputWatch.entries.isEmpty else { return }
        let spacing = 60 / Double(max(1, timing.outputChecksPerMinute))
        noOutputTimer = scheduler.schedule(after: spacing) { [weak self] in
            guard let self else { return }
            self.noOutputTimer = nil
            self.checkNextOutput()
            self.scheduleNoOutputTick()
        }
    }

    private func checkNextOutput() {
        guard let ticket = noOutputWatch.takeDue(now: scheduler.now, interval: timing.outputCheckInterval),
              let watched = agent(ticket.address) else { return }
        let (tool, app, clis) = (watched.tool, watched.app, agentCLIs)
        let lines = timing.outputCheckLines
        Task { [client = client(for: ticket.address)] in
            // The screen text lives only for this hash.
            let hash = (try? await client.read(terminal: ticket.address, lines: lines))
                .map { OutputFilter.activityFingerprint($0.text, tool: tool, app: app, clis: clis) }
            let before = self.noOutputThreshold.flatMap { self.noOutputWatch.quietSince(ticket.address, threshold: $0) }
            self.noOutputWatch.record(ticket, hash: hash, now: self.scheduler.now)
            let after = self.noOutputThreshold.flatMap { self.noOutputWatch.quietSince(ticket.address, threshold: $0) }
            // Most checks change nothing visible: skip the full rebuild then.
            if before != after { self.rebuild() }
        }
    }

    // MARK: Today timeline

    /// The user's Clear.
    public func clearTimeline() {
        timeline.clear()
        midnightTimer?.cancel()
        midnightTimer = nil
    }

    private func trackTimeline(_ agent: Agent, from previous: AgentState?) {
        guard timelineEnabled else { return }
        switch agent.state {
        case .done, .idle, .exited:
            guard agent.state.endsTurn(from: previous) else { return }
            recordTimeline(agent)
        case .error:
            recordTimeline(agent)
        case .working, .starting, .needsYou:
            if timeline.isOpen(agent.address) { timeline.close(agent.address) }
        case .unknown:
            break
        }
    }

    /// The day may have changed without the midnight timer (it doesn't count while the Mac sleeps), or the
    /// time zone did: drop what is no longer today. Called on wake and day / time zone changes.
    public func rollOverTimeline() {
        let start = calendar.startOfDay(for: scheduler.now)
        guard timeline.entries.contains(where: { $0.at < start }) else { return }
        timeline.drop(before: start)
    }

    private func recordTimeline(_ agent: Agent) {
        let now = scheduler.now
        timeline.drop(before: calendar.startOfDay(for: now))
        timeline.record(agent, at: now, seen: panel?.address == agent.address)
        scheduleMidnight()
    }

    private func scheduleMidnight() {
        let now = scheduler.now
        guard midnightTimer == nil,
              let next = calendar.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime)
        else { return }
        midnightTimer = scheduler.schedule(after: next.timeIntervalSince(now)) { [weak self] in
            guard let self else { return }
            self.midnightTimer = nil
            self.timeline.drop(before: self.calendar.startOfDay(for: self.scheduler.now))
        }
    }

    // MARK: Waiting reminders

    private func reconcileReminders() {
        var waiting: [String: Date] = [:]
        for agent in agents where agent.state.isNeedsYou {
            if let since = agent.waitingSince { waiting[agent.address] = since }
        }
        reminders.sync(waiting: waiting) { [records] in records[$0]?.waitingSince }
    }

    /// Done agents the Herdr app shows as idle were looked at there: acknowledged as if opened here. Only for
    /// agents whose status hasn't changed since the read started, so a stale read can't swallow a newer Done.
    /// One way: Herdr has no way to be told an agent was seen here.
    private func acknowledgeSeenInHerdr(_ spaces: [HerdrSpace], readStartedAt: Date) {
        let idle = Set(spaces.flatMap(\.idle))
        guard !idle.isEmpty else { return }
        var changed = false
        for (address, record) in records where record.source == .core && idle.contains(address)
            && state(of: record) == .done && runtimes[address]?.acknowledged != true {
            if let since = record.lastStatusChange, since >= readStartedAt { continue }
            runtimes[address, default: AgentRuntime()].acknowledged = true
            changed = true
        }
        if changed { rebuild() }
    }

    // MARK: Panel

    public func openPanel(_ address: String) {
        guard isKnown(address) else { return }
        if panel?.address != address {
            outputRequest += 1
            forgetTranscript()
            panel = PanelState(address: address)
            queueNotices.removeAll()
            disarmAdvance()
        }
        if stateOfStored(address) == .done {
            // Local only: never written back to Herdr.
            runtimes[address, default: AgentRuntime()].acknowledged = true
        }
        if timeline.hasUnseen(address) { timeline.markSeen(address) }
        rebuild()
        refreshPanelOutput()
    }

    // MARK: Changes view

    /// Shows the open panel's agent's last turn changes in place of its output, listing the files on demand.
    public func showChanges() {
        guard let inspector = changeInspector, var current = panel, current.changes == nil,
              let summary = agent(current.address)?.changeSummary, !summary.isEmpty else { return }
        current.changes = PanelChanges(summary: summary)
        panel = current
        let address = current.address
        Task {
            let files = await inspector.files(for: summary)
            guard self.panel?.address == address, self.panel?.changes?.summary == summary else { return }
            self.panel?.changes?.files = files.map { .loaded($0) } ?? .failed
        }
    }

    public func hideChanges() {
        panel?.changes = nil
        refreshTranscript()
    }

    /// Expands a file (loading its diff the first time) or collapses it.
    public func toggleDiff(_ file: ChangedFile) {
        guard let inspector = changeInspector, let changes = panel?.changes, file.hasDiff else { return }
        if changes.expanded.contains(file.path) {
            panel?.changes?.expanded.remove(file.path)
            return
        }
        panel?.changes?.expanded.insert(file.path)
        if let existing = changes.diffs[file.path], existing != .failed { return }
        panel?.changes?.diffs[file.path] = .loading
        let address = panel?.address
        let summary = changes.summary
        Task {
            let diff = await inspector.diff(of: file, for: summary)
            guard self.panel?.address == address, self.panel?.changes?.summary == summary else { return }
            self.panel?.changes?.diffs[file.path] = diff.map { .loaded($0) } ?? .failed
        }
    }

    /// A new turn (or a recomputed summary) makes the shown changes stale.
    private func dropStaleChanges() {
        guard let current = panel, let changes = current.changes,
              agent(current.address)?.changeSummary != changes.summary else { return }
        panel?.changes = nil
        refreshTranscript()
    }

    public func closePanel() {
        outputRequest += 1
        forgetTranscript()
        let wasOpen = panel != nil
        panel = nil
        queueNotices.removeAll()
        disarmAdvance()
        // An ended agent kept on screen for its open panel may leave now.
        if wasOpen { rebuild() }
    }

    // MARK: Auto-advance

    /// Only an answer from the open panel to an agent that is waiting arms the advance.
    private func armAdvance(_ address: String) {
        guard autoAdvance, panel?.address == address, agent(address)?.state.isNeedsYou == true else { return }
        advanceTimer?.cancel()
        advanceTimer = nil
        advanceArmed = address
    }

    private func disarmAdvance(_ address: String? = nil) {
        guard address == nil || advanceArmed == address else { return }
        advanceArmed = nil
        advanceTimer?.cancel()
        advanceTimer = nil
    }

    /// The source reported the answered agent out of Needs you: wait out the grace period, then move on.
    private func advanceAfterTransition(_ agent: Agent, from previous: AgentState?) {
        guard advanceArmed == agent.address, previous?.isNeedsYou == true,
              !agent.state.isNeedsYou, agent.state != .unknown else { return }
        let address = agent.address
        advanceTimer?.cancel()
        advanceTimer = scheduler.schedule(after: timing.autoAdvanceGrace) { [weak self] in
            self?.finishAdvance(address)
        }
    }

    private func finishAdvance(_ address: String) {
        advanceTimer = nil
        guard advanceArmed == address else { return }
        advanceArmed = nil
        // Back in Needs you (a chained prompt), or the user moved elsewhere: stay put.
        guard autoAdvance, panel?.address == address, let agent = agent(address),
              !agent.state.isNeedsYou, agent.state != .unknown else { return }
        if let next = nextWaitingAgent(excluding: address) {
            onAutoAdvance?(next.address)
        } else {
            onAllClear?()
        }
    }

    public func refreshPanelOutput() {
        guard panel != nil else { return }
        let hadTranscript = panel?.transcript != nil
        refreshTranscript()
        // While a transcript is shown the screen isn't, so it isn't read; dropping the transcript reads it at once.
        if panel?.transcript?.entries.isEmpty == false || (hadTranscript && panel?.transcript == nil) { return }
        readScreen()
    }

    private func readScreen() {
        guard var current = panel else { return }
        outputRequest += 1
        let request = outputRequest
        let address = current.address
        current.isLoading = true
        panel = current
        let lines = timing.outputLines
        Task { [client = client(for: address)] in
            let result: Result<ReadOutput, HerdrError>
            do {
                result = .success(try await client.readStyled(terminal: address, lines: lines))
            } catch let error as HerdrError {
                result = .failure(error)
            } catch {
                result = .failure(.unavailable(error.localizedDescription))
            }
            self.finishOutput(request: request, address: address, result: result)
        }
    }

    /// The conversation from the open agent's transcript, when its session can be found for certain (ticket 61); then
    /// again every `transcriptPollInterval` while the panel stays open. This is the one place that decides when the
    /// panel has a transcript: never for an agent without one, with Messages only off, or while the agent needs you
    /// (its dialog is only on the screen), so the panel drops it then. While the changes view is up it is kept but not
    /// read. Whenever it isn't read the timer stops; what ends each case restarts it: turning Messages only on, the
    /// status change out of Needs you (it refreshes the panel), hiding the changes.
    private func refreshTranscript() {
        transcriptPoll?.cancel()
        transcriptPoll = nil
        guard let address = panel?.address else { return }
        guard transcriptTarget() != nil else {
            transcriptRequest += 1
            transcriptMissSince = nil
            dropTranscript()
            return
        }
        guard panel?.changes == nil else { return }
        // One read at a time: asked again while one runs, one more follows it (only the newest result counts).
        if transcriptLoading { transcriptAgain = true } else { startTranscriptLoad() }
        transcriptPoll = scheduler.schedule(after: timing.transcriptPollInterval) { [weak self] in
            guard let self, self.panel?.address == address else { return }
            self.refreshTranscript()
        }
    }

    /// The open panel's agent, when its transcript would be shown.
    private func transcriptTarget() -> Agent? {
        guard let address = panel?.address, let agent = agent(address), agent.tool != .generic,
              wantsTranscript, !agent.state.isNeedsYou else { return nil }
        return agent
    }

    private func startTranscriptLoad() {
        guard let agent = transcriptTarget(), panel?.changes == nil else { return }
        let address = agent.address
        transcriptLoading = true
        transcriptRequest += 1
        let request = transcriptRequest
        let previous = transcriptChain
        transcriptChain = Task { [transcripts, locator = transcriptLocator, hint = agent.session, cwd = agent.projectPath, tool = agent.tool] in
            await previous?.value
            let snapshot = await transcripts.load(address: address, tool: tool, hint: hint, cwd: cwd, locator: locator)
            self.finishTranscript(request: request, address: address, snapshot: snapshot)
        }
    }

    private func finishTranscript(request: Int, address: String, snapshot: TranscriptSnapshot?) {
        transcriptLoading = false
        defer {
            if transcriptAgain {
                transcriptAgain = false
                startTranscriptLoad()
            }
        }
        guard request == transcriptRequest, var current = panel, current.address == address else { return }
        if snapshot == nil, current.transcript != nil {
            // Let a passing miss go (a session file being rewritten, a new one not written yet) for a while.
            let since = transcriptMissSince ?? scheduler.now
            transcriptMissSince = since
            if scheduler.now.timeIntervalSince(since) < timing.transcriptMissGrace { return }
            transcriptMissSince = nil
            dropTranscript()
            return
        }
        transcriptMissSince = nil
        // Unchanged (the usual poll): leave the panel alone, so nothing re-renders.
        guard current.transcript?.identity != snapshot?.identity else { return }
        current.transcript = snapshot
        panel = current
    }

    /// The panel no longer shows a transcript: back to the screen, read now (it wasn't while the transcript was up).
    private func dropTranscript() {
        guard panel?.transcript != nil else { return }
        panel?.transcript = nil
        readScreen()
    }

    /// Stops polling and drops what was read for the open panel's agent.
    private func forgetTranscript() {
        transcriptPoll?.cancel()
        transcriptPoll = nil
        transcriptMissSince = nil
        transcriptAgain = false
        transcriptRequest += 1
        if let address = panel?.address {
            let previous = transcriptChain
            transcriptChain = Task { [transcripts] in
                await previous?.value
                await transcripts.forget(address: address)
            }
        }
    }

    private func finishOutput(request: Int, address: String, result: Result<ReadOutput, HerdrError>) {
        guard request == outputRequest, var current = panel, current.address == address else { return }
        current.isLoading = false
        switch result {
        case .success(let output):
            current.output = output
            current.fetchedAt = scheduler.now
            current.error = nil
        case .failure(let error):
            current.error = error
        }
        panel = current
    }

    // MARK: Send

    /// Returns false when nothing was sent (wrong mode, already in flight, empty text).
    @discardableResult
    public func send(_ text: String, to address: String, completion: (@MainActor (SendState) -> Void)? = nil) -> Bool {
        guard let agent = agent(address) else { return false }
        let force: Bool
        switch agent.replyMode {
        case .text(let f): force = f
        case .textAndKeys: force = true
        default: return false
        }
        if sendStates[address]?.isInFlight == true { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        sendStates[address] = .waiting
        armAdvance(address)
        Task { [client = client(for: address)] in
            let state: SendState
            do {
                let output = try await client.send(terminal: address, text: text, force: force)
                state = switch output.started {
                case .some(true): .started
                case .some(false): .delivered
                case .none: .unconfirmed
                }
            } catch let error as HerdrError {
                state = .failed(error)
                self.disarmAdvance(address)
            } catch {
                state = .failed(.unavailable(error.localizedDescription))
                self.disarmAdvance(address)
            }
            self.keepSendState(state, for: address)
            completion?(state)
        }
        return true
    }

    /// Reply to a Needs-you agent only if it still waits in the episode the user saw (e.g. from a notification).
    /// `completion` gets nil when nothing was sent because it moved on.
    public func reply(_ text: String, to address: String, episode: Date?, completion: @escaping @MainActor (SendState?) -> Void) {
        guard let agent = agent(address), agent.state.isNeedsYou, let episode, agent.waitingSince == episode else {
            completion(nil)
            return
        }
        if !send(text, to: address, completion: { completion($0) }) {
            completion(.failed(HerdrError(kind: "not_sent", message: "Another message is still being sent, or the reply was empty.")))
        }
    }

    /// Gone meanwhile: the caller still hears how it went, but no state is kept for it.
    private func keepSendState(_ state: SendState, for address: String) {
        guard isKnown(address) else { return }
        sendStates[address] = state
    }

    public func clearSendState(_ address: String) {
        if sendStates[address]?.isInFlight == true { return }
        sendStates[address] = nil
    }

    // MARK: Keys

    public nonisolated static let permissionKeys: [String] = ["1", "2", "3", "y", "n", "enter", "esc"]

    public func pressKey(_ key: String, on address: String) {
        guard let agent = agent(address), agent.replyMode == .keys || agent.replyMode == .textAndKeys else { return }
        if case .sending = keyStates[address] { return }
        keyStates[address] = .sending(key)
        armAdvance(address)
        Task { [client = client(for: address)] in
            let result: KeyPressState
            do {
                try await client.keys(terminal: address, keys: [key])
                result = .sent(key)
            } catch let error as HerdrError {
                result = .failed(key, error)
                self.disarmAdvance(address)
            } catch {
                result = .failed(key, .unavailable(error.localizedDescription))
                self.disarmAdvance(address)
            }
            self.keepKeyState(result, for: address)
        }
    }

    private func keepKeyState(_ state: KeyPressState, for address: String) {
        guard isKnown(address) else { return }
        keyStates[address] = state
    }

    // MARK: Interrupt

    public func interruptState(_ address: String) -> InterruptButtonState {
        interruptStates[address] ?? .ready
    }

    /// First press arms; a second press within the confirm window interrupts.
    public func pressInterrupt(_ address: String) {
        guard let agent = agent(address), agent.state != .exited else { return }
        switch interruptState(address) {
        case .ready:
            interruptStates[address] = .confirming
            schedule(.interruptConfirm, for: address, after: timing.interruptConfirmWindow) { [weak self] in
                guard let self, self.interruptStates[address] == .confirming else { return }
                self.interruptStates[address] = .ready
            }
        case .confirming:
            cancel(.interruptConfirm, for: address)
            interruptStates[address] = .interrupting
            armAdvance(address)
            Task { [client = client(for: address)] in
                let outcome: InterruptOutcome
                var failure: HerdrError?
                do {
                    outcome = try await client.interrupt(terminal: address)
                } catch let error as HerdrError {
                    outcome = .unknown
                    failure = error
                } catch {
                    outcome = .unknown
                    failure = .unavailable(error.localizedDescription)
                }
                self.finishInterrupt(address, outcome: outcome, failure: failure)
            }
        case .interrupting:
            break
        }
    }

    private func finishInterrupt(_ address: String, outcome: InterruptOutcome, failure: HerdrError?) {
        // Gone while the interrupt was out: nothing to show it on.
        guard isKnown(address) else { return }
        interruptStates[address] = .ready
        runtimes[address, default: AgentRuntime()].interruptFeedback = outcome
        lastInterruptError[address] = failure
        schedule(.interruptFeedback, for: address, after: timing.interruptFeedbackDuration) { [weak self] in
            self?.runtimes[address]?.interruptFeedback = nil
            self?.lastInterruptError[address] = nil
            self?.rebuild()
        }
        rebuild()
    }

    public private(set) var lastInterruptError: [String: HerdrError] = [:]

    // MARK: Launch

    /// Creates worktrees for "New worktree" launches; nil = unavailable.
    public var worktreeCreator: (any WorktreeCreating)?
    /// The catalog with the Settings CLIs, for telling generic agents' layouts apart.
    public var agentCLIs: [AgentCLI] = AgentCLI.catalog
    /// The worktree the last launch created, kept on disk even if the launch then failed.
    public private(set) var launchWorktree: String?
    /// A launch created a worktree (its path), e.g. for the recent-folders list.
    public var onWorktreeCreated: ((_ path: String) -> Void)?

    public var isLaunchBusy: Bool {
        switch launchState {
        case .starting, .creatingWorktree: true
        default: false
        }
    }

    /// With a plan, first creates the worktree, then launches in it (`request.folder` is replaced).
    /// Without the Herdr app, the agent starts in herdr-core, labelled for its space (the picked one, else the
    /// one Herdr showed last; a new space gets a fresh id and its name waits in `pendingSpaceNames`).
    public func launch(_ request: LaunchRequest, worktree: WorktreePlan? = nil) {
        if isLaunchBusy { return }
        var request = request
        request.withoutApp = !herdrAppRunning
        if request.withoutApp {
            if request.newSpaceName != nil {
                request.space = HerdrLabels.newID("sp")
            } else {
                request.space = HerdrLabels.target(picked: request.space, spaces: spaceTracker.offlineSpaces)
            }
        }
        launchWorktree = nil
        guard let worktree else { return startLaunch(request) }
        guard let creator = worktreeCreator else {
            launchState = .failed(HerdrError(kind: "worktree_failed", message: "Worktrees aren't available"))
            return
        }
        launchState = .creatingWorktree
        Task {
            switch await creator.create(worktree) {
            case .failure(let error):
                self.launchState = .failed(HerdrError(kind: "worktree_failed", message: error.message))
            case .success:
                self.launchWorktree = worktree.path
                self.onWorktreeCreated?(worktree.launchFolder)
                var request = request
                request.folder = worktree.launchFolder
                self.startLaunch(request)
            }
        }
    }

    private func startLaunch(_ request: LaunchRequest) {
        launchState = .starting(terminal: nil)
        launchHasTask = !request.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Task { [client] in
            do {
                let output = try await client.launch(request)
                // Only a space that came to be (a terminal labelled for it) waits for its name.
                if request.withoutApp, let name = request.newSpaceName, !name.isEmpty, let id = request.space {
                    self.pendingSpaceNames[id] = name
                }
                self.launchReturned(output)
            } catch {
                self.launchState = .failed(error as? HerdrError ?? .unavailable(error.localizedDescription))
            }
        }
    }

    private func launchReturned(_ output: LaunchOutput) {
        guard let terminal = output.terminal else {
            launchState = .unconfirmed(terminal: nil)
            return
        }
        if let status = records[terminal]?.info.status, status.state == "working" || !launchHasTask {
            launchState = .launched(terminal: terminal)
            return
        }
        if records[terminal]?.info.status == nil { launching.insert(terminal) }
        launchState = .starting(terminal: terminal)
        rebuild()
        launchTimer?.cancel()
        launchTimer = scheduler.schedule(after: timing.launchConfirmWindow) { [weak self] in
            guard let self, case .starting(let pending) = self.launchState, pending == terminal else { return }
            self.launchState = .unconfirmed(terminal: terminal)
            self.launching.remove(terminal)
            self.rebuild()
        }
    }

    public func resetLaunch() {
        if isLaunchBusy { return }
        launchState = .idle
        launchWorktree = nil
    }

    // MARK: Focus

    public func openInHerdr(_ address: String) async -> HerdrError? {
        // herdr-core agents open in the Herdr app; other sources focus in their own app.
        let source = records[address]?.source ?? primary
        guard source != primary || herdrAppRunning else {
            return HerdrError(kind: "app_not_running", message: "Herdr app isn't running")
        }
        do {
            try await client(for: address).focus(terminal: address)
            return nil
        } catch let error as HerdrError {
            return error
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }
}

// MARK: - State types

public struct PanelState: Equatable, Sendable {
    public var address: String
    public var output: ReadOutput?
    /// The agent's conversation from its transcript, when found (ticket 61).
    public var transcript: TranscriptSnapshot?
    public var fetchedAt: Date?
    public var isLoading = false
    public var error: HerdrError?
    /// The turn's changes view, while it's shown in this panel. Code lives only here: gone with the panel.
    public var changes: PanelChanges?

    public init(address: String) {
        self.address = address
    }
}

/// The open panel's view of a finished turn's changes.
public struct PanelChanges: Equatable, Sendable {
    public enum Load<Value: Equatable & Sendable>: Equatable, Sendable {
        case loading
        case loaded(Value)
        case failed
    }

    /// The summary being inspected; a new turn replaces it and closes the view.
    public var summary: ChangeSummary
    public var files: Load<[ChangedFile]> = .loading
    /// Diffs of the files expanded so far, by path.
    public var diffs: [String: Load<FileDiff>] = [:]
    public var expanded: Set<String> = []

    public init(summary: ChangeSummary) {
        self.summary = summary
    }
}

public enum SendState: Equatable, Sendable {
    /// In flight: Herdr waits until nobody has typed for a few seconds.
    case waiting
    case delivered
    case started
    case unconfirmed
    case failed(HerdrError)

    public var isInFlight: Bool { self == .waiting }

    public var label: String {
        switch self {
        case .waiting: "Waiting for you to stop typing…"
        case .delivered: "Delivered"
        case .started: "Agent started"
        case .unconfirmed: "Sent · unconfirmed"
        case .failed: "Failed"
        }
    }
}

public enum KeyPressState: Equatable, Sendable {
    case sending(String)
    case sent(String)
    case failed(String, HerdrError)
}

public enum InterruptButtonState: Equatable, Sendable {
    case ready
    case confirming
    case interrupting

    public var label: String {
        switch self {
        case .ready: "Interrupt current task"
        case .confirming: "Press again to confirm"
        case .interrupting: "Interrupting…"
        }
    }
}

public enum LaunchState: Equatable, Sendable {
    case idle
    /// "New worktree": `git worktree add` is running; the launch follows.
    case creatingWorktree
    /// Command sent (terminal nil) or terminal created and waiting for it to start working.
    case starting(terminal: String?)
    case launched(terminal: String)
    case unconfirmed(terminal: String?)
    case failed(HerdrError)

    public var label: String {
        switch self {
        case .idle: ""
        case .creatingWorktree: "Creating worktree…"
        case .starting: "Starting…"
        case .launched: "Launched"
        case .unconfirmed: "Created · task start unconfirmed"
        case .failed: "Launch failed"
        }
    }
}
