import Foundation
import Observation
import Testing
@testable import WiettyShared

/// `WorkspaceStore` against `FakeControlLink`, with the sleep and the probe in the
/// test's hands.
///
/// No test waits for time to pass. A test waits for something the store does (a link it
/// makes, a message it sends, a sleep or a probe it asks for, a property it changes), or
/// for the link's reader to have dealt with what was delivered (`settled()`), and looks
/// afterwards. That nothing was scheduled is shown the same way: the store asks for its
/// sleep on the main actor, within the job that decides to retry, so a retry that was
/// decided on is on record by the time the test looks. A wait for something that never
/// comes gives up after `TestWaiter.limit`, and the expectation after it fails. No test
/// awaits the store directly: a request that is never answered would hang the run,
/// since the time limit cannot end a task that waits on a continuation.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WorkspaceStoreTests {
    static let timeout = Duration.seconds(7)
    static let retry = Duration.seconds(3)
    /// Not the request timeout, as it is outside the tests, so that a test can tell the
    /// sleep of a handshake's deadline from the sleep of a request's timeout.
    static let handshake = Duration.seconds(11)
    static let version = ControlProtocol.version

    static let first = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    static let rowA = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    /// One store with everything it is given.
    @MainActor
    final class Harness {
        let links = TestLog<FakeControlLink>()
        /// The sleeps of request timeouts and retry delays.
        let sleeps: ManualCalls<Duration, Bool>
        /// The sleeps of handshake deadlines, one per link.
        let handshakes: ManualCalls<Duration, Bool>
        let probes: ManualCalls<Void, Int?>
        let store: WorkspaceStore

        /// `linkable` false gives a store whose `makeLink` answers nil. With
        /// `honourCancellation` false the sleeps and the probe go on when their task is
        /// cancelled and answer what the test answers, so that what stops the store from
        /// acting on them is its own guard.
        init(probe: Bool = true, linkable: Bool = true, honourCancellation: Bool = true) {
            let links = links
            let sleeps = ManualCalls<Duration, Bool>(honoursCancellation: honourCancellation)
            let handshakes = ManualCalls<Duration, Bool>(honoursCancellation: honourCancellation)
            let probes = ManualCalls<Void, Int?>(honoursCancellation: honourCancellation)
            self.sleeps = sleeps
            self.handshakes = handshakes
            self.probes = probes
            let makeLink: @MainActor () -> (any ControlLink)? = {
                guard linkable else { return nil }
                let link = FakeControlLink()
                links.append(link)
                return link
            }
            let asked: @Sendable () async -> Int? = {
                guard let status = await probes.call(()) else { return nil }
                return status
            }
            let sleep: @MainActor @Sendable (Duration) async throws -> Void = { duration in
                let calls = duration == WorkspaceStoreTests.handshake ? handshakes : sleeps
                if await calls.call(duration) != true { throw CancellationError() }
            }
            store = WorkspaceStore(connection: nil, makeLink: makeLink, probe: probe ? asked : nil,
                                   requestTimeout: WorkspaceStoreTests.timeout,
                                   handshakeTimeout: WorkspaceStoreTests.handshake,
                                   retryDelay: WorkspaceStoreTests.retry, sleep: sleep)
        }

        /// The link the store made as its `number`th, counted from 1.
        func link(_ number: Int = 1) async throws -> FakeControlLink {
            let made = await links.first(number)
            try #require(made.count == number, "the store made no link number \(number)")
            return made[number - 1]
        }

        /// A started store whose first link went through the handshake and one state.
        func connected(_ workspaces: [Workspace] = []) async throws -> FakeControlLink {
            store.start()
            let link = try await link()
            try await greet(link, workspaces)
            return link
        }

        func greet(_ link: FakeControlLink, _ workspaces: [Workspace] = []) async throws {
            link.deliver(.hello(protocolVersion: WorkspaceStoreTests.version))
            link.deliver(try WorkspaceStoreTests.state(workspaces))
            await link.settled()
        }
    }

    static func state(_ workspaces: [Workspace]) throws -> ControlMessage {
        .state(part: ControlPart.workspaces, value: try ControlJSON.encode(workspaces))
    }

    static func workspace(_ name: String, rows: [TerminalRow] = [], git: GitState? = nil) -> Workspace {
        Workspace(id: UUID(), name: name, terminals: rows, git: git)
    }

    static func row(_ label: String) -> TerminalRow {
        TerminalRow(id: UUID(), session: "gt:\(label)", label: label, kind: "terminal", running: true,
                    exited: false, needsAttention: false)
    }

    static func success(_ id: Int, _ json: String = "{}") -> ControlMessage {
        .response(id: id, outcome: .success(Data(json.utf8)))
    }

    /// Returns once `condition` holds, woken by the changes of the observed properties
    /// it reads.
    func until(_ condition: @MainActor () -> Bool) async {
        let start = DispatchTime.now()
        while !condition(), DispatchTime.now() < start + TestWaiter.limit {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waiter = TestWaiter(continuation)
                withObservationTracking {
                    _ = condition()
                } onChange: {
                    waiter.resume()
                }
                waiter.giveUpAfterTheLimit()
            }
        }
    }

    /// How a request ended, or nil when it did not end within `TestWaiter.limit`.
    func outcome<T: Sendable>(of request: Task<T, any Error>) async -> Result<T, any Error>? {
        let ended = TestLog<Result<T, any Error>>()
        Task { ended.append(await request.result) }
        return await ended.first(1).first
    }

    /// What a request returned. Throws what it threw, and when it did not end.
    func value<T: Sendable>(of request: Task<T, any Error>) async throws -> T {
        try #require(await outcome(of: request), "the request did not end").get()
    }

    /// What a request threw, or nil when it threw nothing or something else, or did not
    /// end.
    func failure<T: Sendable>(of request: Task<T, any Error>) async -> ControlError? {
        guard case .failure(let error) = await outcome(of: request) else { return nil }
        return error as? ControlError
    }

    /// The request with that id as the link got it: its method and its params as text.
    func request(_ id: Int, on link: FakeControlLink, after count: Int) async -> (method: String, params: String)? {
        guard case .request(let sentId, let method, let params) = await link.sent.first(count).last,
              link.sent.count >= count, sentId == id else { return nil }
        return (method, String(decoding: params, as: UTF8.self))
    }

    // MARK: The handshake

    @Test func aStoreThatWasNotStartedIsConnectingAndMakesNoLink() {
        let h = Harness()
        #expect(h.store.state == .connecting)
        #expect(h.store.workspaces.isEmpty)
        #expect(h.store.connection == nil)
        #expect(h.links.count == 0)
    }

    @Test func startMakesALinkStartsItAndSendsHello() async throws {
        let h = Harness()
        h.store.start()
        #expect(h.links.count == 1)
        let link = try await h.link()
        #expect(link.starts == 1)
        #expect(link.sent.all == [.hello(protocolVersion: ControlProtocol.version)])
        #expect(h.store.state == .connecting)
    }

    @Test func aSecondStartDoesNothing() async throws {
        let h = Harness()
        h.store.start()
        h.store.start()
        #expect(h.links.count == 1)
        #expect(try await h.link().sent.count == 1)
    }

    /// The server's hello with this client's version changes nothing to see: the store
    /// waits for state. The first `workspaces` part makes it connected.
    @Test func theServersHelloLeavesItConnectingAndTheFirstStateConnects() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(link.sent.count == 1)

        let workspaces = [Self.workspace("demo", rows: [Self.row("zsh")])]
        link.deliver(try Self.state(workspaces))
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == workspaces)
    }

    @Test func anEmptyFirstStateConnectsToo() async throws {
        let h = Harness()
        _ = try await h.connected([])
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces.isEmpty)
    }

    /// A server sends its hello first. State that comes before it is not the state of a
    /// connection that was agreed on.
    @Test func stateBeforeTheServersHelloIsIgnored() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(try Self.state([Self.workspace("early")]))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.workspaces.isEmpty)
    }

    @Test func aSecondHelloIsIgnoredWhateverItsVersion() async throws {
        let h = Harness()
        let link = try await h.connected([Self.workspace("demo")])
        link.deliver(.hello(protocolVersion: Self.version + 1))
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(link.stops == 0)
    }

    // MARK: The handshake's deadline

    /// A server that never says hello (a Mac that still serves the old control socket
    /// sends snapshots instead) must not leave the store connecting for good.
    @Test func aLinkWithNoHelloByTheDeadlineIsTreatedAsDropped() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliverUnparsed(#"{"type":"snapshot","workspaces":[]}"#)
        #expect(await h.handshakes.inputs.first(1) == [Self.handshake])
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(link.stops == 0)

        h.handshakes.answer(0, with: true)
        _ = await h.probes.inputs.first(1)
        #expect(link.stops == 1)
        #expect(h.store.state == .connecting)
        h.probes.answer(0, with: nil)
        await until { h.store.state == .unreachable }
        #expect(await h.sleeps.inputs.first(1) == [Self.retry])
        h.sleeps.answer(0, with: true)
        let second = try await h.link(2)
        #expect(second.sent.all == [.hello(protocolVersion: Self.version)])
        #expect(await h.handshakes.inputs.first(2).count == 2)
    }

    @Test func aLinkWithAHelloAndNoStateByTheDeadlineIsTreatedAsDropped() async throws {
        let h = Harness(probe: false)
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(.state(part: "logs", value: Data("[]".utf8)))
        _ = await h.handshakes.inputs.first(1)
        await link.settled()
        let store = h.store
        let pending = Task { try await store.refreshGit() }
        _ = await link.sent.first(2)

        h.handshakes.answer(0, with: true)
        #expect(await failure(of: pending) == WorkspaceStore.connectionLost)
        #expect(link.stops == 1)
        #expect(h.store.state == .unreachable)
        #expect(await h.sleeps.inputs.first(2).last == Self.retry)
    }

    /// A store with no probe says `unreachable` once and keeps saying it while it
    /// retries: a retry's connect sets no `connecting`, so a section's line is steady.
    @Test func aRetryWithNoProbeKeepsUnreachable() async throws {
        let h = Harness(probe: false)
        let first = try await h.connected()
        let watcher = StateWatcher(h.store)
        watcher.watch()

        first.close()
        await until { h.store.state == .unreachable }
        #expect(await h.sleeps.inputs.first(1) == [Self.retry])
        h.sleeps.answer(0, with: true)
        let second = try await h.link(2)
        #expect(h.store.state == .unreachable)
        second.close()
        _ = await h.sleeps.inputs.first(2)
        #expect(h.store.state == .unreachable)
        h.sleeps.answer(1, with: true)
        let third = try await h.link(3)
        #expect(h.store.state == .unreachable)
        try await h.greet(third)
        #expect(h.store.state == .connected)
        await Task.yield()
        #expect(!watcher.seen.contains(.connecting))
    }

    /// The first connect of a store with no probe is still `connecting`.
    @Test func theFirstConnectWithNoProbeIsConnecting() async throws {
        let h = Harness(probe: false)
        h.store.start()
        _ = try await h.link()
        #expect(h.store.state == .connecting)
    }

    /// A stop and a start is a first connect again.
    @Test func aStartAfterAStopIsConnectingAgain() async throws {
        let h = Harness(probe: false)
        let first = try await h.connected()
        first.close()
        await until { h.store.state == .unreachable }
        h.store.stop()
        h.store.start()
        _ = try await h.link(2)
        #expect(h.store.state == .connecting)
    }

    /// The first state ends the deadline. Here its sleep wakes all the same, and the
    /// store's own guard is what keeps the link.
    @Test func theDeadlineDoesNothingOnceTheStoreIsConnected() async throws {
        let h = Harness(honourCancellation: false)
        let link = try await h.connected()
        _ = await h.handshakes.inputs.first(1)
        #expect(h.handshakes.cancelled == [0])
        #expect(h.store.handshake == nil)
        h.handshakes.answer(0, with: true)
        // A request and its answer after the wake: the link is still the store's.
        let store = h.store
        let pending = Task { try await store.refreshGit() }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1))
        try await value(of: pending)
        #expect(link.stops == 0)
        #expect(h.store.state == .connected)
        #expect(h.probes.inputs.count == 0)
    }

    @Test func theDeadlineOfAnOldLinkDoesNothingToTheNewOne() async throws {
        let h = Harness(honourCancellation: false)
        h.store.start()
        let old = try await h.link()
        _ = await h.handshakes.inputs.first(1)
        let deadline = try #require(h.store.handshake)
        h.store.stop()
        h.store.start()
        let new = try await h.link(2)
        h.handshakes.answer(0, with: true)
        await deadline.value
        #expect(old.stops == 1)
        #expect(new.stops == 0)
        #expect(h.store.state == .connecting)
        #expect(h.probes.inputs.count == 0)
        #expect(h.links.count == 2)
    }

    /// Outside the tests the deadline is the request timeout.
    @Test func theDeadlineIsTheRequestTimeoutUnlessGivenItsOwn() async throws {
        let sleeps = ManualCalls<Duration, Bool>()
        let store = WorkspaceStore(connection: nil, makeLink: { FakeControlLink() }, probe: nil,
                                   requestTimeout: Self.timeout, retryDelay: Self.retry,
                                   sleep: { if await sleeps.call($0) != true { throw CancellationError() } })
        store.start()
        #expect(await sleeps.inputs.first(1) == [Self.timeout])
        store.stop()
        #expect(sleeps.cancelled == [0])
    }

    // MARK: Another version

    /// The store names both versions, lets go of the link and stays as it is: the
    /// `.closed` that follows (the server closes after its hello) is no drop, so there is
    /// no probe, no retry and no second link.
    @Test func aServerOfAnotherVersionMakesItIncompatibleForGood() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version + 1))
        link.close()
        await link.settled()
        #expect(h.store.state == .incompatible(server: Self.version + 1, client: Self.version))
        #expect(link.stops == 1)
        #expect(h.probes.inputs.count == 0)
        #expect(h.sleeps.inputs.count == 0)
        #expect(h.links.count == 1)
    }

    @Test func anOlderServerIsIncompatibleToo() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: 0))
        await link.settled()
        #expect(h.store.state == .incompatible(server: 0, client: Self.version))
    }

    @Test func aRequestToAnIncompatibleServerFailsAsConnectionLost() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        let store = h.store
        let pending = Task { try await store.refreshGit() }
        _ = await link.sent.first(2)
        link.deliver(.hello(protocolVersion: Self.version + 1))
        await link.settled()
        #expect(await failure(of: pending) == WorkspaceStore.connectionLost)
        let later = Task { try await store.refreshGit() }
        #expect(await failure(of: later) == WorkspaceStore.noConnection)
        #expect(h.store.state == .incompatible(server: Self.version + 1, client: Self.version))
    }

    /// Before any hello a `.closed` is an ordinary drop: the server never said its
    /// version, so nothing says it is incompatible.
    @Test func aCloseBeforeAnyHelloIsAnOrdinaryDrop() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.close()
        await link.settled()
        #expect(h.store.state == .connecting)
        _ = await h.probes.inputs.first(1)
        h.probes.answer(0, with: nil)
        await until { h.store.state == .unreachable }
        #expect(await h.sleeps.inputs.first(1) == [Self.retry])
    }

    // MARK: State

    @Test func aStateMessageReplacesTheWorkspacesWholesale() async throws {
        let h = Harness()
        let a = Self.workspace("a", rows: [Self.row("one"), Self.row("two")])
        let b = Self.workspace("b")
        let link = try await h.connected([a, b])
        #expect(h.store.workspaces == [a, b])

        let git = GitState(branch: "develop", ahead: 1, behind: 0, hasUpstream: true,
                           issueURLString: "https://example.com/issues/84")
        let c = Self.workspace("c", git: git)
        link.deliver(try Self.state([c]))
        await link.settled()
        #expect(h.store.workspaces == [c])
        #expect(h.store.workspaces.first?.git?.issueURL == URL(string: "https://example.com/issues/84"))

        link.deliver(try Self.state([]))
        await link.settled()
        #expect(h.store.workspaces.isEmpty)
        #expect(h.store.state == .connected)
    }

    @Test func aPartItDoesNotKnowIsIgnored() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(.state(part: "logs", value: Data("[]".utf8)))
        await link.settled()
        #expect(h.store.state == .connecting)

        let a = Self.workspace("a")
        link.deliver(try Self.state([a]))
        link.deliver(.state(part: "logs", value: Data(#"{"anything":1}"#.utf8)))
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [a])
    }

    @Test func aValueThatDoesNotDecodeIsIgnoredAndTheStoreKeepsWhatItHad() async throws {
        let h = Harness()
        let a = Self.workspace("a", rows: [Self.row("one")])
        let link = try await h.connected([a])
        for broken in [#"{"not":"a list"}"#, #"[{"id":"x"}]"#, #"[{"name":"no id","terminals":[]}]"#] {
            link.deliver(.state(part: ControlPart.workspaces, value: Data(broken.utf8)))
        }
        await link.settled()
        #expect(h.store.workspaces == [a])
        #expect(h.store.state == .connected)
        #expect(link.stops == 0)
    }

    /// A first value that does not decode does not claim a connection either.
    @Test func aFirstValueThatDoesNotDecodeDoesNotConnect() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(.state(part: ControlPart.workspaces, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.state == .connecting)
    }

    @Test func aFrameThatIsNoMessageAndARequestOfTheServerAreIgnored() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        link.deliverUnparsed(#"{"type":"event","name":"later"}"#)
        link.deliver(.request(id: 1, method: "client.do", params: ControlJSON.emptyObject))
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [a])
        #expect(link.sent.count == 1)
        #expect(link.stops == 0)
    }

    // MARK: The actions

    /// Each action sends one request with its method and its params as they are on the
    /// wire, and returns what the response carries. The ids count up from 1.
    @Test func eachActionSendsItsRequestAndReturnsItsResult() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let workspace = #""E621E1F8-C36C-495A-93FC-0C247A3E6E5F""#
        let terminal = #"{"terminal":"11111111-2222-3333-4444-555555555555"}"#

        let open = Task { try await store.openTerminal(in: Self.first, kind: "claude") }
        var sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == "terminal.open")
        #expect(sent.params == #"{"kind":"claude","workspace":\#(workspace)}"#)
        link.deliver(Self.success(1, #"{"terminal":"11111111-2222-3333-4444-555555555555","session":"gt:new"}"#))
        #expect(try await value(of: open) == TerminalOpenResult(terminal: Self.rowA, session: "gt:new"))

        let activate = Task { try await store.activate(terminal: Self.rowA) }
        sent = try #require(await request(2, on: link, after: 3))
        #expect(sent.method == "terminal.activate")
        #expect(sent.params == terminal)
        link.deliver(Self.success(2, #"{"session":"gt:live"}"#))
        #expect(try await value(of: activate) == "gt:live")

        let restart = Task { try await store.restart(terminal: Self.rowA) }
        sent = try #require(await request(3, on: link, after: 4))
        #expect(sent.method == "terminal.restart")
        #expect(sent.params == terminal)
        link.deliver(Self.success(3, #"{"session":"gt:again"}"#))
        #expect(try await value(of: restart) == "gt:again")

        let stop = Task { try await store.stop(terminal: Self.rowA) }
        sent = try #require(await request(4, on: link, after: 5))
        #expect(sent.method == "terminal.stop")
        #expect(sent.params == terminal)
        link.deliver(Self.success(4))
        try await value(of: stop)

        let close = Task { try await store.close(terminal: Self.rowA) }
        sent = try #require(await request(5, on: link, after: 6))
        #expect(sent.method == "terminal.close")
        #expect(sent.params == terminal)
        link.deliver(Self.success(5))
        try await value(of: close)

        let refresh = Task { try await store.refreshGit() }
        sent = try #require(await request(6, on: link, after: 7))
        #expect(sent.method == "git.refresh")
        #expect(sent.params == "{}")
        link.deliver(Self.success(6))
        try await value(of: refresh)

        #expect(link.sent.count == 7)
        #expect(link.stops == 0)
    }

    @Test func anErrorResponseIsThrownWithTheServersCodeAndMessage() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        let refusal = ControlError(code: "not-found", message: "No such terminal.")
        link.deliver(.response(id: 1, outcome: .failure(refusal)))
        #expect(await failure(of: pending) == refusal)
        #expect(h.store.state == .connected)
        #expect(link.stops == 0)
    }

    /// Responses resume the requests they name, whatever order they come in.
    @Test func responsesResumeTheirOwnRequests() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let one = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        let two = Task { try await store.restart(terminal: Self.rowA) }
        _ = await link.sent.first(3)
        link.deliver(Self.success(2, #"{"session":"second"}"#))
        link.deliver(Self.success(1, #"{"session":"first"}"#))
        #expect(try await value(of: one) == "first")
        #expect(try await value(of: two) == "second")
    }

    @Test func aResponseForAnIdItDoesNotKnowIsIgnored() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        link.deliver(Self.success(99))
        let pending = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        link.deliver(Self.success(2, #"{"session":"not this one"}"#))
        link.deliver(.response(id: 0, outcome: .failure(ControlError(code: "failed", message: "Not this one."))))
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(link.stops == 0)
        link.deliver(Self.success(1, #"{"session":"gt:mine"}"#))
        #expect(try await value(of: pending) == "gt:mine")
    }

    @Test func aResultThatCannotBeReadIsThrownAsInvalid() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1, #"{"no_session":true}"#))
        #expect(await failure(of: pending) == WorkspaceStore.unreadableAnswer)
        #expect(h.store.state == .connected)
    }

    /// A response ends the wait for it: the sleep that would have timed the request out
    /// is cancelled.
    @Test func aResponseEndsTheTimeoutOfItsRequest() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.refreshGit() }
        #expect(await h.sleeps.inputs.first(1) == [Self.timeout])
        link.deliver(Self.success(1))
        try await value(of: pending)
        #expect(h.sleeps.cancelled == [0])
    }

    @Test func aRequestWithNoLinkFailsAtOnceAsConnectionLost() async throws {
        let h = Harness()
        let store = h.store
        let early = Task { try await store.refreshGit() }
        #expect(await failure(of: early) == WorkspaceStore.noConnection)
        _ = try await h.connected()
        h.store.stop()
        let late = Task { try await store.refreshGit() }
        #expect(await failure(of: late) == WorkspaceStore.noConnection)
        #expect(h.sleeps.inputs.count == 0)
    }

    /// The link drops a message above the limit without a word, so the store measures
    /// first. No request of this step can be that large, hence the internal entry.
    @Test func aRequestAboveTheSizeLimitIsRefusedAndNotSent() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let huge = Data(("{\"a\":\"" + String(repeating: "a", count: ControlProtocol.maxMessageSize) + "\"}").utf8)
        let refused = Task { try await store.request("terminal.open", params: huge) }
        #expect(await failure(of: refused) == WorkspaceStore.tooLarge)
        #expect(link.sent.count == 1)
        #expect(h.sleeps.inputs.count == 0)
        #expect(link.stops == 0)

        // The id it would have had was not used up.
        let pending = Task { try await store.refreshGit() }
        #expect(await request(1, on: link, after: 2)?.method == "git.refresh")
        link.deliver(Self.success(1))
        try await value(of: pending)
    }

    /// The promise of the order: the server sends the state an action produced before
    /// the action's response, so the first line after the action already sees it.
    @Test func whenAnActionReturnsTheWorkspacesAlreadyHoldWhatItProduced() async throws {
        let h = Harness()
        let before = Workspace(id: Self.first, name: "demo", terminals: [])
        let link = try await h.connected([before])
        let opened = TerminalRow(id: Self.rowA, session: "gt:new", label: "zsh", kind: "terminal",
                                 running: true, exited: false, needsAttention: false)
        let after = Workspace(id: Self.first, name: "demo", terminals: [opened])
        let store = h.store
        let action = Task { @MainActor in
            let result = try await store.openTerminal(in: Self.first, kind: "terminal")
            return (result, store.workspaces)
        }
        _ = await link.sent.first(2)
        #expect(h.store.workspaces == [before])
        link.deliver(try Self.state([after]))
        link.deliver(Self.success(1, #"{"terminal":"11111111-2222-3333-4444-555555555555","session":"gt:new"}"#))
        let (result, seen) = try await value(of: action)
        #expect(result == TerminalOpenResult(terminal: Self.rowA, session: "gt:new"))
        #expect(seen == [after])
    }

    @Test func theErrorsTheStoreMakesAreSentencesWithTheirCodes() {
        #expect(WorkspaceStore.timedOut
                == ControlError(code: "timeout", message: "The request got no answer in time."))
        #expect(WorkspaceStore.connectionLost
                == ControlError(code: "connection-lost",
                                message: "The connection was lost before the request was answered."))
        #expect(WorkspaceStore.noConnection
                == ControlError(code: "connection-lost", message: "There is no connection to send the request over."))
        #expect(WorkspaceStore.tooLarge
                == ControlError(code: "invalid", message: "The request is too large to send."))
        #expect(WorkspaceStore.notEncodable
                == ControlError(code: "invalid", message: "The request could not be encoded."))
        #expect(WorkspaceStore.unreadableAnswer
                == ControlError(code: "invalid", message: "The answer to the request could not be read."))
    }

    // MARK: A timeout

    /// The ruling: a request that times out closes the link. The link has no ping, so
    /// a peer that vanished without closing is only noticed this way. The request
    /// throws `timeout`, every other one in flight `connection-lost`, and the store goes
    /// the way of a drop.
    @Test func aRequestThatTimesOutThrowsAndClosesTheLink() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        let store = h.store
        let slow = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        let other = Task { try await store.refreshGit() }
        _ = await link.sent.first(3)
        #expect(await h.sleeps.inputs.first(2) == [Self.timeout, Self.timeout])

        h.sleeps.answer(0, with: true)
        #expect(await failure(of: slow) == WorkspaceStore.timedOut)
        #expect(await failure(of: other) == WorkspaceStore.connectionLost)
        #expect(link.stops == 1)
        #expect(h.sleeps.cancelled == [1])
        #expect(h.store.state == .connecting)
        #expect(h.store.workspaces == [a])

        _ = await h.probes.inputs.first(1)
        h.probes.answer(0, with: 200)
        await until { h.store.state == .unreachable }
        #expect(await h.sleeps.inputs.first(3).last == Self.retry)
        h.sleeps.answer(2, with: true)
        let second = try await h.link(2)
        #expect(second.sent.all == [.hello(protocolVersion: Self.version)])
    }

    /// A sleep that wakes although it was cancelled: the timeout of a request of the
    /// old link must not time out the request of the new link that has the same id.
    @Test func aTimeoutOfAnOldLinkDoesNotTimeOutARequestOfTheNewOne() async throws {
        let h = Harness(honourCancellation: false)
        let old = try await h.connected()
        let store = h.store
        let lost = Task { try await store.refreshGit() }
        _ = await old.sent.first(2)
        _ = await h.sleeps.inputs.first(1)
        h.store.stop()
        #expect(await failure(of: lost) == WorkspaceStore.connectionLost)

        h.store.start()
        let new = try await h.link(2)
        try await h.greet(new)
        let pending = Task { try await store.activate(terminal: Self.rowA) }
        #expect(await request(1, on: new, after: 2) != nil)
        _ = await h.sleeps.inputs.first(2)
        h.sleeps.answer(0, with: true)
        new.deliver(Self.success(1, #"{"session":"gt:fresh"}"#))
        #expect(try await value(of: pending) == "gt:fresh")
        #expect(new.stops == 0)
        #expect(h.store.state == .connected)
    }

    // MARK: A drop

    @Test func aDropFailsTheRequestsInFlightAndKeepsTheWorkspaces() async throws {
        let h = Harness()
        let a = Self.workspace("a", rows: [Self.row("one")])
        let link = try await h.connected([a])
        let store = h.store
        let one = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        let two = Task { try await store.close(terminal: Self.rowA) }
        _ = await link.sent.first(3)
        _ = await h.sleeps.inputs.first(2)

        link.close()
        #expect(await failure(of: one) == WorkspaceStore.connectionLost)
        #expect(await failure(of: two) == WorkspaceStore.connectionLost)
        #expect(h.store.state == .connecting)
        #expect(h.store.workspaces == [a])
        #expect(h.sleeps.cancelled == [0, 1])
    }

    /// 401 from the probe: the token is wrong, and trying again would not mend it.
    @Test func afterADropAProbeOf401IsUnauthorizedWithNoRetry() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        link.close()
        await link.settled()
        #expect(h.store.state == .connecting)
        _ = await h.probes.inputs.first(1)
        #expect(h.store.state == .connecting)
        h.probes.answer(0, with: 401)
        await until { h.store.state == .unauthorized }
        #expect(h.sleeps.inputs.count == 0)
        #expect(h.links.count == 1)
        #expect(h.store.workspaces == [a])
    }

    /// 404 from the probe: the server has no `GET /api/hello`, so it is one from before
    /// the control channel. It is incompatible, with 0 for the version it does not have.
    @Test func afterADropAProbeOf404IsIncompatibleWithNoRetry() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        link.close()
        _ = await h.probes.inputs.first(1)
        h.probes.answer(0, with: 404)
        await until { h.store.state != .connecting }
        #expect(h.store.state == .incompatible(server: 0, client: Self.version))
        #expect(h.sleeps.inputs.count == 0)
        #expect(h.links.count == 1)
        #expect(h.store.workspaces == [a])
    }

    /// Any other answer, and none, is unreachable, with a new attempt after the retry
    /// delay. The workspaces stay through it and the new link's state replaces them.
    @Test(arguments: [nil, 200, 403, 500] as [Int?])
    func afterADropAnyOtherProbeIsUnreachableAndRetries(status: Int?) async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        link.close()
        _ = await h.probes.inputs.first(1)
        #expect(h.store.state == .connecting)
        #expect(h.links.count == 1)
        h.probes.answer(0, with: status)
        await until { h.store.state == .unreachable }
        #expect(h.sleeps.inputs.all == [Self.retry])
        #expect(h.links.count == 1)
        #expect(h.store.workspaces == [a])

        h.sleeps.answer(0, with: true)
        let second = try await h.link(2)
        #expect(second !== link)
        #expect(second.starts == 1)
        #expect(second.sent.all == [.hello(protocolVersion: Self.version)])
        #expect(h.store.state == .connecting)
        #expect(h.store.workspaces == [a])

        let b = Self.workspace("b")
        try await h.greet(second, [b])
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [b])
    }

    /// A local store has nothing to probe: it is unreachable at once and tries again
    /// after the retry delay.
    @Test func afterADropAStoreWithNoProbeGoesStraightToTheRetry() async throws {
        let h = Harness(probe: false)
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        link.close()
        await link.settled()
        #expect(h.store.state == .unreachable)
        #expect(h.store.workspaces == [a])
        #expect(await h.sleeps.inputs.first(1) == [Self.retry])
        #expect(h.links.count == 1)
        h.sleeps.answer(0, with: true)
        let second = try await h.link(2)
        #expect(second.sent.all == [.hello(protocolVersion: Self.version)])
        #expect(h.store.state == .unreachable)
    }

    /// A link that keeps failing is tried again each time, and each new link counts its
    /// requests from 1.
    @Test func everyNewLinkCountsItsRequestsFromOne() async throws {
        let h = Harness(probe: false)
        let first = try await h.connected()
        let store = h.store
        let before = Task { try await store.refreshGit() }
        #expect(await request(1, on: first, after: 2) != nil)
        first.deliver(Self.success(1))
        try await value(of: before)
        _ = await h.sleeps.inputs.first(1)

        first.close()
        #expect(await h.sleeps.inputs.first(2).last == Self.retry)
        h.sleeps.answer(1, with: true)
        let second = try await h.link(2)
        second.close()
        #expect(await h.sleeps.inputs.first(3).last == Self.retry)
        h.sleeps.answer(2, with: true)
        let third = try await h.link(3)
        try await h.greet(third)

        let after = Task { try await store.refreshGit() }
        #expect(await request(1, on: third, after: 2) != nil)
        third.deliver(Self.success(1))
        try await value(of: after)
    }

    /// A URL that cannot be built will not build on a second try either.
    @Test func aNilLinkIsUnreachableWithNoRetry() {
        let h = Harness(linkable: false)
        h.store.start()
        #expect(h.store.state == .unreachable)
        #expect(h.sleeps.inputs.count == 0)
        #expect(h.probes.inputs.count == 0)
    }

    // MARK: Stop

    @Test func stopDuringARequestFailsItClosesTheLinkAndSchedulesNothing() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        let store = h.store
        let pending = Task { try await store.activate(terminal: Self.rowA) }
        _ = await link.sent.first(2)
        _ = await h.sleeps.inputs.first(1)

        h.store.stop()
        #expect(link.stops == 1)
        #expect(await failure(of: pending) == WorkspaceStore.connectionLost)
        // The link's own `.closed` is read now, and is no drop to a stopped store.
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [a])
        #expect(h.probes.inputs.count == 0)
        #expect(h.sleeps.inputs.all == [Self.timeout])
        #expect(h.sleeps.cancelled == [0])
        #expect(h.links.count == 1)
    }

    /// The probe here goes on although its task was cancelled, and answers 401 after the
    /// stop, so what keeps the answer out is the store's own guard.
    @Test func stopWhileTheProbeIsOutLeavesTheStateAndRetriesNothing() async throws {
        let h = Harness(honourCancellation: false)
        let link = try await h.connected()
        link.close()
        _ = await h.probes.inputs.first(1)
        let recovery = try #require(h.store.recovery)
        h.store.stop()
        h.probes.answer(0, with: 401)
        await recovery.value
        #expect(h.store.state == .connecting)
        #expect(h.sleeps.inputs.count == 0)
        #expect(h.links.count == 1)
    }

    /// A probe of the old link that answers after a stop and a start says nothing about
    /// the new link.
    @Test func aProbeAnswerAfterStopAndStartDoesNotTouchTheNewLink() async throws {
        let h = Harness(honourCancellation: false)
        let old = try await h.connected()
        old.close()
        _ = await h.probes.inputs.first(1)
        let recovery = try #require(h.store.recovery)
        h.store.stop()
        h.store.start()
        let new = try await h.link(2)
        h.probes.answer(0, with: 401)
        await recovery.value
        #expect(h.store.state == .connecting)
        #expect(new.stops == 0)
        #expect(h.sleeps.inputs.count == 0)
        try await h.greet(new)
        #expect(h.store.state == .connected)
        #expect(h.links.count == 2)
    }

    /// A retry delay of the old link that ends after a stop and a start makes no second
    /// link beside the one the start made.
    @Test func aRetryDelayThatEndsAfterStopAndStartMakesNoSecondLink() async throws {
        let h = Harness(probe: false, honourCancellation: false)
        let old = try await h.connected()
        old.close()
        _ = await h.sleeps.inputs.first(1)
        let recovery = try #require(h.store.recovery)
        h.store.stop()
        h.store.start()
        let new = try await h.link(2)
        h.sleeps.answer(0, with: true)
        await recovery.value
        #expect(h.links.count == 2)
        #expect(new.stops == 0)
        #expect(h.store.state == .connecting)
    }

    @Test func stopDuringTheRetryDelayMakesNoNewLink() async throws {
        let h = Harness(probe: false)
        let link = try await h.connected()
        link.close()
        _ = await h.sleeps.inputs.first(1)
        let recovery = try #require(h.store.recovery)
        h.store.stop()
        #expect(h.sleeps.cancelled == [0])
        await recovery.value
        #expect(h.links.count == 1)
        #expect(h.store.state == .unreachable)
    }

    /// The same with a sleep that wakes although it was cancelled.
    @Test func aRetryDelayThatEndsAfterStopMakesNoNewLink() async throws {
        let h = Harness(probe: false, honourCancellation: false)
        let link = try await h.connected()
        link.close()
        _ = await h.sleeps.inputs.first(1)
        let recovery = try #require(h.store.recovery)
        h.store.stop()
        h.sleeps.answer(0, with: true)
        await recovery.value
        #expect(h.links.count == 1)
        #expect(h.store.state == .unreachable)
    }

    @Test func startAfterStopMakesANewLinkAndConnectsAgain() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let first = try await h.connected([a])
        h.store.stop()
        h.store.start()
        #expect(h.links.count == 2)
        #expect(first.stops == 1)
        #expect(h.store.state == .connecting)
        #expect(h.store.workspaces == [a])
        let second = try await h.link(2)
        let b = Self.workspace("b")
        try await h.greet(second, [b])
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [b])
    }

    // MARK: An old link

    /// What an old link still had to say when the store let go of it changes nothing:
    /// not its state, not its `.closed`. Here the old link's reader has a state message
    /// and the `.closed` left to read when the new link already exists.
    @Test func eventsOfAnOldLinkChangeNothingOnceThereIsANewOne() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let old = try await h.connected([a])
        old.deliver(try Self.state([Self.workspace("stale")]))
        old.deliver(.hello(protocolVersion: Self.version + 1))
        h.store.stop()
        h.store.start()
        let new = try await h.link(2)

        await old.settled()
        #expect(h.store.workspaces == [a])
        #expect(h.store.state == .connecting)
        #expect(new.stops == 0)
        #expect(h.probes.inputs.count == 0)
        #expect(h.links.count == 2)

        let b = Self.workspace("b")
        try await h.greet(new, [b])
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [b])
    }

    @Test func eventsThatWereUnreadAtStopChangeNothing() async throws {
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        link.deliver(try Self.state([Self.workspace("stale")]))
        h.store.stop()
        await link.settled()
        #expect(h.store.workspaces == [a])
        #expect(h.store.state == .connected)
        #expect(h.probes.inputs.count == 0)
    }

    /// A response the old link still held does not answer a request of the new link
    /// that happens to have the same id.
    @Test func aResponseOfAnOldLinkDoesNotAnswerARequestOfTheNewOne() async throws {
        let h = Harness()
        let old = try await h.connected()
        old.deliver(Self.success(1, #"{"session":"stale"}"#))
        h.store.stop()
        h.store.start()
        let new = try await h.link(2)
        let store = h.store
        let pending = Task { try await store.activate(terminal: Self.rowA) }
        #expect(await request(1, on: new, after: 2) != nil)
        await old.settled()
        new.deliver(Self.success(1, #"{"session":"gt:fresh"}"#))
        #expect(try await value(of: pending) == "gt:fresh")
    }

    // MARK: What keeps what alive

    final class WeakLink {
        weak var link: FakeControlLink?
    }

    final class WeakStore {
        weak var store: WorkspaceStore?
        init(_ store: WorkspaceStore?) { self.store = store }
    }

    /// The reader of a link's events holds neither the store nor the link.
    @Test func aStoppedStoreAndItsLinkAreReleased() async throws {
        let made = WeakLink()
        var store: WorkspaceStore? = WorkspaceStore(makeLink: {
            let link = FakeControlLink()
            made.link = link
            return link
        })
        let released = WeakStore(store)
        do {
            store?.start()
            let link = try #require(made.link)
            link.deliver(.hello(protocolVersion: Self.version))
            link.deliver(try Self.state([]))
            await link.settled()
            #expect(store?.state == .connected)
            store?.stop()
            await link.settled()
        }
        #expect(made.link == nil)
        store = nil
        #expect(released.store == nil)
    }

    /// A store that is let go of while it runs takes its link with it, and the link's
    /// end is the reader's end.
    @Test func aRunningStoreThatIsReleasedReleasesItsLink() async throws {
        let made = WeakLink()
        var store: WorkspaceStore? = WorkspaceStore(makeLink: {
            let link = FakeControlLink()
            made.link = link
            return link
        })
        let released = WeakStore(store)
        store?.start()
        let events = try #require(made.link).events
        do {
            let link = try #require(made.link)
            link.deliver(.hello(protocolVersion: Self.version))
            await link.settled()
        }
        store = nil
        #expect(released.store == nil)
        #expect(made.link == nil)
        // The stream the reader was on has ended: nothing is left to read from it.
        var rest: [ControlLinkEvent] = []
        for await event in events { rest.append(event) }
        #expect(rest.isEmpty)
    }

    // MARK: The store of a connection

    @Test func theStoreOfAConnectionKeepsItAndStartsOutConnecting() {
        let connection = RemoteConnection(id: UUID(), name: "B", host: "127.0.0.1", port: 1, token: "t")
        let store = WorkspaceStore(connection: connection)
        #expect(store.connection == connection)
        #expect(store.state == .connecting)
    }

    /// A host or a port that builds no URL gives no link, with no socket and no network.
    @Test(arguments: [("not a host", 1), ("127.0.0.1", -1)])
    func aConnectionThatBuildsNoURLIsUnreachable(host: String, port: Int) {
        let store = WorkspaceStore(
            connection: RemoteConnection(id: UUID(), name: "B", host: host, port: port, token: "t"))
        store.start()
        #expect(store.state == .unreachable)
    }

    // MARK: Observation

    /// A value equal to the one the store holds is not assigned, so whoever observes is
    /// not told: the same `workspaces` part again, and a state that stays `.connected`.
    @Test func anEqualStateTellsNoObserver() async throws {
        let h = Harness()
        let a = Self.workspace("a", rows: [Self.row("one")])
        let link = try await h.connected([a])
        let changes = TestLog<String>()
        withObservationTracking {
            _ = h.store.state
        } onChange: {
            changes.append("state")
        }
        withObservationTracking {
            _ = h.store.workspaces
        } onChange: {
            changes.append("workspaces")
        }
        link.deliver(try Self.state([a]))
        link.deliver(.hello(protocolVersion: Self.version))
        await link.settled()
        #expect(changes.all.isEmpty)

        // The trackers are still armed: a value that differs tells them.
        link.deliver(try Self.state([]))
        await link.settled()
        #expect(changes.all == ["workspaces"])
    }

    @Test func stateAndWorkspacesAreObserved() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        let changes = TestLog<String>()
        withObservationTracking {
            _ = h.store.state
        } onChange: {
            changes.append("state")
        }
        withObservationTracking {
            _ = h.store.workspaces
        } onChange: {
            changes.append("workspaces")
        }
        try await h.greet(link, [Self.workspace("a")])
        #expect(Set(changes.all) == ["state", "workspaces"])
    }

    // MARK: Events, agents and the new requests

    static let agentId = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    static func agentsPart(_ agents: [Agent]) throws -> ControlMessage {
        .state(part: ControlPart.agents, value: try ControlJSON.encode(agents))
    }

    static func agent(_ name: String) -> Agent {
        Agent(id: UUID(), name: name, command: name.lowercased(), defaultArguments: "--x")
    }

    /// Reads the store's one stream into a log, for as long as the test runs.
    func collect(_ store: WorkspaceStore) -> (log: TestLog<ControlEvent>, reader: Task<Void, Never>) {
        let log = TestLog<ControlEvent>()
        let events = store.events
        let reader = Task { @MainActor in
            for await event in events { log.append(event) }
        }
        return (log, reader)
    }

    @Test func anEventYieldsInOrderWithStateAroundIt() async throws {
        let h = Harness()
        let link = try await h.connected()
        let (log, reader) = collect(h.store)
        defer { reader.cancel() }
        let a = Self.workspace("a")
        try link.arriveEvent(.bell(terminal: Self.rowA))
        link.deliver(try Self.state([a]))
        try link.arriveEvent(.attentionCleared(terminal: Self.rowA))
        await link.settled()
        #expect(await log.first(2) == [.bell(terminal: Self.rowA), .attentionCleared(terminal: Self.rowA)])
        #expect(h.store.workspaces == [a])
        #expect(h.store.state == .connected)
    }

    @Test func anEventBeforeHelloIsIgnored() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        let (log, reader) = collect(h.store)
        defer { reader.cancel() }
        try link.arriveEvent(.bell(terminal: Self.rowA))
        try await h.greet(link)
        let later = UUID()
        try link.arriveEvent(.bell(terminal: later))
        // The later event arrives after the first one was dealt with, so if the first had
        // been taken it would be ahead of it.
        #expect(await log.first(1) == [.bell(terminal: later)])
    }

    @Test func anUnknownEventNameOrValueIsIgnoredAndTheNextOneStillArrives() async throws {
        let h = Harness()
        let link = try await h.connected()
        let (log, reader) = collect(h.store)
        defer { reader.cancel() }
        link.deliver(.event(name: "later", value: ControlJSON.emptyObject))
        link.deliver(.event(name: ControlEventName.bell, value: Data("7".utf8)))
        try link.arriveEvent(.showTerminal(terminal: Self.rowA))
        #expect(await log.first(1) == [.showTerminal(terminal: Self.rowA)])
        await link.settled()
        #expect(log.count == 1)
        #expect(h.store.state == .connected)
    }

    @Test func anEventIsIgnoredByAStoreThatCannotReadIt() async throws {
        // What a 2.0.0 link hands its store: a frame it cannot parse.
        let h = Harness()
        let a = Self.workspace("a")
        let link = try await h.connected([a])
        let text = ControlCodec.text(for: try ControlEvent.bell(terminal: Self.rowA).message())
        link.deliverUnparsed(text)
        await link.settled()
        #expect(h.store.state == .connected)
        #expect(h.store.workspaces == [a])
        #expect(link.stops == 0)
    }

    @Test func aReconnectReplaysNoEvents() async throws {
        let h = Harness()
        let link = try await h.connected()
        let (log, reader) = collect(h.store)
        defer { reader.cancel() }
        try link.arriveEvent(.bell(terminal: Self.rowA))
        #expect(await log.first(1).count == 1)
        link.close()
        #expect(await h.probes.inputs.first(1).count == 1)
        h.probes.answer(0, with: 500)
        #expect(await h.sleeps.inputs.first(1).count == 1)
        h.sleeps.answer(0, with: true)
        let second = try await h.link(2)
        try await h.greet(second)
        let next = UUID()
        try second.arriveEvent(.bell(terminal: next))
        // The same stream goes on across the link, and only what the new link said is on it.
        #expect(await log.first(2) == [.bell(terminal: Self.rowA), .bell(terminal: next)])
    }

    @Test func theStreamBuffersTheNewest256EventsWhileNobodyReads() async throws {
        let h = Harness()
        let link = try await h.connected()
        let ids = (0..<300).map { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))! }
        for id in ids { try link.arriveEvent(.bell(terminal: id)) }
        await link.settled()
        var iterator = h.store.events.makeAsyncIterator()
        var read: [UUID] = []
        for _ in 0..<256 {
            if let event = await iterator.next() { read.append(event.terminal) }
        }
        #expect(read == Array(ids.suffix(256)))
    }

    @Test func theStreamFinishesWhenTheStoreIsGone() async throws {
        var store: WorkspaceStore? = WorkspaceStore(connection: nil, makeLink: { nil }, probe: nil,
                                                    requestTimeout: Self.timeout, retryDelay: Self.retry,
                                                    sleep: { _ in throw CancellationError() })
        let events = store!.events
        store = nil
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == nil)
    }

    @Test func anAgentsPartReplacesTheAgentsAndIsKeptAcrossADrop() async throws {
        let h = Harness()
        let link = try await h.connected()
        #expect(h.store.agents.isEmpty)
        let one = [Self.agent("Claude"), Self.agent("Codex")]
        link.deliver(try Self.agentsPart(one))
        await link.settled()
        #expect(h.store.agents == one)
        let two = [Self.agent("Other")]
        link.deliver(try Self.agentsPart(two))
        await link.settled()
        #expect(h.store.agents == two)
        link.close()
        await link.settled()
        #expect(h.store.agents == two)
    }

    @Test func anAgentsPartBeforeHelloIsIgnored() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(try Self.agentsPart([Self.agent("Claude")]))
        await link.settled()
        #expect(h.store.agents.isEmpty)
    }

    @Test func anAgentsPartThatDoesNotDecodeIsIgnoredAndDoesNotConnect() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(.state(part: ControlPart.agents, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.agents.isEmpty)

        // A good part does not connect it either: only `workspaces` does.
        let kept = [Self.agent("Claude")]
        link.deliver(try Self.agentsPart(kept))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.agents == kept)
        link.deliver(.state(part: ControlPart.agents, value: Data(#"[{"id":1}]"#.utf8)))
        await link.settled()
        #expect(h.store.agents == kept)
    }

    @Test func agentsAreObserved() async throws {
        let h = Harness()
        let link = try await h.connected()
        let changes = TestLog<String>()
        withObservationTracking { _ = h.store.agents } onChange: { changes.append("agents") }
        link.deliver(try Self.agentsPart([Self.agent("Claude")]))
        await link.settled()
        #expect(changes.all == ["agents"])
    }

    @Test func openingWithAnAgentSendsItsIdAndArgumentsAndReturnsTheResult() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let result = #"{"terminal":"11111111-2222-3333-4444-555555555555","session":"gt:new"}"#

        let open = Task {
            try await store.openTerminal(in: Self.first, kind: "claude", agent: Self.agentId, arguments: "--resume")
        }
        var sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == "terminal.open")
        #expect(try ControlJSON.decode(TerminalOpenParams.self, from: Data(sent.params.utf8))
                == TerminalOpenParams(workspace: Self.first, kind: "claude", agent: Self.agentId,
                                      arguments: "--resume"))
        link.deliver(Self.success(1, result))
        #expect(try await value(of: open) == TerminalOpenResult(terminal: Self.rowA, session: "gt:new"))

        // An empty string is the bare command and stays on the wire.
        let bare = Task { try await store.openTerminal(in: Self.first, kind: "claude", agent: Self.agentId, arguments: "") }
        sent = try #require(await request(2, on: link, after: 3))
        #expect(sent.params.contains(#""arguments":"""#))
        link.deliver(Self.success(2, result))
        _ = try await value(of: bare)

        // Without an agent neither key is sent.
        let plain = Task { try await store.openTerminal(in: Self.first, kind: "terminal") }
        sent = try #require(await request(3, on: link, after: 4))
        #expect(sent.params == #"{"kind":"terminal","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        link.deliver(Self.success(3, result))
        #expect(try await value(of: plain) == TerminalOpenResult(terminal: Self.rowA, session: "gt:new"))
    }

    @Test func renameSendAndClearAttentionSendTheirRequests() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store

        let rename = Task { try await store.rename(terminal: Self.rowA, to: "build") }
        var sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == "terminal.rename")
        #expect(sent.params == #"{"name":"build","terminal":"11111111-2222-3333-4444-555555555555"}"#)
        link.deliver(Self.success(1))
        try await value(of: rename)

        let send = Task { try await store.send(terminal: Self.rowA, text: "ls\n") }
        sent = try #require(await request(2, on: link, after: 3))
        #expect(sent.method == "terminal.send")
        #expect(sent.params == #"{"terminal":"11111111-2222-3333-4444-555555555555","text":"ls\n"}"#)
        link.deliver(Self.success(2))
        try await value(of: send)

        let clear = Task { try await store.clearAttention(terminal: Self.rowA) }
        sent = try #require(await request(3, on: link, after: 4))
        #expect(sent.method == "terminal.clear_attention")
        #expect(sent.params == #"{"terminal":"11111111-2222-3333-4444-555555555555"}"#)
        link.deliver(Self.success(3))
        try await value(of: clear)
        #expect(link.sent.count == 4)
    }

    @Test func aSendAboveTheSizeLimitIsRefusedAndNotSent() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let text = String(repeating: "a", count: ControlProtocol.maxMessageSize)
        let refused = Task { try await store.send(terminal: Self.rowA, text: text) }
        #expect(await failure(of: refused) == WorkspaceStore.tooLarge)
        #expect(link.sent.count == 1)
        #expect(h.sleeps.inputs.count == 0)
        #expect(link.stops == 0)
    }

    // MARK: Workspace and group management

    nonisolated static let groupA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    nonisolated static let groupB = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    nonisolated static let rowAJSON = #""11111111-2222-3333-4444-555555555555""#
    nonisolated static let groupAJSON = #""AAAAAAAA-0000-0000-0000-000000000001""#
    nonisolated static let groupBJSON = #""BBBBBBBB-0000-0000-0000-000000000002""#

    static func groupsPart(_ list: GroupList) throws -> ControlMessage {
        .state(part: ControlPart.groups, value: try ControlJSON.encode(list))
    }

    /// One request of a table: the action, the method and params it must send, and the
    /// response body it is answered with.
    struct Case: @unchecked Sendable {
        let name: String
        let act: @MainActor (WorkspaceStore) async throws -> Void
        let method: String
        let params: String
        let answer: String
    }

    nonisolated static let cases: [Case] = [
        Case(name: "createWorkspace", act: { _ = try await $0.createWorkspace(at: "~/code") },
             method: "workspace.create", params: #"{"path":"~/code"}"#,
             answer: #"{"workspace":\#(rowAJSON)}"#),
        Case(name: "deleteWorkspace", act: { try await $0.deleteWorkspace(WorkspaceStoreTests.rowA) },
             method: "workspace.delete", params: #"{"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "renameWorkspace", act: { try await $0.renameWorkspace(WorkspaceStoreTests.rowA, to: "x") },
             method: "workspace.rename", params: #"{"name":"x","workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "renameWorkspace nil", act: { try await $0.renameWorkspace(WorkspaceStoreTests.rowA, to: nil) },
             method: "workspace.rename", params: #"{"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "moveWorkspace", act: { try await $0.moveWorkspace(WorkspaceStoreTests.rowA, before: WorkspaceStoreTests.groupA) },
             method: "workspace.move", params: #"{"before":\#(groupAJSON),"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "moveWorkspace end", act: { try await $0.moveWorkspace(WorkspaceStoreTests.rowA, before: nil) },
             method: "workspace.move", params: #"{"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "setCollapsed", act: { try await $0.setCollapsed(WorkspaceStoreTests.rowA, true) },
             method: "workspace.set_collapsed", params: #"{"collapsed":true,"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "setGroup", act: { try await $0.setGroup(of: WorkspaceStoreTests.rowA, to: WorkspaceStoreTests.groupA) },
             method: "workspace.set_group", params: #"{"group":\#(groupAJSON),"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "setGroup nil", act: { try await $0.setGroup(of: WorkspaceStoreTests.rowA, to: nil) },
             method: "workspace.set_group", params: #"{"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "createGroup", act: { _ = try await $0.createGroup(named: "work") },
             method: "group.create", params: #"{"name":"work"}"#, answer: #"{"group":\#(groupAJSON)}"#),
        Case(name: "renameGroup", act: { try await $0.renameGroup(WorkspaceStoreTests.groupA, to: "play") },
             method: "group.rename", params: #"{"group":\#(groupAJSON),"name":"play"}"#, answer: "{}"),
        Case(name: "deleteGroup", act: { try await $0.deleteGroup(WorkspaceStoreTests.groupA) },
             method: "group.delete", params: #"{"group":\#(groupAJSON)}"#, answer: "{}"),
        Case(name: "moveGroup", act: { try await $0.moveGroup(WorkspaceStoreTests.groupA, before: WorkspaceStoreTests.groupB) },
             method: "group.move", params: #"{"before":\#(groupBJSON),"group":\#(groupAJSON)}"#, answer: "{}"),
        Case(name: "moveGroup end", act: { try await $0.moveGroup(WorkspaceStoreTests.groupA, before: nil) },
             method: "group.move", params: #"{"group":\#(groupAJSON)}"#, answer: "{}"),
        Case(name: "selectGroup", act: { try await $0.selectGroup(WorkspaceStoreTests.groupA) },
             method: "group.select", params: #"{"group":\#(groupAJSON)}"#, answer: "{}"),
        Case(name: "selectGroup All", act: { try await $0.selectGroup(nil) },
             method: "group.select", params: "{}", answer: "{}"),
        Case(name: "listDirectory", act: { _ = try await $0.listDirectory("/tmp") },
             method: "fs.list", params: #"{"hidden":false,"path":"/tmp"}"#,
             answer: #"{"path":"/tmp","entries":[],"truncated":false}"#),
        Case(name: "listDirectory home hidden", act: { _ = try await $0.listDirectory(nil, hidden: true) },
             method: "fs.list", params: #"{"hidden":true}"#,
             answer: #"{"path":"/Users/x","entries":[],"truncated":false}"#),
    ]

    @Test(arguments: cases)
    func eachManagementRequestSendsItsMethodAndParams(_ c: Case) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == c.method)
        #expect(sent.params == c.params)
        link.deliver(Self.success(1, c.answer))
        try await value(of: pending)
    }

    @Test(arguments: cases, ["invalid", "not-found", "failed"])
    func eachManagementRequestSurfacesTheServersError(_ c: Case, _ code: String) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        _ = await link.sent.first(2)
        let refusal = ControlError(code: code, message: "The server's words.")
        link.deliver(.response(id: 1, outcome: .failure(refusal)))
        #expect(await failure(of: pending) == refusal)
        #expect(h.store.state == .connected)
    }

    @Test func theCreatesAndTheListingReturnTheirAnswers() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store

        let workspace = Task { try await store.createWorkspace(at: "/p") }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1, #"{"workspace":\#(Self.rowAJSON)}"#))
        #expect(try await value(of: workspace) == Self.rowA)

        let group = Task { try await store.createGroup(named: "g") }
        _ = await link.sent.first(3)
        link.deliver(Self.success(2, #"{"group":\#(Self.groupAJSON)}"#))
        #expect(try await value(of: group) == Self.groupA)

        let listing = Task { try await store.listDirectory("/p") }
        _ = await link.sent.first(4)
        let entry = DirectoryEntry(name: "src", git: true, config: false, workspace: Self.rowA)
        let expected = DirectoryListing(path: "/p", parent: "/", entries: [entry], truncated: true)
        link.deliver(Self.success(3, String(decoding: try ControlJSON.encode(expected), as: UTF8.self)))
        #expect(try await value(of: listing) == expected)
    }

    @Test func anAnswerThatCannotBeReadThrowsTheUnreadableAnswer() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let acts: [@MainActor (WorkspaceStore) async throws -> Void] = [
            { _ = try await $0.createWorkspace(at: "/p") },
            { _ = try await $0.createGroup(named: "g") },
            { _ = try await $0.listDirectory(nil) },
        ]
        for (index, act) in acts.enumerated() {
            let pending = Task { try await act(store) }
            _ = await link.sent.first(index + 2)
            link.deliver(Self.success(index + 1, #"{"nothing":1}"#))
            #expect(await failure(of: pending) == WorkspaceStore.unreadableAnswer)
        }
        #expect(h.store.state == .connected)
    }

    @Test func aServerOfTwoPointOneDoesNotSupportManagement() async throws {
        let h = Harness()
        let link = try await h.connected([Self.workspace("a")])
        #expect(h.store.groups == nil)
        #expect(!h.store.supportsManagement)
        link.deliver(try Self.agentsPart([Self.agent("Claude")]))
        await link.settled()
        #expect(!h.store.supportsManagement)
    }

    @Test func aGroupsPartSupportsManagementAndIsKeptAcrossADrop() async throws {
        let h = Harness()
        let link = try await h.connected()
        let list = GroupList(groups: [GroupItem(id: Self.groupA, name: "work")], selected: Self.groupA)
        link.deliver(try Self.groupsPart(list))
        await link.settled()
        #expect(h.store.groups == list)
        #expect(h.store.supportsManagement)
        let all = GroupList(groups: [], selected: nil)
        link.deliver(try Self.groupsPart(all))
        await link.settled()
        #expect(h.store.groups == all)
        #expect(h.store.supportsManagement)

        link.close()
        await link.settled()
        await until { h.store.state != .connected }
        #expect(h.store.state != .connected)
        #expect(h.store.groups == all)
        #expect(h.store.supportsManagement)
    }

    @Test func aReconnectWithNoGroupsPartKeepsTheEarlierGroups() async throws {
        let h = Harness(probe: false)
        let link = try await h.connected()
        let list = GroupList(groups: [GroupItem(id: Self.groupA, name: "work")], selected: Self.groupA)
        link.deliver(try Self.groupsPart(list))
        await link.settled()
        link.close()
        await until { h.store.state != .connected }
        _ = await h.sleeps.inputs.first(1)
        h.sleeps.answer(0, with: true)
        let second = try await h.link(2)
        try await h.greet(second, [Self.workspace("a")])
        #expect(h.store.state == .connected)
        #expect(h.store.groups == list)
        #expect(h.store.supportsManagement)
    }

    @Test func theDirectoryBrowserModelOfAStoreListsAndCreatesThroughIt() async throws {
        let h = Harness()
        let link = try await h.connected()
        let model = DirectoryBrowserModel(store: h.store)

        let listing = DirectoryListing(path: "/p", parent: "/", entries: [
            DirectoryEntry(name: "src", git: true, config: false)])
        let listed = Task { await model.open("/p") }
        let first = try #require(await request(1, on: link, after: 2))
        #expect(first.method == "fs.list")
        #expect(first.params == #"{"hidden":false,"path":"/p"}"#)
        link.deliver(Self.success(1, String(decoding: try ControlJSON.encode(listing), as: UTF8.self)))
        await listed.value
        #expect(model.listing == listing)

        model.selection = "src"
        let added = Task { await model.add() }
        let second = try #require(await request(2, on: link, after: 3))
        #expect(second.method == "workspace.create")
        #expect(second.params == #"{"path":"/p/src"}"#)
        link.deliver(Self.success(2, #"{"workspace":\#(Self.rowAJSON)}"#))
        #expect(await added.value == Self.rowA)
    }

    @Test func aGroupsPartThatDoesNotDecodeLeavesTheGroupsAsTheyWere() async throws {
        let h = Harness()
        let link = try await h.connected()
        link.deliver(.state(part: ControlPart.groups, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.groups == nil)
        #expect(!h.store.supportsManagement)

        let kept = GroupList(groups: [GroupItem(id: Self.groupA, name: "work")], selected: nil)
        link.deliver(try Self.groupsPart(kept))
        link.deliver(.state(part: ControlPart.groups, value: Data(#"{"groups":[{"id":1}]}"#.utf8)))
        await link.settled()
        #expect(h.store.groups == kept)
    }

    @Test func aGroupsPartAloneNeverConnectsTheStore() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(try Self.groupsPart(GroupList(groups: [], selected: nil)))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.supportsManagement)
    }

    @Test func aGroupsPartBeforeHelloIsIgnored() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(try Self.groupsPart(GroupList(groups: [], selected: nil)))
        await link.settled()
        #expect(h.store.groups == nil)
    }

    @Test func groupsAreObserved() async throws {
        let h = Harness()
        let link = try await h.connected()
        let changes = TestLog<String>()
        withObservationTracking { _ = h.store.groups } onChange: { changes.append("groups") }
        link.deliver(try Self.groupsPart(GroupList(groups: [], selected: nil)))
        await link.settled()
        #expect(changes.all == ["groups"])
    }

    // MARK: Jobs

    nonisolated static let jobRef = JobRef(workspace: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
                                           kind: .test, name: "unit")
    nonisolated static let jobRefJSON =
        #"{"kind":"test","name":"unit","workspace":"11111111-2222-3333-4444-555555555555"}"#

    static func jobsPart(_ list: [JobWorkspace]) throws -> ControlMessage {
        .state(part: ControlPart.jobs, value: try ControlJSON.encode(list))
    }

    static func jobWorkspace(_ id: UUID, tests: [String] = []) -> JobWorkspace {
        JobWorkspace(workspace: id, processes: [],
                     tests: tests.map { JobRow(name: $0, state: .idle, logEnd: 0) }, checks: [])
    }

    nonisolated static let jobCases: [Case] = [
        Case(name: "startJob", act: { try await $0.startJob(WorkspaceStoreTests.jobRef) },
             method: "job.start", params: jobRefJSON, answer: "{}"),
        Case(name: "stopJob", act: { try await $0.stopJob(WorkspaceStoreTests.jobRef) },
             method: "job.stop", params: jobRefJSON, answer: "{}"),
        Case(name: "restartJob", act: { try await $0.restartJob(WorkspaceStoreTests.jobRef) },
             method: "job.restart", params: jobRefJSON, answer: "{}"),
        Case(name: "killJob", act: { try await $0.killJob(WorkspaceStoreTests.jobRef) },
             method: "job.kill", params: jobRefJSON, answer: "{}"),
        Case(name: "clearLog", act: { try await $0.clearLog(of: WorkspaceStoreTests.jobRef) },
             method: "job.clear_log", params: jobRefJSON, answer: "{}"),
        Case(name: "runAllTests", act: { _ = try await $0.runAllTests(in: WorkspaceStoreTests.jobRef.workspace) },
             method: "job.run_all_tests", params: #"{"workspace":\#(rowAJSON)}"#, answer: #"{"started":3}"#),
    ]

    @Test(arguments: jobCases)
    func eachJobRequestSendsItsMethodAndParams(_ c: Case) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == c.method)
        #expect(sent.params == c.params)
        link.deliver(Self.success(1, c.answer))
        try await value(of: pending)
    }

    @Test(arguments: jobCases, ["invalid", "not-found"])
    func eachJobRequestSurfacesTheServersError(_ c: Case, _ code: String) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        _ = await link.sent.first(2)
        let refusal = ControlError(code: code, message: "The server's words.")
        link.deliver(.response(id: 1, outcome: .failure(refusal)))
        #expect(await failure(of: pending) == refusal)
        #expect(h.store.state == .connected)
    }

    @Test func runAllTestsReturnsHowManyStarted() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.runAllTests(in: Self.jobRef.workspace) }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1, #"{"started":4}"#))
        #expect(try await value(of: pending) == 4)
    }

    @Test func anUnreadableAnswerOfRunAllTestsThrowsTheUnreadableAnswer() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.runAllTests(in: Self.jobRef.workspace) }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1, #"{"nothing":1}"#))
        #expect(await failure(of: pending) == WorkspaceStore.unreadableAnswer)
        #expect(h.store.state == .connected)
    }

    @Test func aServerOfTwoPointTwoDoesNotSupportJobs() async throws {
        let h = Harness()
        let link = try await h.connected([Self.workspace("a")])
        link.deliver(try Self.groupsPart(GroupList(groups: [], selected: nil)))
        await link.settled()
        #expect(h.store.jobs == nil)
        #expect(!h.store.supportsJobs)
        #expect(h.store.jobs(of: Self.jobRef.workspace) == nil)
    }

    @Test func aJobsPartSupportsJobsAndIsKeptAcrossADrop() async throws {
        let h = Harness()
        let link = try await h.connected()
        let list = [Self.jobWorkspace(Self.jobRef.workspace, tests: ["unit"])]
        link.deliver(try Self.jobsPart(list))
        await link.settled()
        #expect(h.store.jobs == list)
        #expect(h.store.supportsJobs)

        link.close()
        await link.settled()
        await until { h.store.state != .connected }
        #expect(h.store.state != .connected)
        #expect(h.store.jobs == list)
        #expect(h.store.supportsJobs)
    }

    @Test func aJobsPartThatDoesNotDecodeLeavesTheJobsAsTheyWere() async throws {
        let h = Harness()
        let link = try await h.connected()
        link.deliver(.state(part: ControlPart.jobs, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.jobs == nil)
        #expect(!h.store.supportsJobs)

        let kept = [Self.jobWorkspace(Self.jobRef.workspace)]
        link.deliver(try Self.jobsPart(kept))
        link.deliver(.state(part: ControlPart.jobs, value: Data(#"[{"workspace":1}]"#.utf8)))
        await link.settled()
        #expect(h.store.jobs == kept)
    }

    @Test func aJobsPartAloneNeverConnectsTheStore() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(try Self.jobsPart([]))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.supportsJobs)
    }

    @Test func jobsOfAWorkspaceAreFoundForAListedOneOnly() async throws {
        let h = Harness()
        let link = try await h.connected()
        let listed = Self.jobWorkspace(Self.jobRef.workspace, tests: ["unit"])
        link.deliver(try Self.jobsPart([listed]))
        await link.settled()
        #expect(h.store.jobs(of: Self.jobRef.workspace) == listed)
        #expect(h.store.jobs(of: UUID()) == nil)
    }

    // MARK: Config

    nonisolated static let configRowID = UUID(uuidString: "AAAAAAAA-1111-2222-3333-444444444444")!
    nonisolated static let configRowJSON = #""AAAAAAAA-1111-2222-3333-444444444444""#

    static func configPart(_ list: [WorkspaceConfigState]) throws -> ControlMessage {
        .state(part: ControlPart.config, value: try ControlJSON.encode(list))
    }

    static func configState(_ id: UUID, sync: Bool = true, pending: [String] = []) -> WorkspaceConfigState {
        WorkspaceConfigState(workspace: id, sync: sync, pending: pending)
    }

    nonisolated static let configCases: [Case] = [
        Case(name: "approveConfig", act: { try await $0.approveConfig(of: WorkspaceStoreTests.rowA, commands: ["npm i", "make"]) },
             method: "config.approve", params: #"{"commands":["npm i","make"],"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "enableConfigSync", act: { try await $0.enableConfigSync(for: WorkspaceStoreTests.rowA) },
             method: "config.enable_sync", params: #"{"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "applyConfig", act: { try await $0.applyConfig(of: WorkspaceStoreTests.rowA) },
             method: "config.apply", params: #"{"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "setConfigItem",
             act: { try await $0.setConfigItem(in: WorkspaceStoreTests.rowA, name: "web", replacing: "api",
                                               value: .process(ProcessValue(command: "npm run dev"))) },
             method: "config.item.set",
             params: #"{"kind":"process","name":"web","original_name":"api","value":{"command":"npm run dev","kind":"long_running"},"workspace":\#(rowAJSON)}"#,
             answer: "{}"),
        Case(name: "setConfigItem new test",
             act: { try await $0.setConfigItem(in: WorkspaceStoreTests.rowA, name: "unit", value: .test(TestValue(command: "make test"))) },
             method: "config.item.set",
             params: #"{"kind":"test","name":"unit","value":{"command":"make test"},"workspace":\#(rowAJSON)}"#,
             answer: "{}"),
        Case(name: "removeConfigItem", act: { try await $0.removeConfigItem(WorkspaceStoreTests.jobRef) },
             method: "config.item.remove", params: jobRefJSON, answer: "{}"),
        Case(name: "addConfigRow",
             act: { try await $0.addConfigRow(in: WorkspaceStoreTests.rowA, kind: .agent, slot: "main", type: "claude", prefix: "x", fixedNaming: true) },
             method: "config.row.add",
             params: #"{"fixed_naming":true,"kind":"agent","prefix":"x","slot":"main","type":"claude","workspace":\#(rowAJSON)}"#,
             answer: "{}"),
        Case(name: "addConfigRow terminal",
             act: { try await $0.addConfigRow(in: WorkspaceStoreTests.rowA, kind: .terminal, slot: "t") },
             method: "config.row.add", params: #"{"kind":"terminal","slot":"t","workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "updateConfigRow",
             act: { try await $0.updateConfigRow(WorkspaceStoreTests.configRowID, in: WorkspaceStoreTests.rowA, slot: "s", type: "codex") },
             method: "config.row.update",
             params: #"{"row":\#(configRowJSON),"slot":"s","type":"codex","workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "removeConfigRow",
             act: { try await $0.removeConfigRow(WorkspaceStoreTests.configRowID, in: WorkspaceStoreTests.rowA) },
             method: "config.row.remove", params: #"{"row":\#(configRowJSON),"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "moveConfigRow",
             act: { try await $0.moveConfigRow(WorkspaceStoreTests.configRowID, in: WorkspaceStoreTests.rowA, to: 2) },
             method: "config.row.move", params: #"{"row":\#(configRowJSON),"to":2,"workspace":\#(rowAJSON)}"#, answer: "{}"),
        Case(name: "setShellInit", act: { try await $0.setShellInit(["a", "b"], in: WorkspaceStoreTests.rowA) },
             method: "config.set_shell_init", params: #"{"lines":["a","b"],"workspace":\#(rowAJSON)}"#, answer: "{}"),
    ]

    @Test(arguments: configCases)
    func eachConfigRequestSendsItsMethodAndParams(_ c: Case) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == c.method)
        #expect(sent.params == c.params)
        link.deliver(Self.success(1, c.answer))
        try await value(of: pending)
    }

    @Test(arguments: configCases, ["invalid", "not-found"])
    func eachConfigRequestSurfacesTheServersError(_ c: Case, _ code: String) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        _ = await link.sent.first(2)
        let refusal = ControlError(code: code, message: "The server's words.")
        link.deliver(.response(id: 1, outcome: .failure(refusal)))
        #expect(await failure(of: pending) == refusal)
        #expect(h.store.state == .connected)
    }

    @Test func aServerOfTwoPointThreeDoesNotSupportConfig() async throws {
        let h = Harness()
        let link = try await h.connected([Self.workspace("a")])
        link.deliver(try Self.groupsPart(GroupList(groups: [], selected: nil)))
        link.deliver(try Self.jobsPart([]))
        await link.settled()
        #expect(h.store.config == nil)
        #expect(!h.store.supportsConfig)
        #expect(h.store.config(of: Self.rowA) == nil)
    }

    @Test func aConfigPartSupportsConfigAndIsKeptAcrossADrop() async throws {
        let h = Harness()
        let link = try await h.connected()
        let list = [Self.configState(Self.rowA, pending: ["make"])]
        link.deliver(try Self.configPart(list))
        await link.settled()
        #expect(h.store.config == list)
        #expect(h.store.supportsConfig)

        link.close()
        await link.settled()
        await until { h.store.state != .connected }
        #expect(h.store.state != .connected)
        #expect(h.store.config == list)
        #expect(h.store.supportsConfig)
    }

    @Test func aConfigPartThatDoesNotDecodeLeavesTheConfigAsItWas() async throws {
        let h = Harness()
        let link = try await h.connected()
        link.deliver(.state(part: ControlPart.config, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.config == nil)
        #expect(!h.store.supportsConfig)

        let kept = [Self.configState(Self.rowA)]
        link.deliver(try Self.configPart(kept))
        link.deliver(.state(part: ControlPart.config, value: Data(#"[{"workspace":1}]"#.utf8)))
        await link.settled()
        #expect(h.store.config == kept)
    }

    @Test func aConfigPartAloneNeverConnectsTheStore() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(try Self.configPart([]))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.supportsConfig)
    }

    @Test func aConfigPartBeforeHelloIsIgnored() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(try Self.configPart([]))
        await link.settled()
        #expect(h.store.config == nil)
    }

    @Test func configOfAWorkspaceIsFoundForAListedOneOnly() async throws {
        let h = Harness()
        let link = try await h.connected()
        let listed = Self.configState(Self.rowA)
        link.deliver(try Self.configPart([listed]))
        await link.settled()
        #expect(h.store.config(of: Self.rowA) == listed)
        #expect(h.store.config(of: UUID()) == nil)
    }

    @Test func anEqualConfigPartTellsNoObserver() async throws {
        let h = Harness()
        let link = try await h.connected()
        let list = [Self.configState(Self.rowA)]
        link.deliver(try Self.configPart(list))
        await link.settled()
        let changes = TestLog<String>()
        withObservationTracking { _ = h.store.config } onChange: { changes.append("config") }
        link.deliver(try Self.configPart(list))
        await link.settled()
        #expect(changes.all.isEmpty)

        link.deliver(try Self.configPart([]))
        await link.settled()
        #expect(changes.all == ["config"])
    }

    @Test func addWorkspaceAnswersWhetherTheFileNeedsApproval() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store

        let asked = Task { try await store.addWorkspace(at: "/p") }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == "workspace.create")
        #expect(sent.params == #"{"path":"/p"}"#)
        link.deliver(Self.success(1, #"{"needs_approval":true,"workspace":\#(Self.rowAJSON)}"#))
        #expect(try await value(of: asked) == WorkspaceCreateResult(workspace: Self.rowA, needsApproval: true))

        let old = Task { try await store.addWorkspace(at: "/q") }
        _ = await link.sent.first(3)
        link.deliver(Self.success(2, #"{"workspace":\#(Self.rowAJSON)}"#))
        #expect(try await value(of: old) == WorkspaceCreateResult(workspace: Self.rowA, needsApproval: false))

        let created = Task { try await store.createWorkspace(at: "/r") }
        _ = await link.sent.first(4)
        link.deliver(Self.success(3, #"{"needs_approval":true,"workspace":\#(Self.rowAJSON)}"#))
        #expect(try await value(of: created) == Self.rowA)
    }

    @Test func theModelOfAStoreKeepsTheResultOfItsLastAdd() async throws {
        let h = Harness()
        let link = try await h.connected()
        let model = DirectoryBrowserModel(store: h.store)
        #expect(model.lastAdded == nil)

        let listing = DirectoryListing(path: "/p", parent: "/", entries: [
            DirectoryEntry(name: "src", git: true, config: true)])
        let listed = Task { await model.open("/p") }
        _ = await request(1, on: link, after: 2)
        link.deliver(Self.success(1, String(decoding: try ControlJSON.encode(listing), as: UTF8.self)))
        await listed.value

        model.selection = "src"
        let failed = Task { await model.add() }
        _ = await link.sent.first(3)
        link.deliver(.response(id: 2, outcome: .failure(ControlError(code: "invalid", message: "No."))))
        #expect(await failed.value == nil)
        #expect(model.lastAdded == nil)

        let added = Task { await model.add() }
        _ = await link.sent.first(4)
        link.deliver(Self.success(3, #"{"needs_approval":true,"workspace":\#(Self.rowAJSON)}"#))
        #expect(await added.value == Self.rowA)
        #expect(model.lastAdded == WorkspaceCreateResult(workspace: Self.rowA, needsApproval: true))
    }
}

// MARK: - Settings

extension WorkspaceStoreTests {
    nonisolated static let agentID = UUID(uuidString: "AAAAAAAA-0000-1111-2222-333333333333")!
    nonisolated static let agentJSON = #""AAAAAAAA-0000-1111-2222-333333333333""#

    static func sampleSettings(scrollback: Int = 10000) -> ServerSettings {
        ServerSettings(scrollbackLines: scrollback,
                       checkIntervals: CheckIntervalsValue(fast: 5, normal: 30, slow: 300),
                       notificationSource: "osc-9-777",
                       remote: RemoteAccessState(enabled: false, port: 7434),
                       mcp: MCPState(port: 7500, status: MCPState.Status.running, statusPort: 7500))
    }

    static func settingsPart(_ value: ServerSettings) throws -> ControlMessage {
        .state(part: ControlPart.settings, value: try ControlJSON.encode(value))
    }

    nonisolated static let settingsCases: [Case] = [
        Case(name: "updateSettings", act: { try await $0.updateSettings(SettingsUpdateParams(mcpPort: 7500)) },
             method: "settings.update", params: #"{"mcp_port":7500}"#, answer: "{}"),
        Case(name: "updateSettings empty", act: { try await $0.updateSettings(SettingsUpdateParams()) },
             method: "settings.update", params: "{}", answer: "{}"),
        Case(name: "restartMCP", act: { try await $0.restartMCP() },
             method: "settings.restart_mcp", params: "{}", answer: "{}"),
        Case(name: "stopServer", act: { try await $0.stopServer() },
             method: "server.stop", params: "{}", answer: "{}"),
        Case(name: "setTerminalProfile", act: { try await $0.setTerminalProfile(TerminalProfileModelsTests.profile) },
             method: "terminal.set_profile", params: ##"{"background":"#000000","cell_pixels":{"height":34,"width":16},"color_scheme":"dark","cursor":"#ff0000","desktop_notifications":false,"enquiry":"aGk=","foreground":"#ffffff","grapheme_clustering":true,"palette":["#000000","#ffffff"],"primary_attributes":[62,22,52],"secondary_attributes":[1,10,0],"xtversion":"wietty 1"}"##, answer: "{}"),
        Case(name: "remoteAccessURL", act: { _ = try await $0.remoteAccessURL() },
             method: "settings.remote_access", params: "{}", answer: #"{"url":null}"#),
        Case(name: "createAgent", act: { _ = try await $0.createAgent(name: "Codex", command: "codex") },
             method: "agent.create", params: #"{"command":"codex","default_arguments":"","name":"Codex"}"#,
             answer: #"{"agent":\#(agentJSON)}"#),
        Case(name: "updateAgent", act: { try await $0.updateAgent(WorkspaceStoreTests.agentID, defaultArguments: "") },
             method: "agent.update", params: #"{"agent":\#(agentJSON),"default_arguments":""}"#, answer: "{}"),
        Case(name: "moveAgent", act: { try await $0.moveAgent(WorkspaceStoreTests.agentID, to: 1) },
             method: "agent.move", params: #"{"agent":\#(agentJSON),"to":1}"#, answer: "{}"),
        Case(name: "deleteAgent", act: { try await $0.deleteAgent(WorkspaceStoreTests.agentID) },
             method: "agent.delete", params: #"{"agent":\#(agentJSON)}"#, answer: "{}"),
    ]

    @Test(arguments: settingsCases)
    func eachSettingsRequestSendsItsMethodAndParams(_ c: Case) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == c.method)
        #expect(sent.params == c.params)
        link.deliver(Self.success(1, c.answer))
        try await value(of: pending)
    }

    @Test(arguments: settingsCases, ["unknown-method", "invalid", "not-found", "failed"])
    func eachSettingsRequestSurfacesTheServersError(_ c: Case, _ code: String) async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let act = c.act
        let pending = Task { try await act(store) }
        _ = await link.sent.first(2)
        let refusal = ControlError(code: code, message: "The server's words.")
        link.deliver(.response(id: 1, outcome: .failure(refusal)))
        #expect(await failure(of: pending) == refusal)
        #expect(h.store.state == .connected)
    }

    @Test func remoteAccessURLAnswersTheStringAndKeepsNoCopy() async throws {
        let h = Harness()
        let link = try await h.connected()
        let settings = Self.sampleSettings()
        link.deliver(try Self.settingsPart(settings))
        await link.settled()
        let store = h.store
        let asked = Task { try await store.remoteAccessURL() }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1, #"{"url":"http://192.0.2.1:7434/?token=test"}"#))
        #expect(try await value(of: asked) == "http://192.0.2.1:7434/?token=test")
        #expect(h.store.settings == settings)
    }

    @Test func remoteAccessURLIsNilWhenTheServerHasNone() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let asked = Task { try await store.remoteAccessURL() }
        _ = await link.sent.first(2)
        link.deliver(Self.success(1, #"{"url":null}"#))
        #expect(try await value(of: asked) == nil)
        #expect(h.store.settings == nil)
    }

    @Test func createAgentAnswersTheNewAgentsId() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let asked = Task { try await store.createAgent(name: "Codex", command: "codex", defaultArguments: "--x") }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.params == #"{"command":"codex","default_arguments":"--x","name":"Codex"}"#)
        link.deliver(Self.success(1, #"{"agent":\#(Self.agentJSON)}"#))
        #expect(try await value(of: asked) == Self.agentID)
    }

    @Test func aServerThatSendsNoSettingsPartDoesNotSupportSettings() async throws {
        let h = Harness()
        let link = try await h.connected([Self.workspace("a")])
        link.deliver(try Self.agentsPartForSettingsTests())
        link.deliver(try Self.configPart([]))
        await link.settled()
        #expect(h.store.settings == nil)
        #expect(!h.store.supportsSettings)
    }

    static func agentsPartForSettingsTests() throws -> ControlMessage {
        .state(part: ControlPart.agents, value: try ControlJSON.encode([Agent]()))
    }

    @Test func aSettingsPartSupportsSettingsAndIsKeptAcrossADrop() async throws {
        let h = Harness()
        let link = try await h.connected()
        let settings = Self.sampleSettings()
        link.deliver(try Self.settingsPart(settings))
        await link.settled()
        #expect(h.store.settings == settings)
        #expect(h.store.supportsSettings)

        link.close()
        await link.settled()
        await until { h.store.state != .connected }
        #expect(h.store.state != .connected)
        #expect(h.store.settings == settings)
        #expect(h.store.supportsSettings)
    }

    @Test func aSettingsPartThatDoesNotDecodeLeavesTheSettingsAsTheyWere() async throws {
        let h = Harness()
        let link = try await h.connected()
        link.deliver(.state(part: ControlPart.settings, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.settings == nil)
        #expect(!h.store.supportsSettings)

        let kept = Self.sampleSettings()
        link.deliver(try Self.settingsPart(kept))
        link.deliver(.state(part: ControlPart.settings, value: Data(#"{"scrollback_lines":1}"#.utf8)))
        await link.settled()
        #expect(h.store.settings == kept)
    }

    @Test func aSettingsPartAloneNeverConnectsTheStore() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(try Self.settingsPart(Self.sampleSettings()))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.supportsSettings)
    }

    @Test func anEqualSettingsPartTellsNoObserver() async throws {
        let h = Harness()
        let link = try await h.connected()
        let settings = Self.sampleSettings()
        link.deliver(try Self.settingsPart(settings))
        await link.settled()
        let changes = TestLog<String>()
        withObservationTracking { _ = h.store.settings } onChange: { changes.append("settings") }
        link.deliver(try Self.settingsPart(settings))
        await link.settled()
        #expect(changes.all.isEmpty)

        link.deliver(try Self.settingsPart(Self.sampleSettings(scrollback: 500)))
        await link.settled()
        #expect(changes.all == ["settings"])
    }

    // MARK: notices

    static let noticeID = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!

    static func noticesPart(_ value: [ServerNotice]) throws -> ControlMessage {
        .state(part: ControlPart.notices, value: try ControlJSON.encode(value))
    }

    @Test func noNoticesPartMeansNoSupport() async throws {
        let h = Harness()
        let link = try await h.connected([Self.workspace("a")])
        link.deliver(try Self.agentsPartForSettingsTests())
        link.deliver(try Self.configPart([]))
        link.deliver(try Self.settingsPart(Self.sampleSettings()))
        await link.settled()
        #expect(h.store.notices == nil)
        #expect(!h.store.supportsNotices)
    }

    @Test func aNoticesPartEvenEmptySupportsNoticesAndIsKeptAcrossADrop() async throws {
        let h = Harness()
        let link = try await h.connected()
        link.deliver(try Self.noticesPart([]))
        await link.settled()
        #expect(h.store.notices == [])
        #expect(h.store.supportsNotices)

        let kept = [ServerNotice(id: Self.noticeID, message: "Could not save settings: x")]
        link.deliver(try Self.noticesPart(kept))
        await link.settled()
        #expect(h.store.notices == kept)
        link.close()
        await link.settled()
        await until { h.store.state != .connected }
        #expect(h.store.state != .connected)
        #expect(h.store.notices == kept)
        #expect(h.store.supportsNotices)
    }

    @Test func aNoticesPartThatDoesNotDecodeLeavesTheNoticesAsTheyWere() async throws {
        let h = Harness()
        let link = try await h.connected()
        link.deliver(.state(part: ControlPart.notices, value: Data("7".utf8)))
        await link.settled()
        #expect(h.store.notices == nil)

        let kept = [ServerNotice(id: Self.noticeID, message: "Could not save settings: x")]
        link.deliver(try Self.noticesPart(kept))
        link.deliver(.state(part: ControlPart.notices, value: Data(#"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}]"#.utf8)))
        await link.settled()
        #expect(h.store.notices == kept)
    }

    @Test func aNoticesPartAloneNeverConnectsTheStore() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        link.deliver(.hello(protocolVersion: Self.version))
        link.deliver(try Self.noticesPart([]))
        await link.settled()
        #expect(h.store.state == .connecting)
        #expect(h.store.supportsNotices)
    }

    @Test func anEqualNoticesPartTellsNoObserver() async throws {
        let h = Harness()
        let link = try await h.connected()
        let one = [ServerNotice(id: Self.noticeID, message: "a")]
        link.deliver(try Self.noticesPart(one))
        await link.settled()
        let changes = TestLog<String>()
        withObservationTracking { _ = h.store.notices } onChange: { changes.append("notices") }
        link.deliver(try Self.noticesPart(one))
        await link.settled()
        #expect(changes.all.isEmpty)

        link.deliver(try Self.noticesPart([]))
        await link.settled()
        #expect(changes.all == ["notices"])
    }

    @Test func dismissNoticeSendsItsMethodAndParams() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.dismissNotice(Self.noticeID) }
        let sent = try #require(await request(1, on: link, after: 2))
        #expect(sent.method == "notice.dismiss")
        #expect(sent.params == #"{"notice":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        link.deliver(Self.success(1, "{}"))
        try await value(of: pending)
    }

    @Test func dismissNoticeSurfacesUnknownMethodUnchanged() async throws {
        let h = Harness()
        let link = try await h.connected()
        let store = h.store
        let pending = Task { try await store.dismissNotice(Self.noticeID) }
        _ = await link.sent.first(2)
        let refusal = ControlError(code: "unknown-method", message: "Unknown method.")
        link.deliver(.response(id: 1, outcome: .failure(refusal)))
        #expect(await failure(of: pending) == refusal)
        #expect(h.store.state == .connected)
    }
}

/// Records every value a store's `state` takes, by observation.
@MainActor private final class StateWatcher {
    private let store: WorkspaceStore
    private(set) var seen: [WorkspaceStoreState] = []

    init(_ store: WorkspaceStore) { self.store = store }

    func watch() {
        withObservationTracking { _ = store.state } onChange: { [self] in
            Task { @MainActor in
                seen.append(store.state)
                watch()
            }
        }
    }
}
