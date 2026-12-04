import Foundation
import Testing
@testable import WiettyShared

/// The rule of a `log` message, on its own.
@Suite struct LogLinesTests {
    static func chunk(first: Int, from: Int, _ lines: [String]) -> LogChunk {
        LogChunk(subscription: 1, first: first, from: from, lines: lines)
    }

    static func applied(_ chunks: LogChunk...) -> LogLines {
        var log = LogLines()
        for chunk in chunks { log.apply(chunk) }
        return log
    }

    @Test func anEmptyLogHoldsNothingFromZero() {
        let log = LogLines()
        #expect(log.first == 0)
        #expect(log.texts.isEmpty)
        #expect(log.end == 0)
        #expect(log.identified.isEmpty)
    }

    @Test func theHistoryIsHeldWithItsNumbers() {
        let log = Self.applied(Self.chunk(first: 40, from: 40, ["a", "b", "c"]))
        #expect(log.first == 40)
        #expect(log.texts == ["a", "b", "c"])
        #expect(log.end == 43)
        #expect(log.identified == [LogFeedLine(id: 40, text: "a"), LogFeedLine(id: 41, text: "b"),
                                   LogFeedLine(id: 42, text: "c")])
    }

    @Test func anAppendAddsAtTheEnd() {
        let log = Self.applied(Self.chunk(first: 0, from: 0, ["a", "b"]),
                               Self.chunk(first: 0, from: 2, ["c", "d"]))
        #expect(log.first == 0)
        #expect(log.texts == ["a", "b", "c", "d"])
    }

    /// The open last line is sent again as it grows, from its own number.
    @Test func anOverwriteOfTheOpenLastLineReplacesIt() {
        let log = Self.applied(Self.chunk(first: 0, from: 0, ["a", "progress 10%"]),
                               Self.chunk(first: 0, from: 1, ["progress 90%", "done"]))
        #expect(log.texts == ["a", "progress 90%", "done"])
        #expect(log.end == 3)
    }

    @Test func aTrimDropsTheOldestLinesAndAppends() {
        let log = Self.applied(Self.chunk(first: 0, from: 0, ["a", "b", "c"]),
                               Self.chunk(first: 2, from: 3, ["d"]))
        #expect(log.first == 2)
        #expect(log.texts == ["c", "d"])
        #expect(log.identified.map(\.id) == [2, 3])
    }

    @Test func aClearDropsEverythingAndKeepsTheNumbers() {
        let log = Self.applied(Self.chunk(first: 0, from: 0, ["a", "b", "c"]),
                               Self.chunk(first: 3, from: 3, []))
        #expect(log.first == 3)
        #expect(log.texts.isEmpty)
        #expect(log.end == 3)

        let refilled = Self.applied(Self.chunk(first: 0, from: 0, ["a", "b", "c"]),
                                    Self.chunk(first: 3, from: 3, []),
                                    Self.chunk(first: 3, from: 3, ["x"]))
        #expect(refilled.identified == [LogFeedLine(id: 3, text: "x")])
    }

    /// A correct server never sends one: what is held is dropped and the log starts at `from`.
    @Test func aGapDropsWhatIsHeldAndStartsAtFrom() {
        let log = Self.applied(Self.chunk(first: 0, from: 0, ["a", "b"]),
                               Self.chunk(first: 0, from: 5, ["f", "g"]))
        #expect(log.first == 5)
        #expect(log.texts == ["f", "g"])
        #expect(log.end == 7)
    }

    /// Numbers no honest server sends are ignored rather than trapping.
    @Test func aMessageWithNumbersThatCannotBeHonouredIsIgnored() {
        var log = Self.applied(Self.chunk(first: 0, from: 0, ["a"]))
        log.apply(Self.chunk(first: 0, from: Int.max, ["x"]))
        log.apply(Self.chunk(first: Int.max, from: Int.max, ["x"]))
        log.apply(Self.chunk(first: -5, from: 0, ["x"]))
        log.apply(Self.chunk(first: 0, from: -1, ["x"]))
        #expect(log.first == 0)
        #expect(log.texts == ["a"])

        // Held near the top, a message that would run past it is ignored too.
        var high = Self.applied(Self.chunk(first: Int.max - 1, from: Int.max - 1, []))
        high.apply(Self.chunk(first: 0, from: 0, ["x", "y"]))
        #expect(high.first == Int.max - 1)
        #expect(high.texts.isEmpty)
        #expect(high.end == Int.max - 1)
    }

    @Test func aFromBelowFirstIsTreatedAsFirst() {
        let log = Self.applied(Self.chunk(first: 4, from: 4, ["e", "f"]),
                               Self.chunk(first: 4, from: 2, ["x"]))
        #expect(log.first == 4)
        #expect(log.texts == ["x"])
    }
}

/// `LogFeed` over `WorkspaceStore` and `FakeControlLink`. As in `WorkspaceStoreTests`, no
/// test waits for time to pass: a test waits for what the feed sends, or for the link's
/// reader to have dealt with what was delivered, and looks afterwards. `start()` and
/// `stop()` send on the main actor before they return, so what they did not send is not
/// on the link when the test looks right after them.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LogFeedTests {
    typealias Harness = WorkspaceStoreTests.Harness

    static let job = WorkspaceStoreTests.jobRef
    static let jobJSON = WorkspaceStoreTests.jobRefJSON
    static let other = JobRef(workspace: WorkspaceStoreTests.jobRef.workspace, kind: .process, name: "server")

    /// Greets the link as a server of 2.3.0 does: hello, the `jobs` part, then `workspaces`.
    static func greetWithJobs(_ link: FakeControlLink) async throws {
        link.deliver(.hello(protocolVersion: ControlProtocol.version))
        link.deliver(try WorkspaceStoreTests.jobsPart([WorkspaceStoreTests.jobWorkspace(job.workspace)]))
        link.deliver(try WorkspaceStoreTests.state([]))
        await link.settled()
    }

    /// A started store whose first link is connected to a server that carries jobs.
    static func connected(_ h: Harness) async throws -> FakeControlLink {
        h.store.start()
        let link = try await h.link()
        try await greetWithJobs(link)
        return link
    }

    static func subscribed(_ id: Int, request: Int = 1) -> ControlMessage {
        WorkspaceStoreTests.success(request, #"{"subscription":\#(id)}"#)
    }

    static func log(_ subscription: Int, first: Int = 0, from: Int, _ lines: [String],
                    gone: Bool = false) -> ControlMessage {
        .log(LogChunk(subscription: subscription, first: first, from: from, lines: lines, gone: gone))
    }

    static func refused(_ request: Int, _ code: String, _ message: String) -> ControlMessage {
        .response(id: request, outcome: .failure(ControlError(code: code, message: message)))
    }

    /// The request with that id as the link got it, the `count`th message sent.
    static func request(_ id: Int, on link: FakeControlLink, at count: Int) async -> (method: String, params: String)? {
        let sent = await link.sent.first(count)
        guard sent.count == count, case .request(let sentId, let method, let params) = sent.last,
              sentId == id else { return nil }
        return (method, String(decoding: params, as: UTF8.self))
    }

    static func texts(_ feed: LogFeed) -> [String] { feed.lines.map(\.text) }

    // MARK: Subscribing

    @Test func startSubscribesWithTheJob() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        #expect(feed.job == Self.job)
        #expect(!feed.loading)
        #expect(link.sent.count == 1)

        feed.start()
        #expect(feed.loading)
        let sent = try #require(await Self.request(1, on: link, at: 2))
        #expect(sent.method == "log.subscribe")
        #expect(sent.params == Self.jobJSON)
    }

    @Test func aSecondStartSendsNothing() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        feed.start()
        #expect(link.sent.count == 2)
    }

    @Test func theFirstMessageEndsLoading() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.subscribed(7))
        await link.settled()
        #expect(feed.loading)
        #expect(feed.lines.isEmpty)

        link.deliver(Self.log(7, first: 10, from: 10, ["a", "b"]))
        await link.settled()
        #expect(!feed.loading)
        #expect(feed.lines == [LogFeedLine(id: 10, text: "a"), LogFeedLine(id: 11, text: "b")])

        link.deliver(Self.log(7, first: 10, from: 11, ["b2", "c"]))
        await link.settled()
        #expect(Self.texts(feed) == ["a", "b2", "c"])
        #expect(!feed.gone)
        #expect(feed.error == nil)
    }

    /// The store reads every message of the link in order, so a `log` message read right
    /// after a response is routed before the task that awaited the response could run:
    /// the subscription is known the moment its response is read.
    @Test func messagesBeforeTheResponseOfAnotherFeedDoNotCross() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let a = h.store.log(of: Self.job)
        let b = h.store.log(of: Self.other)
        a.start()
        b.start()
        let second = try #require(await Self.request(2, on: link, at: 3))
        #expect(second.method == "log.subscribe")
        #expect(second.params.contains(#""name":"server""#))

        link.deliver(Self.subscribed(5, request: 1))
        link.deliver(Self.log(5, from: 0, ["a1"]))
        link.deliver(Self.log(6, from: 0, ["not yet b's"]))
        link.deliver(Self.subscribed(6, request: 2))
        link.deliver(Self.log(6, from: 0, ["b1"]))
        link.deliver(Self.log(5, from: 1, ["a2"]))
        await link.settled()
        #expect(Self.texts(a) == ["a1", "a2"])
        #expect(Self.texts(b) == ["b1"])
        #expect(!a.loading)
        #expect(!b.loading)
    }

    @Test func aMessageOfAnUnknownSubscriptionIsIgnored() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.subscribed(1))
        link.deliver(Self.log(9, from: 0, ["someone else's"]))
        await link.settled()
        #expect(feed.lines.isEmpty)
        #expect(feed.loading)
    }

    @Test func startOnAStoreThatIsNotConnectedSubscribesWhenItConnects() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        let feed = h.store.log(of: Self.job)
        feed.start()
        #expect(link.sent.count == 1)

        try await Self.greetWithJobs(link)
        #expect(feed.loading)
        let sent = try #require(await Self.request(1, on: link, at: 2))
        #expect(sent.method == "log.subscribe")
    }

    // MARK: The end of a log

    @Test func goneEndsTheSubscriptionForGood() async throws {
        let h = Harness(probe: false)
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.subscribed(3))
        link.deliver(Self.log(3, from: 0, ["a"]))
        // A `gone` message changes no lines, even one that would empty the log by the rule.
        link.deliver(Self.log(3, first: 0, from: 0, [], gone: true))
        await link.settled()
        #expect(feed.gone)
        #expect(!feed.loading)
        #expect(Self.texts(feed) == ["a"])

        // The server dropped the subscription itself: stopping sends nothing.
        feed.stop()
        feed.start()
        #expect(link.sent.count == 2)

        // Nor does a reconnect subscribe again.
        link.close()
        await link.settled()
        #expect(!feed.loading)
        #expect(await h.sleeps.inputs.first(2).last == WorkspaceStoreTests.retry)
        h.sleeps.answer(1, with: true)
        let second = try await h.link(2)
        try await Self.greetWithJobs(second)
        #expect(second.sent.count == 1)
        #expect(feed.gone)
    }

    @Test func notFoundOnSubscribingIsGone() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.refused(1, "not-found", "There is no such job."))
        await link.settled()
        #expect(feed.gone)
        #expect(!feed.loading)
        #expect(feed.error == nil)
    }

    @Test func theNinthSubscriptionsRefusalIsTheError() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.refused(1, "invalid", "At most 8 logs can be followed at once."))
        await link.settled()
        #expect(feed.error == "At most 8 logs can be followed at once.")
        #expect(!feed.loading)
        #expect(!feed.gone)
    }

    // MARK: A drop

    @Test func aDropThenAReconnectSubscribesAgainAndTheFirstMessageReplacesTheLines() async throws {
        let h = Harness(probe: false)
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.subscribed(4))
        // Held at higher numbers than the restarted server's, so only a feed that starts over
        // shows "new" as line 0: applied on top of the old lines it would land at line 40.
        link.deliver(Self.log(4, first: 40, from: 40, ["old a", "old b"]))
        await link.settled()
        #expect(!feed.loading)

        link.close()
        await link.settled()
        #expect(feed.loading)
        #expect(Self.texts(feed) == ["old a", "old b"])

        // The subscribe's timeout was the first sleep, the retry is the second.
        #expect(await h.sleeps.inputs.first(2).last == WorkspaceStoreTests.retry)
        h.sleeps.answer(1, with: true)
        let second = try await h.link(2)
        try await Self.greetWithJobs(second)
        let sent = try #require(await Self.request(1, on: second, at: 2))
        #expect(sent.method == "log.subscribe")
        #expect(sent.params == Self.jobJSON)
        #expect(feed.loading)
        #expect(Self.texts(feed) == ["old a", "old b"])

        // Ids restart per connection: the old one means nothing now.
        second.deliver(Self.subscribed(1))
        second.deliver(Self.log(4, from: 2, ["stale"]))
        second.deliver(Self.log(1, first: 0, from: 0, ["new"]))
        await second.settled()
        #expect(feed.lines == [LogFeedLine(id: 0, text: "new")])
        #expect(!feed.loading)
    }

    @Test func aDropWhileSubscribingSubscribesAgainAfterTheReconnect() async throws {
        let h = Harness(probe: false)
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        _ = await link.sent.first(2)
        link.close()
        await link.settled()
        #expect(feed.loading)
        #expect(feed.error == nil)
        #expect(!feed.gone)

        #expect(await h.sleeps.inputs.first(2).last == WorkspaceStoreTests.retry)
        h.sleeps.answer(1, with: true)
        let second = try await h.link(2)
        try await Self.greetWithJobs(second)
        let sent = try #require(await Self.request(1, on: second, at: 2))
        #expect(sent.method == "log.subscribe")
    }

    /// A refused feed tries again on the next connection, and the refusal is not shown
    /// beside the new attempt.
    @Test func aRefusedFeedSubscribesAgainAfterAReconnectAndTheNewAttemptClearsTheError() async throws {
        let h = Harness(probe: false)
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.refused(1, "invalid", "At most 8 logs can be followed at once."))
        await link.settled()
        #expect(feed.error != nil)

        link.close()
        await link.settled()
        #expect(await h.sleeps.inputs.first(2).last == WorkspaceStoreTests.retry)
        h.sleeps.answer(1, with: true)
        let second = try await h.link(2)
        try await Self.greetWithJobs(second)
        let sent = try #require(await Self.request(1, on: second, at: 2))
        #expect(sent.method == "log.subscribe")
        #expect(feed.error == nil)
        #expect(feed.loading)

        second.deliver(Self.subscribed(1))
        second.deliver(Self.log(1, from: 0, ["a"]))
        await second.settled()
        #expect(feed.error == nil)
        #expect(!feed.loading)
        #expect(Self.texts(feed) == ["a"])
    }

    /// A subscribe that times out takes the link with it, so the feed waits for the
    /// reconnect as after any drop: no `error`, not `gone`.
    @Test func aTimeoutOnSubscribingIsADropAndTheFeedSubscribesAgain() async throws {
        let h = Harness(probe: false)
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        #expect(await h.sleeps.inputs.first(1) == [WorkspaceStoreTests.timeout])
        h.sleeps.answer(0, with: true)
        #expect(await h.sleeps.inputs.first(2).last == WorkspaceStoreTests.retry)
        #expect(link.stops == 1)
        #expect(feed.error == nil)
        #expect(!feed.gone)
        #expect(feed.loading)

        h.sleeps.answer(1, with: true)
        let second = try await h.link(2)
        try await Self.greetWithJobs(second)
        #expect(await Self.request(1, on: second, at: 2)?.method == "log.subscribe")
    }

    /// A `jobs` part that comes after the store connected still lets a started feed subscribe.
    @Test func aJobsPartAfterTheStoreConnectedSubscribesAStartedFeed() async throws {
        let h = Harness()
        let link = try await h.connected()
        let feed = h.store.log(of: Self.job)
        feed.start()
        #expect(link.sent.count == 1)
        #expect(!feed.loading)

        link.deliver(try WorkspaceStoreTests.jobsPart([]))
        let sent = try #require(await Self.request(1, on: link, at: 2))
        #expect(sent.method == "log.subscribe")
        await link.settled()
        #expect(feed.loading)
    }

    @Test func aStartedFeedSubscribesAgainAfterTheStoreIsStoppedAndStarted() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.subscribed(2))
        link.deliver(Self.log(2, from: 0, ["a"]))
        await link.settled()

        h.store.stop()
        #expect(link.stops == 1)
        #expect(Self.texts(feed) == ["a"])
        h.store.start()
        let second = try await h.link(2)
        try await Self.greetWithJobs(second)
        let sent = try #require(await Self.request(1, on: second, at: 2))
        #expect(sent.method == "log.subscribe")
        #expect(sent.params == Self.jobJSON)
    }

    // MARK: Stopping

    @Test func stopUnsubscribesOnce() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        link.deliver(Self.subscribed(3))
        link.deliver(Self.log(3, from: 0, ["a"]))
        await link.settled()

        feed.stop()
        let sent = try #require(await Self.request(2, on: link, at: 3))
        #expect(sent.method == "log.unsubscribe")
        #expect(sent.params == #"{"subscription":3}"#)
        feed.stop()
        #expect(link.sent.count == 3)

        // Its answer is ignored, and so is output that was already on its way.
        link.deliver(WorkspaceStoreTests.success(2))
        link.deliver(Self.log(3, from: 1, ["late"]))
        await link.settled()
        #expect(Self.texts(feed) == ["a"])
        #expect(!feed.loading)
        #expect(h.store.state == .connected)
    }

    @Test func stopBeforeTheAnswerUnsubscribesWhenItArrives() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        feed.stop()
        #expect(link.sent.count == 2)
        #expect(!feed.loading)

        link.deliver(Self.subscribed(4))
        link.deliver(Self.log(4, from: 0, ["unwanted"]))
        let sent = try #require(await Self.request(2, on: link, at: 3))
        #expect(sent.method == "log.unsubscribe")
        #expect(sent.params == #"{"subscription":4}"#)
        await link.settled()
        #expect(feed.lines.isEmpty)
    }

    /// Started again before the first answer: that one is let go of, the second is kept.
    @Test func aStartAfterAStopBeforeTheAnswerKeepsOnlyTheNewSubscription() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        let feed = h.store.log(of: Self.job)
        feed.start()
        feed.stop()
        feed.start()
        #expect(feed.loading)
        #expect(await Self.request(2, on: link, at: 3)?.method == "log.subscribe")

        link.deliver(Self.subscribed(1, request: 1))
        link.deliver(Self.subscribed(2, request: 2))
        link.deliver(Self.log(2, from: 0, ["kept"]))
        let sent = try #require(await Self.request(3, on: link, at: 4))
        #expect(sent.method == "log.unsubscribe")
        #expect(sent.params == #"{"subscription":1}"#)
        await link.settled()
        #expect(Self.texts(feed) == ["kept"])
        #expect(link.sent.count == 4)
    }

    @Test func releasingAStartedFeedUnsubscribes() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        var feed: LogFeed? = h.store.log(of: Self.job)
        feed?.start()
        link.deliver(Self.subscribed(2))
        await link.settled()

        feed = nil
        let sent = try #require(await Self.request(2, on: link, at: 3))
        #expect(sent.method == "log.unsubscribe")
        #expect(sent.params == #"{"subscription":2}"#)
    }

    @Test func releasingAFeedWhileItSubscribesUnsubscribesWhenTheAnswerArrives() async throws {
        let h = Harness()
        let link = try await Self.connected(h)
        var feed: LogFeed? = h.store.log(of: Self.job)
        feed?.start()
        _ = await link.sent.first(2)
        feed = nil

        link.deliver(Self.subscribed(6))
        let sent = try #require(await Self.request(2, on: link, at: 3))
        #expect(sent.method == "log.unsubscribe")
        #expect(sent.params == #"{"subscription":6}"#)
    }

    // MARK: A server without jobs

    @Test func aStoreWithoutAJobsPartSendsNothing() async throws {
        let h = Harness()
        let link = try await h.connected()
        let feed = h.store.log(of: Self.job)
        feed.start()
        #expect(link.sent.count == 1)
        #expect(!feed.loading)
        feed.stop()
        #expect(link.sent.count == 1)
    }

    @Test func aFeedStartedBeforeAConnectionWithoutJobsSendsNothing() async throws {
        let h = Harness()
        h.store.start()
        let link = try await h.link()
        let feed = h.store.log(of: Self.job)
        feed.start()
        try await h.greet(link)
        #expect(h.store.state == .connected)
        #expect(link.sent.count == 1)
        #expect(!feed.loading)
    }
}
