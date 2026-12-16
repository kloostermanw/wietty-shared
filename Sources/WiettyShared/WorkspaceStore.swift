import Foundation
import Observation

/// Where a `WorkspaceStore` stands with the Mac it shows.
public enum WorkspaceStoreState: Equatable, Sendable {
    /// A link is being made or is waiting for the server's `hello` and its first state,
    /// or a link dropped and the store with a probe does not know yet why. It is the
    /// first connect's, and a probing store's retries, never a retry's of a store with
    /// no probe, which stays `unreachable` until its handshake completes.
    case connecting
    /// The handshake is done and the `workspaces` part has arrived at least once.
    case connected
    /// The server refused the token. The store does not try again.
    case unauthorized
    /// No link could be had. The store tries again, except when no link can be made at
    /// all (an address that builds no URL).
    case unreachable
    /// The server speaks another version of the control channel, or none. The store
    /// does not try again. `server` is the version the server named in its `hello`, or 0
    /// for a server that predates the channel: one that answers 404 to `GET /api/hello`.
    case incompatible(server: Int, client: Int)
}

/// The workspaces of one Mac and the actions on their terminals, over one control
/// channel: the client's side of the handshake, the state parts and the requests.
///
/// The store does not know what carries its channel. `makeLink` hands it a `ControlLink`
/// for every attempt: a `WebSocketControlLink` to another Mac, or the Mac app's link to
/// its own core. A link is used once, so every attempt gets a new one.
///
/// **State.** `workspaces` is replaced wholesale by every `workspaces` part and is not
/// cleared when the link drops, so it is the last state the store was sent, and it is
/// current only while `state` is `.connected` and the store runs. `stop()` leaves
/// `state` and `workspaces` as they were, so both are stale on a stopped store.
///
/// **Requests.** The ten actions are requests. Each returns what the server answered or
/// throws a `ControlError`: the server's own, with its code and message, or one the
/// store makes. Those are `timeout` (no answer within the request timeout),
/// `connection-lost` (the link closed first, or there is none) and `invalid` (the
/// request could not be encoded or is too large to send, or the answer could not be
/// read). A response arrives
/// after the state the action produced, so `workspaces` is up to date when an action
/// returns. Cancelling the task that awaits an action does not withdraw the request:
/// the action returns with the response, or throws when the request times out or the
/// link closes.
///
/// **No more than 64 requests at once.** The server handles one request of a connection
/// at a time, and at most 64 more may wait behind one whose handler suspends. One more
/// and the server closes the connection with no answer to any of them, which the store
/// sees as a drop. The store does not cap or queue what it sends, so a caller that
/// starts many actions at once (one per terminal of a workspace, say) has to throttle
/// them itself.
///
/// **A drop.** When the link closes while the store runs, the requests in flight fail,
/// the store is `.connecting` at once and asks its probe why. 401 makes it
/// `.unauthorized` for good. 404 means a server that has no `GET /api/hello`, so one
/// from before the control channel, and makes it `.incompatible(server: 0, client:)`
/// for good. Anything else makes it `.unreachable`, and it tries again after the retry
/// delay, for as long as it takes. A store with no probe (the local one) is
/// `.unreachable` at once and tries again the same way. It keeps `.unreachable` through
/// those retries, and is `.connected` when a retry's handshake completes.
///
/// **A timeout closes the link.** A link has no ping, so a peer that vanished without
/// closing is only noticed by a request that gets no answer. The store then lets go of
/// the link and goes the way of a drop.
///
/// **The handshake has a deadline.** A link that has not made the store `.connected`
/// within the request timeout of being made (no `hello` of the server, or no first
/// `workspaces` part after it) is let go of too, and the store goes the way of a drop.
/// A Mac that still serves the old control socket ends up `.incompatible` this way: it
/// never says `hello`, and its probe answers 404.
@MainActor @Observable
public final class WorkspaceStore {
    public private(set) var state: WorkspaceStoreState = .connecting
    public private(set) var workspaces: [Workspace] = []
    /// The serving Mac's agents, replaced wholesale by every `agents` part. Kept across a drop.
    /// Empty against a Mac of 2.0.0, which sends none.
    public private(set) var agents: [Agent] = []
    /// The serving Mac's groups and its selected group. Nil until a `groups` part arrived;
    /// a Mac of 2.1.0 never sends one. Kept across a drop, as `agents` is.
    public private(set) var groups: GroupList?
    /// The serving Mac can manage its workspaces and groups over the channel.
    public var supportsManagement: Bool { groups != nil }
    /// The serving Mac's processes, tests and checks, one entry per workspace. Nil until a
    /// `jobs` part arrived; a Mac of 2.2.0 never sends one. Kept across a drop, as `groups` is.
    public private(set) var jobs: [JobWorkspace]?
    /// The serving Mac carries processes, tests, checks and their logs over the channel.
    public var supportsJobs: Bool { jobs != nil }
    /// What each workspace's `wietty.json` says, one entry per workspace. Nil until a `config`
    /// part arrived; a Mac of 2.3.0 never sends one. Kept across a drop, as `jobs` is.
    public private(set) var config: [WorkspaceConfigState]?
    /// The serving Mac carries each workspace's config, and its changes, over the channel.
    public var supportsConfig: Bool { config != nil }
    /// The serving Mac's settings. Nil until a `settings` part arrived, which only the local
    /// socket of the Mac's own window sends. Kept across a drop, as `config` is.
    public private(set) var settings: ServerSettings?
    /// The serving Mac carries its settings, and their changes, over this channel.
    public var supportsSettings: Bool { settings != nil }
    /// The serving Mac's open notices. Nil until a `notices` part arrived (an empty list is a
    /// part), which only the local socket of the Mac's own window sends. Kept across a drop.
    public private(set) var notices: [ServerNotice]?
    /// The serving Mac carries its notices, and their dismissal, over this channel.
    public var supportsNotices: Bool { notices != nil }
    /// The entry of one workspace, or nil without a `config` part or for a workspace it does not list.
    public func config(of workspace: UUID) -> WorkspaceConfigState? {
        config?.first { $0.workspace == workspace }
    }
    /// The entry of one workspace, or nil without a `jobs` part or for a workspace it does not list.
    public func jobs(of workspace: UUID) -> JobWorkspace? {
        jobs?.first { $0.workspace == workspace }
    }
    /// Every event of the server, in order, for one reader. Made once per store and finished
    /// when the store is deinitialized, so it outlives links and reconnects. Buffers the
    /// newest 256 events while nobody reads. Events are not state: a reconnect replays none,
    /// so read `workspaces` when one arrives, as the state it follows is already there.
    @ObservationIgnored public let events: AsyncStream<ControlEvent>
    @ObservationIgnored private let eventSink: AsyncStream<ControlEvent>.Continuation
    /// The connection this store was made for. Nil for a local store.
    public let connection: RemoteConnection?

    @ObservationIgnored private let makeLink: @MainActor () -> (any ControlLink)?
    @ObservationIgnored private let probe: (@Sendable () async -> Int?)?
    @ObservationIgnored private let requestTimeout: Duration
    @ObservationIgnored private let handshakeTimeout: Duration
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let sleep: @MainActor @Sendable (Duration) async throws -> Void

    @ObservationIgnored private var running = false
    /// The link of the current attempt. Nil between attempts and when stopped.
    @ObservationIgnored private var link: (any ControlLink)?
    /// Counts the links and their ends: raised whenever a link is made and whenever one
    /// is let go of. Whatever was started for a link (its reader, the timeouts of its
    /// requests, the recovery after it) carries the number it was started under and does
    /// nothing once that is no longer the current one.
    @ObservationIgnored private var generation = 0
    /// The server's `hello` with this client's version has arrived on the current link.
    @ObservationIgnored private var greeted = false
    @ObservationIgnored private var nextRequestId = 1
    @ObservationIgnored private var inFlight: [Int: InFlight] = [:]
    /// Every feed `log(of:)` made that is still held by someone.
    @ObservationIgnored private var logFeeds: [WeakLogFeed] = []
    /// The live log subscriptions of the current link, by their id. Cleared when the link
    /// is let go of: ids restart per connection.
    @ObservationIgnored private var logSubscriptions: [Int: WeakLogFeed] = [:]
    /// The probe and the retry after a drop. Internal so a test can wait for its end.
    @ObservationIgnored private(set) var recovery: Task<Void, Never>?
    /// The deadline of the current link's handshake. Internal for the same reason.
    @ObservationIgnored private(set) var handshake: Task<Void, Never>?

    private struct InFlight {
        /// Told the outcome as the store reads it: a response within the job that reads
        /// it, so before the link's next message is handled.
        let answered: (Result<Data, ControlError>) -> Void
        let timeout: Task<Void, Never>
    }

    private struct WeakLogFeed {
        weak var feed: LogFeed?
    }

    // MARK: The errors the store makes

    static let timedOut = ControlError(code: "timeout", message: "The request got no answer in time.")
    static let connectionLost = ControlError(
        code: "connection-lost", message: "The connection was lost before the request was answered.")
    static let noConnection = ControlError(
        code: "connection-lost", message: "There is no connection to send the request over.")
    static let tooLarge = ControlError(code: "invalid", message: "The request is too large to send.")
    static let notEncodable = ControlError(code: "invalid", message: "The request could not be encoded.")
    static let unreadableAnswer = ControlError(
        code: "invalid", message: "The answer to the request could not be read.")

    // MARK: Making one

    /// `makeLink` is asked for a new link on `start()` and for every retry. Nil means
    /// that no link can be made at all (an address that builds no URL), which makes the
    /// store `.unreachable` with no retry.
    ///
    /// `probe` answers the HTTP status of `GET /api/hello`, or nil when the host could
    /// not be reached. It is asked after a link dropped. A local store passes nil.
    public convenience init(connection: RemoteConnection? = nil,
                            makeLink: @escaping @MainActor () -> (any ControlLink)?,
                            probe: (@Sendable () async -> Int?)? = nil,
                            requestTimeout: Duration = .seconds(15),
                            retryDelay: Duration = .seconds(2)) {
        self.init(connection: connection, makeLink: makeLink, probe: probe, requestTimeout: requestTimeout,
                  retryDelay: retryDelay, sleep: { try await Task.sleep(for: $0) })
    }

    /// The store of another Mac: a `WebSocketControlLink` to its control channel, and a
    /// probe of its `GET /api/hello`. Both addresses come from `RemoteEndpoints`, with
    /// the token the connection carries.
    public convenience init(connection: RemoteConnection) {
        let endpoints = RemoteEndpoints(connection)
        self.init(connection: connection,
                  makeLink: { endpoints.control.map { WebSocketControlLink(url: $0) } },
                  probe: { await Self.probeStatus(url: endpoints.hello) })
    }

    /// Internal: `sleep` is how the store waits out a request's timeout, the handshake's
    /// deadline and the retry delay, so the tests can hold the clock. It runs on the main
    /// actor, and throws when its task is cancelled. `handshakeTimeout` is the request
    /// timeout unless a test gives it a value of its own, to tell the two sleeps apart.
    init(connection: RemoteConnection?,
         makeLink: @escaping @MainActor () -> (any ControlLink)?,
         probe: (@Sendable () async -> Int?)?,
         requestTimeout: Duration,
         handshakeTimeout: Duration? = nil,
         retryDelay: Duration,
         sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void) {
        self.connection = connection
        self.makeLink = makeLink
        self.probe = probe
        self.requestTimeout = requestTimeout
        self.handshakeTimeout = handshakeTimeout ?? requestTimeout
        self.retryDelay = retryDelay
        self.sleep = sleep
        (events, eventSink) = AsyncStream.makeStream(of: ControlEvent.self, bufferingPolicy: .bufferingNewest(256))
    }

    deinit {
        eventSink.finish()
    }

    /// The HTTP status of a GET, or nil when the host could not be reached or no URL
    /// could be built. Whatever error there was is dropped here: an error of URLSession
    /// names the address, and the address carries the token.
    private nonisolated static func probeStatus(url: URL?) async -> Int? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    // MARK: Running

    /// Makes a link and begins the handshake. Does nothing on a store that runs, also
    /// one that ended up `.unauthorized`, `.incompatible` or with no link to make: call
    /// `stop()` first to try those again.
    public func start() {
        guard !running else { return }
        running = true
        connect()
    }

    /// Closes the link, fails the requests in flight with `connection-lost` and
    /// schedules nothing. `state` and `workspaces` stay as they were.
    public func stop() {
        running = false
        recovery?.cancel()
        recovery = nil
        releaseLink()
    }

    private func connect(retry: Bool = false) {
        guard let link = makeLink() else {
            setState(.unreachable)
            return
        }
        generation += 1
        self.link = link
        greeted = false
        nextRequestId = 1
        // A retry of a store with no probe keeps `unreachable` until the handshake
        // completes: such a store retries without end, and `connecting` on every
        // attempt would make whoever draws the state flicker once per retry.
        if !(retry && probe == nil) { setState(.connecting) }

        // The reader holds the stream and not the link, and the store only weakly, so
        // neither is kept by it. It ends when the stream does: after the link's
        // `.closed`, which `stop()` on the link makes too. It is never cancelled, so it
        // never waits for a `.closed` that cannot come.
        let events = link.events
        let generation = generation
        Task { @MainActor [weak self] in
            for await event in events {
                self?.handle(event, of: generation)
            }
        }
        link.start()
        link.send(.hello(protocolVersion: ControlProtocol.version))

        // A server that never says hello, or never sends its first state, would leave
        // the store connecting for good with the link open.
        let handshakeTimeout = handshakeTimeout
        let sleep = sleep
        handshake = Task { @MainActor [weak self] in
            guard (try? await sleep(handshakeTimeout)) != nil else { return }
            self?.handshakeTimedOut(of: generation)
        }
    }

    private func handshakeTimedOut(of generation: Int) {
        guard generation == self.generation, state != .connected else { return }
        dropped()
    }

    /// Lets go of the current link, if there is one: what it still says changes nothing
    /// from here on, and its requests fail.
    private func releaseLink() {
        generation += 1
        let old = link
        link = nil
        greeted = false
        handshake?.cancel()
        handshake = nil
        let failed = inFlight.values
        inFlight = [:]
        old?.stop()
        logSubscriptions = [:]
        for feed in liveLogFeeds() { feed.linkReleased() }
        for request in failed {
            request.timeout.cancel()
            request.answered(.failure(Self.connectionLost))
        }
    }

    private func setState(_ new: WorkspaceStoreState) {
        if state != new { state = new }
    }

    // MARK: What the link says

    private func handle(_ event: ControlLinkEvent, of generation: Int) {
        // `stop()` lets go of the link too, so a stopped store has no current link.
        guard generation == self.generation else { return }
        switch event {
        case .message(.hello(let version)):
            guard !greeted else { return }
            if version == ControlProtocol.version {
                greeted = true
            } else {
                // The server closes after its hello. The store lets go of the link
                // first, so that `.closed` is one of an old link and no drop.
                releaseLink()
                setState(.incompatible(server: version, client: ControlProtocol.version))
            }
        case .message(.state(let part, let value)):
            guard greeted else { return }
            switch part {
            case ControlPart.workspaces:
                guard let decoded = try? ControlJSON.decode([Workspace].self, from: value) else { return }
                if workspaces != decoded { workspaces = decoded }
                let connects = state != .connected
                setState(.connected)
                handshake?.cancel()
                handshake = nil
                if connects {
                    for feed in liveLogFeeds() { feed.subscribeIfDue() }
                }
            case ControlPart.agents:
                // Not a part that connects the store: only `workspaces` does.
                guard let decoded = try? ControlJSON.decode([Agent].self, from: value) else { return }
                if agents != decoded { agents = decoded }
            case ControlPart.groups:
                // Not a part that connects the store either.
                guard let decoded = try? ControlJSON.decode(GroupList.self, from: value) else { return }
                if groups != decoded { groups = decoded }
            case ControlPart.jobs:
                // Not a part that connects the store either.
                guard let decoded = try? ControlJSON.decode([JobWorkspace].self, from: value) else { return }
                let arrives = jobs == nil
                if jobs != decoded { jobs = decoded }
                // A server sends `jobs` before `workspaces`; one that sends it later still
                // lets a started feed subscribe.
                if arrives, state == .connected {
                    for feed in liveLogFeeds() { feed.subscribeIfDue() }
                }
            case ControlPart.config:
                // Not a part that connects the store either.
                guard let decoded = try? ControlJSON.decode([WorkspaceConfigState].self, from: value) else { return }
                if config != decoded { config = decoded }
            case ControlPart.settings:
                // Not a part that connects the store either.
                guard let decoded = try? ControlJSON.decode(ServerSettings.self, from: value) else { return }
                if settings != decoded { settings = decoded }
            case ControlPart.notices:
                // Not a part that connects the store either.
                guard let decoded = try? ControlJSON.decode([ServerNotice].self, from: value) else { return }
                if notices != decoded { notices = decoded }
            default:
                return
            }
        case .message(.event(let name, let value)):
            guard greeted, let event = ControlEvent(name: name, value: value) else { return }
            eventSink.yield(event)
        case .message(.response(let id, let outcome)):
            guard let request = inFlight.removeValue(forKey: id) else { return }
            request.timeout.cancel()
            request.answered(outcome)
        case .message(.log(let chunk)):
            // A message of a subscription this link does not hold (one stopped, or one of
            // an earlier connection whose id was reused) is dropped.
            guard greeted, let feed = logSubscriptions[chunk.subscription]?.feed else { return }
            if chunk.gone { logSubscriptions[chunk.subscription] = nil }
            feed.receive(chunk)
        case .message(.request), .unparsed:
            break
        case .closed:
            dropped()
        }
    }

    /// The current link is gone: by its own `.closed`, because a request timed out, or
    /// because its handshake did. Only ever called for the current link, and there is
    /// one only while the store runs, so there is always something to recover. A store
    /// with no probe says `unreachable` at once and keeps it through every retry, so a
    /// line that draws the state is steady. A store with a probe says `connecting`
    /// until the probe answers.
    private func dropped() {
        releaseLink()
        recovery?.cancel()
        let generation = generation
        let probe = probe
        let retryDelay = retryDelay
        let sleep = sleep
        // Set before the probe is awaited: a host that sleeps drops packets and does
        // not refuse them, so the probe can take its whole timeout, and until then the
        // store would look connected to a Mac that is gone.
        setState(probe == nil ? .unreachable : .connecting)
        recovery = Task { @MainActor [weak self] in
            if let probe {
                let status = await probe()
                guard let self, self.isCurrent(generation) else { return }
                // A wrong token does not mend itself, and neither does a server with no
                // `GET /api/hello`, which is one from before the control channel. Trying
                // either again would go on forever.
                switch status {
                case 401:
                    self.setState(.unauthorized)
                    return
                case 404:
                    self.setState(.incompatible(server: 0, client: ControlProtocol.version))
                    return
                default:
                    self.setState(.unreachable)
                }
            }
            guard (try? await sleep(retryDelay)) != nil else { return }
            guard let self, self.isCurrent(generation) else { return }
            self.connect(retry: true)
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        running && generation == self.generation && !Task.isCancelled
    }

    // MARK: Requests

    /// Opens a row. `agent` and `arguments` need `kind` to be `claude`: nil `arguments` is
    /// the agent's defaults, an empty string its bare command.
    public func openTerminal(in workspace: UUID, kind: String, agent: UUID? = nil,
                             arguments: String? = nil) async throws -> TerminalOpenResult {
        try await call(ControlMethod.terminalOpen,
                       TerminalOpenParams(workspace: workspace, kind: kind, agent: agent, arguments: arguments))
    }

    /// Gives the row a name of its own, on the serving Mac.
    public func rename(terminal: UUID, to name: String) async throws {
        _ = try await request(ControlMethod.terminalRename,
                              params: Self.encoded(TerminalRenameParams(terminal: terminal, name: name)))
    }

    /// Types `text` into the row's terminal. A request above the 4 MiB message limit throws
    /// `invalid` and sends nothing.
    public func send(terminal: UUID, text: String) async throws {
        _ = try await request(ControlMethod.terminalSend,
                              params: Self.encoded(TerminalSendParams(terminal: terminal, text: text)))
    }

    /// Clears the row's need for attention on the serving Mac.
    public func clearAttention(terminal: UUID) async throws {
        _ = try await request(ControlMethod.terminalClearAttention,
                              params: Self.encoded(TerminalParams(terminal: terminal)))
    }

    /// Makes sure the row has a running session and answers with it. Attach to the
    /// session this returns and not to the one the row carried: a row that had to be
    /// started has a new one.
    public func activate(terminal: UUID) async throws -> String {
        let result: SessionResult = try await call(ControlMethod.terminalActivate, TerminalParams(terminal: terminal))
        return result.session
    }

    /// Answers with the row's new session.
    public func restart(terminal: UUID) async throws -> String {
        let result: SessionResult = try await call(ControlMethod.terminalRestart, TerminalParams(terminal: terminal))
        return result.session
    }

    /// Ends the row's program and keeps the row. Not `stop()`, which ends this store's
    /// own connection.
    public func stop(terminal: UUID) async throws {
        _ = try await request(ControlMethod.terminalStop, params: Self.encoded(TerminalParams(terminal: terminal)))
    }

    /// Ends the row's program and removes the row.
    public func close(terminal: UUID) async throws {
        _ = try await request(ControlMethod.terminalClose, params: Self.encoded(TerminalParams(terminal: terminal)))
    }

    public func refreshGit() async throws {
        _ = try await request(ControlMethod.gitRefresh, params: ControlJSON.emptyObject)
    }

    // MARK: Workspace and group management

    /// Adds the folder at `path` as a workspace and answers with its id. A leading `~` is
    /// expanded by the serving Mac.
    public func createWorkspace(at path: String) async throws -> UUID {
        try await addWorkspace(at: path).workspace
    }

    /// As `createWorkspace(at:)`, with the whole answer: `needsApproval` is true when the
    /// folder's `wietty.json` left lines waiting for approval (always false against a Mac of
    /// 2.3.0 or earlier, which does not say).
    public func addWorkspace(at path: String) async throws -> WorkspaceCreateResult {
        try await call(ControlMethod.workspaceCreate, WorkspaceCreateParams(path: path))
    }

    public func deleteWorkspace(_ workspace: UUID) async throws {
        _ = try await request(ControlMethod.workspaceDelete,
                              params: Self.encoded(WorkspaceParams(workspace: workspace)))
    }

    /// A nil `name` resets the name.
    public func renameWorkspace(_ workspace: UUID, to name: String?) async throws {
        _ = try await request(ControlMethod.workspaceRename,
                              params: Self.encoded(WorkspaceRenameParams(workspace: workspace, name: name)))
    }

    /// A nil `before` moves the workspace to the end.
    public func moveWorkspace(_ workspace: UUID, before: UUID?) async throws {
        _ = try await request(ControlMethod.workspaceMove,
                              params: Self.encoded(WorkspaceMoveParams(workspace: workspace, before: before)))
    }

    public func setCollapsed(_ workspace: UUID, _ collapsed: Bool) async throws {
        _ = try await request(ControlMethod.workspaceSetCollapsed,
                              params: Self.encoded(WorkspaceCollapsedParams(workspace: workspace, collapsed: collapsed)))
    }

    /// A nil `group` removes the workspace from its group.
    public func setGroup(of workspace: UUID, to group: UUID?) async throws {
        _ = try await request(ControlMethod.workspaceSetGroup,
                              params: Self.encoded(WorkspaceGroupParams(workspace: workspace, group: group)))
    }

    /// Answers with the new group's id.
    public func createGroup(named name: String) async throws -> UUID {
        let result: GroupCreateResult = try await call(ControlMethod.groupCreate, GroupCreateParams(name: name))
        return result.group
    }

    public func renameGroup(_ group: UUID, to name: String) async throws {
        _ = try await request(ControlMethod.groupRename,
                              params: Self.encoded(GroupRenameParams(group: group, name: name)))
    }

    public func deleteGroup(_ group: UUID) async throws {
        _ = try await request(ControlMethod.groupDelete, params: Self.encoded(GroupParams(group: group)))
    }

    /// A nil `before` moves the group to the end.
    public func moveGroup(_ group: UUID, before: UUID?) async throws {
        _ = try await request(ControlMethod.groupMove,
                              params: Self.encoded(GroupMoveParams(group: group, before: before)))
    }

    /// A nil `group` selects All.
    public func selectGroup(_ group: UUID?) async throws {
        _ = try await request(ControlMethod.groupSelect, params: Self.encoded(GroupSelectParams(group: group)))
    }

    /// The folders of `path` on the serving Mac. A nil `path` starts at its user's home.
    public func listDirectory(_ path: String?, hidden: Bool = false) async throws -> DirectoryListing {
        try await call(ControlMethod.fsList, DirectoryListParams(path: path, hidden: hidden))
    }

    /// Starts a job: a process starts, a test runs, and a check runs now, past its cache.
    /// Throws `invalid` for a job that is running or cannot start, and `not-found` for a
    /// workspace or definition that does not exist.
    public func startJob(_ job: JobRef) async throws {
        _ = try await request(ControlMethod.jobStart, params: Self.encoded(job))
    }

    /// Stops a process (its stop command, or the signal ladder), or cancels a test or a
    /// check. Throws `not-found` for a workspace or definition that does not exist.
    public func stopJob(_ job: JobRef) async throws {
        _ = try await request(ControlMethod.jobStop, params: Self.encoded(job))
    }

    /// Restarts a process. A process only: a test or a check throws `invalid`, and a
    /// workspace or definition that does not exist `not-found`.
    public func restartJob(_ job: JobRef) async throws {
        _ = try await request(ControlMethod.jobRestart, params: Self.encoded(job))
    }

    /// Ends a job with SIGKILL. Throws `not-found` for a workspace or definition that does
    /// not exist.
    public func killJob(_ job: JobRef) async throws {
        _ = try await request(ControlMethod.jobKill, params: Self.encoded(job))
    }

    /// Clears the job's log. Its line numbers go on from where they were. Throws
    /// `not-found` for a workspace or definition that does not exist.
    public func clearLog(of job: JobRef) async throws {
        _ = try await request(ControlMethod.jobClearLog, params: Self.encoded(job))
    }

    /// Starts every test of `workspace` that is not running. Returns how many started.
    public func runAllTests(in workspace: UUID) async throws -> Int {
        let result: RunAllTestsResult = try await call(ControlMethod.jobRunAllTests,
                                                       WorkspaceJobsParams(workspace: workspace))
        return result.started
    }

    // MARK: Config

    /// Approves the lines of the workspace's `wietty.json` that wait for approval. Send the
    /// lines you showed (`config(of:).pending`): the server approves exactly those. With
    /// nothing pending it does nothing and succeeds. Throws `not-found` for a workspace that
    /// does not exist.
    public func approveConfig(of workspace: UUID, commands: [String]) async throws {
        _ = try await request(ControlMethod.configApprove,
                              params: Self.encoded(ConfigApproveParams(workspace: workspace, commands: commands)))
    }

    /// Turns config sync on: writes the workspace's `wietty.json` from what it runs now.
    /// Throws `invalid` when sync is already on.
    public func enableConfigSync(for workspace: UUID) async throws {
        _ = try await request(ControlMethod.configEnableSync,
                              params: Self.encoded(WorkspaceParams(workspace: workspace)))
    }

    /// Applies the changes of the workspace's `wietty.json` to what it runs.
    public func applyConfig(of workspace: UUID) async throws {
        _ = try await request(ControlMethod.configApply,
                              params: Self.encoded(WorkspaceParams(workspace: workspace)))
    }

    /// Adds a process, test or check named `name`, or replaces the one named `originalName`
    /// (a rename when the names differ). Throws `invalid` while sync is off, approval is
    /// pending or the file cannot be read, for an empty or taken name, and when the item it
    /// replaces was renamed or removed meanwhile.
    public func setConfigItem(in workspace: UUID, name: String, replacing originalName: String? = nil,
                              value: ConfigItemValue) async throws {
        _ = try await request(ControlMethod.configItemSet,
                              params: Self.encoded(ConfigItemSetParams(workspace: workspace, name: name,
                                                                       originalName: originalName, value: value)))
    }

    /// Removes a process, test or check. Throws `not-found` for one that does not exist.
    public func removeConfigItem(_ item: JobRef) async throws {
        _ = try await request(ControlMethod.configItemRemove, params: Self.encoded(item))
    }

    public func addConfigRow(in workspace: UUID, kind: ConfigRowKind, slot: String, type: String? = nil,
                             prefix: String? = nil, fixedNaming: Bool? = nil) async throws {
        _ = try await request(ControlMethod.configRowAdd,
                              params: Self.encoded(ConfigRowAddParams(workspace: workspace, kind: kind, slot: slot,
                                                                      type: type, prefix: prefix,
                                                                      fixedNaming: fixedNaming)))
    }

    public func updateConfigRow(_ row: UUID, in workspace: UUID, slot: String, type: String? = nil,
                                prefix: String? = nil, fixedNaming: Bool? = nil) async throws {
        _ = try await request(ControlMethod.configRowUpdate,
                              params: Self.encoded(ConfigRowUpdateParams(workspace: workspace, row: row, slot: slot,
                                                                         type: type, prefix: prefix,
                                                                         fixedNaming: fixedNaming)))
    }

    public func removeConfigRow(_ row: UUID, in workspace: UUID) async throws {
        _ = try await request(ControlMethod.configRowRemove,
                              params: Self.encoded(ConfigRowParams(workspace: workspace, row: row)))
    }

    /// `index` is the row's index among the rows of its kind after the move.
    public func moveConfigRow(_ row: UUID, in workspace: UUID, to index: Int) async throws {
        _ = try await request(ControlMethod.configRowMove,
                              params: Self.encoded(ConfigRowMoveParams(workspace: workspace, row: row, to: index)))
    }

    public func setShellInit(_ lines: [String], in workspace: UUID) async throws {
        _ = try await request(ControlMethod.configSetShellInit,
                              params: Self.encoded(ConfigShellInitParams(workspace: workspace, lines: lines)))
    }

    // MARK: Settings

    public func updateSettings(_ change: SettingsUpdateParams) async throws {
        _ = try await request(ControlMethod.settingsUpdate, params: Self.encoded(change))
    }

    public func restartMCP() async throws {
        _ = try await request(ControlMethod.settingsRestartMCP, params: ControlJSON.emptyObject)
    }

    /// Asks the serving process to stop. It answers before it goes, and every terminal
    /// it has is closed. Refused by a server whose process is not its own to end.
    public func stopServer() async throws {
        _ = try await request(ControlMethod.serverStop, params: ControlJSON.emptyObject)
    }

    public func setTerminalProfile(_ profile: TerminalProfileSettings) async throws {
        _ = try await request(ControlMethod.terminalSetProfile, params: Self.encoded(profile))
    }

    /// The URL of this Mac's remote access, or nil when the server has no network address to
    /// give (it answers whether or not remote access is on). It holds the access
    /// token: the store keeps no copy and logs nothing of it, and neither may the caller.
    public func remoteAccessURL() async throws -> String? {
        let result: RemoteAccessResult = try await call(ControlMethod.settingsRemoteAccess, EmptyParams())
        return result.url
    }

    /// Answers with the new agent's id.
    public func createAgent(name: String, command: String, defaultArguments: String = "") async throws -> UUID {
        let result: AgentCreateResult = try await call(
            ControlMethod.agentCreate,
            AgentCreateParams(name: name, command: command, defaultArguments: defaultArguments))
        return result.agent
    }

    /// A nil field keeps the agent's value; an empty `defaultArguments` clears it.
    public func updateAgent(_ agent: UUID, name: String? = nil, command: String? = nil,
                            defaultArguments: String? = nil) async throws {
        _ = try await request(ControlMethod.agentUpdate,
                              params: Self.encoded(AgentUpdateParams(agent: agent, name: name, command: command,
                                                                     defaultArguments: defaultArguments)))
    }

    public func moveAgent(_ agent: UUID, to: Int) async throws {
        _ = try await request(ControlMethod.agentMove, params: Self.encoded(AgentMoveParams(agent: agent, to: to)))
    }

    public func deleteAgent(_ agent: UUID) async throws {
        _ = try await request(ControlMethod.agentDelete, params: Self.encoded(AgentParams(agent: agent)))
    }

    /// Dismisses one notice of the serving Mac. Only its own window's socket serves it.
    public func dismissNotice(_ notice: UUID) async throws {
        _ = try await request(ControlMethod.noticeDismiss, params: Self.encoded(NoticeParams(notice: notice)))
    }

    private struct EmptyParams: Encodable {}

    private func call<Params: Encodable, Answer: Decodable>(_ method: String, _ params: Params) async throws -> Answer {
        let data = try await request(method, params: Self.encoded(params))
        guard let answer = try? ControlJSON.decode(Answer.self, from: data) else { throw Self.unreadableAnswer }
        return answer
    }

    private static func encoded<Params: Encodable>(_ params: Params) throws -> Data {
        guard let data = try? ControlJSON.encode(params) else { throw notEncodable }
        return data
    }

    /// Sends one request on the current link and waits for its response, its timeout or
    /// the end of the link. Internal so a test can send a request no action makes.
    func request(_ method: String, params: Data) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            do {
                try send(method, params: params) { continuation.resume(with: $0.mapError { $0 as any Error }) }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// Sends one request on the current link and tells `answered` its response, its
    /// timeout or the end of the link, once. Throws, and sends nothing, when there is no
    /// link or the request is too large.
    private func send(_ method: String, params: Data,
                      answered: @escaping (Result<Data, ControlError>) -> Void) throws {
        guard let link else { throw Self.noConnection }
        let id = nextRequestId
        let message = ControlMessage.request(id: id, method: method, params: params)
        // The link drops a message above the limit without a word, and the request
        // would then wait out its timeout and take the link with it.
        guard ControlCodec.text(for: message).utf8.count <= ControlProtocol.maxMessageSize else {
            throw Self.tooLarge
        }
        nextRequestId += 1
        let generation = generation
        let requestTimeout = requestTimeout
        let sleep = sleep
        let timeout = Task { @MainActor [weak self] in
            guard (try? await sleep(requestTimeout)) != nil else { return }
            self?.timedOut(id, of: generation)
        }
        inFlight[id] = InFlight(answered: answered, timeout: timeout)
        link.send(message)
    }

    private func timedOut(_ id: Int, of generation: Int) {
        guard generation == self.generation, let request = inFlight.removeValue(forKey: id) else { return }
        request.answered(.failure(Self.timedOut))
        dropped()
    }

    // MARK: Logs

    /// A feed of one job's log. It does nothing until `start()`. The store holds it weakly.
    public func log(of job: JobRef) -> LogFeed {
        let feed = LogFeed(job: job, store: self)
        logFeeds.removeAll { $0.feed == nil }
        logFeeds.append(WeakLogFeed(feed: feed))
        return feed
    }

    private func liveLogFeeds() -> [LogFeed] {
        logFeeds.removeAll { $0.feed == nil }
        return logFeeds.compactMap(\.feed)
    }

    /// Sends `log.subscribe` for `feed`. Its answer is dealt with as it is read, so the
    /// subscription is known before the `log` messages that follow the response are.
    func subscribeLog(_ feed: LogFeed, attempt: Int) throws {
        try send(ControlMethod.logSubscribe, params: Self.encoded(feed.job)) { [weak self, weak feed] outcome in
            guard let self else { return }
            switch outcome {
            case .success(let data):
                guard let result = try? ControlJSON.decode(LogSubscribeResult.self, from: data) else {
                    feed?.refused(Self.unreadableAnswer, attempt: attempt)
                    return
                }
                if let feed, feed.subscribed(result.subscription, attempt: attempt) {
                    self.logSubscriptions[result.subscription] = WeakLogFeed(feed: feed)
                } else {
                    // Stopped, started again or released while the subscribe was in flight.
                    self.unsubscribeLog(result.subscription)
                }
            case .failure(let refusal):
                feed?.refused(refusal, attempt: attempt)
            }
        }
    }

    /// Sends `log.unsubscribe` and ignores its answer.
    func unsubscribeLog(_ subscription: Int) {
        logSubscriptions[subscription] = nil
        guard let params = try? Self.encoded(LogUnsubscribeParams(subscription: subscription)) else { return }
        try? send(ControlMethod.logUnsubscribe, params: params) { _ in }
    }

    /// A feed was released while subscribed. Only an entry whose feed is gone is
    /// unsubscribed: after a drop the table was cleared and the id may name another feed's
    /// subscription on the new link.
    func logFeedReleased(subscription: Int) {
        // The task that calls this runs after the feed's deinit, and a drop and a reconnect
        // may come in between: the table is cleared then, and the new connection numbers its
        // subscriptions from 1 again, so the same id may now be another feed's. Only an entry
        // whose feed is gone is this one.
        guard let entry = logSubscriptions[subscription], entry.feed == nil else { return }
        unsubscribeLog(subscription)
    }
}
