import Foundation

/// The names of the `event` messages this version knows.
public enum ControlEventName {
    public static let bell = "bell"
    public static let notification = "notification"
    public static let programStatus = "program_status"
    public static let attentionCleared = "attention_cleared"
    public static let showTerminal = "show_terminal"
}

/// What a server tells every connection as it happens. `terminal` is always a row id.
public enum ControlEvent: Equatable, Sendable {
    case bell(terminal: UUID)
    case notification(terminal: UUID, title: String, body: String)
    case programStatus(terminal: UUID, status: ProgramStatus)
    case attentionCleared(terminal: UUID)
    /// Sent to connections on the local socket only.
    case showTerminal(terminal: UUID)

    public var terminal: UUID {
        switch self {
        case .bell(let terminal), .attentionCleared(let terminal), .showTerminal(let terminal):
            return terminal
        case .notification(let terminal, _, _), .programStatus(let terminal, _):
            return terminal
        }
    }

    public var name: String {
        switch self {
        case .bell: return ControlEventName.bell
        case .notification: return ControlEventName.notification
        case .programStatus: return ControlEventName.programStatus
        case .attentionCleared: return ControlEventName.attentionCleared
        case .showTerminal: return ControlEventName.showTerminal
        }
    }

    private struct Terminal: Codable { var terminal: UUID }
    private struct Notification: Codable { var terminal: UUID; var title: String; var body: String }
    private struct Status: Codable { var terminal: UUID; var status: ProgramStatus }

    /// The `event` message of this event, its value written with `ControlJSON`.
    public func message() throws -> ControlMessage {
        let value: Data
        switch self {
        case .bell(let terminal), .attentionCleared(let terminal), .showTerminal(let terminal):
            value = try ControlJSON.encode(Terminal(terminal: terminal))
        case let .notification(terminal, title, body):
            value = try ControlJSON.encode(Notification(terminal: terminal, title: title, body: body))
        case let .programStatus(terminal, status):
            value = try ControlJSON.encode(Status(terminal: terminal, status: status))
        }
        return .event(name: name, value: value)
    }

    /// Nil for a name this version does not know, or a value that does not decode.
    public init?(name: String, value: Data) {
        switch name {
        case ControlEventName.bell:
            guard let v = try? ControlJSON.decode(Terminal.self, from: value) else { return nil }
            self = .bell(terminal: v.terminal)
        case ControlEventName.attentionCleared:
            guard let v = try? ControlJSON.decode(Terminal.self, from: value) else { return nil }
            self = .attentionCleared(terminal: v.terminal)
        case ControlEventName.showTerminal:
            guard let v = try? ControlJSON.decode(Terminal.self, from: value) else { return nil }
            self = .showTerminal(terminal: v.terminal)
        case ControlEventName.notification:
            guard let v = try? ControlJSON.decode(Notification.self, from: value) else { return nil }
            self = .notification(terminal: v.terminal, title: v.title, body: v.body)
        case ControlEventName.programStatus:
            guard let v = try? ControlJSON.decode(Status.self, from: value) else { return nil }
            self = .programStatus(terminal: v.terminal, status: v.status)
        default:
            return nil
        }
    }
}
