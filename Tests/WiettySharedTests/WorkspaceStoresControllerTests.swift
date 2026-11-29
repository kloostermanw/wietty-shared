import Foundation
import Observation
import Testing
@testable import WiettyShared

/// The rule of `sync()`, with stores on `FakeControlLink`, so no test opens a socket.
/// Whether a store was started or stopped is read from its link.
@MainActor
@Suite struct WorkspaceStoresControllerTests {
    /// A controller whose stores are made on fake links, and the links by connection.
    @MainActor
    final class Harness {
        let connections = RemoteConnectionsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                                 secretStore: InMemorySecretStore())
        let links = TestLog<(connection: RemoteConnection, link: FakeControlLink)>()
        let controller: WorkspaceStoresController

        init() {
            let links = links
            controller = WorkspaceStoresController(connections: connections, makeStore: { connection in
                WorkspaceStore(connection: connection, makeLink: {
                    let link = FakeControlLink()
                    links.append((connection, link))
                    return link
                })
            })
        }
    }

    private func connection(id: UUID = UUID(), name: String = "B") -> RemoteConnection {
        RemoteConnection(id: id, name: name, host: "127.0.0.1", port: 1, token: "t")
    }

    @Test func syncStartsAStoreForANewConnection() throws {
        let h = Harness()
        let c = connection()
        h.connections.add(c)

        h.controller.sync()

        let store = try #require(h.controller.stores[c.id])
        #expect(store.connection == c)
        #expect(h.links.count == 1)
        let link = try #require(h.links.all.first?.link)
        #expect(link.starts == 1)
        #expect(link.sent.all == [.hello(protocolVersion: ControlProtocol.version)])
    }

    @Test func syncAgainWithNoChangesKeepsTheSameStoreAndItsLink() throws {
        let h = Harness()
        let c = connection()
        h.connections.add(c)
        h.controller.sync()
        let original = h.controller.stores[c.id]

        h.controller.sync()

        #expect(h.controller.stores[c.id] === original)
        #expect(h.links.count == 1)
        #expect(h.links.all.first?.link.stops == 0)
    }

    @Test func syncAfterEditingAConnectionStopsItsStoreAndStartsANewOne() throws {
        let h = Harness()
        var c = connection(name: "B")
        h.connections.add(c)
        h.controller.sync()
        let original = h.controller.stores[c.id]

        c.name = "B renamed"
        h.connections.update(c)
        h.controller.sync()

        let replacement = try #require(h.controller.stores[c.id])
        #expect(replacement !== original)
        #expect(replacement.connection?.name == "B renamed")
        #expect(h.controller.stores.count == 1)
        let links = h.links.all
        #expect(links.count == 2)
        #expect(links.first?.link.stops == 1)
        #expect(links.last?.link.starts == 1)
        #expect(links.last?.link.stops == 0)
        #expect(links.last?.connection == c)
    }

    @Test func syncAfterRemovingAConnectionStopsAndDropsItsStore() throws {
        let h = Harness()
        let kept = connection(name: "kept")
        let removed = connection(name: "removed")
        h.connections.add(kept)
        h.connections.add(removed)
        h.controller.sync()
        #expect(h.controller.stores.count == 2)

        h.connections.remove(id: removed.id)
        h.controller.sync()

        #expect(h.controller.stores[removed.id] == nil)
        #expect(h.controller.stores[kept.id] != nil)
        let links = h.links.all
        #expect(links.first { $0.connection == removed }?.link.stops == 1)
        #expect(links.first { $0.connection == kept }?.link.stops == 0)
    }

    /// The public initializer makes stores of the connections themselves. This one's
    /// address builds no URL, so its store opens nothing.
    @Test func theControllerOfThePublicInitializerMakesAStorePerConnection() throws {
        let connections = RemoteConnectionsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!,
                                                 secretStore: InMemorySecretStore())
        let c = RemoteConnection(id: UUID(), name: "B", host: "not a host", port: 1, token: "t")
        connections.add(c)
        let controller = WorkspaceStoresController(connections: connections)
        controller.sync()
        let store = try #require(controller.stores[c.id])
        #expect(store.connection == c)
        #expect(store.state == .unreachable)
    }

    /// A view that reads a store through the controller is told when the set of stores
    /// changes and when a store does, with no wrapper in between.
    @Test func theStoresAndWhatTheyHoldAreObservedThroughTheController() async throws {
        let h = Harness()
        let c = connection()
        let changes = TestLog<String>()
        withObservationTracking {
            _ = h.controller.stores
        } onChange: {
            changes.append("stores")
        }
        h.connections.add(c)
        h.controller.sync()
        #expect(changes.all == ["stores"])

        withObservationTracking {
            _ = h.controller.stores[c.id]?.state
        } onChange: {
            changes.append("state")
        }
        let link = try #require(h.links.all.first?.link)
        link.deliver(.hello(protocolVersion: ControlProtocol.version))
        link.deliver(.state(part: ControlPart.workspaces, value: Data("[]".utf8)))
        await link.settled()
        #expect(changes.all == ["stores", "state"])
        #expect(h.controller.stores[c.id]?.state == .connected)
    }
}
