import Foundation

// MARK: - The `jobs` part

/// What a definition of `wietty.json` is: a managed process, a test or a check.
public enum JobKind: String, Codable, Sendable, CaseIterable {
    case process, test, check
}

/// Where a job is in its run. A `JobRow` reads a state this version does not know as
/// `idle`; decoding a `JobState` on its own fails for one.
public enum JobState: String, Codable, Sendable {
    case idle, starting, running, stopping, finished, failed, orphaned
}

/// Names one definition of one workspace. It never carries a command.
public struct JobRef: Codable, Hashable, Sendable {
    public var workspace: UUID
    public var kind: JobKind
    public var name: String

    public init(workspace: UUID, kind: JobKind, name: String) {
        self.workspace = workspace
        self.kind = kind
        self.name = name
    }
}

/// One process, test or check of a workspace, as the `jobs` part lists it.
public struct JobRow: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var state: JobState
    /// Only with `.failed`. -1 for a launch that was blocked or refused.
    public var exitCode: Int?
    /// Processes only: `long_running`, `daemon` or `short_running`. A string, so a kind
    /// of a later server is still a row.
    public var kind: String?
    /// The number after the last line of the job's log.
    public var logEnd: Int
    /// Checks only, nil before a first run.
    public var actionNeeded: Bool?
    /// Checks only, with `actionNeeded`.
    public var message: String?
    /// Checks only, with `actionNeeded`.
    public var detail: String?

    public var id: String { name }

    public init(name: String, state: JobState, exitCode: Int? = nil, kind: String? = nil, logEnd: Int = 0,
                actionNeeded: Bool? = nil, message: String? = nil, detail: String? = nil) {
        self.name = name
        self.state = state
        self.exitCode = exitCode
        self.kind = kind
        self.logEnd = logEnd
        self.actionNeeded = actionNeeded
        self.message = message
        self.detail = detail
    }

    private enum CodingKeys: String, CodingKey {
        case name, state, exitCode, kind, logEnd, actionNeeded, message, detail
    }

    /// Written by hand for leniency: `name` and `state` are required, a `state` this
    /// version does not know is `idle`, an absent `logEnd` is 0 and an absent optional nil.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        state = JobState(rawValue: try container.decode(String.self, forKey: .state)) ?? .idle
        exitCode = try container.decodeIfPresent(Int.self, forKey: .exitCode)
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        logEnd = try container.decodeIfPresent(Int.self, forKey: .logEnd) ?? 0
        actionNeeded = try container.decodeIfPresent(Bool.self, forKey: .actionNeeded)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
    }
}

/// The jobs of one workspace. The `jobs` part is a list of these.
public struct JobWorkspace: Codable, Equatable, Identifiable, Sendable {
    public var workspace: UUID
    public var processes: [JobRow]
    public var tests: [JobRow]
    public var checks: [JobRow]

    public var id: UUID { workspace }

    public init(workspace: UUID, processes: [JobRow] = [], tests: [JobRow] = [], checks: [JobRow] = []) {
        self.workspace = workspace
        self.processes = processes
        self.tests = tests
        self.checks = checks
    }
}

/// The params of `job.run_all_tests`.
public struct WorkspaceJobsParams: Codable, Equatable, Sendable {
    public var workspace: UUID

    public init(workspace: UUID) { self.workspace = workspace }
}

/// The result of `job.run_all_tests`.
public struct RunAllTestsResult: Codable, Equatable, Sendable {
    public var started: Int

    public init(started: Int) { self.started = started }
}

/// The result of `log.subscribe`.
public struct LogSubscribeResult: Codable, Equatable, Sendable {
    public var subscription: Int

    public init(subscription: Int) { self.subscription = subscription }
}

/// The params of `log.unsubscribe`.
public struct LogUnsubscribeParams: Codable, Equatable, Sendable {
    public var subscription: Int

    public init(subscription: Int) { self.subscription = subscription }
}

/// The body of a `log` message. A client holds lines numbered from `first` on. On each
/// message it drops every line below `first`, then replaces every line from `from` on
/// with `lines` (`lines[0]` is line `from`).
public struct LogChunk: Equatable, Sendable {
    public var subscription: Int
    public var first: Int
    public var from: Int
    public var lines: [String]
    /// The job's definition is gone. Absent on the wire reads false, written only when true.
    public var gone: Bool

    public init(subscription: Int, first: Int, from: Int, lines: [String], gone: Bool = false) {
        self.subscription = subscription
        self.first = first
        self.from = from
        self.lines = lines
        self.gone = gone
    }
}
