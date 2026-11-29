# wietty-shared

The platform neutral client for [Wietty](https://github.com/kloostermanw/wietty)'s LAN
remote protocol. Shared by the macOS app (which both serves and consumes the protocol) and the
iPadOS client. The terminal stream's messages and framings are used by the serving side of the
macOS app as well, so they are the one definition both ends of a stream speak.

## What is in here

| Type | Responsibility |
| --- | --- |
| `RemoteWorkspace`, `RemoteSession`, `RemoteGit`, `RemoteChecks` | Remote native models, with no local filesystem notion |
| `RemoteSnapshotDecoder` | Decodes a `/control` snapshot into those models, tolerantly |
| `RemoteEndpoints` | Every URL one remote instance exposes |
| `RemoteWorkspaceStore` | One instance's live state: the old `/control` socket, plus REST actions. Replaced by `WorkspaceStore` and removed once both apps have moved |
| `RemoteWorkspacesController` | Maps saved connections to live `RemoteWorkspaceStore`s. Replaced by `WorkspaceStoresController` and removed with its store |
| `ControlMessage`, `ControlCodec`, `ControlProtocol`, `ControlError` | The control channel's messages (protocol version 1) and their WebSocket and Unix socket framings. Used by the server too |
| `Workspace`, `TerminalRow`, `GitState`, `GitChecks` | The `workspaces` state part of the control channel |
| `ControlMethod`, `ControlPart`, `ControlJSON`, and the params and results | The names of the methods and parts, what each method takes and answers, and the one JSON encoder and decoder for both sides |
| `ControlLink`, `WebSocketControlLink` | One connection of the control channel as a protocol, and the one over `WS /control` of another Mac |
| `WorkspaceStore` | One Mac's workspaces and the actions on their terminals, over a `ControlLink`: the handshake, the state, the requests, and the retry after a drop |
| `WorkspaceStoresController` | Maps saved connections to live `WorkspaceStore`s |
| `StreamMessage`, `StreamCodec`, `StreamFrameReader` | The terminal stream's messages (protocol version 2) and their WebSocket and Unix socket framings. Used by the server too; the Unix socket framing only between the macOS app's server and its own pane |
| `TerminalStreamConnection` | One session's `/attach` stream, in both directions, bound to no actor. Accepts messages up to `StreamProtocol.maxMessageSize` (64 MiB) |
| `GridOwnership` | Whether this viewer's claim is the grid in force, counted from the claims sent and the resizes received |
| `RemoteTerminalConnection` | The same stream for a terminal view on the main actor, in repaint mode. The iPadOS client uses it; the macOS app uses `TerminalStreamConnection` directly |
| `RemoteConnection`, `RemoteConnectionsStore`, `SecretStore` | Saved connections, with tokens in the Keychain |

The protocol itself is documented in the macOS repo, at `docs/remote-access.md`.

## Requirements

iOS 17, macOS 14. Nothing outside Foundation, Observation, Combine, and Security, so the package
builds for either platform without conditionals.

## Tests

```sh
swift test
```

## SwiftUI note

`WorkspaceStore`, `WorkspaceStoresController` and `RemoteConnectionsStore` use the `@Observable`
macro. A view that reads one of them is redrawn when what it read changes, also when it reached a
store through `WorkspaceStoresController.stores`, so no subview per store is needed. Hold one with
`@State` or pass it as a plain property. `@ObservedObject`, `@StateObject` and `@EnvironmentObject`
do not accept these types: `RemoteConnectionsStore` was an `ObservableObject` before 2.0.0, and a
consumer that held it that way has to change.

`RemoteWorkspaceStore` and `RemoteWorkspacesController` still conform to `ObservableObject`, as they
did when the package supported iOS 16, and stay that way until they are removed. Nested
`ObservableObject` changes do not propagate, so render each connection's UI from a subview that
observes its own `RemoteWorkspaceStore`.

## Consuming this package

A few things are easy to get wrong because nothing in the type system enforces them.

The control channel (`WorkspaceStore`):

- `workspaces` is the last state the store was sent, and it is current only while `state` is
  `.connected` on a store that runs. A drop does not clear it. `stop()` leaves both `state` and
  `workspaces` as they were, so on a stopped store both are stale, also a `state` that still
  reads `.connected`. Gate any UI that acts on `workspaces` on `state`, and do not show a store
  you stopped, or a Mac that is gone shows its terminals as live.
- Call `WorkspaceStoresController.sync()` once at launch and again after every add, edit, or
  remove of a connection. Nothing enforces this, and a missed call fails silently.
- Every action is `async throws` and waits for the server's answer. It throws a `ControlError`:
  the server's own (`not-found`, `invalid`, `failed`, `unknown-method`, with a message worth
  showing as it is), or one the store makes, `timeout` after 15 seconds with no answer,
  `connection-lost` when the link closed first or there is none, and `invalid` for a request too
  large to send or an answer that could not be read. When an action returns, `workspaces`
  already holds the state the action produced.
- Cancelling the task that awaits an action does not withdraw the request. The server still
  carries it out, and the action returns with the response, or throws when the request times
  out or the connection is lost.
- A request that times out closes the connection. The link has no ping, so a Mac that vanished
  without closing is only noticed this way. Every other request in flight then fails with
  `connection-lost`, and the store connects again as after any drop.
- Attach to the session `activate(terminal:)` and `restart(terminal:)` return, not to the one the
  row carried before. Every method names a row by the row's id, never by a session id.
- `stop(terminal:)` ends a row's program and keeps the row, where `close(terminal:)` removes the
  row as well. Neither is `stop()`, which ends the store's own connection.
- `.unauthorized` and `.incompatible(server:client:)` are final: the store does not try again
  until it is stopped and started, or replaced through `sync()` after the connection was edited.
  `.unreachable` is retried every 2 seconds, except for a connection whose address builds no URL.
- After a drop the store asks `GET /api/hello` why. 401 is `.unauthorized`. 404 is
  `.incompatible(server: 0, client:)`: the server has no such route, so it predates the control
  channel, and 0 stands for the version it does not have. Otherwise `server` is the version the
  server named in its `hello`. Anything else, and no answer, is `.unreachable`.
- The handshake has a deadline. A connection that has not made the store `.connected` within
  the request timeout (15 seconds) of being opened, because the server never said `hello` or
  never sent its first `workspaces` part, is closed and handled as a drop. A Mac that still
  serves the old control socket ends up `.incompatible` with `server: 0` this way.
- A local store (one made with `makeLink` and no probe) cannot tell why its link dropped, so it is
  `.unreachable` at once and tries again after the retry delay.
- Cancelling the task that reads `ControlLink.events` ends the stream without `.closed` and does
  not close the link. Whoever owns a link closes it with `stop()`.

The old control socket (`RemoteWorkspaceStore`) and the terminal stream:

- `workspaces` is only meaningful while `state == .connected`. `RemoteWorkspaceStore` does not
  clear the last good snapshot on a drop, so a disconnected store still holds it indefinitely.
  Gate any UI built from `workspaces` on `state`. The obvious implementation, a list bound
  straight to `store.workspaces` with a status badge beside it, would show a dead remote's
  sessions as live forever and let the user tap into an attach socket that ends immediately.
- Call `RemoteWorkspacesController.sync()` once at launch and again after every add, edit, or
  remove of a connection. Nothing enforces this, and a missed call fails silently: a newly added
  connection's section never appears, or an edited connection keeps talking to its old address.
- Attach to the session id `activate(refId:)` returns, not to the one the row already carried.
  A row whose serving instance has no live session for it (never opened, or relaunched since)
  gets a new session, and the id it had before is the dead one. Every other action on the store
  is fire and forget because the next snapshot reconciles it a few hundred milliseconds later;
  a click cannot wait that long without attaching to the wrong session, which is why this one
  is `async` and answers.
- `stopSession(sessionId:)` ends a session on the serving instance and keeps its row, where
  `close(sessionId:)` removes the row as well. It is not `stop()`, which ends this store's own
  connection. The call exists since 1.2.0 of this package. The route it posts to
  (`POST /api/sessions/{sid}/stop`) is the server's, and exists since the Wietty for macOS that
  serves it. An older serving instance answers 404, which shows up in
  `lastActionError` as "Action failed (404).", the same as a session no row carries any more.
- Handle every `TerminalEndReason`. `serverTooOld` means the Mac speaks an older protocol than
  this client and needs updating; `refused` carries the server's own code and message, worth
  showing as is. Reconnecting can help only after `connectionLost`; after `sessionEnded`,
  `serverTooOld` or `refused` it cannot.
- `onEnded` fires at most once per `start()`, and never because you called `stop()`. Calling
  `start()` again before a queued `onEnded` was delivered drops that `onEnded`, so reconnect from
  `onEnded`, not blindly.
- After `stop()` returns, nothing is delivered if `stop()` was called on the callback queue (from
  a callback, or on the main actor for `RemoteTerminalConnection`). Called from any other thread,
  at most one callback that was already about to run may still run.
- A snapshot arrives as one message, and with real history it is larger than URLSession's
  default limit of 1 MiB. Its size depends on the content and on the serving Mac's history
  setting: at that setting's ceiling of 100,000 lines, ordinary output is some megabytes to
  about 12 MB, and 34 MB was measured for densely coloured output (the figures are in the macOS
  repo's `docs/remote-access.md`). `TerminalStreamConnection` raises its
  socket's limit to `StreamProtocol.maxMessageSize`, 64 MiB, the same limit `StreamFrameReader`
  applies on the Unix socket. Anything else that opens an `/attach` socket must do the same.
- `StreamFrameReader.failure` (1.1.0) is set as soon as the append that met a bad frame has
  returned its earlier messages, so a server need not wait for the next read to learn the stream
  is broken. It is nil on a sound stream and after a skipped frame of an unknown type.
  `StreamCodec.checkedSocketFrame(for:maxPayload:)` is `socketFrame(for:)` plus a size check that
  throws `.frameTooLarge` for a payload the reader would refuse; `socketFrame(for:)` is unchanged.
- Set the callbacks before `start()`: `TerminalStreamConnection` reads them on its callback queue
  without a lock. Any callback queue works, a concurrent one included, because the connection
  wraps it in a serial queue of its own. Messages always arrive in order and one at a time, and the
  next one is read from the socket only after the callback for the current one has returned. A slow
  callback therefore holds back the socket, which is what lets the server's bound and resync work.
  A callback that hands its work to a task and returns at once gives that up.
- Input typed after `start()` and before the server's hello has been accepted is held, not lost:
  up to 64 KiB in order (the oldest bytes go first beyond that). Every claim is held too, in
  order and never merged, because the server answers each claim once and `GridOwnership` counts
  each claim made; at most 64 are kept, the oldest dropped first, so a caller making more than 64
  claims before a hello would over count its unanswered claims. When the hello is accepted the
  held claims and then the held input are written, before anything sent later. If the stream
  ends instead, they are discarded. Before `start()` and after an end, `send` and `claim` write
  and hold nothing.
- Nested `ObservableObject` changes do not propagate. A view that only observes
  `RemoteWorkspacesController` will not redraw when one of its stores changes. Render each
  connection's UI from a subview that observes its own `RemoteWorkspaceStore` as an
  `@ObservedObject`, or snapshots arriving on a socket will never redraw anything.
