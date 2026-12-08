import Foundation
import Testing
@testable import WiettyShared

struct ConfigModelsTests {
    static let ws = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    static let row = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func keys(_ value: some Encodable) throws -> Set<String> {
        let data = try ControlJSON.encode(value)
        return Set(try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: ControlJSON.encode(value)) as? [String: Any])
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        #expect(try ControlJSON.decode(T.self, from: ControlJSON.encode(value)) == value)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try ControlJSON.decode(type, from: Data(text.utf8))
    }

    static let fullProcess = ProcessValue(
        command: "npm run dev", kind: "daemon", stop: "pkill node", status: "curl localhost",
        autoStart: true, autoRestart: true, restartWhenChanged: [".env"], env: ["A": "1"],
        allowEmptyVars: true, shellInit: ["nvm use"])
    static let fullTest = TestValue(command: "swift test", env: ["B": "2"], allowEmptyVars: true,
                                    shellInit: ["x"])
    static let fullCheck = CheckValue(command: "git diff --quiet", message: "dirty", watch: ".git")

    // MARK: values and definitions

    @Test func theValuesAndDefinitionsRoundTrip() throws {
        try roundTrip(Self.fullProcess)
        try roundTrip(Self.fullTest)
        try roundTrip(Self.fullCheck)
        try roundTrip(ProcessValue(command: "a"))
        try roundTrip(ProcessDefinition(name: "web", value: Self.fullProcess))
        try roundTrip(TestDefinition(name: "unit", value: Self.fullTest))
        try roundTrip(CheckDefinition(name: "clean", value: Self.fullCheck))
    }

    @Test func aProcessWithOnlyNameAndCommandDecodesWithEveryDefault() throws {
        let def = try decode(ProcessDefinition.self, #"{"name":"web","command":"npm run dev"}"#)
        #expect(def == ProcessDefinition(name: "web", value: ProcessValue(command: "npm run dev")))
        #expect(def.value.kind == "long_running")
        #expect(def.value.env.isEmpty && def.value.shellInit.isEmpty && def.value.restartWhenChanged.isEmpty)
        #expect(!def.value.autoStart && !def.value.autoRestart && !def.value.allowEmptyVars)
        #expect(def.value.stop == nil && def.value.status == nil)
        let test = try decode(TestValue.self, #"{"command":"x"}"#)
        #expect(test == TestValue(command: "x"))
        let check = try decode(CheckValue.self, #"{"command":"x"}"#)
        #expect(check == CheckValue(command: "x"))
    }

    @Test func aValueWithoutCommandFails() {
        #expect(throws: (any Error).self) { try decode(ProcessValue.self, #"{"kind":"daemon"}"#) }
        #expect(throws: (any Error).self) { try decode(TestValue.self, "{}") }
        #expect(throws: (any Error).self) { try decode(CheckValue.self, "{}") }
        #expect(throws: (any Error).self) { try decode(ProcessDefinition.self, #"{"command":"x"}"#) }
    }

    @Test func aFullProcessWritesExactlyTheseKeys() throws {
        let def = ProcessDefinition(name: "web", value: Self.fullProcess)
        #expect(try keys(def) == ["allow_empty_vars", "auto_restart", "auto_start", "command", "env", "kind",
                                  "name", "restart_when_changed", "shell_init", "status", "stop"])
    }

    @Test func aDefaultProcessWritesOnlyCommandKindAndName() throws {
        let def = ProcessDefinition(name: "web", value: ProcessValue(command: "npm run dev"))
        #expect(try keys(def) == ["command", "kind", "name"])
        let data = try ControlJSON.encode(def)
        #expect(String(decoding: data, as: UTF8.self)
                == #"{"command":"npm run dev","kind":"long_running","name":"web"}"#)
    }

    @Test func testsAndChecksWriteSparsely() throws {
        #expect(try keys(TestValue(command: "x")) == ["command"])
        #expect(try keys(Self.fullTest) == ["allow_empty_vars", "command", "env", "shell_init"])
        #expect(try keys(CheckValue(command: "x")) == ["command"])
        #expect(try keys(Self.fullCheck) == ["command", "message", "watch"])
        #expect(try keys(TestDefinition(name: "u", value: TestValue(command: "x"))) == ["command", "name"])
    }

    @Test func envKeysAreNotConverted() throws {
        let env = ["DATABASE_URL": "a", "myVar": "b", "my_var": "c", "API_KEY_2": "d"]
        let value = ProcessValue(command: "x", env: env)
        let written = try #require(try object(value)["env"] as? [String: String])
        #expect(Set(written.keys) == Set(env.keys))
        try roundTrip(value)
        let test = TestValue(command: "x", env: env)
        try roundTrip(test)
        #expect(try ControlJSON.decode(TestValue.self, from: ControlJSON.encode(test)).env == env)
    }

    // MARK: the state

    @Test func aStateWithOnlyAWorkspaceDecodes() throws {
        let state = try decode(WorkspaceConfigState.self, #"{"workspace":"\#(Self.ws.uuidString)"}"#)
        #expect(state == WorkspaceConfigState(workspace: Self.ws))
        #expect(!state.sync && !state.changed && state.pending.isEmpty && state.error == nil)
        #expect(state.shellInit.isEmpty && state.processes.isEmpty && state.tests.isEmpty)
        #expect(state.checks.isEmpty && state.agents.isEmpty && state.terminals.isEmpty)
        #expect(state.id == Self.ws)
        #expect(throws: (any Error).self) { try decode(WorkspaceConfigState.self, #"{"sync":true}"#) }
    }

    @Test func aFullStateRoundTripsWithItsWireNames() throws {
        let state = WorkspaceConfigState(
            workspace: Self.ws, sync: true, changed: true, pending: ["rm -rf x"], error: "bad json",
            shellInit: ["nvm use"],
            processes: [ProcessDefinition(name: "web", value: Self.fullProcess)],
            tests: [TestDefinition(name: "unit", value: Self.fullTest)],
            checks: [CheckDefinition(name: "clean", value: Self.fullCheck)],
            agents: [AgentRowDefinition(row: Self.row, slot: "a", type: "codex", prefix: "p", fixedNaming: true)],
            terminals: [TerminalRowDefinition(row: Self.row, slot: "t")])
        try roundTrip(state)
        #expect(try keys(state) == ["agents", "changed", "checks", "error", "pending", "processes", "shell_init",
                                    "sync", "terminals", "tests", "workspace"])
        let agents = try #require(try object(state)["agents"] as? [[String: Any]])
        #expect(Set(agents[0].keys) == ["fixed_naming", "prefix", "row", "slot", "type"])
        let terminals = try #require(try object(state)["terminals"] as? [[String: Any]])
        #expect(Set(terminals[0].keys) == ["row", "slot"])
    }

    @Test func aNilErrorWritesNoErrorKeyAndTheRestIsAlwaysWritten() throws {
        let k = try keys(WorkspaceConfigState(workspace: Self.ws))
        #expect(!k.contains("error"))
        #expect(k == ["agents", "changed", "checks", "pending", "processes", "shell_init", "sync",
                      "terminals", "tests", "workspace"])
    }

    @Test func anAgentRowDefinitionDefaults() throws {
        let def = AgentRowDefinition(row: Self.row, slot: "a")
        #expect(def.type == "claude" && def.prefix == "" && def.fixedNaming == false)
        #expect(def.id == Self.row)
    }

    // MARK: params

    @Test func configItemSetRoundTripsForEachKind() throws {
        let values: [ConfigItemValue] = [.process(Self.fullProcess), .test(Self.fullTest), .check(Self.fullCheck)]
        let kinds = ["process", "test", "check"]
        for (value, kind) in zip(values, kinds) {
            let params = ConfigItemSetParams(workspace: Self.ws, name: "n", value: value)
            try roundTrip(params)
            let o = try object(params)
            #expect(o["kind"] as? String == kind)
            #expect(Set(o.keys) == ["kind", "name", "value", "workspace"])
            #expect(o["original_name"] == nil)
            let renamed = ConfigItemSetParams(workspace: Self.ws, name: "n", originalName: "old", value: value)
            try roundTrip(renamed)
            #expect(try object(renamed)["original_name"] as? String == "old")
        }
        #expect(ConfigItemValue.process(Self.fullProcess).kind == .process)
        #expect(ConfigItemValue.test(Self.fullTest).kind == .test)
        #expect(ConfigItemValue.check(Self.fullCheck).kind == .check)
    }

    @Test func configItemSetReadsTheKindFirstEvenWhenItComesLast() throws {
        let text = #"{"workspace":"\#(Self.ws.uuidString)","value":{"command":"x"},"name":"n","kind":"check"}"#
        let params = try decode(ConfigItemSetParams.self, text)
        #expect(params.value == .check(CheckValue(command: "x")))
    }

    @Test func configItemSetFailsForAnUnknownKindAndForAValueWithoutCommand() {
        let ws = Self.ws.uuidString
        #expect(throws: (any Error).self) {
            try decode(ConfigItemSetParams.self,
                       #"{"kind":"agent","name":"n","value":{"command":"x"},"workspace":"\#(ws)"}"#)
        }
        #expect(throws: (any Error).self) {
            try decode(ConfigItemSetParams.self,
                       #"{"kind":"process","name":"n","value":{"kind":"daemon"},"workspace":"\#(ws)"}"#)
        }
    }

    @Test func configRowAddWithAndWithoutTheAgentFields() throws {
        let terminal = ConfigRowAddParams(workspace: Self.ws, kind: .terminal, slot: "t")
        try roundTrip(terminal)
        #expect(try keys(terminal) == ["kind", "slot", "workspace"])
        let agent = ConfigRowAddParams(workspace: Self.ws, kind: .agent, slot: "a", type: "codex",
                                       prefix: "p", fixedNaming: true)
        try roundTrip(agent)
        #expect(try keys(agent) == ["fixed_naming", "kind", "prefix", "slot", "type", "workspace"])
        let update = ConfigRowUpdateParams(workspace: Self.ws, row: Self.row, slot: "a", type: "x",
                                           prefix: "p", fixedNaming: false)
        try roundTrip(update)
        #expect(try keys(update) == ["fixed_naming", "prefix", "row", "slot", "type", "workspace"])
        #expect(try keys(ConfigRowUpdateParams(workspace: Self.ws, row: Self.row, slot: "a"))
                == ["row", "slot", "workspace"])
    }

    @Test func theOtherParamsUseTheirWireNames() throws {
        let move = ConfigRowMoveParams(workspace: Self.ws, row: Self.row, to: 2)
        try roundTrip(move)
        #expect(try keys(move) == ["row", "to", "workspace"])
        let row = ConfigRowParams(workspace: Self.ws, row: Self.row)
        try roundTrip(row)
        #expect(try keys(row) == ["row", "workspace"])
        let approve = ConfigApproveParams(workspace: Self.ws, commands: ["a"])
        try roundTrip(approve)
        #expect(try keys(approve) == ["commands", "workspace"])
        let shell = ConfigShellInitParams(workspace: Self.ws, lines: ["a"])
        try roundTrip(shell)
        #expect(try keys(shell) == ["lines", "workspace"])
        #expect(ConfigRowKind.allCases == [.agent, .terminal])
    }

    @Test func theConstantsAreTheSpecs() {
        #expect(ControlMethod.configApprove == "config.approve")
        #expect(ControlMethod.configEnableSync == "config.enable_sync")
        #expect(ControlMethod.configApply == "config.apply")
        #expect(ControlMethod.configItemSet == "config.item.set")
        #expect(ControlMethod.configItemRemove == "config.item.remove")
        #expect(ControlMethod.configRowAdd == "config.row.add")
        #expect(ControlMethod.configRowUpdate == "config.row.update")
        #expect(ControlMethod.configRowRemove == "config.row.remove")
        #expect(ControlMethod.configRowMove == "config.row.move")
        #expect(ControlMethod.configSetShellInit == "config.set_shell_init")
        #expect(ControlPart.config == "config")
    }
}
