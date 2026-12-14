import Foundation
import Testing
@testable import WiettyShared

struct TerminalProfileModelsTests {
    static let profile = TerminalProfileSettings(
        primaryAttributes: [62, 22, 52], secondaryAttributes: [1, 10, 0], xtversion: "wietty 1",
        enquiry: "aGk=", colorScheme: "dark", foreground: "#ffffff", background: "#000000",
        cursor: "#ff0000", palette: ["#000000", "#ffffff"],
        cellPixels: .init(width: 16, height: 34), graphemeClustering: true, desktopNotifications: false)

    @Test func aProfileEncodesWithSnakeCaseKeysAndDecodesBack() throws {
        let data = try ControlJSON.encode(Self.profile)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["primary_attributes"] as? [Int] == [62, 22, 52])
        #expect(object["color_scheme"] as? String == "dark")
        #expect((object["cell_pixels"] as? [String: Int])?["width"] == 16)
        #expect(try ControlJSON.decode(TerminalProfileSettings.self, from: data) == Self.profile)
    }

    @Test func anAbsentCursorAndCellDecodeAsNil() throws {
        let json = ##"{"primary_attributes":[],"secondary_attributes":[],"xtversion":"","enquiry":"","color_scheme":"light","foreground":"#000000","background":"#ffffff","palette":[],"grapheme_clustering":true,"desktop_notifications":true}"##
        let profile = try ControlJSON.decode(TerminalProfileSettings.self, from: Data(json.utf8))
        #expect(profile.cursor == nil)
        #expect(profile.cellPixels == nil)
    }
}
