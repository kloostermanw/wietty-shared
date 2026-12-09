import Foundation

// MARK: - Methods

public enum ControlMethod {
    public static let terminalOpen = "terminal.open"
    public static let terminalActivate = "terminal.activate"
    public static let terminalRestart = "terminal.restart"
    public static let terminalStop = "terminal.stop"
    public static let terminalClose = "terminal.close"
    public static let gitRefresh = "git.refresh"
    public static let terminalRename = "terminal.rename"
    public static let terminalSend = "terminal.send"
    public static let terminalClearAttention = "terminal.clear_attention"
    public static let workspaceCreate = "workspace.create"
    public static let workspaceDelete = "workspace.delete"
    public static let workspaceRename = "workspace.rename"
    public static let workspaceMove = "workspace.move"
    public static let workspaceSetCollapsed = "workspace.set_collapsed"
    public static let workspaceSetGroup = "workspace.set_group"
    public static let groupCreate = "group.create"
    public static let groupRename = "group.rename"
    public static let groupDelete = "group.delete"
    public static let groupMove = "group.move"
    public static let groupSelect = "group.select"
    public static let fsList = "fs.list"
    public static let jobStart = "job.start"
    public static let jobStop = "job.stop"
    public static let jobRestart = "job.restart"
    public static let jobKill = "job.kill"
    public static let jobClearLog = "job.clear_log"
    public static let jobRunAllTests = "job.run_all_tests"
    public static let logSubscribe = "log.subscribe"
    public static let logUnsubscribe = "log.unsubscribe"
}

/// The params of `terminal.open`.
public struct TerminalOpenParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    /// `terminal`, `claude`, or whatever else the serving Mac can open.
    public var kind: String
    /// The agent to start, which needs `kind` to be `claude`. Left out when nil.
    public var agent: UUID?
    /// The agent's arguments. Nil means its defaults, an empty string the bare command.
    /// Left out when nil.
    public var arguments: String?

    public init(workspace: UUID, kind: String, agent: UUID? = nil, arguments: String? = nil) {
        self.workspace = workspace
        self.kind = kind
        self.agent = agent
        self.arguments = arguments
    }
}

/// The params of `terminal.rename`.
public struct TerminalRenameParams: Codable, Equatable, Sendable {
    public var terminal: UUID
    public var name: String

    public init(terminal: UUID, name: String) {
        self.terminal = terminal
        self.name = name
    }
}

/// The params of `terminal.send`. The text is written as it is, no newline added.
public struct TerminalSendParams: Codable, Equatable, Sendable {
    public var terminal: UUID
    public var text: String

    public init(terminal: UUID, text: String) {
        self.terminal = terminal
        self.text = text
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
    /// A list of `Agent`, in menu order.
    public static let agents = "agents"
    /// A `GroupList`. A server that manages workspaces always sends it, also with no groups.
    public static let groups = "groups"
    /// A list of `JobWorkspace`: each workspace's processes, tests and checks.
    public static let jobs = "jobs"
}

/// One of the serving Mac's agent definitions. An agent runs on the Mac that starts it.
public struct Agent: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var command: String
    public var defaultArguments: String

    public init(id: UUID, name: String, command: String, defaultArguments: String) {
        self.id = id
        self.name = name
        self.command = command
        self.defaultArguments = defaultArguments
    }
}

/// The summary a row draws: the most urgent record of the row's program status. The
/// package does not clamp `progress`.
public struct ProgramStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case idle, working, done, blocked, error }
    public enum Kind: String, Codable, Sendable { case permission, question, auth }

    public var state: State
    /// Only a blocked status has one.
    public var kind: Kind?
    /// Absent unless the server sent it.
    public var progress: Int?
    public var app: String?
    public var title: String?
    public var msg: String?

    public init(state: State, kind: Kind? = nil, progress: Int? = nil,
                app: String? = nil, title: String? = nil, msg: String? = nil) {
        self.state = state
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.msg = msg
    }
}

// Every field that is not optional is always on the wire, and one that is missing
// fails the decode of the whole part: there is no per element tolerance. The exception
// is the four fields added in 2.2.0 (`path`, `group`, `collapsed`, `customName`), which
// default when absent, so the part of a 2.1.0 server still decodes. An optional that is
// nil is left out by the encoder, never written as `null`, and the decoder reads an
// absent one and a `null` one alike.

public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var terminals: [TerminalRow]
    /// Nil until the serving Mac knows it.
    public var git: GitState?
    /// The workspace's folder on the serving Mac. Empty from a server that does not send it.
    public var path: String
    /// The id of the workspace's group. Nil when it has none.
    public var group: UUID?
    /// The workspace is collapsed in the sidebar.
    public var collapsed: Bool
    /// The name was set by a rename, so a rename to nil can reset it.
    public var customName: Bool

    public init(id: UUID, name: String, terminals: [TerminalRow], git: GitState? = nil,
                path: String = "", group: UUID? = nil, collapsed: Bool = false,
                customName: Bool = false) {
        self.id = id
        self.name = name
        self.terminals = terminals
        self.git = git
        self.path = path
        self.group = group
        self.collapsed = collapsed
        self.customName = customName
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, terminals, git, path, group, collapsed, customName
    }

    /// Written by hand so that a server that does not send the last four fields (one
    /// that cannot manage workspaces) still decodes: they read as their defaults. The
    /// first four are read as the synthesized decoder would, and a missing one fails
    /// the part.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        terminals = try container.decode([TerminalRow].self, forKey: .terminals)
        git = try container.decodeIfPresent(GitState.self, forKey: .git)
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        group = try container.decodeIfPresent(UUID.self, forKey: .group)
        collapsed = try container.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        customName = try container.decodeIfPresent(Bool.self, forKey: .customName) ?? false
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
    /// Nil when the row has none, and when the serving Mac sent one this client cannot read.
    public var status: ProgramStatus?
    /// The row runs but is no longer in the workspace's file. Written only when true.
    public var localOnly: Bool

    public init(id: UUID, session: String, label: String, kind: String, running: Bool,
                exited: Bool, needsAttention: Bool, jobName: String? = nil,
                status: ProgramStatus? = nil, localOnly: Bool = false) {
        self.id = id
        self.session = session
        self.label = label
        self.kind = kind
        self.running = running
        self.exited = exited
        self.needsAttention = needsAttention
        self.jobName = jobName
        self.status = status
        self.localOnly = localOnly
    }

    private enum CodingKeys: String, CodingKey {
        case id, session, label, kind, running, exited, needsAttention, jobName, status, localOnly
    }

    /// Written by hand for `status` only, which is read with `try?`: a `state` or `kind`
    /// of a later server costs the glyph and not the part. Every other field is read as
    /// the synthesized decoder would, and a missing one fails the part.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        session = try container.decode(String.self, forKey: .session)
        label = try container.decode(String.self, forKey: .label)
        kind = try container.decode(String.self, forKey: .kind)
        running = try container.decode(Bool.self, forKey: .running)
        exited = try container.decode(Bool.self, forKey: .exited)
        needsAttention = try container.decode(Bool.self, forKey: .needsAttention)
        jobName = try container.decodeIfPresent(String.self, forKey: .jobName)
        status = try? container.decodeIfPresent(ProgramStatus.self, forKey: .status)
        localOnly = try container.decodeIfPresent(Bool.self, forKey: .localOnly) ?? false
    }

    /// Written by hand so that `local_only` appears only when true: a row of a workspace
    /// whose file holds it encodes to the bytes 2.3.0 wrote.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(session, forKey: .session)
        try container.encode(label, forKey: .label)
        try container.encode(kind, forKey: .kind)
        try container.encode(running, forKey: .running)
        try container.encode(exited, forKey: .exited)
        try container.encode(needsAttention, forKey: .needsAttention)
        try container.encodeIfPresent(jobName, forKey: .jobName)
        try container.encodeIfPresent(status, forKey: .status)
        if localOnly { try container.encode(true, forKey: .localOnly) }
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
    /// The issue's address as the serving Mac sent it, `issue_url` on the wire. A
    /// string, so that one this client cannot read as a URL costs the link and not the
    /// whole part. `issueURL` is what to open.
    public var issueURLString: String?
    public var prNumber: Int?
    /// The pull request's address, `pr_url` on the wire. As `issueURLString`.
    public var prURLString: String?
    public var checks: GitChecks?

    /// Nil when there is no address or it is no URL.
    public var issueURL: URL? { issueURLString.flatMap(URL.init(string:)) }
    /// Nil when there is no address or it is no URL.
    public var prURL: URL? { prURLString.flatMap(URL.init(string:)) }

    public init(branch: String, ahead: Int, behind: Int, hasUpstream: Bool, upstreamRef: String? = nil,
                hasBase: Bool = false, baseRef: String? = nil, baseAhead: Int = 0, baseBehind: Int = 0,
                uncommitted: Int = 0, issueNumber: Int? = nil, issueURLString: String? = nil,
                prNumber: Int? = nil, prURLString: String? = nil, checks: GitChecks? = nil) {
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
        self.issueURLString = issueURLString
        self.prNumber = prNumber
        self.prURLString = prURLString
        self.checks = checks
    }

    /// Spelled out for the two addresses only, whose wire names are `issue_url` and
    /// `pr_url`. Each key is given in the camel case the key strategies of `ControlJSON`
    /// work from: they write `issueUrl` as `issue_url` and read `issue_url` as `issueUrl`.
    private enum CodingKeys: String, CodingKey {
        case branch, ahead, behind, hasUpstream, upstreamRef, hasBase, baseRef, baseAhead, baseBehind
        case uncommitted, issueNumber, prNumber, checks
        case issueURLString = "issueUrl"
        case prURLString = "prUrl"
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
