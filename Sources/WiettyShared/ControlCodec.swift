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
/// text as it is, and the reader hands back the same bytes. It is the caller's to be
/// JSON: the writer does not check it. The reader finds where an embedded value begins
/// and ends, and of `params` and a result that they are objects. Whether the value is
/// sound all the way through is found by decoding it with `ControlJSON`, so a decode
/// that throws is how a broken one shows.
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

    // MARK: Reading

    /// Nil for a text that is no message: no JSON object, a `type` this version does
    /// not know, a known type with a field missing or of the wrong kind, a member named
    /// twice, or more than `ControlProtocol.maxMessageSize` bytes. A member the type
    /// does not have is ignored.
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
    /// that it can still be answered. Nil when the text is no JSON object, is no
    /// `request`, has no integer `id` or has two. The size is not looked at.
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
        case unknown

        private enum Key: String, CodingKey {
            case type, `protocol`, id, method, error, part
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
}

/// Where the value of each member of a JSON object stands in its bytes, so that an
/// embedded value can be handed on as the bytes it arrived as.
///
/// It finds where values begin and end and checks nothing else about them: whether the
/// text is JSON is `JSONDecoder`'s to say, and the codec asks it too. It reads bytes a
/// peer wrote, so every step is bounds checked, it never recurses, and anything it does
/// not expect makes the whole text no object (`init` returns nil). So does a member
/// named twice, and a name with an escape in it, because this reader and `JSONDecoder`
/// could then disagree about which member is which.
struct ControlMembers {
    private let bytes: [UInt8]
    private var ranges: [String: Range<Int>] = [:]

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
                let known = ranges.updateValue(index..<valueEnd, forKey: String(decoding: name, as: UTF8.self))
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

    func has(_ name: String) -> Bool { ranges[name] != nil }

    /// The bytes of the member's value, whatever kind of value it is.
    func value(_ name: String) -> Data? {
        ranges[name].map { Data(bytes[$0]) }
    }

    /// The bytes of the member's value when it is an object.
    func object(_ name: String) -> Data? {
        guard let range = ranges[name], bytes[range.lowerBound] == ControlCodec.openBrace else { return nil }
        return Data(bytes[range])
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

    /// The index after the closing quote of the string that opens at `start`.
    private func endOfString(from start: Int) -> Int? {
        var index = start + 1
        while let byte = at(index) {
            if byte == ControlCodec.quote { return index + 1 }
            index += byte == ControlCodec.backslash ? 2 : 1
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
