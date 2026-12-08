import Foundation
import Testing
@testable import WiettyShared

@MainActor
struct DirectoryBrowserModelTests {
    struct Failure: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let id = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!

    static func entry(_ name: String, workspace: UUID? = nil) -> DirectoryEntry {
        DirectoryEntry(name: name, git: false, config: false, workspace: workspace)
    }

    static func listing(_ path: String, parent: String? = nil, _ entries: [DirectoryEntry] = []) -> DirectoryListing {
        DirectoryListing(path: path, parent: parent, entries: entries)
    }

    /// Closures that record their calls and answer from a table, or wait for the test.
    @MainActor final class Script {
        var listed: [(path: String?, hidden: Bool)] = []
        var created: [String] = []
        var answers: [String: DirectoryListing] = [:]
        var home = DirectoryBrowserModelTests.listing("/Users/me", parent: "/Users")
        var failure: Failure?
        var createFailure: Failure?
        var createdID = DirectoryBrowserModelTests.id
        /// When set, a list waits for `release` instead of answering.
        var held: [CheckedContinuation<Void, Never>] = []
        var holdNext = 0
        var holdCreate = false
        var createHeld: [CheckedContinuation<Void, Never>] = []

        func list(_ path: String?, _ hidden: Bool) async throws -> DirectoryListing {
            listed.append((path, hidden))
            let hold = holdNext > 0
            if hold {
                holdNext -= 1
                await withCheckedContinuation { held.append($0) }
            }
            if let failure { throw failure }
            guard let path else { return home }
            return answers[path] ?? DirectoryBrowserModelTests.listing(path)
        }

        func create(_ path: String) async throws -> UUID {
            created.append(path)
            if holdCreate { await withCheckedContinuation { createHeld.append($0) } }
            if let createFailure { throw createFailure }
            return createdID
        }
    }

    func make(_ script: Script) -> DirectoryBrowserModel {
        DirectoryBrowserModel(list: { try await script.list($0, $1) }, create: { try await script.create($0) })
    }

    func settle(_ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { await Task.yield() }
    }

    @Test func startListsTheServersHomeAndSetsTheTypedPath() async {
        let s = Script()
        let m = make(s)
        await m.start()
        #expect(s.listed.count == 1)
        #expect(s.listed[0].path == nil)
        #expect(s.listed[0].hidden == false)
        #expect(m.listing?.path == "/Users/me")
        #expect(m.typedPath == "/Users/me")
        #expect(m.error == nil)
        #expect(!m.loading)
    }

    @Test func enterListsTheEntryAndSelectionIsCleared() async {
        let s = Script()
        s.answers["/Users/me"] = Self.listing("/Users/me", parent: "/Users", [Self.entry("code")])
        s.answers["/Users/me/code"] = Self.listing("/Users/me/code", parent: "/Users/me")
        let m = make(s)
        await m.open("/Users/me")
        m.selection = "code"
        await m.enter(Self.entry("code"))
        #expect(s.listed.last?.path == "/Users/me/code")
        #expect(m.listing?.path == "/Users/me/code")
        #expect(m.selection == nil)
        #expect(m.typedPath == "/Users/me/code")
    }

    @Test func enterJoinsWithOneSlashAtTheRoot() async {
        let s = Script()
        s.answers["/"] = Self.listing("/", parent: nil, [Self.entry("usr")])
        let m = make(s)
        await m.open("/")
        await m.enter(Self.entry("usr"))
        #expect(s.listed.last?.path == "/usr")
    }

    @Test func upListsTheParentAndNothingAtTheRoot() async {
        let s = Script()
        s.answers["/Users/me"] = Self.listing("/Users/me", parent: "/Users")
        s.answers["/"] = Self.listing("/", parent: nil)
        let m = make(s)
        await m.open("/Users/me")
        await m.up()
        #expect(s.listed.last?.path == "/Users")
        await m.open("/")
        let count = s.listed.count
        await m.up()
        #expect(s.listed.count == count)
        #expect(m.listing?.path == "/")
    }

    @Test func goToTypedListsTheTypedPath() async {
        let s = Script()
        let m = make(s)
        await m.start()
        m.typedPath = "~/work"
        await m.goToTyped()
        #expect(s.listed.last?.path == "~/work")
        #expect(m.typedPath == "~/work")
    }

    @Test func openListsThatPath() async {
        let s = Script()
        let m = make(s)
        await m.open("/tmp")
        #expect(s.listed.map(\.path) == ["/tmp"])
        #expect(m.listing?.path == "/tmp")
    }

    @Test func theTargetIsTheSelectedEntryElseTheListedFolder() async {
        let s = Script()
        s.answers["/a"] = Self.listing("/a", parent: "/", [Self.entry("b")])
        s.answers["/"] = Self.listing("/", parent: nil, [Self.entry("a")])
        let m = make(s)
        #expect(m.target == nil)
        await m.open("/a")
        #expect(m.target == "/a")
        m.selection = "b"
        #expect(m.target == "/a/b")
        await m.open("/")
        m.selection = "a"
        #expect(m.target == "/a")
    }

    @Test func anEntryThatIsAWorkspaceCannotBeAdded() async {
        let s = Script()
        s.answers["/a"] = Self.listing("/a", parent: "/", [Self.entry("w", workspace: Self.id), Self.entry("free")])
        let m = make(s)
        #expect(!m.canAdd)
        await m.open("/a")
        #expect(m.canAdd)
        m.selection = "w"
        #expect(!m.canAdd)
        m.selection = "free"
        #expect(m.canAdd)
    }

    @Test func theListedFolderThatIsAWorkspaceCannotBeAddedWhenTheParentKnowsIt() async {
        let s = Script()
        s.answers["/p"] = Self.listing("/p", parent: "/", [Self.entry("w", workspace: Self.id)])
        s.answers["/p/w"] = Self.listing("/p/w", parent: "/p")
        let m = make(s)
        await m.open("/p")
        await m.enter(Self.entry("w", workspace: Self.id))
        #expect(m.listing?.path == "/p/w")
        #expect(!m.canAdd)
        // The listing of the parent is remembered, whichever way the folder is reached again.
        await m.open("/p/w")
        #expect(!m.canAdd)
        await m.open("/q")
        #expect(m.canAdd)
    }

    @Test func canAddIsFalseWhileLoading() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        #expect(m.canAdd)
        s.holdNext = 1
        let task = Task { await m.open("/b") }
        await settle { m.loading }
        #expect(m.loading)
        #expect(!m.canAdd)
        s.held.removeFirst().resume()
        await task.value
        #expect(!m.loading)
        #expect(m.canAdd)
    }

    @Test func addSendsTheTargetAndReturnsTheID() async {
        let s = Script()
        s.answers["/a"] = Self.listing("/a", parent: "/", [Self.entry("b")])
        let m = make(s)
        await m.open("/a")
        m.selection = "b"
        let id = await m.add()
        #expect(id == Self.id)
        #expect(s.created == ["/a/b"])
        #expect(m.error == nil)
    }

    @Test func aTwoClosureModelKeepsTheIdAsAResultWithoutApproval() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        #expect(m.lastAdded == nil)
        #expect(await m.add() == Self.id)
        #expect(m.lastAdded == WorkspaceCreateResult(workspace: Self.id, needsApproval: false))
    }

    @Test func aModelMadeWithAddKeepsTheWholeResultAndKeepsTheLastOneAfterAFailure() async {
        let s = Script()
        let m = DirectoryBrowserModel(list: { try await s.list($0, $1) },
                                      add: { path in
            s.created.append(path)
            if let failure = s.createFailure { throw failure }
            return WorkspaceCreateResult(workspace: Self.id, needsApproval: true)
        })
        await m.open("/a")
        #expect(await m.add() == Self.id)
        #expect(m.lastAdded == WorkspaceCreateResult(workspace: Self.id, needsApproval: true))
        await m.open("/b")
        s.createFailure = Failure(message: "no")
        #expect(await m.add() == nil)
        #expect(m.lastAdded == WorkspaceCreateResult(workspace: Self.id, needsApproval: true))
    }

    @Test func addWithNoListingSendsNothing() async {
        let s = Script()
        let m = make(s)
        #expect(await m.add() == nil)
        #expect(s.created.isEmpty)
    }

    @Test func aFailingCreateSetsTheErrorAndKeepsTheListing() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        s.createFailure = Failure(message: "already a workspace")
        #expect(await m.add() == nil)
        #expect(m.error == "already a workspace")
        #expect(m.listing?.path == "/a")
    }

    @Test func aFailingListSetsTheErrorAndKeepsTheListingUntilTheNextSuccess() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        s.failure = Failure(message: "no such folder")
        await m.open("/b")
        #expect(m.error == "no such folder")
        #expect(m.listing?.path == "/a")
        #expect(!m.loading)
        s.failure = nil
        await m.open("/c")
        #expect(m.error == nil)
        #expect(m.listing?.path == "/c")
    }

    @Test func aStaleListingIsDropped() async {
        let s = Script()
        let m = make(s)
        s.holdNext = 2
        let first = Task { await m.open("/old") }
        await settle { s.held.count == 1 }
        let second = Task { await m.open("/new") }
        await settle { s.held.count == 2 }
        // The newer answers first, then the older one.
        s.held[1].resume()
        await second.value
        #expect(m.listing?.path == "/new")
        s.held[0].resume()
        await first.value
        #expect(m.listing?.path == "/new")
        #expect(m.typedPath == "/new")
        #expect(!m.loading)
    }

    @Test func aStaleFailureIsDropped() async {
        let s = Script()
        let m = make(s)
        s.holdNext = 1
        s.failure = Failure(message: "late")
        let first = Task { await m.open("/old") }
        await settle { s.held.count == 1 }
        s.failure = nil
        await m.open("/new")
        s.failure = Failure(message: "late")
        s.held[0].resume()
        await first.value
        #expect(m.error == nil)
        #expect(m.listing?.path == "/new")
    }

    @Test func togglingHiddenListsTheCurrentFolderAgain() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        m.showsHidden = true
        await settle { s.listed.count == 2 }
        #expect(s.listed.count == 2)
        #expect(s.listed[1].path == "/a")
        #expect(s.listed[1].hidden == true)
        await m.open("/b")
        #expect(s.listed.last?.hidden == true)
    }

    @Test func settingHiddenToTheSameValueListsNothing() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        // Hold a list so the main actor is free while it waits: a reload queued by the
        // assignment would run before the held call is released and be recorded.
        s.holdNext = 1
        let going = Task { await m.open("/b") }
        await settle { s.held.count == 1 }
        m.showsHidden = false
        await settle { s.listed.count > 2 }
        s.held.removeFirst().resume()
        await going.value
        #expect(s.listed.map(\.path) == ["/a", "/b"])
    }

    @Test func togglingHiddenDuringNavigationListsTheFolderAskedFor() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        s.holdNext = 1
        let going = Task { await m.open("/a/b") }
        await settle { s.held.count == 1 }
        m.showsHidden = true
        await settle { s.listed.count == 3 }
        #expect(s.listed[2].path == "/a/b")
        #expect(s.listed[2].hidden == true)
        s.held.removeFirst().resume()
        await going.value
        await settle { !m.loading }
        #expect(m.listing?.path == "/a/b")
    }

    @Test func aSecondAddWhileTheFirstIsInFlightSendsNothing() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        s.holdCreate = true
        let first = Task { await m.add() }
        await settle { s.createHeld.count == 1 }
        #expect(!m.canAdd)
        #expect(await m.add() == nil)
        #expect(s.created == ["/a"])
        s.createHeld.removeFirst().resume()
        #expect(await first.value == Self.id)
        #expect(s.created == ["/a"])
    }

    @Test func afterAnAddTheTargetCannotBeAddedAgain() async {
        let s = Script()
        s.answers["/a"] = Self.listing("/a", parent: "/", [Self.entry("b")])
        let m = make(s)
        await m.open("/a")
        #expect(await m.add() == Self.id)
        #expect(!m.canAdd)
        m.selection = "b"
        #expect(m.canAdd)
        #expect(await m.add() == Self.id)
        #expect(!m.canAdd)
        #expect(s.created == ["/a", "/a/b"])
    }

    @Test func aFailedAddLeavesTheTargetAddable() async {
        let s = Script()
        let m = make(s)
        await m.open("/a")
        s.createFailure = Failure(message: "no")
        #expect(await m.add() == nil)
        #expect(m.canAdd)
    }

    @Test func aSelectionThatNamesNoEntryCannotBeAdded() async {
        let s = Script()
        s.answers["/a"] = Self.listing("/a", parent: "/", [Self.entry("b")])
        let m = make(s)
        await m.open("/a")
        m.selection = "gone"
        #expect(!m.canAdd)
        #expect(await m.add() == nil)
        #expect(s.created.isEmpty)
    }

    @Test func goToTypedSendsTheTrimmedText() async {
        let s = Script()
        let m = make(s)
        m.typedPath = " \n/tmp \n"
        await m.goToTyped()
        #expect(s.listed.map(\.path) == ["/tmp"])
        m.typedPath = " \n "
        await m.goToTyped()
        #expect(s.listed.count == 1)
    }

    @Test func aControlErrorShowsTheServersMessage() async {
        let refusal = ControlError(code: "not-found", message: "That folder is not there.")
        let m = DirectoryBrowserModel(list: { _, _ in throw refusal }, create: { _ in throw refusal })
        await m.open("/x")
        #expect(m.error == "That folder is not there.")
        #expect(m.listing == nil)
    }
}
