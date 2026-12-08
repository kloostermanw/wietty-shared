import Foundation
import Testing
@testable import WiettyShared

struct ControlModelsTests {
    static let first = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    static let second = UUID(uuidString: "0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11")!
    static let rowA = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static let rowB = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    /// A `workspaces` part as it is on the wire, written out by hand. The names in it
    /// are the protocol's, so a renamed property fails here and not only at the other end.
    static let literalPart = """
    [
      {
        "id": "E621E1F8-C36C-495A-93FC-0C247A3E6E5F",
        "name": "wietty",
        "terminals": [
          {
            "id": "11111111-2222-3333-4444-555555555555",
            "session": "gt:abc",
            "label": "claude: fix the build",
            "kind": "claude",
            "running": true,
            "exited": false,
            "needs_attention": true,
            "job_name": "node"
          },
          {
            "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "session": "",
            "label": "Terminal",
            "kind": "terminal",
            "running": false,
            "exited": true,
            "needs_attention": false
          }
        ],
        "git": {
          "branch": "feature/control-channel",
          "ahead": 2,
          "behind": 1,
          "has_upstream": true,
          "upstream_ref": "origin/feature/control-channel",
          "has_base": true,
          "base_ref": "origin/develop",
          "base_ahead": 5,
          "base_behind": 3,
          "uncommitted": 4,
          "issue_number": 84,
          "issue_url": "https://github.com/example/wietty/issues/84",
          "pr_number": 91,
          "pr_url": "https://github.com/example/wietty/pull/91",
          "checks": {
            "passing": 6,
            "failing": 1,
            "cancelled": 2,
            "skipped": 3,
            "pending": 4,
            "summary": "1 failing, 2 cancelled, 6 successfull checks, 4 pending"
          }
        }
      },
      {
        "id": "0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11",
        "name": "notes",
        "terminals": []
      }
    ]
    """

    static let literalValue: [Workspace] = [
        Workspace(
            id: first, name: "wietty",
            terminals: [
                TerminalRow(id: rowA, session: "gt:abc", label: "claude: fix the build", kind: "claude",
                            running: true, exited: false, needsAttention: true, jobName: "node"),
                TerminalRow(id: rowB, session: "", label: "Terminal", kind: "terminal",
                            running: false, exited: true, needsAttention: false, jobName: nil),
            ],
            git: GitState(
                branch: "feature/control-channel", ahead: 2, behind: 1,
                hasUpstream: true, upstreamRef: "origin/feature/control-channel",
                hasBase: true, baseRef: "origin/develop", baseAhead: 5, baseBehind: 3,
                uncommitted: 4,
                issueNumber: 84, issueURLString: "https://github.com/example/wietty/issues/84",
                prNumber: 91, prURLString: "https://github.com/example/wietty/pull/91",
                checks: GitChecks(passing: 6, failing: 1, cancelled: 2, skipped: 3, pending: 4,
                                  summary: "1 failing, 2 cancelled, 6 successfull checks, 4 pending"))),
        Workspace(id: second, name: "notes", terminals: [], git: nil),
    ]

    static func decodePart(_ text: String) throws -> [Workspace] {
        try ControlJSON.decode([Workspace].self, from: Data(text.utf8))
    }

    // MARK: The wire names

    @Test func aLiteralPartDecodesToItsValues() throws {
        #expect(try Self.decodePart(Self.literalPart) == Self.literalValue)
    }

    @Test func theAddressesOfALiteralPartReadAsURLs() throws {
        let git = try #require(try Self.decodePart(Self.literalPart)[0].git)
        #expect(git.issueURLString == "https://github.com/example/wietty/issues/84")
        #expect(git.issueURL == URL(string: "https://github.com/example/wietty/issues/84"))
        #expect(git.prURLString == "https://github.com/example/wietty/pull/91")
        #expect(git.prURL == URL(string: "https://github.com/example/wietty/pull/91"))
    }

    /// An address is a string on the wire, so one that is no URL costs the link and
    /// nothing else: the part still decodes, and the string is sent on as it came.
    @Test(arguments: ["", "http://[::1"])
    func anAddressThatIsNoURLLeavesThePartDecodable(address: String) throws {
        #expect(URL(string: address) == nil)
        let git = String(Self.minimalGit.dropLast()) + #","issue_url":"\#(address)","pr_url":"\#(address)"}"#
        let part = try Self.decodePart(Self.workspace(git: git))
        let state = try #require(part[0].git)
        #expect(state.branch == "main")
        #expect(state.issueURLString == address)
        #expect(state.prURLString == address)
        #expect(state.issueURL == nil)
        #expect(state.prURL == nil)
        #expect(String(decoding: try ControlJSON.encode(part), as: UTF8.self).contains(#""issue_url":"\#(address)""#))
    }

    @Test func noAddressIsNoURL() {
        let state = GitState(branch: "main", ahead: 0, behind: 0, hasUpstream: false)
        #expect(state.issueURL == nil)
        #expect(state.prURL == nil)
    }

    /// The other direction, against text written out here: every name the encoder
    /// writes, in sorted order, with the absent optionals left out.
    @Test func theEncoderWritesTheSameNames() throws {
        let rows = [
            #"{"exited":false,"id":"11111111-2222-3333-4444-555555555555","job_name":"node","kind":"claude","#
                + #""label":"claude: fix the build","needs_attention":true,"running":true,"session":"gt:abc"}"#,
            #"{"exited":true,"id":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","kind":"terminal","#
                + #""label":"Terminal","needs_attention":false,"running":false,"session":""}"#,
        ].joined(separator: ",")
        let checks = #"{"cancelled":2,"failing":1,"passing":6,"pending":4,"skipped":3,"#
            + #""summary":"1 failing, 2 cancelled, 6 successfull checks, 4 pending"}"#
        let git = #"{"ahead":2,"base_ahead":5,"base_behind":3,"base_ref":"origin/develop","behind":1,"#
            + #""branch":"feature/control-channel","checks":"# + checks
            + #","has_base":true,"has_upstream":true,"issue_number":84,"#
            + #""issue_url":"https://github.com/example/wietty/issues/84","pr_number":91,"#
            + #""pr_url":"https://github.com/example/wietty/pull/91","uncommitted":4,"#
            + #""upstream_ref":"origin/feature/control-channel"}"#
        let expected = #"[{"collapsed":false,"custom_name":false,"git":"# + git
            + #","id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","name":"wietty","path":"","#
            + #""terminals":["# + rows + #"]},"#
            + #"{"collapsed":false,"custom_name":false,"id":"0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11","#
            + #""name":"notes","path":"","terminals":[]}]"#
        let encoded = try ControlJSON.encode(Self.literalValue)
        #expect(String(decoding: encoded, as: UTF8.self) == expected)
    }

    @Test func aPartSurvivesEncodingAndDecoding() throws {
        let encoded = try ControlJSON.encode(Self.literalValue)
        #expect(try ControlJSON.decode([Workspace].self, from: encoded) == Self.literalValue)
    }

    // MARK: Equal values, equal bytes

    @Test func equalValuesGiveEqualBytes() throws {
        let again = try Self.decodePart(Self.literalPart)
        #expect(try ControlJSON.encode(again) == ControlJSON.encode(Self.literalValue))
        #expect(try ControlJSON.encode(Self.literalValue) == ControlJSON.encode(Self.literalValue))
    }

    @Test func aChangedValueGivesOtherBytes() throws {
        var changed = Self.literalValue
        changed[0].terminals[0].label = "claude: done"
        #expect(try ControlJSON.encode(changed) != ControlJSON.encode(Self.literalValue))
    }

    /// Sorted keys are what make the bytes a function of the value: a dictionary has
    /// no order of its own.
    @Test func keysAreSortedAndSnakeCase() throws {
        struct Sample: Codable { var zebraCount = 1; var appleName = "a"; var mid = true }
        #expect(String(decoding: try ControlJSON.encode(Sample()), as: UTF8.self)
                == #"{"apple_name":"a","mid":true,"zebra_count":1}"#)
        let back = try ControlJSON.decode(Sample.self, from: Data(#"{"zebra_count":9,"mid":false,"apple_name":"b"}"#.utf8))
        #expect(back.zebraCount == 9)
        #expect(back.appleName == "b")
    }

    // MARK: Optional fields

    static func workspace(git: String?, rowExtra: String = "") -> String {
        let gitMember = git.map { #","git":\#($0)"# } ?? ""
        return #"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","name":"w","terminals":["#
            + #"{"id":"11111111-2222-3333-4444-555555555555","session":"s","label":"l","kind":"terminal","#
            + #""running":true,"exited":false,"needs_attention":false\#(rowExtra)}]\#(gitMember)}]"#
    }

    static let minimalGit = #"{"branch":"main","ahead":0,"behind":0,"has_upstream":false,"has_base":false,"#
        + #""base_ahead":0,"base_behind":0,"uncommitted":0}"#

    @Test func anAbsentOptionalAndANullOneBothReadAsNothing() throws {
        let absent = try Self.decodePart(Self.workspace(git: nil))
        let null = try Self.decodePart(Self.workspace(git: "null", rowExtra: #","job_name":null"#))
        #expect(absent == null)
        #expect(absent[0].git == nil)
        #expect(absent[0].terminals[0].jobName == nil)

        let bare = try Self.decodePart(Self.workspace(git: Self.minimalGit))
        let nulls = #"{"branch":"main","ahead":0,"behind":0,"has_upstream":false,"upstream_ref":null,"#
            + #""has_base":false,"base_ref":null,"base_ahead":0,"base_behind":0,"uncommitted":0,"#
            + #""issue_number":null,"issue_url":null,"pr_number":null,"pr_url":null,"checks":null}"#
        #expect(try Self.decodePart(Self.workspace(git: nulls)) == bare)
        #expect(bare[0].git == GitState(branch: "main", ahead: 0, behind: 0, hasUpstream: false))
    }

    @Test func anAbsentOptionalIsLeftOutAndNeverWrittenAsNull() throws {
        let value = [Workspace(
            id: Self.first, name: "w",
            terminals: [TerminalRow(id: Self.rowA, session: "", label: "l", kind: "terminal",
                                    running: false, exited: false, needsAttention: false)],
            git: GitState(branch: "main", ahead: 0, behind: 0, hasUpstream: false))]
        let text = String(decoding: try ControlJSON.encode(value), as: UTF8.self)
        #expect(!text.contains("null"))
        #expect(!text.contains("job_name"))
        #expect(!text.contains("upstream_ref"))
        #expect(!text.contains("checks"))
        #expect(text.contains(#""git":{"ahead":0,"base_ahead":0,"base_behind":0,"behind":0,"branch":"main","#
                              + #""has_base":false,"has_upstream":false,"uncommitted":0}"#))
    }

    // MARK: Strictness

    @Test func aKindTheClientDoesNotKnowIsKept() throws {
        let part = Self.workspace(git: nil).replacingOccurrences(of: #""kind":"terminal""#, with: #""kind":"codex""#)
        #expect(try Self.decodePart(part)[0].terminals[0].kind == "codex")
    }

    @Test func aFieldTheClientDoesNotKnowIsIgnored() throws {
        let part = Self.workspace(git: nil, rowExtra: #","of_a_later_step":[1,2]"#)
        #expect(try Self.decodePart(part) == Self.decodePart(Self.workspace(git: nil)))
    }

    /// A part with everything that is not optional in it, and `checks`, whose own
    /// fields are all required once it is there.
    static let fullPart = workspace(
        git: String(minimalGit.dropLast())
            + #","checks":{"passing":1,"failing":2,"cancelled":3,"skipped":4,"pending":5,"summary":"ok"}}"#)

    static let requiredMembers: [String] = [
        #""id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","#,
        #""name":"w","#,
        #""terminals":["#,
        #""id":"11111111-2222-3333-4444-555555555555","#,
        #""session":"s","#,
        #""label":"l","#,
        #""kind":"terminal","#,
        #""running":true,"#,
        #""exited":false,"#,
        #""needs_attention":false"#,
        #""branch":"main","#,
        #""ahead":0,"#,
        #""behind":0,"#,
        #""has_upstream":false,"#,
        #""has_base":false,"#,
        #""base_ahead":0,"#,
        #""base_behind":0,"#,
        #""uncommitted":0"#,
        #""passing":1,"#,
        #""failing":2,"#,
        #""cancelled":3,"#,
        #""skipped":4,"#,
        #""pending":5,"#,
        #""summary":"ok""#,
    ]

    /// One row or one workspace with a field missing fails the whole part. Both sides
    /// are one version, so there is nothing to be lenient about.
    @Test(arguments: requiredMembers)
    func aMissingFieldFailsThePart(member: String) throws {
        let sound = Self.fullPart
        #expect(sound.components(separatedBy: member).count == 2)
        // Renamed and not removed, so the text stays JSON whatever stood around the member.
        let broken = sound.replacingOccurrences(of: member, with: member.replacingOccurrences(of: #"":"#, with: #"_x":"#))
        #expect(broken != sound)
        _ = try Self.decodePart(sound)
        #expect(throws: DecodingError.self) { _ = try Self.decodePart(broken) }
    }

    @Test func aMistypedFieldFailsThePart() {
        let part = Self.workspace(git: nil).replacingOccurrences(of: #""running":true"#, with: #""running":"yes""#)
        #expect(throws: DecodingError.self) { _ = try Self.decodePart(part) }
    }

    // MARK: Methods, params and results

    @Test func theMethodAndPartNames() {
        #expect(ControlMethod.terminalOpen == "terminal.open")
        #expect(ControlMethod.terminalActivate == "terminal.activate")
        #expect(ControlMethod.terminalRestart == "terminal.restart")
        #expect(ControlMethod.terminalStop == "terminal.stop")
        #expect(ControlMethod.terminalClose == "terminal.close")
        #expect(ControlMethod.gitRefresh == "git.refresh")
        #expect(ControlPart.workspaces == "workspaces")
    }

    static func text<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try ControlJSON.encode(value), as: UTF8.self)
    }

    @Test func theParamsAndResultsOnTheWire() throws {
        #expect(try Self.text(TerminalOpenParams(workspace: Self.first, kind: "claude"))
                == #"{"kind":"claude","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        #expect(try Self.text(TerminalParams(terminal: Self.rowA))
                == #"{"terminal":"11111111-2222-3333-4444-555555555555"}"#)
        #expect(try Self.text(TerminalOpenResult(terminal: Self.rowA, session: "gt:abc"))
                == #"{"session":"gt:abc","terminal":"11111111-2222-3333-4444-555555555555"}"#)
        #expect(try Self.text(SessionResult(session: "gt:abc")) == #"{"session":"gt:abc"}"#)
        #expect(try Self.text(ControlError(code: "not-found", message: "No such row."))
                == #"{"code":"not-found","message":"No such row."}"#)
    }

    @Test func theParamsAndResultsReadFromLiteralText() throws {
        func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
            try ControlJSON.decode(type, from: Data(text.utf8))
        }
        #expect(try decode(TerminalOpenParams.self, #"{"workspace":"e621e1f8-c36c-495a-93fc-0c247a3e6e5f","kind":"terminal"}"#)
                == TerminalOpenParams(workspace: Self.first, kind: "terminal"))
        #expect(try decode(TerminalParams.self, #"{"terminal":"11111111-2222-3333-4444-555555555555"}"#)
                == TerminalParams(terminal: Self.rowA))
        #expect(try decode(TerminalOpenResult.self, #"{"terminal":"11111111-2222-3333-4444-555555555555","session":"s"}"#)
                == TerminalOpenResult(terminal: Self.rowA, session: "s"))
        #expect(try decode(SessionResult.self, #"{"session":"s"}"#) == SessionResult(session: "s"))
        #expect(throws: DecodingError.self) { _ = try decode(TerminalParams.self, "{}") }
        #expect(throws: DecodingError.self) { _ = try decode(TerminalParams.self, #"{"terminal":"not a uuid"}"#) }
    }

    /// What travels inside a message is what `ControlJSON` wrote, byte for byte.
    @Test func aPartTravelsThroughAMessageUnchanged() throws {
        let part = try ControlJSON.encode(Self.literalValue)
        let text = ControlCodec.text(for: .state(part: ControlPart.workspaces, value: part))
        guard case .state(let name, let value) = ControlCodec.message(fromText: text) else {
            Issue.record("a state message must come back as one"); return
        }
        #expect(name == "workspaces")
        #expect(value == part)
        #expect(try ControlJSON.decode([Workspace].self, from: value) == Self.literalValue)
    }

    @Test func theEmptyObject() throws {
        struct Nothing: Codable, Equatable {}
        #expect(ControlJSON.emptyObject == Data("{}".utf8))
        #expect(try ControlJSON.encode(Nothing()) == ControlJSON.emptyObject)
    }

    // MARK: Step 2 additions

    static let statusRow = #"""
    {"id":"11111111-2222-3333-4444-555555555555","session":"s","label":"L","kind":"claude",
     "running":true,"exited":false,"needs_attention":false,
     "status":{"state":"blocked","kind":"question","progress":10,"app":"claude","title":"T","msg":"M"}}
    """#

    @Test func aRowWithAStatusDecodes() throws {
        let row = try ControlJSON.decode(TerminalRow.self, from: Data(Self.statusRow.utf8))
        #expect(row.status == ProgramStatus(state: .blocked, kind: .question, progress: 10,
                                            app: "claude", title: "T", msg: "M"))
        #expect(try ControlJSON.decode(TerminalRow.self, from: ControlJSON.encode(row)) == row)
    }

    @Test func aStatusThisClientCannotReadCostsTheGlyphAndNotThePart() throws {
        for status in [#"{"state":"paused"}"#, #"{"state":"blocked","kind":"later"}"#, #"{}"#, "7"] {
            let text = #"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","name":"w","terminals":[{"id":"11111111-2222-3333-4444-555555555555","session":"s","label":"L","kind":"terminal","running":false,"exited":false,"needs_attention":false,"status":\#(status)}]}]"#
            let part = try Self.decodePart(text)
            #expect(part.count == 1)
            #expect(part[0].terminals.count == 1)
            #expect(part[0].terminals[0].status == nil)
            #expect(part[0].terminals[0].label == "L")
        }
    }

    @Test func aMissingFieldOfARowStillFailsThePartWithAStatus() {
        let text = #"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","name":"w","terminals":[{"id":"11111111-2222-3333-4444-555555555555","session":"s","kind":"terminal","running":false,"exited":false,"needs_attention":false,"status":{"state":"idle"}}]}]"#
        #expect(throws: DecodingError.self) { _ = try Self.decodePart(text) }
    }

    @Test func aRowWithoutAStatusEncodesWithoutAStatusKey() throws {
        let row = TerminalRow(id: Self.rowA, session: "s", label: "L", kind: "terminal", running: false,
                              exited: false, needsAttention: false)
        #expect(row.status == nil)
        #expect(!(try Self.text(row)).contains("status"))
        let withStatus = TerminalRow(id: Self.rowA, session: "s", label: "L", kind: "terminal", running: true,
                                     exited: false, needsAttention: false,
                                     status: ProgramStatus(state: .working, progress: 3))
        #expect(try Self.text(withStatus).contains(#""status":{"progress":3,"state":"working"}"#))
    }

    @Test func theProgressIsNotClamped() throws {
        let status = try ControlJSON.decode(ProgramStatus.self, from: Data(#"{"state":"working","progress":250}"#.utf8))
        #expect(status.progress == 250)
    }

    @Test func theStepTwoMethodAndPartNames() {
        #expect(ControlMethod.terminalRename == "terminal.rename")
        #expect(ControlMethod.terminalSend == "terminal.send")
        #expect(ControlMethod.terminalClearAttention == "terminal.clear_attention")
        #expect(ControlPart.agents == "agents")
    }

    @Test func theStepTwoParamsOnTheWire() throws {
        #expect(try Self.text(TerminalRenameParams(terminal: Self.rowA, name: "Build"))
                == #"{"name":"Build","terminal":"11111111-2222-3333-4444-555555555555"}"#)
        #expect(try Self.text(TerminalSendParams(terminal: Self.rowA, text: "ls\n"))
                == #"{"terminal":"11111111-2222-3333-4444-555555555555","text":"ls\n"}"#)
        #expect(try Self.text(TerminalOpenParams(workspace: Self.first, kind: "claude", agent: Self.second, arguments: ""))
                == #"{"agent":"0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11","arguments":"","kind":"claude","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
    }

    @Test func terminalOpenWithoutAnAgentIsAsIn200() throws {
        #expect(try Self.text(TerminalOpenParams(workspace: Self.first, kind: "claude"))
                == #"{"kind":"claude","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
    }

    @Test func theStepTwoParamsReadFromLiteralText() throws {
        func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
            try ControlJSON.decode(type, from: Data(text.utf8))
        }
        #expect(try decode(TerminalRenameParams.self, #"{"terminal":"11111111-2222-3333-4444-555555555555","name":"N"}"#)
                == TerminalRenameParams(terminal: Self.rowA, name: "N"))
        #expect(try decode(TerminalSendParams.self, #"{"terminal":"11111111-2222-3333-4444-555555555555","text":"x"}"#)
                == TerminalSendParams(terminal: Self.rowA, text: "x"))
        #expect(try decode(TerminalOpenParams.self, #"{"workspace":"e621e1f8-c36c-495a-93fc-0c247a3e6e5f","kind":"claude","agent":"0b4e0c39-2f0b-4c6e-9b43-0e1d5b7a1c11","arguments":"--x"}"#)
                == TerminalOpenParams(workspace: Self.first, kind: "claude", agent: Self.second, arguments: "--x"))
        #expect(try decode(TerminalOpenParams.self, #"{"workspace":"e621e1f8-c36c-495a-93fc-0c247a3e6e5f","kind":"terminal"}"#).agent == nil)
        #expect(throws: DecodingError.self) { _ = try decode(TerminalSendParams.self, #"{"terminal":"11111111-2222-3333-4444-555555555555"}"#) }
    }

    @Test func aLiteralAgentsPartDecodes() throws {
        let text = #"[{"id":"0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11","name":"Claude","command":"claude","default_arguments":"--continue"},{"id":"11111111-2222-3333-4444-555555555555","name":"Bare","command":"x","default_arguments":""}]"#
        let agents = try ControlJSON.decode([Agent].self, from: Data(text.utf8))
        #expect(agents == [Agent(id: Self.second, name: "Claude", command: "claude", defaultArguments: "--continue"),
                           Agent(id: Self.rowA, name: "Bare", command: "x", defaultArguments: "")])
        #expect(try ControlJSON.decode([Agent].self, from: ControlJSON.encode(agents)) == agents)
        #expect(try Self.text(agents[0])
                == #"{"command":"claude","default_arguments":"--continue","id":"0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11","name":"Claude"}"#)
    }

    /// The 2.0.0 `TerminalRow`, as it was.
    struct TerminalRow200: Codable, Equatable {
        var id: UUID
        var session: String
        var label: String
        var kind: String
        var running: Bool
        var exited: Bool
        var needsAttention: Bool
        var jobName: String?
    }

    struct Workspace200: Codable, Equatable {
        var id: UUID
        var name: String
        var terminals: [TerminalRow200]
        var git: GitState?
    }

    /// A part of 2.1.0 read in the 2.0.0 shape, and a `workspaces` read that is never
    /// handed the `agents` part.
    @Test func aPartOf210ReadsInThe200Shape() throws {
        let part = try ControlJSON.encode([Workspace(id: Self.first, name: "w", terminals: [
            TerminalRow(id: Self.rowA, session: "s", label: "L", kind: "claude", running: true, exited: false,
                        needsAttention: true, jobName: "node",
                        status: ProgramStatus(state: .blocked, kind: .permission, progress: 1,
                                              app: "a", title: "t", msg: "m")),
            TerminalRow(id: Self.rowB, session: "", label: "T", kind: "terminal", running: false, exited: true,
                        needsAttention: false),
        ])])
        let old = try ControlJSON.decode([Workspace200].self, from: part)
        let new = try ControlJSON.decode([Workspace].self, from: part)
        #expect(old.count == 1 && new.count == 1)
        #expect(old[0].terminals.count == new[0].terminals.count)
        for (o, n) in zip(old[0].terminals, new[0].terminals) {
            #expect(o.id == n.id && o.session == n.session && o.label == n.label && o.kind == n.kind)
            #expect(o.running == n.running && o.exited == n.exited)
            #expect(o.needsAttention == n.needsAttention && o.jobName == n.jobName)
        }
        // The agents part is a list of something else; a store that reads `workspaces` only never decodes it.
        let agents = try ControlJSON.encode([Agent(id: Self.second, name: "n", command: "c", defaultArguments: "")])
        let text = ControlCodec.text(for: .state(part: ControlPart.agents, value: agents))
        guard case .state(let name, _)? = ControlCodec.message(fromText: text) else {
            Issue.record("an agents part must be a state message"); return
        }
        #expect(name != ControlPart.workspaces)
        #expect((try? ControlJSON.decode([Workspace].self, from: agents)) == nil)
    }
}

struct WorkspaceManagementFieldsTests {
    static let id = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    static let group = UUID(uuidString: "0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11")!

    @Test func aWorkspaceOfTwoPointOneDecodesWithTheDefaults() throws {
        let data = Data(#"[{"id":"\#(Self.id.uuidString)","name":"w","terminals":[]}]"#.utf8)
        let workspaces = try ControlJSON.decode([Workspace].self, from: data)
        #expect(workspaces == [Workspace(id: Self.id, name: "w", terminals: [])])
        #expect(workspaces[0].path == "")
        #expect(workspaces[0].group == nil)
        #expect(workspaces[0].collapsed == false)
        #expect(workspaces[0].customName == false)
    }

    @Test func aWorkspaceWithTheNewKeysDecodesThem() throws {
        let data = Data("""
        {"id":"\(Self.id.uuidString)","name":"w","terminals":[],"path":"/Users/x/w",
         "group":"\(Self.group.uuidString)","collapsed":true,"custom_name":true}
        """.utf8)
        let workspace = try ControlJSON.decode(Workspace.self, from: data)
        #expect(workspace.path == "/Users/x/w")
        #expect(workspace.group == Self.group)
        #expect(workspace.collapsed)
        #expect(workspace.customName)
    }

    @Test func theEncoderWritesCollapsedAndCustomNameAlsoWhenFalse() throws {
        let data = try ControlJSON.encode(Workspace(id: Self.id, name: "w", terminals: []))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["collapsed"] as? Bool == false)
        #expect(object["custom_name"] as? Bool == false)
        #expect(object["path"] as? String == "")
        #expect(object["group"] == nil)
    }

    @Test func aWorkspaceRoundTripsWithAllEightFields() throws {
        let workspace = Workspace(id: Self.id, name: "w", terminals: [], path: "/p",
                                  group: Self.group, collapsed: true, customName: true)
        let data = try ControlJSON.encode([workspace])
        #expect(try ControlJSON.decode([Workspace].self, from: data) == [workspace])
    }

    @Test func anUnknownExtraKeyStillDecodes() throws {
        let data = Data(#"[{"id":"\#(Self.id.uuidString)","name":"w","terminals":[],"later":{"x":1}}]"#.utf8)
        #expect(try ControlJSON.decode([Workspace].self, from: data).count == 1)
    }

    @Test func aMissingOldFieldStillFailsThePart() {
        let data = Data(#"[{"id":"\#(Self.id.uuidString)","terminals":[]}]"#.utf8)
        #expect(throws: (any Error).self) { try ControlJSON.decode([Workspace].self, from: data) }
    }

    @Test func aRowWithLocalOnlyRoundTripsAndWritesIt() throws {
        let row = TerminalRow(id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, session: "", label: "a", kind: "terminal", running: false,
                              exited: false, needsAttention: false, localOnly: true)
        let data = try ControlJSON.encode(row)
        #expect(String(decoding: data, as: UTF8.self).contains(#""local_only":true"#))
        #expect(try ControlJSON.decode(TerminalRow.self, from: data) == row)
    }

    @Test func aRowWithoutLocalOnlyWritesExactlyWhat230Wrote() throws {
        let row = TerminalRow(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, session: "",
                              label: "a", kind: "terminal", running: false, exited: false, needsAttention: false)
        let literal = #"{"exited":false,"id":"00000000-0000-0000-0000-000000000001","kind":"terminal","label":"a","needs_attention":false,"running":false,"session":""}"#
        #expect(String(decoding: try ControlJSON.encode(row), as: UTF8.self) == literal)
        #expect(try ControlJSON.decode(TerminalRow.self, from: Data(literal.utf8)).localOnly == false)
    }
}
