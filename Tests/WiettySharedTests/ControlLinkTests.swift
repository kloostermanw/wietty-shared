import Foundation
import Testing
@testable import WiettyShared

/// The contract of a `ControlLink`, proven on `WebSocketControlLink` through the
/// `WebSocketTransport` seam and the `FakeTransport` of the terminal stream's tests, so
/// no test needs a server.
///
/// Nothing here waits to see that something did not happen. The fake calls the link back
/// on the test's own thread, and the stream of a closed link finishes, so a test does
/// what it has to do, closes the link and then reads every event the link ever made. A
/// link that failed to finish its stream would hang such a test, which the time limit
/// turns into a failure.
///
/// Covered nowhere in this package: a live `URLSessionWebSocketTask`. The macOS app
/// proves the link against its real server.
@Suite(.timeLimit(.minutes(1)))
struct ControlLinkTests {
    /// Makes the sockets of one link and remembers them.
    final class Factory: Sendable {
        private let made = Locked<[FakeTransport]>([])
        var all: [FakeTransport] { made.value }
        func make() -> any WebSocketTransport {
            let transport = FakeTransport()
            made.update { $0.append(transport) }
            return transport
        }
    }

    final class Locked<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: Value
        init(_ value: Value) { _value = value }
        var value: Value { lock.withLock { _value } }
        func update(_ body: (inout Value) -> Void) { lock.withLock { body(&_value) } }
    }

    struct TokenBearingFailure: Error, CustomStringConvertible {
        var description: String { "could not open ws://127.0.0.1:1/control?token=\(ControlLinkTests.token)" }
    }

    static let token = "0123456789abcdef0123456789abcdef"

    private let hello = ControlMessage.hello(protocolVersion: ControlProtocol.version)

    private func link() -> (WebSocketControlLink, Factory) {
        let factory = Factory()
        return (WebSocketControlLink(transport: { factory.make() }), factory)
    }

    /// A link that was started, with its socket.
    private func started() throws -> (WebSocketControlLink, FakeTransport) {
        let (link, factory) = link()
        link.start()
        return (link, try #require(factory.all.first))
    }

    /// Every event of a closed link. Returns only once the stream has finished.
    private func drained(_ link: any ControlLink) async -> [ControlLinkEvent] {
        var events: [ControlLinkEvent] = []
        for await event in link.events { events.append(event) }
        return events
    }

    private func text(_ message: ControlMessage) -> URLSessionWebSocketTask.Message {
        .string(ControlCodec.text(for: message))
    }

    /// A state message whose JSON is exactly `size` bytes.
    private func state(ofSize size: Int) -> ControlMessage {
        let empty = ControlMessage.state(part: "p", value: Data(#""""#.utf8))
        let padding = size - ControlCodec.text(for: empty).utf8.count
        return .state(part: "p", value: Data(("\"" + String(repeating: "a", count: padding) + "\"").utf8))
    }

    // MARK: Opening

    @Test func startOpensTheSocketAndWaitsForAFrame() throws {
        let (link, socket) = try started()
        #expect(socket.resumed)
        #expect(socket.pendingReceives == 1)
        #expect(!socket.cancelled)
        link.stop()
    }

    /// A state part may be 4 MiB, and URLSession's default limit for one message is
    /// 1 MiB, above which it fails the socket. It must be told before the socket opens.
    @Test func theSocketAcceptsTheLargestControlMessageBeforeItOpens() throws {
        let (_, socket) = try started()
        #expect(socket.sizeWhenResumed == ControlProtocol.maxMessageSize)
    }

    @Test func aSecondStartDoesNothing() throws {
        let (link, factory) = link()
        link.start()
        link.start()
        #expect(factory.all.count == 1)
        #expect(try #require(factory.all.first).pendingReceives == 1)
    }

    @Test func nothingIsOpenedBeforeStart() {
        let (link, factory) = link()
        #expect(factory.all.isEmpty)
        withExtendedLifetime(link) {}
    }

    /// A link of the public initializer that is stopped before it was started makes its
    /// one `.closed` and finishes its stream. That it opened no socket on the way is not
    /// something this test sees: `nothingIsOpenedBeforeStart` shows that, on the seam.
    @Test func aLinkOfThePublicInitializerClosesWithoutEverStarting() async throws {
        let url = try #require(RemoteEndpoints(host: "127.0.0.1", port: 1, token: Self.token).controlChannel)
        let link = WebSocketControlLink(url: url)
        link.stop()
        #expect(await drained(link) == [.closed])
    }

    /// The socket of the public initializer is a real `URLSessionWebSocketTask` for the
    /// address it was given. Inspected without being resumed, so nothing connects. The
    /// task reports its address with the scheme `http`, so the rest is compared.
    @Test func thePublicInitializersSocketIsATaskForItsURL() throws {
        let url = try #require(URL(string: "ws://127.0.0.1:1/control?token=t&protocol=1"))
        let transport = WebSocketControlLink.urlSessionTransport(url: url, session: .shared)
        defer { transport.cancel(with: .goingAway, reason: nil) }
        let task = try #require(transport as? URLSessionWebSocketTask)
        #expect(task.state == .suspended)
        let asked = try #require(task.originalRequest?.url)
        #expect(asked.host == "127.0.0.1")
        #expect(asked.port == 1)
        #expect(asked.path == "/control")
        #expect(asked.query == "token=t&protocol=1")
    }

    // MARK: Receiving

    @Test func framesTheCodecReadsAreMessagesInTheOrderTheyCame() async throws {
        let (link, socket) = try started()
        let state = ControlMessage.state(part: ControlPart.workspaces, value: Data("[]".utf8))
        let response = ControlMessage.response(id: 1, outcome: .success(Data("{}".utf8)))
        let refusal = ControlMessage.response(
            id: 2, outcome: .failure(ControlError(code: "not-found", message: "No such terminal.")))
        for message in [hello, state, response, refusal] {
            socket.complete(.success(text(message)))
        }
        #expect(socket.pendingReceives == 1)
        link.stop()
        #expect(await drained(link)
                == [.message(hello), .message(state), .message(response), .message(refusal), .closed])
    }

    @Test func aFrameTheCodecDoesNotReadIsUnparsedWithItsText() async throws {
        let (link, socket) = try started()
        let unknown = #"{"type":"event","name":"later"}"#
        let broken = #"{"type":"request","id":7,"method":3}"#
        socket.complete(.success(.string(unknown)))
        socket.complete(.success(.string("not json")))
        socket.complete(.success(.string(broken)))
        socket.complete(.success(text(hello)))
        link.stop()
        #expect(await drained(link)
                == [.unparsed(unknown), .unparsed("not json"), .unparsed(broken), .message(hello), .closed])
    }

    /// The control channel has no binary frame, and `.unparsed` carries a text, which a
    /// binary frame has none of. It is skipped and the link reads on, so a later server
    /// that sends one does not cost this client its connection.
    @Test func aBinaryFrameIsSkippedAndReadingGoesOn() async throws {
        let (link, socket) = try started()
        socket.complete(.success(.data(Data(ControlCodec.text(for: hello).utf8))))
        #expect(socket.pendingReceives == 1)
        #expect(!socket.cancelled)
        socket.complete(.success(text(hello)))
        link.stop()
        #expect(await drained(link) == [.message(hello), .closed])
    }

    /// An event is there to be read when its frame has arrived, not only once the link
    /// has closed.
    @Test func anEventCanBeReadWhileTheLinkIsOpen() async throws {
        let (link, socket) = try started()
        var events = link.events.makeAsyncIterator()
        socket.complete(.success(text(hello)))
        #expect(await events.next() == .message(hello))
        socket.complete(.success(.string("?")))
        #expect(await events.next() == .unparsed("?"))
        link.stop()
        #expect(await events.next() == .closed)
        #expect(await events.next() == nil)
    }

    // MARK: Closing

    /// URLSession reports a peer that closed and a transport that failed the same way:
    /// the receive fails.
    @Test func aFailedReceiveClosesOnce() async throws {
        let (link, socket) = try started()
        socket.complete(.success(text(hello)))
        socket.complete(.failure(FakeTransport.Failure()))
        #expect(socket.cancelled)
        #expect(socket.pendingReceives == 0)
        #expect(await drained(link) == [.message(hello), .closed])
    }

    @Test func stopClosesOnce() async throws {
        let (link, socket) = try started()
        link.stop()
        #expect(socket.cancelled)
        #expect(await drained(link) == [.closed])
    }

    @Test func aSecondStopAddsNothing() async throws {
        let (link, _) = try started()
        link.stop()
        link.stop()
        #expect(await drained(link) == [.closed])
    }

    @Test func stopBeforeStartClosesOnceAndStartThenOpensNothing() async {
        let (link, factory) = link()
        link.stop()
        link.start()
        link.send(hello)
        #expect(factory.all.isEmpty)
        #expect(await drained(link) == [.closed])
    }

    /// The receive that was waiting when `stop()` cancelled the socket fails afterwards,
    /// as URLSession fails it. That is no second close.
    @Test func theReceiveThatFailsAfterStopAddsNothing() async throws {
        let (link, socket) = try started()
        link.stop()
        #expect(socket.pendingReceives == 1)
        socket.complete(.failure(FakeTransport.Failure()))
        #expect(socket.pendingReceives == 0)
        #expect(await drained(link) == [.closed])
    }

    @Test func stopAfterAFailedReceiveAddsNothing() async throws {
        let (link, socket) = try started()
        socket.complete(.failure(FakeTransport.Failure()))
        link.stop()
        #expect(await drained(link) == [.closed])
    }

    /// A frame that was already on its way when the link closed comes after `.closed`,
    /// so it is not delivered, and the link does not ask for another.
    @Test func aFrameThatArrivesAfterStopIsNotDelivered() async throws {
        let (link, socket) = try started()
        link.stop()
        socket.complete(.success(text(hello)))
        #expect(socket.pendingReceives == 0)
        #expect(await drained(link) == [.closed])
    }

    @Test func aLinkThatClosedIsNotStartedAgain() async throws {
        let (link, factory) = link()
        link.start()
        try #require(factory.all.first).complete(.failure(FakeTransport.Failure()))
        link.start()
        #expect(factory.all.count == 1)
        #expect(await drained(link) == [.closed])
    }

    /// Stops from eight threads at once, with the receive failing among them: whoever
    /// closes first is the only one.
    @Test func closingFromManyThreadsAtOnceClosesOnce() async throws {
        for _ in 0..<50 {
            let (link, socket) = try started()
            socket.complete(.success(text(hello)))
            DispatchQueue.concurrentPerform(iterations: 8) { index in
                if index == 0 {
                    socket.complete(.failure(FakeTransport.Failure()))
                } else {
                    link.stop()
                }
            }
            #expect(await drained(link) == [.message(hello), .closed])
        }
    }

    /// An owner that lets go of a link without stopping it still leaves a stream that
    /// ends, and no open socket.
    @Test func aLinkThatIsReleasedClosesItsSocketAndItsStream() async throws {
        let factory = Factory()
        var link: WebSocketControlLink? = WebSocketControlLink(transport: { factory.make() })
        let events = try #require(link).events
        link?.start()
        let socket = try #require(factory.all.first)
        socket.complete(.success(text(hello)))
        link = nil
        #expect(socket.cancelled)
        var seen: [ControlLinkEvent] = []
        for await event in events { seen.append(event) }
        #expect(seen == [.message(hello), .closed])
    }

    /// A send whose completion the socket still holds does not hold the link: the
    /// completion captures it weakly. With a strong capture the link would outlive its
    /// owner for as long as the socket keeps the completion, open, with nobody to stop it.
    @Test func aLinkWithASendInFlightIsReleasedAndCloses() async throws {
        let factory = Factory()
        var link: WebSocketControlLink? = WebSocketControlLink(transport: { factory.make() })
        let events = try #require(link).events
        link?.start()
        let socket = try #require(factory.all.first)
        link?.send(hello)
        #expect(socket.sent.count == 1)
        link = nil
        // Required, not expected: a link that is still alive never finishes its stream.
        try #require(socket.cancelled)
        var seen: [ControlLinkEvent] = []
        for await event in events { seen.append(event) }
        #expect(seen == [.closed])
        socket.completeSends(with: FakeTransport.Failure())
    }

    // MARK: A reader that is cancelled

    /// Cancelling the task that reads `events` ends the stream for good, which is what
    /// `AsyncStream` does, and it ends it with no `.closed`. The link is not closed by
    /// it: its socket stays open and still sends. Only `stop()` closes it, and the
    /// `.closed` it makes then has no stream left to arrive on.
    @Test func cancellingTheReaderEndsTheStreamWithoutClosedAndLeavesTheLinkOpen() async throws {
        let (link, socket) = try started()
        let (read, readSignal) = AsyncStream.makeStream(of: ControlLinkEvent.self)
        let events = link.events
        let reader = Task {
            var seen: [ControlLinkEvent] = []
            for await event in events {
                seen.append(event)
                readSignal.yield(event)
            }
            return seen
        }
        socket.complete(.success(text(hello)))
        var firstRead = read.makeAsyncIterator()
        #expect(await firstRead.next() == .message(hello))

        reader.cancel()
        #expect(await reader.value == [.message(hello)])

        #expect(!socket.cancelled)
        #expect(socket.pendingReceives == 1)
        link.send(hello)
        #expect(socket.sent == [.text(ControlCodec.text(for: hello))])
        // What arrives now is read off the socket and has nowhere to go.
        socket.complete(.success(text(hello)))
        #expect(socket.pendingReceives == 1)

        link.stop()
        #expect(socket.cancelled)
        #expect(await drained(link) == [])
    }

    // MARK: Sending

    @Test func aMessageIsSentAsTheCodecsTextInOneTextFrame() throws {
        let (link, socket) = try started()
        let request = ControlMessage.request(id: 1, method: ControlMethod.gitRefresh, params: Data("{}".utf8))
        link.send(hello)
        link.send(request)
        #expect(socket.sent == [.text(ControlCodec.text(for: hello)), .text(ControlCodec.text(for: request))])
        link.stop()
    }

    /// Dropped, and not held for later either: the socket that `start()` opens
    /// afterwards is sent nothing.
    @Test func aMessageSentBeforeStartIsDropped() async throws {
        let (link, factory) = link()
        link.send(hello)
        #expect(factory.all.isEmpty)
        link.start()
        let socket = try #require(factory.all.first)
        #expect(socket.sent.isEmpty)
        link.stop()
        #expect(await drained(link) == [.closed])
    }

    @Test func aMessageSentAfterStopIsDropped() async throws {
        let (link, socket) = try started()
        link.send(hello)
        link.stop()
        link.send(hello)
        #expect(socket.sent.count == 1)
        #expect(await drained(link) == [.closed])
    }

    @Test func aMessageSentAfterAFailedReceiveIsDropped() async throws {
        let (link, socket) = try started()
        socket.complete(.failure(FakeTransport.Failure()))
        link.send(hello)
        #expect(socket.sent.isEmpty)
        #expect(await drained(link) == [.closed])
    }

    @Test func aSendThatSucceedsClosesNothing() async throws {
        let (link, socket) = try started()
        link.send(hello)
        socket.completeSends(with: nil)
        socket.complete(.success(text(hello)))
        link.stop()
        #expect(await drained(link) == [.message(hello), .closed])
    }

    @Test func aSendThatFailsClosesOnce() async throws {
        let (link, socket) = try started()
        link.send(hello)
        link.send(hello)
        socket.completeSends(with: FakeTransport.Failure())
        #expect(socket.cancelled)
        #expect(await drained(link) == [.closed])
    }

    @Test func aSendThatFailsAfterStopAddsNothing() async throws {
        let (link, socket) = try started()
        link.send(hello)
        link.stop()
        socket.completeSends(with: FakeTransport.Failure())
        #expect(await drained(link) == [.closed])
    }

    // MARK: The size limit

    @Test func aMessageOfExactlyTheLimitIsSent() throws {
        let (link, socket) = try started()
        let message = state(ofSize: ControlProtocol.maxMessageSize)
        #expect(ControlCodec.text(for: message).utf8.count == ControlProtocol.maxMessageSize)
        link.send(message)
        #expect(socket.sent.count == 1)
        link.stop()
    }

    /// One byte too many: not sent, and the link stays open. What is sent and what
    /// arrives afterwards goes through as before.
    @Test func aMessageAboveTheLimitIsDroppedAndTheLinkStaysOpen() async throws {
        let (link, socket) = try started()
        link.send(state(ofSize: ControlProtocol.maxMessageSize + 1))
        #expect(socket.sent.isEmpty)
        #expect(!socket.cancelled)
        link.send(hello)
        #expect(socket.sent == [.text(ControlCodec.text(for: hello))])
        socket.complete(.success(text(hello)))
        link.stop()
        #expect(await drained(link) == [.message(hello), .closed])
    }

    /// The limit counts the bytes of the text's UTF-8, which is what goes over the wire.
    /// This message has far fewer characters than the limit and more bytes.
    @Test func theLimitIsMeasuredInBytesNotInCharacters() throws {
        let (link, socket) = try started()
        let characters = ControlProtocol.maxMessageSize / 2
        let message = ControlMessage.state(
            part: "p", value: Data(("\"" + String(repeating: "é", count: characters) + "\"").utf8))
        let text = ControlCodec.text(for: message)
        #expect(text.count < ControlProtocol.maxMessageSize)
        #expect(text.utf8.count > ControlProtocol.maxMessageSize)
        link.send(message)
        #expect(socket.sent.isEmpty)
        link.stop()
    }

    // MARK: The token

    /// The address of a link carries the token, and an error of URLSession names the
    /// address it failed for. No event has room for either, so nothing of an error
    /// reaches whoever reads the events.
    @Test func anErrorThatNamesTheTokenLeavesNoTraceInTheEvents() async throws {
        let (link, socket) = try started()
        link.send(hello)
        socket.completeSends(with: TokenBearingFailure())
        socket.complete(.failure(TokenBearingFailure()))
        let events = await drained(link)
        #expect(events == [.closed])
        // Everything the link holds after both failures, property by property. A link
        // that kept an error would show its text here.
        var held = ""
        dump(link, to: &held)
        #expect(!held.isEmpty)
        #expect(!held.contains(Self.token))
    }
}
