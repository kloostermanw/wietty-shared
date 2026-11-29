import Foundation
import Testing
@testable import WiettyShared

struct ControlCodecTests {
    static func json(_ text: String) -> Data { Data(text.utf8) }

    static let all: [ControlMessage] = [
        .hello(protocolVersion: 1),
        .hello(protocolVersion: 0),
        .request(id: 7, method: "terminal.open",
                 params: json(#"{"kind":"claude","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)),
        .request(id: 0, method: "git.refresh", params: json("{}")),
        .request(id: -3, method: "a \"quoted\" \\ method\n", params: json(#"{"a":{"b":[1,2,{"c":null}]}}"#)),
        .response(id: 7, outcome: .success(json(#"{"session":"gt:abc","terminal":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#))),
        .response(id: 8, outcome: .success(json("{}"))),
        .response(id: 9, outcome: .failure(ControlError(code: "not-found", message: "No such terminal."))),
        .response(id: 10, outcome: .failure(ControlError(code: "failed", message: "Tab\t, \"quote\", /slash and \u{1F600}."))),
        .state(part: "workspaces", value: json("[]")),
        .state(part: "workspaces", value: json(#"[{"id":"x","name":"a } \" ] { [ b","terminals":[]}]"#)),
        .state(part: "later", value: json("null")),
        .state(part: "later", value: json("12.5")),
        .state(part: "later", value: json(#""a string""#)),
        .state(part: "later", value: json("true")),
    ]

    // MARK: Round trips

    @Test func everyMessageSurvivesTheTextFraming() {
        for message in Self.all {
            #expect(ControlCodec.message(fromText: ControlCodec.text(for: message)) == message)
        }
    }

    @Test func everyMessageSurvivesTheSocketFraming() throws {
        for message in Self.all {
            let frame = try ControlCodec.socketFrame(for: message)
            #expect(ControlCodec.message(fromSocketPayload: Array(frame.dropFirst(5))) == message)
        }
    }

    // MARK: Shapes

    @Test func theShapesAreTheOnesOfTheProtocol() {
        #expect(ControlCodec.text(for: .hello(protocolVersion: 1)) == #"{"type":"hello","protocol":1}"#)
        #expect(ControlCodec.text(for: .request(id: 7, method: "terminal.open", params: Self.json(#"{"kind":"claude"}"#)))
                == #"{"type":"request","id":7,"method":"terminal.open","params":{"kind":"claude"}}"#)
        #expect(ControlCodec.text(for: .response(id: 7, outcome: .success(Self.json(#"{"session":"gt:abc"}"#))))
                == #"{"type":"response","id":7,"result":{"session":"gt:abc"}}"#)
        #expect(ControlCodec.text(for: .response(id: 7, outcome: .failure(ControlError(code: "not-found", message: "No such row."))))
                == #"{"type":"response","id":7,"error":{"code":"not-found","message":"No such row."}}"#)
        #expect(ControlCodec.text(for: .state(part: "workspaces", value: Self.json(#"[{"id":1}]"#)))
                == #"{"type":"state","part":"workspaces","value":[{"id":1}]}"#)
    }

    @Test func aRequestWithoutParamsStillSendsAnEmptyObject() {
        #expect(ControlCodec.text(for: .request(id: 1, method: "git.refresh", params: Self.json("{}")))
                == #"{"type":"request","id":1,"method":"git.refresh","params":{}}"#)
    }

    @Test func stringsAreEscapedSoTheTextStaysJSON() throws {
        let message = ControlMessage.response(
            id: 1, outcome: .failure(ControlError(code: "failed", message: "a \"b\" \\ c\n\u{01}/d")))
        let text = ControlCodec.text(for: message)
        #expect(text == #"{"type":"response","id":1,"error":{"code":"failed","message":"a \"b\" \\ c\n\u0001/d"}}"#)
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        #expect((object?["error"] as? [String: Any])?["message"] as? String == "a \"b\" \\ c\n\u{01}/d")
    }

    /// The embedded JSON is JSON in the message, not a string and not base64: any
    /// JSON reader sees the object itself.
    @Test func theEmbeddedValueIsJSONToAnyReader() throws {
        let text = ControlCodec.text(for: .state(part: "workspaces", value: Self.json(#"[{"name":"a"}]"#)))
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        let value = object?["value"] as? [[String: Any]]
        #expect(value?.first?["name"] as? String == "a")
    }

    // MARK: Decoding

    @Test func aRequestWithNoParamsReadsAsAnEmptyObject() {
        #expect(ControlCodec.message(fromText: #"{"type":"request","id":4,"method":"git.refresh"}"#)
                == .request(id: 4, method: "git.refresh", params: Self.json("{}")))
    }

    /// The bytes of an embedded value come back as they were sent, whitespace inside
    /// them included and whitespace around them left out.
    @Test func theEmbeddedBytesComeBackAsTheyWereSent() {
        let text = """
         { "params" :  { "a" : "} \\" { ]" , "b" : [ 1 , { } ] }  ,
           "method" : "m" , "id" : 7 , "type" : "request" }\u{20}
        """
        #expect(ControlCodec.message(fromText: text)
                == .request(id: 7, method: "m", params: Self.json(#"{ "a" : "} \" { ]" , "b" : [ 1 , { } ] }"#)))
    }

    @Test func aBackslashBeforeAClosingQuoteDoesNotEndTheScanEarly() {
        let text = #"{"type":"state","part":"p","value":{"a":"x\\","b":"\\\"}"}}"#
        #expect(ControlCodec.message(fromText: text)
                == .state(part: "p", value: Self.json(#"{"a":"x\\","b":"\\\"}"}"#)))
    }

    @Test func aScalarValueEndsAtTheNextMember() {
        #expect(ControlCodec.message(fromText: #"{"type":"state","value":-1.5e3,"part":"p"}"#)
                == .state(part: "p", value: Self.json("-1.5e3")))
        #expect(ControlCodec.message(fromText: #"{"type":"state","part":"p","value":false}"#)
                == .state(part: "p", value: Self.json("false")))
    }

    @Test func aFieldTheReceiverDoesNotKnowIsIgnored() {
        #expect(ControlCodec.message(fromText: #"{"type":"hello","protocol":1,"later":{"a":[1]}}"#)
                == .hello(protocolVersion: 1))
        #expect(ControlCodec.message(fromText: #"{"type":"state","part":"p","value":[],"id":"not a number"}"#)
                == .state(part: "p", value: Self.json("[]")))
    }

    static let malformed: [String] = [
        "",
        "not json",
        "[]",
        #""hello""#,
        "{}",
        #"{"protocol":1}"#,                                             // no type
        #"{"type":7,"protocol":1}"#,                                    // type is no string
        #"{"type":"event","name":"bell"}"#,                             // a type of a later step
        #"{"type":"hello"}"#,
        #"{"type":"hello","protocol":"1"}"#,
        #"{"type":"hello","protocol":true}"#,
        #"{"type":"hello","protocol":1.5}"#,
        #"{"type":"hello","protocol":null}"#,
        #"{"type":"hello","protocol":1} trailing"#,
        #"{"type":"hello","protocol":1"#,                               // cut off
        #"{"type":"request","method":"m"}"#,                            // no id
        #"{"type":"request","id":"7","method":"m"}"#,
        #"{"type":"request","id":7.5,"method":"m"}"#,
        #"{"type":"request","id":true,"method":"m"}"#,
        #"{"type":"request","id":7}"#,                                  // no method
        #"{"type":"request","id":7,"method":9}"#,
        #"{"type":"request","id":7,"method":"m","params":[1]}"#,
        #"{"type":"request","id":7,"method":"m","params":"{}"}"#,
        #"{"type":"request","id":7,"method":"m","params":3}"#,
        #"{"type":"request","id":7,"method":"m","params":null}"#,
        #"{"type":"request","id":7,"method":"m","params":{},"params":{}}"#,
        #"{"type":"response","id":7}"#,                                 // neither result nor error
        #"{"type":"response","result":{}}"#,                            // no id
        #"{"type":"response","id":"7","result":{}}"#,
        #"{"type":"response","id":7,"result":[]}"#,
        #"{"type":"response","id":7,"result":"ok"}"#,
        #"{"type":"response","id":7,"result":null}"#,
        #"{"type":"response","id":7,"result":{},"error":{"code":"failed","message":"m"}}"#,
        #"{"type":"response","id":7,"error":{"message":"m"}}"#,
        #"{"type":"response","id":7,"error":{"code":"failed"}}"#,
        #"{"type":"response","id":7,"error":{"code":1,"message":"m"}}"#,
        #"{"type":"response","id":7,"error":"failed"}"#,
        #"{"type":"response","id":7,"error":null}"#,
        #"{"type":"state","value":[]}"#,                                // no part
        #"{"type":"state","part":3,"value":[]}"#,
        #"{"type":"state","part":"workspaces"}"#,                       // no value
        #"{"type":"state","part":"workspaces","value":[],"value":[]}"#,
        #"{"type":"state","part":"p","value":}"#,
        #"{"type":"state","part":"p","value":[}"#,
        #"{"type":"state","part":"p","value":[1,2"#,
        #"{"type":"state","part":"p","value":"abc}"#,                   // a string that never ends
        #"{"type":"state","part":"p","value":"abc\"#,                   // cut off inside an escape
        #"{"type":"hello","protocol":1,}"#,
        #"{"type":"hello","type":"hello","protocol":1}"#,               // a member named twice
        #"{"t\u0079pe":"hello","protocol":1}"#,                         // a name with an escape in it
        #"{"type":"request","id":7,"method":"m","par\u0061ms":[1]}"#,
        "\u{FEFF}" + #"{"type":"hello","protocol":1}"#,                 // a byte order mark
    ]

    @Test(arguments: malformed)
    func aMalformedMessageIsNoMessage(text: String) {
        #expect(ControlCodec.message(fromText: text) == nil)
        #expect(ControlCodec.message(fromSocketPayload: Array(text.utf8)) == nil)
    }

    @Test func bytesThatAreNoTextAreNoMessage() {
        #expect(ControlCodec.message(fromSocketPayload: []) == nil)
        #expect(ControlCodec.message(fromSocketPayload: [0xC3, 0x28]) == nil)
        let hello = Array(#"{"type":"state","part":"p","value":""#.utf8) + [0xFF, 0xFE] + Array(#""}"#.utf8)
        // Whatever this reads as, it must not trap. A value that is no UTF-8 is no message.
        #expect(ControlCodec.message(fromSocketPayload: hello) == nil)
    }

    /// The reader never recurses, so nesting a peer chose cannot exhaust the stack.
    @Test func nestingDeeperThanAnyReaderAllowsIsNoMessageAndNoTrap() {
        let depth = 100_000
        let text = #"{"type":"state","part":"p","value":"# + String(repeating: "[", count: depth)
            + String(repeating: "]", count: depth) + "}"
        #expect(ControlCodec.message(fromText: text) == nil)
    }

    /// The codec finds where an embedded value begins and ends. Whether the value is
    /// sound all the way through is for whoever decodes it: one with a broken escape or
    /// a broken number is refused here or there, and is never read as something.
    @Test(arguments: [#"{"terminal":"\q"}"#, #"{"terminal":01}"#])
    func aBrokenEmbeddedValueIsRefusedHereOrByItsDecoder(params: String) {
        let text = #"{"type":"request","id":7,"method":"terminal.stop","params":"# + params + "}"
        switch ControlCodec.message(fromText: text) {
        case nil:
            break
        case .request(let id, _, let embedded):
            #expect(id == 7)
            #expect(embedded == Self.json(params))
            #expect(throws: (any Error).self) { _ = try ControlJSON.decode(TerminalParams.self, from: embedded) }
        default:
            Issue.record("a request must not come back as another message")
        }
    }

    // MARK: The id of a broken request

    @Test func theIdOfARequestThatDoesNotDecodeIsStillFound() {
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":7}"#) == 7)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":12,"method":"m","params":[1]}"#) == 12)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":3,"method":9,"params":null}"#) == 3)
        #expect(ControlCodec.requestId(inText: #"{"id":-4,"type":"request"}"#) == -4)
    }

    @Test func theIdOfASoundRequestIsFoundToo() {
        #expect(ControlCodec.requestId(inText: ControlCodec.text(for: .request(id: 5, method: "m", params: Self.json("{}")))) == 5)
    }

    @Test func thereIsNoIdWhereThereIsNoRequestWithAnIntegerId() {
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":"7"}"#) == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":7.5}"#) == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":true}"#) == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":null}"#) == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"request"}"#) == nil)
        #expect(ControlCodec.requestId(inText: "not json") == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":7"#) == nil)
        #expect(ControlCodec.requestId(inText: "[7]") == nil)
        #expect(ControlCodec.requestId(inText: "") == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"request","id":1,"id":2}"#) == nil)
    }

    /// Only a request is answered. A message of a type this receiver does not know is
    /// ignored, also when it carries an id.
    @Test func aMessageThatIsNoRequestHasNoRequestId() {
        #expect(ControlCodec.requestId(inText: #"{"type":"event","id":7}"#) == nil)
        #expect(ControlCodec.requestId(inText: #"{"type":"response","id":7}"#) == nil)
        #expect(ControlCodec.requestId(inText: #"{"id":7}"#) == nil)
    }

    // MARK: The socket frame and the size limit

    @Test func aSocketFrameIsLengthThenTheJSONTypeByteThenTheText() throws {
        let message = ControlMessage.hello(protocolVersion: 1)
        let text = Array(ControlCodec.text(for: message).utf8)
        #expect(text.count == 29)
        #expect(try ControlCodec.socketFrame(for: message) == [0, 0, 0, 30, 0x01] + text)
    }

    /// The header is the one the terminal stream writes for its JSON messages: the
    /// length counts the type byte and the payload, and the type byte is the same.
    @Test func theHeaderIsTheOneTheStreamWritesForJSON() throws {
        let stream = StreamCodec.socketFrame(for: .ended)
        let control = try ControlCodec.socketFrame(for: .state(part: "workspaces", value: Self.json("[]")))
        #expect(control[4] == stream[4])
        #expect(control[4] == StreamCodec.jsonType)
        for frame in [stream, control] {
            let length = Int(frame[0]) << 24 | Int(frame[1]) << 16 | Int(frame[2]) << 8 | Int(frame[3])
            #expect(length == frame.count - 4)
        }
    }

    /// A state message whose text is exactly `size` bytes of UTF-8.
    static func state(ofSize size: Int) -> ControlMessage {
        let empty = ControlCodec.text(for: .state(part: "p", value: json(#""""#))).utf8.count
        let value = "\"" + String(repeating: "a", count: size - empty) + "\""
        return .state(part: "p", value: json(value))
    }

    @Test func aMessageOfExactlyTheLimitIsFramed() throws {
        let message = Self.state(ofSize: ControlProtocol.maxMessageSize)
        #expect(ControlCodec.text(for: message).utf8.count == ControlProtocol.maxMessageSize)
        let frame = try ControlCodec.socketFrame(for: message)
        #expect(frame.count == ControlProtocol.maxMessageSize + 5)
        #expect(Array(frame.prefix(5)) == [0x00, 0x40, 0x00, 0x01, 0x01])
        #expect(ControlCodec.message(fromSocketPayload: Array(frame.dropFirst(5))) == message)
    }

    @Test func aMessageAboveTheLimitIsNotFramed() {
        let size = ControlProtocol.maxMessageSize + 1
        let message = Self.state(ofSize: size)
        #expect(throws: ControlFrameError.messageTooLarge(size: size)) {
            _ = try ControlCodec.socketFrame(for: message)
        }
    }

    @Test func aMessageAboveTheLimitIsNotReadAndItsRequestIdStillIs() {
        let padding = String(repeating: "a", count: ControlProtocol.maxMessageSize)
        let text = #"{"type":"request","id":41,"method":"m","params":{"padding":""# + padding + #""}}"#
        #expect(ControlCodec.message(fromText: text) == nil)
        #expect(ControlCodec.message(fromSocketPayload: Array(text.utf8)) == nil)
        #expect(ControlCodec.requestId(inText: text) == 41)
    }

    @Test func theProtocolNumbers() {
        #expect(ControlProtocol.version == 1)
        #expect(ControlProtocol.maxMessageSize == 4_194_304)
    }
}
