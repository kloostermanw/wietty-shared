import Foundation
import Testing
@testable import WiettyShared

struct ManagementModelsTests {
    static let a = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    static let b = UUID(uuidString: "0B4E0C39-2F0B-4C6E-9B43-0E1D5B7A1C11")!

    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try ControlJSON.encode(value)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        let data = try ControlJSON.encode(value)
        #expect(try ControlJSON.decode(T.self, from: data) == value)
    }

    @Test func theMethodNamesAreTheSpecs() {
        #expect(ControlMethod.workspaceCreate == "workspace.create")
        #expect(ControlMethod.workspaceDelete == "workspace.delete")
        #expect(ControlMethod.workspaceRename == "workspace.rename")
        #expect(ControlMethod.workspaceMove == "workspace.move")
        #expect(ControlMethod.workspaceSetCollapsed == "workspace.set_collapsed")
        #expect(ControlMethod.workspaceSetGroup == "workspace.set_group")
        #expect(ControlMethod.groupCreate == "group.create")
        #expect(ControlMethod.groupRename == "group.rename")
        #expect(ControlMethod.groupDelete == "group.delete")
        #expect(ControlMethod.groupMove == "group.move")
        #expect(ControlMethod.groupSelect == "group.select")
        #expect(ControlMethod.fsList == "fs.list")
        #expect(ControlPart.groups == "groups")
    }

    @Test func everyTypeRoundTrips() throws {
        try roundTrip(GroupItem(id: Self.a, name: "work"))
        try roundTrip(GroupList(groups: [GroupItem(id: Self.a, name: "work")], selected: Self.a))
        try roundTrip(GroupList(groups: [], selected: nil))
        try roundTrip(WorkspaceCreateParams(path: "~/repos"))
        try roundTrip(WorkspaceParams(workspace: Self.a))
        try roundTrip(WorkspaceRenameParams(workspace: Self.a, name: "x"))
        try roundTrip(WorkspaceRenameParams(workspace: Self.a, name: nil))
        try roundTrip(WorkspaceMoveParams(workspace: Self.a, before: Self.b))
        try roundTrip(WorkspaceMoveParams(workspace: Self.a, before: nil))
        try roundTrip(WorkspaceCollapsedParams(workspace: Self.a, collapsed: true))
        try roundTrip(WorkspaceGroupParams(workspace: Self.a, group: Self.b))
        try roundTrip(WorkspaceGroupParams(workspace: Self.a, group: nil))
        try roundTrip(GroupCreateParams(name: "g"))
        try roundTrip(GroupParams(group: Self.a))
        try roundTrip(GroupRenameParams(group: Self.a, name: "g"))
        try roundTrip(GroupMoveParams(group: Self.a, before: Self.b))
        try roundTrip(GroupSelectParams(group: Self.a))
        try roundTrip(GroupSelectParams(group: nil))
        try roundTrip(DirectoryListParams(path: "/tmp", hidden: true))
        try roundTrip(DirectoryListParams(path: nil, hidden: false))
        try roundTrip(WorkspaceCreateResult(workspace: Self.a))
        try roundTrip(GroupCreateResult(group: Self.a))
        try roundTrip(DirectoryEntry(name: "wietty", git: true, config: false, workspace: Self.a))
        try roundTrip(DirectoryEntry(name: "x", git: false, config: true, workspace: nil))
        try roundTrip(DirectoryListing(path: "/Users/x/repos", parent: "/Users/x",
                                       entries: [DirectoryEntry(name: "w", git: true, config: true, workspace: nil)],
                                       truncated: true))
        try roundTrip(DirectoryListing(path: "/", parent: nil, entries: [], truncated: false))
    }

    @Test func theWireNamesAreTheSpecs() throws {
        let id = Self.a.uuidString
        #expect(try json(WorkspaceCreateParams(path: "p")) as NSDictionary == ["path": "p"])
        #expect(try json(WorkspaceParams(workspace: Self.a)) as NSDictionary == ["workspace": id])
        #expect(try json(WorkspaceRenameParams(workspace: Self.a, name: "n")) as NSDictionary
                == ["workspace": id, "name": "n"])
        #expect(try json(WorkspaceMoveParams(workspace: Self.a, before: Self.b)) as NSDictionary
                == ["workspace": id, "before": Self.b.uuidString])
        #expect(try json(WorkspaceCollapsedParams(workspace: Self.a, collapsed: false)) as NSDictionary
                == ["workspace": id, "collapsed": false])
        #expect(try json(WorkspaceGroupParams(workspace: Self.a, group: Self.b)) as NSDictionary
                == ["workspace": id, "group": Self.b.uuidString])
        #expect(try json(GroupCreateParams(name: "g")) as NSDictionary == ["name": "g"])
        #expect(try json(GroupParams(group: Self.a)) as NSDictionary == ["group": id])
        #expect(try json(GroupRenameParams(group: Self.a, name: "g")) as NSDictionary == ["group": id, "name": "g"])
        #expect(try json(GroupMoveParams(group: Self.a, before: Self.b)) as NSDictionary
                == ["group": id, "before": Self.b.uuidString])
        #expect(try json(GroupSelectParams(group: Self.a)) as NSDictionary == ["group": id])
        #expect(try json(DirectoryListParams(path: "/", hidden: true)) as NSDictionary
                == ["path": "/", "hidden": true])
        #expect(try json(WorkspaceCreateResult(workspace: Self.a)) as NSDictionary
                == ["workspace": id, "needs_approval": false])
        #expect(try json(GroupCreateResult(group: Self.a)) as NSDictionary == ["group": id])
        #expect(try json(GroupList(groups: [GroupItem(id: Self.a, name: "g")], selected: Self.b)) as NSDictionary
                == ["groups": [["id": id, "name": "g"]], "selected": Self.b.uuidString])
        #expect(try json(DirectoryEntry(name: "n", git: true, config: false, workspace: Self.a)) as NSDictionary
                == ["name": "n", "git": true, "config": false, "workspace": id])
        #expect(try json(DirectoryListing(path: "/a", parent: "/", entries: [], truncated: false)) as NSDictionary
                == ["path": "/a", "parent": "/", "entries": [], "truncated": false])
    }

    @Test func aNilOptionalIsLeftOutAndMeansResetAllOrEnd() throws {
        #expect(try json(WorkspaceRenameParams(workspace: Self.a, name: nil)).keys.contains("name") == false)
        #expect(try json(GroupSelectParams(group: nil)).isEmpty)
        #expect(try json(WorkspaceMoveParams(workspace: Self.a, before: nil)).keys.contains("before") == false)
        #expect(try json(DirectoryListParams(path: nil, hidden: false)).keys.contains("path") == false)
        let rename = try ControlJSON.decode(WorkspaceRenameParams.self,
                                            from: Data(#"{"workspace":"\#(Self.a.uuidString)"}"#.utf8))
        #expect(rename.name == nil)
        let select = try ControlJSON.decode(GroupSelectParams.self, from: Data("{}".utf8))
        #expect(select.group == nil)
    }

    @Test func hiddenAbsentReadsFalse() throws {
        let params = try ControlJSON.decode(DirectoryListParams.self, from: Data(#"{"path":"/tmp"}"#.utf8))
        #expect(params == DirectoryListParams(path: "/tmp", hidden: false))
        let none = try ControlJSON.decode(DirectoryListParams.self, from: Data("{}".utf8))
        #expect(none == DirectoryListParams(path: nil, hidden: false))
    }

    @Test func workspaceCreateResultReadsNeedsApprovalAndDefaultsFalse() throws {
        let bare = try ControlJSON.decode(WorkspaceCreateResult.self,
                                          from: Data(#"{"workspace":"\#(Self.a.uuidString)"}"#.utf8))
        #expect(bare == WorkspaceCreateResult(workspace: Self.a))
        #expect(bare.needsApproval == false)
        let result = WorkspaceCreateResult(workspace: Self.a, needsApproval: true)
        #expect(try json(result)["needs_approval"] as? Bool == true)
        try roundTrip(result)
        #expect(try json(bare)["needs_approval"] as? Bool == false)
    }
}
