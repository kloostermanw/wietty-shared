import Foundation
import Observation

/// What a folder picker needs to browse the serving Mac's folders and add one as a
/// workspace, with no view in it: the listing, the selection, the path field, the
/// hidden folders switch, and the error of the last call that failed.
///
/// Every call that lists carries a number, and an answer that arrives after a later
/// call was made is dropped, so a fast double click never shows the older folder.
@MainActor @Observable
public final class DirectoryBrowserModel {
    public private(set) var listing: DirectoryListing?
    /// The server's message of the last failed call, cleared by the next call that succeeds.
    public private(set) var error: String?
    public private(set) var loading = false
    /// The name of the selected entry in `listing`, or nil for the folder itself.
    public var selection: String?
    /// The text of the path field; set to `listing.path` after each listing.
    public var typedPath = ""
    /// A change lists the current folder again.
    public var showsHidden = false {
        didSet {
            guard showsHidden != oldValue else { return }
            let path: String?
            if let requested {
                path = requested
            } else if let listing {
                path = listing.path
            } else {
                return
            }
            Task { await load(path) }
        }
    }

    /// The folder `add()` would create: the selected entry's path, else the listed folder.
    public var target: String? {
        guard let listing else { return nil }
        guard let selection else { return listing.path }
        return Self.join(listing.path, selection)
    }

    /// False while loading or adding, with no listing, when the selection names no entry of
    /// the listing, or when the target is already a workspace (including one this model added).
    public var canAdd: Bool {
        guard !loading, !adding, let listing, let target else { return false }
        if let selection {
            guard let entry = listing.entries.first(where: { $0.name == selection }) else { return false }
            return !(foldersWithAWorkspace[target] ?? (entry.workspace != nil))
        }
        return !(foldersWithAWorkspace[target] ?? false)
    }

    private let list: @MainActor (String?, Bool) async throws -> DirectoryListing
    private let add: @MainActor (String) async throws -> WorkspaceCreateResult
    @ObservationIgnored private var generation = 0
    /// The path of the latest listing asked for (nil inside is the server's home), so a
    /// change of `showsHidden` lists the folder being gone to, not the one shown.
    @ObservationIgnored private var requested: String??
    private var adding = false
    /// What the serving Mac answered to the last `add()` that succeeded, so a caller can see
    /// that the new workspace's file waits for approval. Nil until one did; a failed `add()`
    /// leaves it as it was.
    public private(set) var lastAdded: WorkspaceCreateResult?
    /// Whether a folder is a workspace, as the listings seen so far said of it. The server
    /// answers for a folder never listed as an entry, and refuses a workspace twice.
    private var foldersWithAWorkspace: [String: Bool] = [:]

    private init(list: @escaping @MainActor (String?, Bool) async throws -> DirectoryListing,
                 resolving add: @escaping @MainActor (String) async throws -> WorkspaceCreateResult) {
        self.list = list
        self.add = add
    }

    /// `create` answers the new workspace's id; `lastAdded` then says it needs no approval.
    public convenience init(list: @escaping @MainActor (String?, Bool) async throws -> DirectoryListing,
                            create: @escaping @MainActor (String) async throws -> UUID) {
        self.init(list: list, resolving: { WorkspaceCreateResult(workspace: try await create($0)) })
    }

    /// As `init(list:create:)`, with a create that answers the whole result.
    public convenience init(list: @escaping @MainActor (String?, Bool) async throws -> DirectoryListing,
                            add: @escaping @MainActor (String) async throws -> WorkspaceCreateResult) {
        self.init(list: list, resolving: add)
    }

    public convenience init(store: WorkspaceStore) {
        self.init(list: { try await store.listDirectory($0, hidden: $1) },
                  add: { try await store.addWorkspace(at: $0) })
    }

    /// Lists the server's home folder.
    public func start() async {
        await load(nil)
    }

    public func open(_ path: String) async {
        await load(path)
    }

    public func enter(_ entry: DirectoryEntry) async {
        guard let listing else { return }
        await load(Self.join(listing.path, entry.name))
    }

    /// Lists the parent of the listed folder. Does nothing at the root.
    public func up() async {
        guard let parent = listing?.parent else { return }
        await load(parent)
    }

    /// Lists the folder in the path field.
    public func goToTyped() async {
        let path = typedPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        await load(path)
    }

    /// Creates a workspace at `target`. On failure sets `error` and returns nil.
    public func add() async -> UUID? {
        guard canAdd, let target else { return nil }
        adding = true
        defer { adding = false }
        do {
            let result = try await add(target)
            foldersWithAWorkspace[target] = true
            lastAdded = result
            error = nil
            return result.workspace
        } catch {
            self.error = Self.message(of: error)
            return nil
        }
    }

    private func load(_ path: String?) async {
        generation += 1
        requested = .some(path)
        let mine = generation
        loading = true
        do {
            let answer = try await list(path, showsHidden)
            guard mine == generation else { return }
            for entry in answer.entries {
                foldersWithAWorkspace[Self.join(answer.path, entry.name)] = entry.workspace != nil
            }
            listing = answer
            typedPath = answer.path
            selection = nil
            error = nil
        } catch {
            guard mine == generation else { return }
            self.error = Self.message(of: error)
        }
        loading = false
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    private static func message(of error: Error) -> String {
        (error as? ControlError)?.message ?? error.localizedDescription
    }
}
