import Foundation
import Testing
@testable import WiettyShared

struct ControlEventTests {
    static let row = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static let rowText = "11111111-2222-3333-4444-555555555555"

    static let status = ProgramStatus(state: .blocked, kind: .permission, progress: 40,
                                      app: "claude", title: "Build", msg: "Allow rm?")

    static let all: [ControlEvent] = [
        .bell(terminal: row),
        .notification(terminal: row, title: "Done \"now\"", body: "line\nbreak / slash"),
        .programStatus(terminal: row, status: status),
        .programStatus(terminal: row, status: ProgramStatus(state: .idle)),
        .attentionCleared(terminal: row),
        .showTerminal(terminal: row),
    ]

    @Test func everyEventSurvivesTheTextFraming() throws {
        for event in Self.all {
            let message = try event.message()
            let back = try #require(ControlCodec.message(fromText: ControlCodec.text(for: message)))
            #expect(back == message)
            guard case let .event(name, value) = back else { Issue.record("not an event"); continue }
            #expect(ControlEvent(name: name, value: value) == event)
        }
    }

    @Test func everyEventSurvivesTheSocketFraming() throws {
        for event in Self.all {
            let message = try event.message()
            let frame = try ControlCodec.socketFrame(for: message)
            let back = try #require(ControlCodec.message(fromSocketPayload: Array(frame.dropFirst(5))))
            guard case let .event(name, value) = back else { Issue.record("not an event"); continue }
            #expect(ControlEvent(name: name, value: value) == event)
        }
    }

    @Test func theNamesAreTheProtocols() {
        #expect(ControlEventName.bell == "bell")
        #expect(ControlEventName.notification == "notification")
        #expect(ControlEventName.programStatus == "program_status")
        #expect(ControlEventName.attentionCleared == "attention_cleared")
        #expect(ControlEventName.showTerminal == "show_terminal")
        #expect(Self.all.map(\.name) == ["bell", "notification", "program_status", "program_status",
                                         "attention_cleared", "show_terminal"])
        #expect(Self.all.allSatisfy { $0.terminal == Self.row })
    }

    static func literal(_ name: String, _ value: String) -> ControlEvent? {
        ControlEvent(name: name, value: Data(value.utf8))
    }

    @Test func literalTextsDecode() {
        #expect(Self.literal("bell", #"{"terminal":"\#(Self.rowText)"}"#) == .bell(terminal: Self.row))
        #expect(Self.literal("notification", #"{"terminal":"\#(Self.rowText)","title":"T","body":"B"}"#)
                == .notification(terminal: Self.row, title: "T", body: "B"))
        #expect(Self.literal("program_status", #"""
            {"terminal":"\#(Self.rowText)","status":{"state":"blocked","kind":"auth","progress":5,"app":"a","title":"t","msg":"m"}}
            """#)
                == .programStatus(terminal: Self.row,
                                  status: ProgramStatus(state: .blocked, kind: .auth, progress: 5,
                                                        app: "a", title: "t", msg: "m")))
        #expect(Self.literal("program_status", #"{"terminal":"\#(Self.rowText)","status":{"state":"done"}}"#)
                == .programStatus(terminal: Self.row, status: ProgramStatus(state: .done)))
        #expect(Self.literal("attention_cleared", #"{"terminal":"\#(Self.rowText)"}"#)
                == .attentionCleared(terminal: Self.row))
        #expect(Self.literal("show_terminal", #"{"terminal":"\#(Self.rowText)"}"#)
                == .showTerminal(terminal: Self.row))
    }

    @Test func theWireTextOfAnEvent() throws {
        let text = ControlCodec.text(for: try ControlEvent.bell(terminal: Self.row).message())
        #expect(text == #"{"type":"event","name":"bell","value":{"terminal":"\#(Self.rowText)"}}"#)
    }

    @Test func aStatusWithNothingToSayLeavesItsOptionalsOut() throws {
        let message = try ControlEvent.programStatus(terminal: Self.row, status: ProgramStatus(state: .working)).message()
        guard case let .event(_, value) = message else { Issue.record("not an event"); return }
        #expect(String(decoding: value, as: UTF8.self)
                == #"{"status":{"state":"working"},"terminal":"\#(Self.rowText)"}"#)
    }

    @Test func anUnknownNameGivesNil() {
        #expect(Self.literal("later", #"{"terminal":"\#(Self.rowText)"}"#) == nil)
    }

    @Test func aValueWithAFieldMissingGivesNil() {
        #expect(Self.literal("bell", "{}") == nil)
        #expect(Self.literal("bell", #"{"terminal":"not a uuid"}"#) == nil)
        #expect(Self.literal("notification", #"{"terminal":"\#(Self.rowText)","title":"T"}"#) == nil)
        #expect(Self.literal("notification", #"{"terminal":"\#(Self.rowText)","body":"B"}"#) == nil)
        #expect(Self.literal("program_status", #"{"terminal":"\#(Self.rowText)"}"#) == nil)
        #expect(Self.literal("program_status", #"{"terminal":"\#(Self.rowText)","status":{"state":"paused"}}"#) == nil)
        #expect(Self.literal("program_status", #"{"terminal":"\#(Self.rowText)","status":{}}"#) == nil)
        #expect(Self.literal("attention_cleared", #"{"id":"\#(Self.rowText)"}"#) == nil)
        #expect(Self.literal("show_terminal", "[]") == nil)
    }
}
