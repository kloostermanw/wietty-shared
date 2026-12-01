import Foundation
import Observation

/// Maps saved `RemoteConnection`s to live `WorkspaceStore`s: starts a store for each new
/// connection, replaces the store of a connection whose id was kept and whose details
/// changed, and stops and drops the store of a connection that was removed. Callers
/// render one section per entry of `stores`, and call `sync()` once at launch and after
/// every add, edit or remove of a connection.
///
/// Both this type and its stores are `@Observable`, so a view that reads a store through
/// `stores` is redrawn when that store changes. No subview per store is needed for that.
@MainActor @Observable
public final class WorkspaceStoresController {
    public private(set) var stores: [UUID: WorkspaceStore] = [:]

    @ObservationIgnored private let connections: RemoteConnectionsStore
    @ObservationIgnored private let makeStore: @MainActor (RemoteConnection) -> WorkspaceStore

    public convenience init(connections: RemoteConnectionsStore) {
        self.init(connections: connections, makeStore: { WorkspaceStore(connection: $0) })
    }

    /// Internal: `makeStore` makes the store of a connection, so the tests can hand in
    /// stores that open no socket.
    init(connections: RemoteConnectionsStore, makeStore: @escaping @MainActor (RemoteConnection) -> WorkspaceStore) {
        self.connections = connections
        self.makeStore = makeStore
    }

    public func sync() {
        let ids = Set(connections.connections.map(\.id))
        for connection in connections.connections {
            if let existing = stores[connection.id], existing.connection == connection { continue }
            stores[connection.id]?.stop()
            let store = makeStore(connection)
            stores[connection.id] = store
            store.start()
        }
        for (id, store) in stores where !ids.contains(id) {
            store.stop()
            stores[id] = nil
        }
    }
}
