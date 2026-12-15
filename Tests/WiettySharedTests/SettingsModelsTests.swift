import Foundation
import Testing
@testable import WiettyShared

struct SettingsModelsTests {
    static let id = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!

    private func text(_ value: some Encodable) throws -> String {
        String(decoding: try ControlJSON.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try ControlJSON.decode(type, from: Data(text.utf8))
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        #expect(try ControlJSON.decode(T.self, from: ControlJSON.encode(value)) == value)
    }

    static let literal = #"{"check_intervals":{"fast":15,"normal":60,"slow":300},"mcp":{"port":7433,"status":"running","status_port":7433},"notification_source":"osc-9-777","remote":{"enabled":false,"port":7434},"scrollback_lines":10000}"#

    static func settings(remote: RemoteAccessState = RemoteAccessState(enabled: false, port: 7434),
                         mcp: MCPState = MCPState(port: 7433, status: "running", statusPort: 7433),
                         source: String = "osc-9-777") -> ServerSettings {
        ServerSettings(scrollbackLines: 10000, checkIntervals: CheckIntervalsValue(fast: 15, normal: 60, slow: 300),
                       notificationSource: source, remote: remote, mcp: mcp)
    }

    @Test func theLiteralDecodesAndEncodesBackToTheSameBytes() throws {
        let value = try decode(ServerSettings.self, Self.literal)
        #expect(value == Self.settings())
        #expect(try text(value) == Self.literal)
    }

    @Test func aSettingsPartWithoutServerDecodes() throws {
        let value = try decode(ServerSettings.self, Self.literal)
        #expect(value.server == nil)
    }

    @Test func aSettingsPartCarriesTheServer() throws {
        let json = Self.literal.replacingOccurrences(of: #"{"check_intervals""#,
                                                     with: #"{"server":{"build":"A+B","setup_error":null},"check_intervals""#)
        let value = try decode(ServerSettings.self, json)
        #expect(value.server == ServerInfo(build: "A+B", setupError: nil))
    }

    @Test func aNilServerIsNotEncoded() throws {
        let data = try ControlJSON.encode(Self.settings())
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["server"] == nil)
    }

    @Test func theServerRoundTrips() throws {
        var value = Self.settings()
        value.server = ServerInfo(build: "A+B", setupError: "no socket")
        let back = try decode(ServerSettings.self, try text(value))
        #expect(back == value)
    }

    @Test func errorAndMessageRoundTrip() throws {
        let value = Self.settings(remote: RemoteAccessState(enabled: true, port: 7434, error: "in use"),
                                  mcp: MCPState(port: 7433, status: MCPState.Status.failed, message: "bind"))
        try roundTrip(value)
        let json = try text(value)
        #expect(json.contains(#""error":"in use""#))
        #expect(json.contains(#""message":"bind""#))
        #expect(!json.contains("status_port"))
    }

    @Test func nullOptionalsReadNil() throws {
        let json = #"{"enabled":true,"port":1,"error":null}"#
        #expect(try decode(RemoteAccessState.self, json).error == nil)
        let mcp = try decode(MCPState.self, #"{"port":1,"status":"stopped","status_port":null,"message":null}"#)
        #expect(mcp.statusPort == nil && mcp.message == nil)
    }

    @Test func unknownValuesAreKept() throws {
        let value = try decode(ServerSettings.self, Self.literal
            .replacingOccurrences(of: "running", with: "sleeping")
            .replacingOccurrences(of: "osc-9-777", with: "osc-1"))
        #expect(value.mcp.status == "sleeping")
        #expect(value.notificationSource == "osc-1")
        try roundTrip(value)
    }

    @Test func aPartThatLacksAFieldDoesNotDecode() throws {
        #expect(throws: (any Error).self) {
            try decode(ServerSettings.self, #"{"check_intervals":{"fast":15,"normal":60,"slow":300},"notification_source":"osc-9-777","remote":{"enabled":false,"port":7434},"scrollback_lines":10000}"#)
        }
        #expect(throws: (any Error).self) { try decode(CheckIntervalsValue.self, #"{"fast":1,"normal":2}"#) }
        #expect(throws: (any Error).self) { try decode(RemoteAccessState.self, #"{"enabled":true}"#) }
        #expect(throws: (any Error).self) { try decode(MCPState.self, #"{"port":1}"#) }
    }

    @Test func updateParamsWriteOnlyWhatIsSet() throws {
        #expect(try text(SettingsUpdateParams()) == "{}")
        #expect(try decode(SettingsUpdateParams.self, "{}") == SettingsUpdateParams())
        #expect(try text(SettingsUpdateParams(remotePort: 7500)) == #"{"remote_port":7500}"#)
        #expect(try text(SettingsUpdateParams(checkIntervals: CheckIntervalsChange(slow: 600)))
                == #"{"check_intervals":{"slow":600}}"#)
        #expect(try text(CheckIntervalsChange()) == "{}")
        #expect(try decode(CheckIntervalsChange.self, "{}") == CheckIntervalsChange())
        let all = SettingsUpdateParams(scrollbackLines: 1, checkIntervals: CheckIntervalsChange(fast: 2),
                                       notificationSource: "osc-7501", remoteEnabled: true, remotePort: 3, mcpPort: 4)
        #expect(try text(all) == #"{"check_intervals":{"fast":2},"mcp_port":4,"notification_source":"osc-7501","remote_enabled":true,"remote_port":3,"scrollback_lines":1}"#)
        try roundTrip(all)
    }

    @Test func remoteAccessResultWritesAnExplicitNull() throws {
        #expect(try text(RemoteAccessResult(url: nil)) == #"{"url":null}"#)
        #expect(try decode(RemoteAccessResult.self, "{}").url == nil)
        #expect(try decode(RemoteAccessResult.self, #"{"url":null}"#).url == nil)
        try roundTrip(RemoteAccessResult(url: "http://h"))
    }

    @Test func agentParams() throws {
        #expect(try decode(AgentCreateParams.self, #"{"name":"a","command":"c"}"#).defaultArguments == "")
        #expect(try text(AgentCreateParams(name: "a", command: "c"))
                == #"{"command":"c","default_arguments":"","name":"a"}"#)
        #expect(try text(AgentUpdateParams(agent: Self.id)) == #"{"agent":"\#(Self.id.uuidString)"}"#)
        #expect(try text(AgentUpdateParams(agent: Self.id, defaultArguments: ""))
                == #"{"agent":"\#(Self.id.uuidString)","default_arguments":""}"#)
        try roundTrip(AgentUpdateParams(agent: Self.id, name: "n", command: "c", defaultArguments: "x"))
        #expect(try text(AgentMoveParams(agent: Self.id, to: 2)) == #"{"agent":"\#(Self.id.uuidString)","to":2}"#)
        #expect(try text(AgentParams(agent: Self.id)) == #"{"agent":"\#(Self.id.uuidString)"}"#)
        #expect(try text(AgentCreateResult(agent: Self.id)) == #"{"agent":"\#(Self.id.uuidString)"}"#)
        try roundTrip(AgentCreateResult(agent: Self.id))
    }

    @Test func constants() {
        #expect(ControlMethod.settingsUpdate == "settings.update")
        #expect(ControlMethod.settingsRestartMCP == "settings.restart_mcp")
        #expect(ControlMethod.settingsRemoteAccess == "settings.remote_access")
        #expect(ControlMethod.agentCreate == "agent.create")
        #expect(ControlMethod.agentUpdate == "agent.update")
        #expect(ControlMethod.agentMove == "agent.move")
        #expect(ControlMethod.agentDelete == "agent.delete")
        #expect(ControlPart.settings == "settings")
        #expect(MCPState.Status.stopped == "stopped" && MCPState.Status.starting == "starting")
    }
}
