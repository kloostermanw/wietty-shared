import Foundation
import Testing
@testable import WiettyShared

struct ServerModelsTests {
    @Test func theMethodIsNamedOnTheWire() {
        #expect(ControlMethod.serverStop == "server.stop")
    }

    @Test func serverInfoUsesSnakeCaseKeys() throws {
        let data = try JSONEncoder().encode(ServerInfo(build: "A+B", setupError: "no socket"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["build"] as? String == "A+B")
        #expect(object["setup_error"] as? String == "no socket")
    }

    @Test func aMissingSetupErrorDecodesAsNil() throws {
        let info = try JSONDecoder().decode(ServerInfo.self, from: Data(#"{"build":"A+B"}"#.utf8))
        #expect(info == ServerInfo(build: "A+B", setupError: nil))
    }

    @Test func aNilSetupErrorIsNotEncoded() throws {
        let data = try JSONEncoder().encode(ServerInfo(build: "A+B", setupError: nil))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["setup_error"] == nil)
    }
}
