import Foundation

// The `config` part and the `config.*` methods: what a workspace's `wietty.json` says,
// whether it is in sync and whether lines wait for approval.

extension ControlMethod {
    public static let configApprove = "config.approve"
    public static let configEnableSync = "config.enable_sync"
    public static let configApply = "config.apply"
    public static let configItemSet = "config.item.set"
    public static let configItemRemove = "config.item.remove"
    public static let configRowAdd = "config.row.add"
    public static let configRowUpdate = "config.row.update"
    public static let configRowRemove = "config.row.remove"
    public static let configRowMove = "config.row.move"
    public static let configSetShellInit = "config.set_shell_init"
}

extension ControlPart {
    /// A list of `WorkspaceConfigState`, in the order of the `workspaces` part.
    public static let config = "config"
}

// MARK: - Values

/// A process without its name: the `value` of `config.item.set`. Read leniently and
/// written sparsely, as `wietty.json` is: `command` is required, `kind` is always written
/// and every other field is left out at its default.
public struct ProcessValue: Codable, Equatable, Sendable {
    public var command: String
    /// "long_running", "daemon" or "short_running".
    public var kind: String
    public var stop: String?
    public var status: String?
    public var autoStart: Bool
    public var autoRestart: Bool
    public var restartWhenChanged: [String]
    /// The keys are the user's and are never converted.
    public var env: [String: String]
    public var allowEmptyVars: Bool
    public var shellInit: [String]

    public init(command: String, kind: String = "long_running", stop: String? = nil, status: String? = nil,
                autoStart: Bool = false, autoRestart: Bool = false, restartWhenChanged: [String] = [],
                env: [String: String] = [:], allowEmptyVars: Bool = false, shellInit: [String] = []) {
        self.command = command
        self.kind = kind
        self.stop = stop
        self.status = status
        self.autoStart = autoStart
        self.autoRestart = autoRestart
        self.restartWhenChanged = restartWhenChanged
        self.env = env
        self.allowEmptyVars = allowEmptyVars
        self.shellInit = shellInit
    }

    private enum CodingKeys: String, CodingKey {
        case command, kind, stop, status, autoStart, autoRestart, restartWhenChanged, env
        case allowEmptyVars, shellInit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decode(String.self, forKey: .command)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "long_running"
        stop = try c.decodeIfPresent(String.self, forKey: .stop)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? false
        autoRestart = try c.decodeIfPresent(Bool.self, forKey: .autoRestart) ?? false
        restartWhenChanged = try c.decodeIfPresent([String].self, forKey: .restartWhenChanged) ?? []
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        allowEmptyVars = try c.decodeIfPresent(Bool.self, forKey: .allowEmptyVars) ?? false
        shellInit = try c.decodeIfPresent([String].self, forKey: .shellInit) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(command, forKey: .command)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(stop, forKey: .stop)
        try c.encodeIfPresent(status, forKey: .status)
        if autoStart { try c.encode(true, forKey: .autoStart) }
        if autoRestart { try c.encode(true, forKey: .autoRestart) }
        if !restartWhenChanged.isEmpty { try c.encode(restartWhenChanged, forKey: .restartWhenChanged) }
        if !env.isEmpty { try c.encode(env, forKey: .env) }
        if allowEmptyVars { try c.encode(true, forKey: .allowEmptyVars) }
        if !shellInit.isEmpty { try c.encode(shellInit, forKey: .shellInit) }
    }
}

/// A test without its name. Lenient and sparse like `ProcessValue`.
public struct TestValue: Codable, Equatable, Sendable {
    public var command: String
    public var env: [String: String]
    public var allowEmptyVars: Bool
    public var shellInit: [String]

    public init(command: String, env: [String: String] = [:], allowEmptyVars: Bool = false,
                shellInit: [String] = []) {
        self.command = command
        self.env = env
        self.allowEmptyVars = allowEmptyVars
        self.shellInit = shellInit
    }

    private enum CodingKeys: String, CodingKey { case command, env, allowEmptyVars, shellInit }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decode(String.self, forKey: .command)
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        allowEmptyVars = try c.decodeIfPresent(Bool.self, forKey: .allowEmptyVars) ?? false
        shellInit = try c.decodeIfPresent([String].self, forKey: .shellInit) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(command, forKey: .command)
        if !env.isEmpty { try c.encode(env, forKey: .env) }
        if allowEmptyVars { try c.encode(true, forKey: .allowEmptyVars) }
        if !shellInit.isEmpty { try c.encode(shellInit, forKey: .shellInit) }
    }
}

/// A check without its name. Lenient and sparse like `ProcessValue`.
public struct CheckValue: Codable, Equatable, Sendable {
    public var command: String
    public var message: String
    public var watch: String?

    public init(command: String, message: String = "", watch: String? = nil) {
        self.command = command
        self.message = message
        self.watch = watch
    }

    private enum CodingKeys: String, CodingKey { case command, message, watch }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decode(String.self, forKey: .command)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        watch = try c.decodeIfPresent(String.self, forKey: .watch)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(command, forKey: .command)
        if !message.isEmpty { try c.encode(message, forKey: .message) }
        try c.encodeIfPresent(watch, forKey: .watch)
    }
}

// MARK: - Definitions

private enum DefinitionKeys: String, CodingKey { case name }

/// A definition as the `config` part lists it: `name` beside the value's keys, in one object.
public struct ProcessDefinition: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var value: ProcessValue
    public var id: String { name }

    public init(name: String, value: ProcessValue) {
        self.name = name
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        name = try decoder.container(keyedBy: DefinitionKeys.self).decode(String.self, forKey: .name)
        value = try ProcessValue(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DefinitionKeys.self)
        try c.encode(name, forKey: .name)
        try value.encode(to: encoder)
    }
}

public struct TestDefinition: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var value: TestValue
    public var id: String { name }

    public init(name: String, value: TestValue) {
        self.name = name
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        name = try decoder.container(keyedBy: DefinitionKeys.self).decode(String.self, forKey: .name)
        value = try TestValue(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DefinitionKeys.self)
        try c.encode(name, forKey: .name)
        try value.encode(to: encoder)
    }
}

public struct CheckDefinition: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var value: CheckValue
    public var id: String { name }

    public init(name: String, value: CheckValue) {
        self.name = name
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        name = try decoder.container(keyedBy: DefinitionKeys.self).decode(String.self, forKey: .name)
        value = try CheckValue(from: decoder)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DefinitionKeys.self)
        try c.encode(name, forKey: .name)
        try value.encode(to: encoder)
    }
}

/// An agent row as the page edits it. Not `AgentDefinition`: the server's core has that name.
public struct AgentRowDefinition: Codable, Equatable, Identifiable, Sendable {
    public var row: UUID
    public var slot: String
    /// The line the row runs, "claude" by default.
    public var type: String
    public var prefix: String
    public var fixedNaming: Bool
    public var id: UUID { row }

    public init(row: UUID, slot: String, type: String = "claude", prefix: String = "",
                fixedNaming: Bool = false) {
        self.row = row
        self.slot = slot
        self.type = type
        self.prefix = prefix
        self.fixedNaming = fixedNaming
    }
}

public struct TerminalRowDefinition: Codable, Equatable, Identifiable, Sendable {
    public var row: UUID
    public var slot: String
    public var id: UUID { row }

    public init(row: UUID, slot: String) {
        self.row = row
        self.slot = slot
    }
}

// MARK: - State

/// One workspace's entry of the `config` part. `workspace` is required, every other field
/// reads its default when absent, and every field but `error` is always written.
public struct WorkspaceConfigState: Codable, Equatable, Identifiable, Sendable {
    public var workspace: UUID
    /// The file exists.
    public var sync: Bool
    public var changed: Bool
    public var pending: [String]
    /// Why the file could not be read. Left out when nil.
    public var error: String?
    public var shellInit: [String]
    public var processes: [ProcessDefinition]
    public var tests: [TestDefinition]
    public var checks: [CheckDefinition]
    public var agents: [AgentRowDefinition]
    public var terminals: [TerminalRowDefinition]
    public var id: UUID { workspace }

    public init(workspace: UUID, sync: Bool = false, changed: Bool = false, pending: [String] = [],
                error: String? = nil, shellInit: [String] = [], processes: [ProcessDefinition] = [],
                tests: [TestDefinition] = [], checks: [CheckDefinition] = [],
                agents: [AgentRowDefinition] = [], terminals: [TerminalRowDefinition] = []) {
        self.workspace = workspace
        self.sync = sync
        self.changed = changed
        self.pending = pending
        self.error = error
        self.shellInit = shellInit
        self.processes = processes
        self.tests = tests
        self.checks = checks
        self.agents = agents
        self.terminals = terminals
    }

    private enum CodingKeys: String, CodingKey {
        case workspace, sync, changed, pending, error, shellInit, processes, tests, checks, agents, terminals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.decode(UUID.self, forKey: .workspace)
        sync = try c.decodeIfPresent(Bool.self, forKey: .sync) ?? false
        changed = try c.decodeIfPresent(Bool.self, forKey: .changed) ?? false
        pending = try c.decodeIfPresent([String].self, forKey: .pending) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error)
        shellInit = try c.decodeIfPresent([String].self, forKey: .shellInit) ?? []
        processes = try c.decodeIfPresent([ProcessDefinition].self, forKey: .processes) ?? []
        tests = try c.decodeIfPresent([TestDefinition].self, forKey: .tests) ?? []
        checks = try c.decodeIfPresent([CheckDefinition].self, forKey: .checks) ?? []
        agents = try c.decodeIfPresent([AgentRowDefinition].self, forKey: .agents) ?? []
        terminals = try c.decodeIfPresent([TerminalRowDefinition].self, forKey: .terminals) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workspace, forKey: .workspace)
        try c.encode(sync, forKey: .sync)
        try c.encode(changed, forKey: .changed)
        try c.encode(pending, forKey: .pending)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encode(shellInit, forKey: .shellInit)
        try c.encode(processes, forKey: .processes)
        try c.encode(tests, forKey: .tests)
        try c.encode(checks, forKey: .checks)
        try c.encode(agents, forKey: .agents)
        try c.encode(terminals, forKey: .terminals)
    }
}

// MARK: - Params

public enum ConfigRowKind: String, Codable, Sendable, CaseIterable { case agent, terminal }

/// The `value` of `config.item.set`, decoded as the kind the params name.
public enum ConfigItemValue: Equatable, Sendable {
    case process(ProcessValue)
    case test(TestValue)
    case check(CheckValue)

    public var kind: JobKind {
        switch self {
        case .process: .process
        case .test: .test
        case .check: .check
        }
    }
}

public struct ConfigApproveParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var commands: [String]

    public init(workspace: UUID, commands: [String]) {
        self.workspace = workspace
        self.commands = commands
    }
}

/// On the wire: `workspace`, `kind`, `name`, `original_name` (left out when nil), `value`.
/// `kind` is written from `value` and read first; an unknown kind, or a `value` without
/// `command`, fails to decode.
public struct ConfigItemSetParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var name: String
    public var originalName: String?
    public var value: ConfigItemValue

    public init(workspace: UUID, name: String, originalName: String? = nil, value: ConfigItemValue) {
        self.workspace = workspace
        self.name = name
        self.originalName = originalName
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case workspace, kind, name, originalName, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.decode(UUID.self, forKey: .workspace)
        name = try c.decode(String.self, forKey: .name)
        originalName = try c.decodeIfPresent(String.self, forKey: .originalName)
        switch try c.decode(JobKind.self, forKey: .kind) {
        case .process: value = .process(try c.decode(ProcessValue.self, forKey: .value))
        case .test: value = .test(try c.decode(TestValue.self, forKey: .value))
        case .check: value = .check(try c.decode(CheckValue.self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workspace, forKey: .workspace)
        try c.encode(value.kind, forKey: .kind)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(originalName, forKey: .originalName)
        switch value {
        case .process(let v): try c.encode(v, forKey: .value)
        case .test(let v): try c.encode(v, forKey: .value)
        case .check(let v): try c.encode(v, forKey: .value)
        }
    }
}

public struct ConfigRowAddParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var kind: ConfigRowKind
    public var slot: String
    public var type: String?
    public var prefix: String?
    public var fixedNaming: Bool?

    public init(workspace: UUID, kind: ConfigRowKind, slot: String, type: String? = nil,
                prefix: String? = nil, fixedNaming: Bool? = nil) {
        self.workspace = workspace
        self.kind = kind
        self.slot = slot
        self.type = type
        self.prefix = prefix
        self.fixedNaming = fixedNaming
    }
}

public struct ConfigRowUpdateParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var row: UUID
    public var slot: String
    public var type: String?
    public var prefix: String?
    public var fixedNaming: Bool?

    public init(workspace: UUID, row: UUID, slot: String, type: String? = nil, prefix: String? = nil,
                fixedNaming: Bool? = nil) {
        self.workspace = workspace
        self.row = row
        self.slot = slot
        self.type = type
        self.prefix = prefix
        self.fixedNaming = fixedNaming
    }
}

/// The params of `config.row.remove`.
public struct ConfigRowParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var row: UUID

    public init(workspace: UUID, row: UUID) {
        self.workspace = workspace
        self.row = row
    }
}

public struct ConfigRowMoveParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var row: UUID
    /// The row's index among the rows of its kind after the move.
    public var to: Int

    public init(workspace: UUID, row: UUID, to: Int) {
        self.workspace = workspace
        self.row = row
        self.to = to
    }
}

public struct ConfigShellInitParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var lines: [String]

    public init(workspace: UUID, lines: [String]) {
        self.workspace = workspace
        self.lines = lines
    }
}
