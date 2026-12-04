import Foundation

/// The numbers both ends of a control channel agree on.
public enum ControlProtocol {
    /// The control channel's own version. It is separate from `StreamProtocol.version`.
    public static let version = 1
    /// The most bytes one message's JSON may have, on either transport.
    public static let maxMessageSize = 4 * 1024 * 1024
    /// The most bytes the JSON of one `log` message may have.
    public static let maxLogMessageSize = 1024 * 1024
    /// The most log subscriptions one connection may hold.
    public static let maxLogSubscriptions = 8
}

/// Why a request was not carried out.
///
/// A server answers with `not-found`, `invalid`, `failed` or `unknown-method`. A client
/// makes `timeout` and `connection-lost` itself, for a request no answer came to.
public struct ControlError: Error, Equatable, Sendable, Codable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// One message of the control channel.
///
/// Whatever a method or a state part means stays outside this type: `params`, a
/// successful `outcome` and `value` are the bytes of a JSON value, written and read by
/// `ControlJSON`. `ControlCodec` puts those bytes into the message as they are and
/// hands the same bytes back on the other side.
public enum ControlMessage: Equatable, Sendable {
    case hello(protocolVersion: Int)
    /// `params` is a JSON object, `{}` for a request that has none.
    case request(id: Int, method: String, params: Data)
    /// A success carries a JSON object, `{}` for a method with no result.
    case response(id: Int, outcome: Result<Data, ControlError>)
    /// `value` is the whole part, any JSON value.
    case state(part: String, value: Data)
    /// A thing that happened, server to client. `value` is a JSON object. An event is
    /// not state: a client that connects later never gets the ones it missed. `name` is
    /// any string, and `ControlEvent` reads the ones this version knows.
    case event(name: String, value: Data)
    /// Lines of a job's log, server to client, for a subscription made with `log.subscribe`.
    case log(LogChunk)
}
