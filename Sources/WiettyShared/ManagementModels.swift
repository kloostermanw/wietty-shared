import Foundation

// The messages of workspace and group management. A nil optional is left out on the
// wire, so a rename with no `name` resets the name, a select with no `group` selects
// All, and a move with no `before` moves to the end.

/// One group, as the `groups` part lists it.
public struct GroupItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// The `groups` part: the groups in the server's order and the selected one.
public struct GroupList: Codable, Equatable, Sendable {
    public var groups: [GroupItem]
    /// Nil means All.
    public var selected: UUID?

    public init(groups: [GroupItem], selected: UUID? = nil) {
        self.groups = groups
        self.selected = selected
    }
}

/// The params of `workspace.create`. A leading `~` is expanded by the server.
public struct WorkspaceCreateParams: Codable, Equatable, Sendable {
    public var path: String

    public init(path: String) {
        self.path = path
    }
}

/// The params of `workspace.delete`.
public struct WorkspaceParams: Codable, Equatable, Sendable {
    public var workspace: UUID

    public init(workspace: UUID) {
        self.workspace = workspace
    }
}

/// The params of `workspace.rename`.
public struct WorkspaceRenameParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    /// Nil resets the name.
    public var name: String?

    public init(workspace: UUID, name: String? = nil) {
        self.workspace = workspace
        self.name = name
    }
}

/// The params of `workspace.move`.
public struct WorkspaceMoveParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    /// The workspace to move in front of. Nil moves to the end.
    public var before: UUID?

    public init(workspace: UUID, before: UUID? = nil) {
        self.workspace = workspace
        self.before = before
    }
}

/// The params of `workspace.set_collapsed`.
public struct WorkspaceCollapsedParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    public var collapsed: Bool

    public init(workspace: UUID, collapsed: Bool) {
        self.workspace = workspace
        self.collapsed = collapsed
    }
}

/// The params of `workspace.set_group`.
public struct WorkspaceGroupParams: Codable, Equatable, Sendable {
    public var workspace: UUID
    /// Nil removes the workspace from its group.
    public var group: UUID?

    public init(workspace: UUID, group: UUID? = nil) {
        self.workspace = workspace
        self.group = group
    }
}

/// The params of `group.create`.
public struct GroupCreateParams: Codable, Equatable, Sendable {
    public var name: String

    public init(name: String) {
        self.name = name
    }
}

/// The params of `group.delete`.
public struct GroupParams: Codable, Equatable, Sendable {
    public var group: UUID

    public init(group: UUID) {
        self.group = group
    }
}

/// The params of `group.rename`.
public struct GroupRenameParams: Codable, Equatable, Sendable {
    public var group: UUID
    public var name: String

    public init(group: UUID, name: String) {
        self.group = group
        self.name = name
    }
}

/// The params of `group.move`.
public struct GroupMoveParams: Codable, Equatable, Sendable {
    public var group: UUID
    /// The group to move in front of. Nil moves to the end.
    public var before: UUID?

    public init(group: UUID, before: UUID? = nil) {
        self.group = group
        self.before = before
    }
}

/// The params of `group.select`.
public struct GroupSelectParams: Codable, Equatable, Sendable {
    /// Nil selects All.
    public var group: UUID?

    public init(group: UUID? = nil) {
        self.group = group
    }
}

/// The params of `fs.list`.
public struct DirectoryListParams: Codable, Equatable, Sendable {
    /// Nil starts at the server user's home folder.
    public var path: String?
    /// Whether folders whose name starts with a dot are listed.
    public var hidden: Bool

    public init(path: String? = nil, hidden: Bool = false) {
        self.path = path
        self.hidden = hidden
    }

    private enum CodingKeys: String, CodingKey { case path, hidden }

    /// An absent `hidden` reads false.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
    }
}

/// The result of `workspace.create`.
public struct WorkspaceCreateResult: Codable, Equatable, Sendable {
    public var workspace: UUID
    /// The new workspace's file left lines waiting for approval. An absent value reads false.
    public var needsApproval: Bool

    public init(workspace: UUID, needsApproval: Bool = false) {
        self.workspace = workspace
        self.needsApproval = needsApproval
    }

    private enum CodingKeys: String, CodingKey { case workspace, needsApproval }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try container.decode(UUID.self, forKey: .workspace)
        needsApproval = try container.decodeIfPresent(Bool.self, forKey: .needsApproval) ?? false
    }
}

/// The result of `group.create`.
public struct GroupCreateResult: Codable, Equatable, Sendable {
    public var group: UUID

    public init(group: UUID) {
        self.group = group
    }
}

/// One folder of an `fs.list` answer.
public struct DirectoryEntry: Codable, Equatable, Sendable {
    public var name: String
    /// The folder holds a `.git` entry.
    public var git: Bool
    /// The folder holds a `wietty.json`.
    public var config: Bool
    /// The workspace already at this path. Nil when there is none.
    public var workspace: UUID?

    public init(name: String, git: Bool, config: Bool, workspace: UUID? = nil) {
        self.name = name
        self.git = git
        self.config = config
        self.workspace = workspace
    }
}

/// The result of `fs.list`.
public struct DirectoryListing: Codable, Equatable, Sendable {
    public var path: String
    /// Nil at the root.
    public var parent: String?
    public var entries: [DirectoryEntry]
    /// More folders exist than `entries` holds.
    public var truncated: Bool

    public init(path: String, parent: String? = nil, entries: [DirectoryEntry], truncated: Bool = false) {
        self.path = path
        self.parent = parent
        self.entries = entries
        self.truncated = truncated
    }
}
