import Foundation

// MARK: - Methods and the part

extension ControlMethod {
    public static let settingsUpdate = "settings.update"
    public static let settingsRestartMCP = "settings.restart_mcp"
    public static let settingsRemoteAccess = "settings.remote_access"
    public static let agentCreate = "agent.create"
    public static let agentUpdate = "agent.update"
    public static let agentMove = "agent.move"
    public static let agentDelete = "agent.delete"
}

extension ControlPart {
    /// One `ServerSettings`. Sent to sessions of the local socket only.
    public static let settings = "settings"
}

// MARK: - The `settings` part

/// The serving Mac's settings. Every field is required when decoding, except `server`, which a
/// server before 2.8.0 does not send.
public struct ServerSettings: Codable, Equatable, Sendable {
    public var scrollbackLines: Int
    public var checkIntervals: CheckIntervalsValue
    /// "osc-9-777" or "osc-7501", kept as sent.
    public var notificationSource: String
    public var remote: RemoteAccessState
    public var mcp: MCPState
    /// Who serves. Nil when the server does not say (before 2.8.0).
    public var server: ServerInfo?

    public init(scrollbackLines: Int, checkIntervals: CheckIntervalsValue, notificationSource: String,
                remote: RemoteAccessState, mcp: MCPState, server: ServerInfo? = nil) {
        self.scrollbackLines = scrollbackLines
        self.checkIntervals = checkIntervals
        self.notificationSource = notificationSource
        self.remote = remote
        self.mcp = mcp
        self.server = server
    }
}

public struct CheckIntervalsValue: Codable, Equatable, Sendable {
    public var fast: Int
    public var normal: Int
    public var slow: Int

    public init(fast: Int, normal: Int, slow: Int) {
        self.fast = fast
        self.normal = normal
        self.slow = slow
    }
}

public struct RemoteAccessState: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var port: Int
    /// Left out when nil.
    public var error: String?

    public init(enabled: Bool, port: Int, error: String? = nil) {
        self.enabled = enabled
        self.port = port
        self.error = error
    }
}

public struct MCPState: Codable, Equatable, Sendable {
    /// The known values of `status`. Others decode and are kept.
    public enum Status {
        public static let stopped = "stopped"
        public static let starting = "starting"
        public static let running = "running"
        public static let failed = "failed"
    }

    /// The configured port.
    public var port: Int
    public var status: String
    /// The port the status speaks of. Left out when nil.
    public var statusPort: Int?
    /// The reason of `failed`. Left out when nil.
    public var message: String?

    public init(port: Int, status: String, statusPort: Int? = nil, message: String? = nil) {
        self.port = port
        self.status = status
        self.statusPort = statusPort
        self.message = message
    }
}

// MARK: - Params and results

/// The params of `settings.update`. A nil field is left out and the setting is kept.
public struct SettingsUpdateParams: Codable, Equatable, Sendable {
    public var scrollbackLines: Int?
    public var checkIntervals: CheckIntervalsChange?
    public var notificationSource: String?
    public var remoteEnabled: Bool?
    public var remotePort: Int?
    public var mcpPort: Int?

    public init(scrollbackLines: Int? = nil, checkIntervals: CheckIntervalsChange? = nil,
                notificationSource: String? = nil, remoteEnabled: Bool? = nil, remotePort: Int? = nil,
                mcpPort: Int? = nil) {
        self.scrollbackLines = scrollbackLines
        self.checkIntervals = checkIntervals
        self.notificationSource = notificationSource
        self.remoteEnabled = remoteEnabled
        self.remotePort = remotePort
        self.mcpPort = mcpPort
    }
}

public struct CheckIntervalsChange: Codable, Equatable, Sendable {
    public var fast: Int?
    public var normal: Int?
    public var slow: Int?

    public init(fast: Int? = nil, normal: Int? = nil, slow: Int? = nil) {
        self.fast = fast
        self.normal = normal
        self.slow = slow
    }
}

/// The result of `settings.remote_access`. `url` is always written, as null when nil.
public struct RemoteAccessResult: Codable, Equatable, Sendable {
    public var url: String?

    public init(url: String?) { self.url = url }

    private enum CodingKeys: String, CodingKey { case url }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
    }
}

public struct AgentCreateParams: Codable, Equatable, Sendable {
    public var name: String
    public var command: String
    /// Reads "" when absent, always written.
    public var defaultArguments: String

    public init(name: String, command: String, defaultArguments: String = "") {
        self.name = name
        self.command = command
        self.defaultArguments = defaultArguments
    }

    private enum CodingKeys: String, CodingKey { case name, command, defaultArguments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        command = try c.decode(String.self, forKey: .command)
        defaultArguments = try c.decodeIfPresent(String.self, forKey: .defaultArguments) ?? ""
    }
}

public struct AgentCreateResult: Codable, Equatable, Sendable {
    public var agent: UUID

    public init(agent: UUID) { self.agent = agent }
}

/// The params of `agent.update`. A nil field is left out and the field is kept; "" clears
/// `defaultArguments`.
public struct AgentUpdateParams: Codable, Equatable, Sendable {
    public var agent: UUID
    public var name: String?
    public var command: String?
    public var defaultArguments: String?

    public init(agent: UUID, name: String? = nil, command: String? = nil, defaultArguments: String? = nil) {
        self.agent = agent
        self.name = name
        self.command = command
        self.defaultArguments = defaultArguments
    }
}

public struct AgentMoveParams: Codable, Equatable, Sendable {
    public var agent: UUID
    public var to: Int

    public init(agent: UUID, to: Int) {
        self.agent = agent
        self.to = to
    }
}

/// The params of `agent.delete`.
public struct AgentParams: Codable, Equatable, Sendable {
    public var agent: UUID

    public init(agent: UUID) { self.agent = agent }
}
