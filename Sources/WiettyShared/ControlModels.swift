import Foundation

// MARK: - Methods

public enum ControlMethod {
    public static let terminalOpen = "terminal.open"
    public static let terminalActivate = "terminal.activate"
    public static let terminalRestart = "terminal.restart"
    public static let terminalStop = "terminal.stop"
    public static let terminalClose = "terminal.close"
    public static let gitRefresh = "git.refresh"
}

/// The params of `terminal.open`.
public struct TerminalOpenParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    /// `terminal`, `claude`, or whatever else the serving Mac can open.
    public var kind: String

    public init(workspace: UUID, kind: String) {
        self.workspace = workspace
        self.kind = kind
    }
}

/// The params of every method that names one row. `terminal` is the row's id, never
/// a session id.
public struct TerminalParams: Codable, Equatable, Sendable {
    public var terminal: UUID

    public init(terminal: UUID) {
        self.terminal = terminal
    }
}

/// The result of `terminal.open`.
public struct TerminalOpenResult: Codable, Equatable, Sendable {
    public var terminal: UUID
    public var session: String

    public init(terminal: UUID, session: String) {
        self.terminal = terminal
        self.session = session
    }
}

/// The result of `terminal.activate` and `terminal.restart`.
public struct SessionResult: Codable, Equatable, Sendable {
    public var session: String

    public init(session: String) {
        self.session = session
    }
}

// MARK: - The `workspaces` part

public enum ControlPart {
    /// A list of `Workspace`, in sidebar order.
    public static let workspaces = "workspaces"
}

// Every field that is not optional is always on the wire, and one that is missing
// fails the decode of the whole part: both sides are one version, so there is no per
// element tolerance. An optional that is nil is left out by the encoder, never written
// as `null`, and the decoder reads an absent one and a `null` one alike.

public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var terminals: [TerminalRow]
    /// Nil until the serving Mac knows it.
    public var git: GitState?

    public init(id: UUID, name: String, terminals: [TerminalRow], git: GitState? = nil) {
        self.id = id
        self.name = name
        self.terminals = terminals
        self.git = git
    }
}

public struct TerminalRow: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Empty when the row has no session.
    public var session: String
    /// The resolved display name, with the live title.
    public var label: String
    /// A string and not a closed set: a kind this client does not know is still a row.
    public var kind: String
    /// A job is known to run in the row. Drives the green glyph.
    public var running: Bool
    /// The row's program has ended. Drives the stopped look.
    public var exited: Bool
    public var needsAttention: Bool
    /// Nil when unknown.
    public var jobName: String?

    public init(id: UUID, session: String, label: String, kind: String, running: Bool,
                exited: Bool, needsAttention: Bool, jobName: String? = nil) {
        self.id = id
        self.session = session
        self.label = label
        self.kind = kind
        self.running = running
        self.exited = exited
        self.needsAttention = needsAttention
        self.jobName = jobName
    }
}

public struct GitState: Codable, Equatable, Sendable {
    public var branch: String
    public var ahead: Int
    public var behind: Int
    public var hasUpstream: Bool
    public var upstreamRef: String?
    public var hasBase: Bool
    public var baseRef: String?
    /// 0 when `hasBase` is false.
    public var baseAhead: Int
    /// 0 when `hasBase` is false.
    public var baseBehind: Int
    public var uncommitted: Int
    public var issueNumber: Int?
    public var issueURL: URL?
    public var prNumber: Int?
    public var prURL: URL?
    public var checks: GitChecks?

    public init(branch: String, ahead: Int, behind: Int, hasUpstream: Bool, upstreamRef: String? = nil,
                hasBase: Bool = false, baseRef: String? = nil, baseAhead: Int = 0, baseBehind: Int = 0,
                uncommitted: Int = 0, issueNumber: Int? = nil, issueURL: URL? = nil,
                prNumber: Int? = nil, prURL: URL? = nil, checks: GitChecks? = nil) {
        self.branch = branch
        self.ahead = ahead
        self.behind = behind
        self.hasUpstream = hasUpstream
        self.upstreamRef = upstreamRef
        self.hasBase = hasBase
        self.baseRef = baseRef
        self.baseAhead = baseAhead
        self.baseBehind = baseBehind
        self.uncommitted = uncommitted
        self.issueNumber = issueNumber
        self.issueURL = issueURL
        self.prNumber = prNumber
        self.prURL = prURL
        self.checks = checks
    }

    /// Spelled out for the two URLs only. `ControlJSON` turns `issue_url` into
    /// `issueUrl` when it reads, which is not how the property is spelled, so the key
    /// of each is given here in the camel case the key strategies work from. Without
    /// this the encoder would still write `issue_url` and the decoder would silently
    /// read nil.
    private enum CodingKeys: String, CodingKey {
        case branch, ahead, behind, hasUpstream, upstreamRef, hasBase, baseRef, baseAhead, baseBehind
        case uncommitted, issueNumber, prNumber, checks
        case issueURL = "issueUrl"
        case prURL = "prUrl"
    }
}

public struct GitChecks: Codable, Equatable, Sendable {
    public var passing: Int
    public var failing: Int
    public var cancelled: Int
    public var skipped: Int
    public var pending: Int
    /// A line worded by the serving Mac, displayed as it is.
    public var summary: String

    public init(passing: Int, failing: Int, cancelled: Int, skipped: Int, pending: Int, summary: String) {
        self.passing = passing
        self.failing = failing
        self.cancelled = cancelled
        self.skipped = skipped
        self.pending = pending
        self.summary = summary
    }
}

// MARK: - JSON

/// The one encoder and decoder for what travels inside a control message: params,
/// results and state parts, on both sides.
///
/// Keys are snake case on the wire and sorted, so equal values give equal bytes. The
/// serving side compares bytes to decide whether a part changed. A slash is written as
/// it is and not as `\/`.
public enum ControlJSON {
    /// The params of a request that has none, and the result of a method that has none.
    public static let emptyObject = Data("{}".utf8)

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }
}
