import Foundation
import Testing
@testable import WiettyShared

struct JobModelsTests {
    static let workspace = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!

    static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try ControlJSON.decode(type, from: Data(json.utf8))
    }

    @Test func theMethodsPartAndLimitsAreTheOnesOfTheSpec() {
        #expect(ControlMethod.jobStart == "job.start")
        #expect(ControlMethod.jobStop == "job.stop")
        #expect(ControlMethod.jobRestart == "job.restart")
        #expect(ControlMethod.jobKill == "job.kill")
        #expect(ControlMethod.jobClearLog == "job.clear_log")
        #expect(ControlMethod.jobRunAllTests == "job.run_all_tests")
        #expect(ControlMethod.logSubscribe == "log.subscribe")
        #expect(ControlMethod.logUnsubscribe == "log.unsubscribe")
        #expect(ControlPart.jobs == "jobs")
        #expect(ControlProtocol.maxLogMessageSize == 1024 * 1024)
        #expect(ControlProtocol.maxLogSubscriptions == 8)
    }

    @Test func aJobRefHasTheWireNamesAndRoundTrips() throws {
        let ref = JobRef(workspace: Self.workspace, kind: .check, name: "lint")
        let data = try ControlJSON.encode(ref)
        #expect(Self.text(data) == #"{"kind":"check","name":"lint","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        #expect(try ControlJSON.decode(JobRef.self, from: data) == ref)
    }

    @Test func anUnknownKindInAJobRefFailsToDecode() {
        #expect(throws: (any Error).self) {
            try Self.decode(JobRef.self, #"{"kind":"daemon","name":"x","workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        }
    }

    @Test func everyKindRoundTrips() throws {
        #expect(JobKind.allCases == [.process, .test, .check])
        for kind in JobKind.allCases {
            let ref = JobRef(workspace: Self.workspace, kind: kind, name: "n")
            #expect(try ControlJSON.decode(JobRef.self, from: ControlJSON.encode(ref)) == ref)
        }
    }

    @Test func aFullJobRowUsesTheWireNames() throws {
        let row = JobRow(name: "lint", state: .failed, exitCode: 2, kind: "short_running", logEnd: 40,
                         actionNeeded: true, message: "Fix it", detail: "3 files")
        let data = try ControlJSON.encode(row)
        #expect(Self.text(data) == #"{"action_needed":true,"detail":"3 files","exit_code":2,"kind":"short_running","log_end":40,"message":"Fix it","name":"lint","state":"failed"}"#)
        #expect(try ControlJSON.decode(JobRow.self, from: data) == row)
        #expect(row.id == "lint")
    }

    @Test func aJobRowWithOnlyNameAndStateLeavesTheOptionalsOut() throws {
        let row = JobRow(name: "web", state: .idle)
        let data = try ControlJSON.encode(row)
        #expect(Self.text(data) == #"{"log_end":0,"name":"web","state":"idle"}"#)
        let read = try Self.decode(JobRow.self, #"{"name":"web","state":"idle"}"#)
        #expect(read == row)
        #expect(read.exitCode == nil && read.kind == nil && read.logEnd == 0)
        #expect(read.actionNeeded == nil && read.message == nil && read.detail == nil)
    }

    @Test func aStateThisVersionDoesNotKnowIsIdle() throws {
        #expect(try Self.decode(JobRow.self, #"{"name":"web","state":"hibernating"}"#).state == .idle)
    }

    @Test(arguments: [#"{"state":"idle"}"#, #"{"name":"web"}"#, #"{"name":"web","state":3}"#, #"{"name":7,"state":"idle"}"#])
    func aJobRowNeedsANameAndAState(json: String) {
        #expect(throws: (any Error).self) { try Self.decode(JobRow.self, json) }
    }

    @Test func everyStateRoundTrips() throws {
        for state in [JobState.idle, .starting, .running, .stopping, .finished, .failed, .orphaned] {
            let row = JobRow(name: "a", state: state)
            #expect(try ControlJSON.decode(JobRow.self, from: ControlJSON.encode(row)) == row)
        }
    }

    @Test func aJobWorkspaceRoundTripsWithItsThreeLists() throws {
        let value = JobWorkspace(workspace: Self.workspace,
                                 processes: [JobRow(name: "web", state: .running, kind: "long_running", logEnd: 12)],
                                 tests: [JobRow(name: "unit", state: .finished)],
                                 checks: [JobRow(name: "lint", state: .finished, actionNeeded: false)])
        let data = try ControlJSON.encode([value])
        let json = Self.text(data)
        for name in ["\"workspace\"", "\"processes\"", "\"tests\"", "\"checks\""] { #expect(json.contains(name)) }
        #expect(try ControlJSON.decode([JobWorkspace].self, from: data) == [value])
        #expect(value.id == Self.workspace)
    }

    @Test func theParamsAndResultsHaveTheirWireNames() throws {
        let params = WorkspaceJobsParams(workspace: Self.workspace)
        #expect(Self.text(try ControlJSON.encode(params)) == #"{"workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#)
        #expect(Self.text(try ControlJSON.encode(RunAllTestsResult(started: 3))) == #"{"started":3}"#)
        #expect(Self.text(try ControlJSON.encode(LogSubscribeResult(subscription: 5))) == #"{"subscription":5}"#)
        #expect(Self.text(try ControlJSON.encode(LogUnsubscribeParams(subscription: 5))) == #"{"subscription":5}"#)
        #expect(try Self.decode(RunAllTestsResult.self, #"{"started":3}"#).started == 3)
        #expect(try Self.decode(LogSubscribeResult.self, #"{"subscription":5}"#).subscription == 5)
        #expect(try Self.decode(LogUnsubscribeParams.self, #"{"subscription":5}"#).subscription == 5)
        #expect(try Self.decode(WorkspaceJobsParams.self, #"{"workspace":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#) == params)
    }

    @Test func aLogChunkDefaultsToNotGone() {
        #expect(LogChunk(subscription: 1, first: 0, from: 0, lines: []).gone == false)
    }
}
