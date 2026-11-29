import Foundation

/// What a `ControlLink` tells its owner, in the order it happened.
public enum ControlLinkEvent: Equatable, Sendable {
    /// A message the peer sent.
    case message(ControlMessage)
    /// A frame of the peer that `ControlCodec` reads as no message, with its text: a
    /// `type` of a later version, or a message that is broken. Whoever reads the events
    /// may ignore it.
    case unparsed(String)
    /// The link is over, for whatever reason. Always the last event, and there is one.
    case closed
}

/// One connection of the control channel, whatever carries it: a WebSocket to another
/// Mac (`WebSocketControlLink`), or the Unix socket of the Mac app's own core.
///
/// A link is used once. It is made, started, and at some point it closes: because the
/// peer closed it, because the transport failed, or because `stop()` was called. After
/// that it is not started again, and whoever wants a connection makes a new link.
///
/// A link knows nothing of what the messages mean. The handshake, the requests and
/// their answers, and what to do when a link closes are its owner's.
public protocol ControlLink: AnyObject, Sendable {
    /// Every event of this link, in order, ending with exactly one `.closed`, after
    /// which the stream finishes. That holds however the link ends, also for one that
    /// is stopped twice, or stopped before it was started.
    ///
    /// The stream is for one reader. Events that are not read yet are kept, all of them.
    ///
    /// Cancelling the reader's task ends the stream without `.closed` and does not
    /// close the link; call `stop()`. A reader that may be cancelled must not wait for
    /// `.closed`, and the stream it left reads as finished for whoever iterates it
    /// afterwards, so what the link receives from then on reaches nobody.
    var events: AsyncStream<ControlLinkEvent> { get }

    /// Opens the connection. The first call does; a later one does nothing, whether the
    /// link is open or closed.
    func start()

    /// Sends one message. Dropped, and not held for later, before `start()` and after
    /// the link has closed.
    func send(_ message: ControlMessage)

    /// Closes the link. `.closed` still follows, once, also when the link was never
    /// started. A second call does nothing.
    func stop()
}
