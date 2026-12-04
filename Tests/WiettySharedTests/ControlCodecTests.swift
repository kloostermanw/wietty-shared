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
        .event(name: "bell", value: json(#"{"terminal":"11111111-2222-3333-4444-555555555555"}"#)),
        .event(name: "later", value: json("{}")),
        .log(LogChunk(subscription: 1, first: 0, from: 0, lines: ["one", "two"])),
        .log(LogChunk(subscription: 2, first: 10, from: 12, lines: ["a \"q\" \\ \t \u{1}", "\u{1F600} é"], gone: true)),
        .log(LogChunk(subscription: 3, first: 0, from: 0, lines: [])),
        .log(LogChunk(subscription: 4, first: 0, from: 0, lines: [String(repeating: "\"", count: 8192)])),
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
    /// them included and whitespace around them left out. All four kinds of JSON
    /// whitespace stand between the tokens here: space, tab, line feed, carriage return.
    @Test func theEmbeddedBytesComeBackAsTheyWereSent() {
        let params = "{ \"a\" :\t\"} \\\" { ]\" ,\r\"b\" : [ 1 ,\n{ } ]\t}"
        let text = "\t{\r\n \"params\"\t:\r" + params + "\t,\r\"method\"\t:\t\"m\" ,\n"
            + "\"id\"\r:\r7\t, \"type\" : \"request\"\t}\r\n "
        #expect(ControlCodec.message(fromText: text) == .request(id: 7, method: "m", params: Self.json(params)))
    }

    @Test func aScalarValueEndsAtAnyWhitespace() {
        for space in [" ", "\t", "\n", "\r"] {
            let text = #"{"type":"state","part":"p","value":true"# + space + "}"
            #expect(ControlCodec.message(fromText: text) == .state(part: "p", value: Self.json("true")))
        }
    }

    /// Every escape JSON has, in an embedded value, comes back as the bytes it was.
    @Test func everyEscapeOfJSONPassesAsItIs() {
        let value = #"{"a":"\" \\ \/ \b \f \n \r \t \u00e9 \uABCD \uabcd \uD83D\uDE00","b\n":"\u0000"}"#
        #expect(ControlCodec.message(fromText: #"{"type":"state","part":"p","value":"# + value + "}")
                == .state(part: "p", value: Self.json(value)))
    }

    /// Names are told apart by their bytes. Two that a `String` calls equal, one with
    /// the letter composed and one with a combining accent, are two members.
    @Test func namesThatDifferOnlyInHowTheyAreComposedAreTwoMembers() {
        let composed = "\u{E9}", combining = "e\u{301}"
        #expect(composed == combining)
        #expect(Array(composed.utf8) != Array(combining.utf8))
        let text = "{\"type\":\"hello\",\"protocol\":1,\"\(composed)\":1,\"\(combining)\":2}"
        #expect(ControlCodec.message(fromText: text) == .hello(protocolVersion: 1))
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
        #"{"type":"response","id":1,"result":{},"error":null}"#,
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
        // A string with a broken escape, which one reader could end elsewhere than
        // another. In the first, a reader that skips four bytes after `\u` sees `params`
        // and one that skips a byte does not. In the second the same hides `result`.
        #"{"type":"request","id":1,"method":"m","a":["\u000\"],"params":{"k":1},"z":"],",":1":2}"#,
        #"{"type":"response","id":1,"error":{"code":"c","message":"m"},"a":["\u000\"],"result":{},"z":"],",":1":2}"#,
        #"{"type":"state","part":"p","value":"\q"}"#,
        #"{"type":"state","part":"p","value":"\u12G4"}"#,
        #"{"type":"state","part":"p","value":"\u12"}"#,
        #"{"type":"state","part":"p","value":[{"deep":["\x41"]}]}"#,
        #"{"type":"hello","protocol":1,"later":"\q"}"#,                  // in a member nobody reads
        #"{"type":"hello","protocol":1,"la\qter":1}"#,
        #"{"type":"state","part":"p","value":"a"# + "\n" + #"b"}"#,      // a raw line feed in a string
        #"{"type":"state","part":"p","value":"a"# + "\u{0}" + #"b"}"#,   // a raw NUL
        #"{"type":"state","part":"p","value":"a"# + "\t" + #"b"}"#,      // a raw tab
        #"{"type":"state","part":"p","value":{"a"# + "\u{1F}" + #"b":1}}"#,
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

    /// A string is checked wherever it stands, so a broken escape inside an embedded
    /// value is no message. It has no request id either: where a string ends is then
    /// not certain, so neither is which member is the id.
    @Test func aBrokenEscapeInAnEmbeddedValueIsNoMessageAndHasNoId() {
        let text = #"{"type":"request","id":7,"method":"terminal.stop","params":{"terminal":"\q"}}"#
        #expect(ControlCodec.message(fromText: text) == nil)
        #expect(ControlCodec.message(fromSocketPayload: Array(text.utf8)) == nil)
        #expect(ControlCodec.requestId(inText: text) == nil)
    }

    /// A number is not checked. One that is no JSON, in a member the decoder of the
    /// value never reads, passes the codec and that decoder both.
    @Test func aBrokenNumberNobodyReadsPassesTheCodecAndTheDecoder() throws {
        let params = #"{"terminal":"11111111-2222-3333-4444-555555555555","x":01}"#
        let text = #"{"type":"request","id":7,"method":"terminal.stop","params":"# + params + "}"
        #expect(ControlCodec.message(fromText: text)
                == .request(id: 7, method: "terminal.stop", params: Self.json(params)))
        #expect(try ControlJSON.decode(TerminalParams.self, from: Self.json(params))
                == TerminalParams(terminal: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!))
    }

    /// One the decoder does read passes the codec and is refused by the decoder.
    @Test(arguments: ["01", "1.", "1e", "-"])
    func aBrokenNumberIsFoundByTheDecoderThatReadsIt(number: String) {
        struct Count: Decodable { var count: Int }
        let value = #"{"count":"# + number + "}"
        #expect(ControlCodec.message(fromText: #"{"type":"state","part":"p","value":"# + value + "}")
                == .state(part: "p", value: Self.json(value)))
        #expect(throws: DecodingError.self) { _ = try ControlJSON.decode(Count.self, from: Self.json(value)) }
    }

    /// What an escape stands for is not looked at either: half a surrogate pair passes
    /// the codec, and whoever decodes the string refuses it.
    @Test func halfASurrogatePairPassesTheCodecAndNotTheDecoder() {
        let value = #"{"session":"\ud800"}"#
        #expect(ControlCodec.message(fromText: #"{"type":"state","part":"p","value":"# + value + "}")
                == .state(part: "p", value: Self.json(value)))
        #expect(throws: DecodingError.self) { _ = try ControlJSON.decode(SessionResult.self, from: Self.json(value)) }
    }

    // MARK: Integer fields

    static func request(id literal: String) -> String {
        #"{"type":"request","id":"# + literal + #","method":"m"}"#
    }

    /// An id is an integer by its value, not by how it is spelled, and it is an `Int`.
    @Test(arguments: [("7.0", 7), ("1e2", 100), ("-0", 0), ("-0.0", 0), ("-5", -5),
                      ("9223372036854775807", Int.max), ("-9223372036854775808", Int.min)])
    func anIdIsReadByItsValue(literal: String, id: Int) {
        let text = Self.request(id: literal)
        #expect(ControlCodec.message(fromText: text) == .request(id: id, method: "m", params: Self.json("{}")))
        #expect(ControlCodec.requestId(inText: text) == id)
    }

    @Test(arguments: ["9223372036854775808", "-9223372036854775809", "7.5", "1e400", "1e-2"])
    func anIdThatIsNoIntIsNoMessageAndNoId(literal: String) {
        let text = Self.request(id: literal)
        #expect(ControlCodec.message(fromText: text) == nil)
        #expect(ControlCodec.requestId(inText: text) == nil)
    }

    @Test func theLargestAndSmallestIdSurviveTheRoundTrip() {
        for id in [Int.max, Int.min] {
            let message = ControlMessage.request(id: id, method: "m", params: Self.json("{}"))
            #expect(ControlCodec.message(fromText: ControlCodec.text(for: message)) == message)
        }
    }

    @Test func aProtocolVersionIsReadByItsValue() {
        #expect(ControlCodec.message(fromText: #"{"type":"hello","protocol":1.0}"#) == .hello(protocolVersion: 1))
        #expect(ControlCodec.message(fromText: #"{"type":"hello","protocol":2e0}"#) == .hello(protocolVersion: 2))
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

    // MARK: The event message

    @Test func theEventShape() {
        let message = ControlMessage.event(name: "bell", value: Self.json(#"{"terminal":"x"}"#))
        #expect(ControlCodec.text(for: message) == #"{"type":"event","name":"bell","value":{"terminal":"x"}}"#)
        #expect(ControlCodec.message(fromText: #"{"type":"event","name":"bell","value":{"terminal":"x"}}"#) == message)
    }

    @Test func anEventWhoseValueIsNoObjectIsNoMessage() {
        #expect(ControlCodec.message(fromText: #"{"type":"event","name":"bell","value":7}"#) == nil)
        #expect(ControlCodec.message(fromText: #"{"type":"event","name":"bell","value":[]}"#) == nil)
        #expect(ControlCodec.message(fromText: #"{"type":"event","name":"bell"}"#) == nil)
        #expect(ControlCodec.message(fromText: #"{"type":"event","value":{}}"#) == nil)
        #expect(ControlCodec.message(fromText: #"{"type":"event","name":3,"value":{}}"#) == nil)
    }

    // MARK: The log message

    @Test func aLogMessageIsWrittenAsTheSpecSays() {
        let plain = ControlMessage.log(LogChunk(subscription: 1, first: 2, from: 3, lines: ["a", "b\n"]))
        #expect(ControlCodec.text(for: plain) == #"{"type":"log","subscription":1,"first":2,"from":3,"lines":["a","b\n"]}"#)
        let gone = ControlMessage.log(LogChunk(subscription: 1, first: 2, from: 3, lines: [], gone: true))
        #expect(ControlCodec.text(for: gone) == #"{"type":"log","subscription":1,"first":2,"from":3,"lines":[],"gone":true}"#)
    }

    @Test func goneAbsentReadsFalseAndAnUnknownMemberIsIgnored() {
        let text = #"{"type":"log","subscription":1,"first":0,"from":0,"lines":["x"],"later":{"a":1}}"#
        #expect(ControlCodec.message(fromText: text) == .log(LogChunk(subscription: 1, first: 0, from: 0, lines: ["x"])))
    }

    @Test(arguments: [
        #"{"type":"log","subscription":1,"first":0,"lines":[]}"#,
        #"{"type":"log","subscription":1,"from":0,"lines":[]}"#,
        #"{"type":"log","first":0,"from":0,"lines":[]}"#,
        #"{"type":"log","subscription":1,"first":0,"from":0}"#,
        #"{"type":"log","subscription":"1","first":0,"from":0,"lines":[]}"#,
        #"{"type":"log","subscription":1,"first":0,"from":0,"lines":"x"}"#,
        #"{"type":"log","subscription":1,"first":0,"from":0,"lines":[1]}"#,
        #"{"type":"log","subscription":1,"first":0,"from":0,"lines":[],"gone":"yes"}"#,
    ])
    func aLogMessageWithAFieldMissingOrOfTheWrongKindIsNoMessage(text: String) {
        #expect(ControlCodec.message(fromText: text) == nil)
    }

    @Test func aMessageOfATypeNobodyKnowsStillReadsAsNil() {
        #expect(ControlCodec.message(fromText: #"{"type":"telemetry","subscription":1}"#) == nil)
    }

    @Test func aLineOfEveryEscapeSurvivesBothFramings() throws {
        let lines = ["q\"b\\s/", "ctl \u{0}\u{1F}\u{7F}", "emoji \u{1F600}\u{1F468}\u{200D}\u{1F469}", "tab\tnl\ncr\r"]
        let message = ControlMessage.log(LogChunk(subscription: 9, first: 1, from: 1, lines: lines))
        #expect(ControlCodec.message(fromText: ControlCodec.text(for: message)) == message)
        let frame = try ControlCodec.socketFrame(for: message)
        #expect(ControlCodec.message(fromSocketPayload: Array(frame.dropFirst(5))) == message)
    }

    // MARK: jsonStringSize

    @Test(arguments: [
        "", "plain text", "a \"quote\"", "back\\slash", "tab\tnl\ncr\r", "\u{0}\u{1}\u{1F}\u{20}",
        "\u{7F}", "caf\u{E9}", "\u{20AC}", "\u{1F600}", "mixed \u{1F600} \"\\ \u{1} \u{E9}",
        "/slash/",
    ])
    func jsonStringSizeIsTheBytesOfTheQuotedString(text: String) {
        #expect(ControlCodec.jsonStringSize(text) == ControlCodec.quoted(text).utf8.count)
    }

    @Test func jsonStringSizeHoldsForEveryScalarBelowTheSurrogates() {
        for value in UInt32(0)..<0x800 {
            let text = String(Unicode.Scalar(value)!)
            #expect(ControlCodec.jsonStringSize(text) == ControlCodec.quoted(text).utf8.count)
        }
    }
}
