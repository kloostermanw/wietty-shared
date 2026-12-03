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
            guard showsHidden != oldValue, let path = listing?.path else { return }
            Task { await load(path) }
        }
    }

    /// The folder `add()` would create: the selected entry's path, else the listed folder.
    public var target: String? {
        guard let listing else { return nil }
        guard let selection else { return listing.path }
        return Self.join(listing.path, selection)
    }

    /// False while loading, with no listing, or when the target is already a workspace.
    public var canAdd: Bool {
        guard !loading, let listing, let target else { return false }
        if let selection {
            return listing.entries.first { $0.name == selection }?.workspace == nil
        }
        return !(foldersWithAWorkspace[target] ?? false)
    }

    private let list: @MainActor (String?, Bool) async throws -> DirectoryListing
    private let create: @MainActor (String) async throws -> UUID
    private var generation = 0
    /// Whether a folder is a workspace, as the listings seen so far said of it. The server
    /// answers for a folder never listed as an entry, and refuses a workspace twice.
    private var foldersWithAWorkspace: [String: Bool] = [:]

    public init(list: @escaping @MainActor (String?, Bool) async throws -> DirectoryListing,
                create: @escaping @MainActor (String) async throws -> UUID) {
        self.list = list
        self.create = create
    }

    public convenience init(store: WorkspaceStore) {
        self.init(list: { try await store.listDirectory($0, hidden: $1) },
                  create: { try await store.createWorkspace(at: $0) })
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
        guard !typedPath.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        await load(typedPath)
    }

    /// Creates a workspace at `target`. On failure sets `error` and returns nil.
    public func add() async -> UUID? {
        guard canAdd, let target else { return nil }
        do {
            let id = try await create(target)
            error = nil
            return id
        } catch {
            self.error = Self.message(of: error)
            return nil
        }
    }

    private func load(_ path: String?) async {
        generation += 1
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
