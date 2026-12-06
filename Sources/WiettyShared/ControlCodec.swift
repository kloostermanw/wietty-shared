import Foundation

public enum ControlFrameError: Error, Equatable, Sendable {
    /// The message's JSON is `size` bytes, which is above `ControlProtocol.maxMessageSize`.
    case messageTooLarge(size: Int)
}

/// Writes and reads the messages of the control channel, for both transports.
///
/// Over a WebSocket a message is the text of one frame. Over the Unix socket it is one
/// frame of the layout the terminal stream uses for its JSON messages: four bytes of
/// big endian length (the type byte plus the JSON), the type byte `0x01`, the JSON.
///
/// The JSON a message carries (`params`, a result, a state `value`) is put into the
/// text as it is, and the reader hands back the same bytes. The writer does not check
/// those bytes: they are the caller's to be JSON.
///
/// What the reader checks of a text before it calls it a message:
/// - That it is one JSON object, as far as `JSONDecoder` looks at a text when it scans
///   it: the brackets, the commas and colons, the literals. (It lets a comma before a
///   closing bracket pass inside a value.)
/// - Every string, at every depth and in every member: after a backslash only one of
///   `" \ / b f n r t`, or `u` and four hex digits, and no raw byte below 0x20.
/// - That no member of the object is named twice and no name has an escape in it.
/// - The fields of the message's type, and of `params` and a result that they are objects.
///
/// What it does not check:
/// - A number inside an embedded value. `01`, `1.` or `1e` pass, and are found by
///   whoever decodes the value with `ControlJSON`, when that decoder reads the member.
/// - What an escape stands for. Half a surrogate pair passes and is found the same way.
/// - A member no decoder reads, here or inside an embedded value, beyond its strings and
///   where it ends. Nothing ever looks at a number in it.
public enum ControlCodec {
    // MARK: Writing

    public static func text(for message: ControlMessage) -> String {
        String(decoding: json(for: message), as: UTF8.self)
    }

    /// Throws `ControlFrameError.messageTooLarge` for a message whose JSON is above
    /// `ControlProtocol.maxMessageSize`, which the reader on the other side would refuse.
    public static func socketFrame(for message: ControlMessage) throws -> [UInt8] {
        let payload = json(for: message)
        guard payload.count <= ControlProtocol.maxMessageSize else {
            throw ControlFrameError.messageTooLarge(size: payload.count)
        }
        let length = UInt32(payload.count + 1)
        return [UInt8(length >> 24), UInt8((length >> 16) & 0xFF),
                UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF), StreamCodec.jsonType] + payload
    }

    static func json(for message: ControlMessage) -> [UInt8] {
        switch message {
        case .hello(let version):
            return Array(#"{"type":"hello","protocol":\#(version)}"#.utf8)
        case let .request(id, method, params):
            return Array(#"{"type":"request","id":\#(id),"method":\#(quoted(method)),"params":"#.utf8)
                + params + [closeBrace]
        case let .response(id, .success(result)):
            return Array(#"{"type":"response","id":\#(id),"result":"#.utf8) + result + [closeBrace]
        case let .response(id, .failure(error)):
            let members = #"{"code":\#(quoted(error.code)),"message":\#(quoted(error.message))}"#
            return Array(#"{"type":"response","id":\#(id),"error":\#(members)}"#.utf8)
        case let .state(part, value):
            return Array(#"{"type":"state","part":\#(quoted(part)),"value":"#.utf8) + value + [closeBrace]
        case let .event(name, value):
            return Array(#"{"type":"event","name":\#(quoted(name)),"value":"#.utf8) + value + [closeBrace]
        case .log(let chunk):
            let lines = chunk.lines.map(quoted).joined(separator: ",")
            let gone = chunk.gone ? #","gone":true"# : ""
            return Array(#"{"type":"log","subscription":\#(chunk.subscription),"first":\#(chunk.first),"from":\#(chunk.from),"lines":[\#(lines)]\#(gone)}"#.utf8)
        }
    }

    /// A JSON string for `text`, quotes included. A slash is written as it is.
    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20:
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// The bytes `text` takes as a JSON string in a message this codec writes, quotes
    /// included. It equals `quoted(text).utf8.count` and builds no string.
    public static func jsonStringSize(_ text: String) -> Int {
        var size = 2
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"", "\\", "\n", "\r", "\t": size += 2
            case _ where scalar.value < 0x20: size += 6
            default: size += UTF8.width(scalar)
            }
        }
        return size
    }

    // MARK: Reading

    /// Nil for a text that is no message: no JSON object, a `type` this version does
    /// not know, a known type with a field missing or of the wrong kind, a member named
    /// twice, a string that is not sound, or more than `ControlProtocol.maxMessageSize`
    /// bytes. A member the type does not have is ignored. An integer field is read by
    /// its value, so `7.0` is 7, and one that does not fit an `Int` is a wrong kind.
    public static func message(fromText text: String) -> ControlMessage? {
        message(json: Array(text.utf8))
    }

    /// As `message(fromText:)`, for what follows the type byte of a socket frame.
    public static func message(fromSocketPayload payload: [UInt8]) -> ControlMessage? {
        // The text of a WebSocket frame is UTF-8 by the time it is a `String`. These
        // bytes are whatever the peer wrote.
        guard payload.count <= ControlProtocol.maxMessageSize,
              String(bytes: payload, encoding: .utf8) != nil else { return nil }
        return message(json: payload)
    }

    /// The id of a request, also of one `message(fromText:)` reads as no message, so
    /// that it can still be answered. Nil when the text is no JSON object by the checks
    /// of `message(fromText:)` (its strings and its members' names included), is no
    /// `request`, or has no integer `id`. The size is not looked at.
    public static func requestId(inText text: String) -> Int? {
        struct Head: Decodable {
            var type: String
            var id: Int
        }
        guard ControlMembers(Array(text.utf8)) != nil,
              let head = try? JSONDecoder().decode(Head.self, from: Data(text.utf8)),
              head.type == "request" else { return nil }
        return head.id
    }

    static func message(json bytes: [UInt8]) -> ControlMessage? {
        guard bytes.count <= ControlProtocol.maxMessageSize,
              let members = ControlMembers(bytes),
              let head = try? JSONDecoder().decode(Head.self, from: Data(bytes)) else { return nil }
        switch head {
        case .hello(let version):
            return .hello(protocolVersion: version)
        case let .request(id, method):
            guard members.has("params") else {
                return .request(id: id, method: method, params: ControlJSON.emptyObject)
            }
            guard let params = members.object("params") else { return nil }
            return .request(id: id, method: method, params: params)
        case let .response(id, error?):
            guard !members.has("result") else { return nil }
            return .response(id: id, outcome: .failure(error))
        case let .response(id, nil):
            guard let result = members.object("result") else { return nil }
            return .response(id: id, outcome: .success(result))
        case .state(let part):
            guard let value = members.value("value") else { return nil }
            return .state(part: part, value: value)
        case .event(let name):
            guard let value = members.object("value") else { return nil }
            return .event(name: name, value: value)
        case let .log(subscription, first, from, lines, gone):
            return .log(LogChunk(subscription: subscription, first: first, from: from, lines: lines, gone: gone))
        case .unknown:
            return nil
        }
    }

    /// The fields of a message that are not embedded JSON, read by `JSONDecoder` so
    /// that a number is a number and a string a string.
    private enum Head: Decodable {
        case hello(Int)
        case request(id: Int, method: String)
        case response(id: Int, error: ControlError?)
        case state(part: String)
        case event(name: String)
        case log(subscription: Int, first: Int, from: Int, lines: [String], gone: Bool)
        case unknown

        private enum Key: String, CodingKey {
            case type, `protocol`, id, method, error, part, name, subscription, first, from, lines, gone
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            switch try container.decode(String.self, forKey: .type) {
            case "hello":
                self = .hello(try container.decode(Int.self, forKey: .protocol))
            case "request":
                self = .request(id: try container.decode(Int.self, forKey: .id),
                                method: try container.decode(String.self, forKey: .method))
            case "response":
                // `contains` and not `decodeIfPresent`: an `error` that is `null` is a
                // mistyped field, not an absent one.
                self = .response(id: try container.decode(Int.self, forKey: .id),
                                 error: container.contains(.error)
                                    ? try container.decode(ControlError.self, forKey: .error) : nil)
            case "state":
                self = .state(part: try container.decode(String.self, forKey: .part))
            case "event":
                self = .event(name: try container.decode(String.self, forKey: .name))
            case "log":
                self = .log(subscription: try container.decode(Int.self, forKey: .subscription),
                            first: try container.decode(Int.self, forKey: .first),
                            from: try container.decode(Int.self, forKey: .from),
                            lines: try container.decode([String].self, forKey: .lines),
                            gone: try container.decodeIfPresent(Bool.self, forKey: .gone) ?? false)
            default:
                self = .unknown
            }
        }
    }

    fileprivate static let quote = UInt8(ascii: "\"")
    fileprivate static let backslash = UInt8(ascii: "\\")
    fileprivate static let openBrace = UInt8(ascii: "{")
    fileprivate static let closeBrace = UInt8(ascii: "}")
    fileprivate static let openBracket = UInt8(ascii: "[")
    fileprivate static let closeBracket = UInt8(ascii: "]")
    fileprivate static let colon = UInt8(ascii: ":")
    fileprivate static let comma = UInt8(ascii: ",")
    /// What may follow a backslash in a string, `u` aside.
    fileprivate static let simpleEscapes = Set(#""\/bfnrt"#.utf8)
    fileprivate static let unicodeEscape = UInt8(ascii: "u")
}

/// Where the value of each member of a JSON object stands in its bytes, so that an
/// embedded value can be handed on as the bytes it arrived as.
///
/// The codec reads the fields of a message with `JSONDecoder` and takes the embedded
/// values from here, so the two must agree about where every member begins and ends.
/// Three things keep them from disagreeing, and each makes the whole text no object
/// (`init` returns nil):
/// - A string that is not sound: an escape JSON does not have, or a raw byte below
///   0x20. A reader that takes a broken escape for two bytes and one that takes it for
///   six end such a string in different places. Checked for every string in the text.
/// - A member named twice. Names are compared by their bytes, so two that differ only in
///   how a letter is composed are two members.
/// - A name with an escape in it, which this reader would not recognise as the name it
///   spells.
///
/// Beyond that it finds where values begin and end and checks nothing about them. It
/// counts brackets without matching their kinds and takes a scalar to run up to the
/// next comma, closing bracket or whitespace: whether that is JSON is `JSONDecoder`'s to
/// say when it scans the text, and it does not look inside a number it is not asked
/// for. It reads bytes a peer wrote, so every step is bounds checked and it never recurses.
struct ControlMembers {
    private let bytes: [UInt8]
    private var ranges: [[UInt8]: Range<Int>] = [:]

    init?(_ bytes: [UInt8]) {
        self.bytes = bytes
        var index = skipWhitespace(from: 0)
        guard at(index) == ControlCodec.openBrace else { return nil }
        index = skipWhitespace(from: index + 1)
        if at(index) == ControlCodec.closeBrace {
            index += 1
        } else {
            while true {
                guard at(index) == ControlCodec.quote, let nameEnd = endOfString(from: index) else { return nil }
                let name = bytes[(index + 1)..<(nameEnd - 1)]
                guard !name.contains(ControlCodec.backslash) else { return nil }
                index = skipWhitespace(from: nameEnd)
                guard at(index) == ControlCodec.colon else { return nil }
                index = skipWhitespace(from: index + 1)
                guard let valueEnd = endOfValue(from: index) else { return nil }
                let known = ranges.updateValue(index..<valueEnd, forKey: Array(name))
                guard known == nil else { return nil }
                index = skipWhitespace(from: valueEnd)
                if at(index) == ControlCodec.comma {
                    index = skipWhitespace(from: index + 1)
                    continue
                }
                guard at(index) == ControlCodec.closeBrace else { return nil }
                index += 1
                break
            }
        }
        guard skipWhitespace(from: index) == bytes.count else { return nil }
    }

    func has(_ name: String) -> Bool { range(name) != nil }

    /// The bytes of the member's value, whatever kind of value it is.
    func value(_ name: String) -> Data? {
        range(name).map { Data(bytes[$0]) }
    }

    /// The bytes of the member's value when it is an object.
    func object(_ name: String) -> Data? {
        guard let range = range(name), bytes[range.lowerBound] == ControlCodec.openBrace else { return nil }
        return Data(bytes[range])
    }

    private func range(_ name: String) -> Range<Int>? {
        ranges[Array(name.utf8)]
    }

    private func at(_ index: Int) -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    private func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private func skipWhitespace(from start: Int) -> Int {
        var index = start
        while let byte = at(index), isWhitespace(byte) { index += 1 }
        return index
    }

    private func isHexDigit(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }

    /// The index after the closing quote of the string that opens at `start`. Nil for
    /// a string that does not end, has an escape JSON does not have, or holds a raw
    /// byte below 0x20.
    private func endOfString(from start: Int) -> Int? {
        var index = start + 1
        while let byte = at(index) {
            switch byte {
            case ControlCodec.quote:
                return index + 1
            case ControlCodec.backslash:
                guard let escape = at(index + 1) else { return nil }
                if ControlCodec.simpleEscapes.contains(escape) {
                    index += 2
                } else if escape == ControlCodec.unicodeEscape,
                          (2..<6).allSatisfy({ isHexDigit(at(index + $0)) }) {
                    index += 6
                } else {
                    return nil
                }
            case ..<0x20:
                return nil
            default:
                index += 1
            }
        }
        return nil
    }

    /// The index after the value that begins at `start`. Never empty.
    private func endOfValue(from start: Int) -> Int? {
        switch at(start) {
        case nil:
            return nil
        case ControlCodec.quote:
            return endOfString(from: start)
        case ControlCodec.openBrace, ControlCodec.openBracket:
            var depth = 0
            var index = start
            while let byte = at(index) {
                switch byte {
                case ControlCodec.quote:
                    guard let end = endOfString(from: index) else { return nil }
                    index = end
                    continue
                case ControlCodec.openBrace, ControlCodec.openBracket:
                    depth += 1
                case ControlCodec.closeBrace, ControlCodec.closeBracket:
                    depth -= 1
                    if depth == 0 { return index + 1 }
                default:
                    break
                }
                index += 1
            }
            return nil
        default:
            var index = start
            while let byte = at(index), !isWhitespace(byte), byte != ControlCodec.comma,
                  byte != ControlCodec.closeBrace, byte != ControlCodec.closeBracket {
                index += 1
            }
            return index > start ? index : nil
        }
    }
}
