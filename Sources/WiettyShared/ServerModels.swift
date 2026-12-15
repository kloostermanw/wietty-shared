import Foundation

extension ControlMethod {
    /// Stops the serving process: it answers, closes every terminal and exits. Served to
    /// this Mac's own window only.
    public static let serverStop = "server.stop"
}

/// Who serves: sent in the `settings` part, so to this Mac's own window only.
public struct ServerInfo: Codable, Equatable, Sendable {
    /// The server's build identity. A window compares it with its own, and a
    /// difference means the server runs other code than the window was built with.
    public var build: String
    /// Why the server can open no terminal, or nil.
    public var setupError: String?

    public init(build: String, setupError: String?) {
        self.build = build
        self.setupError = setupError
    }

    private enum CodingKeys: String, CodingKey {
        case build
        case setupError = "setup_error"
    }
}
