import Foundation

// MARK: - The method and the part

extension ControlMethod {
    public static let noticeDismiss = "notice.dismiss"
}

extension ControlPart {
    /// A list of `ServerNotice`. Sent to sessions of the local socket only.
    public static let notices = "notices"
}

// MARK: - The `notices` part

/// A failure of the serving Mac that nobody waits for, shown until it is dismissed.
/// Both fields are required when decoding.
public struct ServerNotice: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var message: String

    public init(id: UUID, message: String) {
        self.id = id
        self.message = message
    }
}

/// The params of `notice.dismiss`.
public struct NoticeParams: Codable, Equatable, Sendable {
    public var notice: UUID

    public init(notice: UUID) {
        self.notice = notice
    }
}

extension TerminalRow {
    /// The row's terminal has ended: the serving Mac writes an empty `jobName` then. Not
    /// `exited`, which is also true for an agent that is back at its shell.
    public var ended: Bool { jobName == "" }
}
