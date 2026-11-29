import Foundation

/// The control channel over a WebSocket: `WS /control` of another Mac, one message per
/// text frame.
///
/// **Receiving.** A text frame that `ControlCodec.message(fromText:)` reads is a
/// `.message`, and one it does not read is `.unparsed` with its text. A binary frame is
/// skipped: no event, and the link reads on. The control channel has none, `.unparsed`
/// carries a text and a binary frame has no text to carry, and closing instead would
/// cost a client its connection the day a later server sends one. The socket is told to
/// accept a message of `ControlProtocol.maxMessageSize` bytes before it opens:
/// URLSession's own limit is 1 MiB, and a state part may be four times that. A message
/// above the limit never becomes an event. URLSession fails the socket over it, which
/// closes the link.
///
/// **Sending.** A message whose text is more than `ControlProtocol.maxMessageSize`
/// bytes of UTF-8 is dropped, silently, and the link stays open. The server would
/// refuse it anyway, so sending it buys nothing, and closing the link over it would
/// fail every other request in flight and take the state away for one message that is
/// wrong in itself. A request dropped this way gets no answer, so its sender finds out
/// by its own timeout. An owner that wants to know sooner measures before it sends.
/// A message sent after `start()` and before the socket is open is not dropped:
/// URLSession holds it until the socket opens.
///
/// A link does not put the sends of several threads in an order. Sends made one after
/// the other reach the socket in that order.
///
/// **Closing.** The link closes when a receive fails (which is how URLSession reports
/// both a peer that closed and a transport that failed), when a send fails, on `stop()`,
/// and when the link is released. Whichever comes first makes the one `.closed`. The
/// error itself is dropped, on purpose: an error of URLSession names the address it
/// failed for, and the address carries the token. No event has room for it, so nothing
/// of the token can reach whoever reads the events. This type keeps the address only
/// inside the closure that makes its socket.
///
/// **The events of a stream nobody reads.** They are kept, without a limit. A reader
/// that stops reading does not close the link. Its owner does, with `stop()`.
///
/// The socket sits behind `WebSocketTransport`, the seam `TerminalStreamConnection` has,
/// so the tests drive every path above with a fake. Only `URLSessionWebSocketTask`
/// itself over a live connection is left to the macOS app's tests against its server.
///
/// `@unchecked Sendable`: `phase` is the only state that changes, and it is read and
/// written under `lock` only. The compiler could check that for a lock that owns its
/// state, but the one there is for these platforms (`OSAllocatedUnfairLock`) lives in
/// `os`, and this package imports Foundation, Observation, Combine and Security only.
public final class WebSocketControlLink: ControlLink, @unchecked Sendable {
    private enum Phase {
        case idle
        case open(any WebSocketTransport)
        case closed
    }

    public let events: AsyncStream<ControlLinkEvent>
    private let continuation: AsyncStream<ControlLinkEvent>.Continuation
    private let makeTransport: @Sendable () -> any WebSocketTransport

    private let lock = NSLock()
    /// Guarded by `lock`. Events are yielded with the lock held too, so that the order
    /// of the events is the order of the changes of `phase`, and none follows `.closed`.
    private var phase = Phase.idle

    /// `url` is the control channel's address, from `RemoteEndpoints.controlChannel`.
    /// Nothing is opened before `start()`.
    public convenience init(url: URL, session: URLSession = .shared) {
        self.init(transport: { Self.urlSessionTransport(url: url, session: session) })
    }

    /// The socket the public initializer makes. Internal so a test can inspect one.
    static func urlSessionTransport(url: URL, session: URLSession) -> any WebSocketTransport {
        session.webSocketTask(with: url)
    }

    /// Internal: `transport` makes the link's one socket, on `start()`, so the tests can
    /// hand in a fake.
    init(transport: @escaping @Sendable () -> any WebSocketTransport) {
        makeTransport = transport
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    deinit {
        close()
    }

    public func start() {
        let socket: (any WebSocketTransport)? = lock.withLock {
            guard case .idle = phase else { return nil }
            let socket = makeTransport()
            // Both before the lock is released, so that a `stop()` on another thread
            // cancels a socket that was resumed and not the other way around. The size
            // must be set before the socket opens.
            socket.maximumMessageSize = ControlProtocol.maxMessageSize
            socket.resume()
            phase = .open(socket)
            return socket
        }
        if let socket { receive(on: socket) }
    }

    public func send(_ message: ControlMessage) {
        guard let socket = openSocket() else { return }
        let text = ControlCodec.text(for: message)
        guard text.utf8.count <= ControlProtocol.maxMessageSize else { return }
        // Outside the lock. A `stop()` that lands in between leaves this a write on a
        // cancelled socket, which fails into a link that is closed already.
        socket.send(.string(text)) { [weak self] error in
            if error != nil { self?.close() }
        }
    }

    public func stop() {
        close()
    }

    private func openSocket() -> (any WebSocketTransport)? {
        lock.withLock {
            if case .open(let socket) = phase { return socket }
            return nil
        }
    }

    /// One frame at a time: the next is asked for after this one's event is in the
    /// stream, so the events are in the order the frames came. The loop arms the next
    /// receive from inside the completion of this one, so it relies on the transport
    /// calling `completionHandler` later and never from inside `receive`, as URLSession
    /// does (`TerminalStreamConnection.sendLocked` relies on the same for its sends): a
    /// transport that completed inside the call would turn the loop into a recursion as
    /// deep as the frames it has ready.
    private func receive(on socket: any WebSocketTransport) {
        socket.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let frame):
                if self.deliver(frame) { self.receive(on: socket) }
            case .failure:
                self.close()
            }
        }
    }

    /// False when the link is closed, and the frame was not delivered.
    private func deliver(_ frame: URLSessionWebSocketTask.Message) -> Bool {
        let event: ControlLinkEvent?
        switch frame {
        case .string(let text):
            event = ControlCodec.message(fromText: text).map(ControlLinkEvent.message) ?? .unparsed(text)
        case .data:
            event = nil
        @unknown default:
            event = nil
        }
        return lock.withLock {
            guard case .open = phase else { return false }
            if let event { continuation.yield(event) }
            return true
        }
    }

    /// Closes the link if it is not closed yet. Whoever gets here first makes the one
    /// `.closed` and finishes the stream. The stream drops what is yielded after that.
    private func close() {
        let socket: (any WebSocketTransport)? = lock.withLock {
            let open: (any WebSocketTransport)?
            switch phase {
            case .closed: return nil
            case .idle: open = nil
            case .open(let socket): open = socket
            }
            phase = .closed
            continuation.yield(.closed)
            continuation.finish()
            return open
        }
        socket?.cancel(with: .goingAway, reason: nil)
    }
}
