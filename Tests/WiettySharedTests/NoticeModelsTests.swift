import Foundation
import Testing
@testable import WiettyShared

struct NoticeModelsTests {
    static let id = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    static let literal = #"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","message":"Could not save settings: x"}]"#

    @Test func theLiteralDecodesAndEncodesBackToTheSameBytes() throws {
        let value = try ControlJSON.decode([ServerNotice].self, from: Data(Self.literal.utf8))
        #expect(value == [ServerNotice(id: Self.id, message: "Could not save settings: x")])
        #expect(String(decoding: try ControlJSON.encode(value), as: UTF8.self) == Self.literal)
    }

    @Test func anEmptyListDecodesToAnEmptyList() throws {
        #expect(try ControlJSON.decode([ServerNotice].self, from: Data("[]".utf8)).isEmpty)
    }

    @Test func aNoticeWithoutAMessageFailsThePart() {
        let text = #"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}]"#
        #expect(throws: (any Error).self) { try ControlJSON.decode([ServerNotice].self, from: Data(text.utf8)) }
    }

    @Test func theNamesAreTheWireStrings() {
        #expect(ControlPart.notices == "notices")
        #expect(ControlMethod.noticeDismiss == "notice.dismiss")
    }

    @Test func noticeParamsUseTheirWireName() throws {
        let text = String(decoding: try ControlJSON.encode(NoticeParams(notice: Self.id)), as: UTF8.self)
        #expect(text == #"{"notice":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        #expect(try ControlJSON.decode(NoticeParams.self, from: Data(text.utf8)) == NoticeParams(notice: Self.id))
    }

    @Test(arguments: [(String?.none, false), ("", true), ("zsh", false)])
    func endedIsTrueOnlyForTheEmptyJobName(_ jobName: String?, _ expected: Bool) {
        let row = TerminalRow(id: Self.id, session: "s", label: "l", kind: "terminal", running: false,
                              exited: true, needsAttention: false, jobName: jobName)
        #expect(row.ended == expected)
    }
}
