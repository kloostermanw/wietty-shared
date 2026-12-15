import Foundation
import Testing
@testable import WiettyShared

struct ServerModelsTests {
    @Test func theMethodIsNamedOnTheWire() {
        #expect(ControlMethod.serverStop == "server.stop")
    }

    @Test func serverInfoUsesSnakeCaseKeys() throws {
        let data = try ControlJSON.encode(ServerInfo(build: "A+B", setupError: "no socket"))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["build"] as? String == "A+B")
        #expect(object["setup_error"] as? String == "no socket")
    }

    @Test func aMissingSetupErrorDecodesAsNil() throws {
        let info = try ControlJSON.decode(ServerInfo.self, from: Data(#"{"build":"A+B"}"#.utf8))
        #expect(info == ServerInfo(build: "A+B", setupError: nil))
    }

    @Test func aSetupErrorDecodesFromItsSnakeCaseKey() throws {
        let json = Data(#"{"build":"A+B","setup_error":"no socket"}"#.utf8)
        let info = try ControlJSON.decode(ServerInfo.self, from: json)
        #expect(info == ServerInfo(build: "A+B", setupError: "no socket"))
    }

    @Test func aNilSetupErrorIsNotEncoded() throws {
        let data = try ControlJSON.encode(ServerInfo(build: "A+B", setupError: nil))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["setup_error"] == nil)
    }
}
