# wietty-shared

The platform neutral client for [Wietty](https://github.com/kloostermanw/wietty)'s LAN
remote protocol. Shared by the macOS app (which both serves and consumes the protocol) and the
iPadOS client. The terminal stream's messages and framings are used by the serving side of the
macOS app as well, so they are the one definition both ends of a stream speak.

## What is in here

| Type | Responsibility |
| --- | --- |
| `RemoteEndpoints` | The URLs of one remote instance a client opens: the control channel, its probe (`GET /api/hello`) and a session's `/attach` stream |
| `ControlMessage`, `ControlCodec`, `ControlProtocol`, `ControlError` | The control channel's messages (protocol version 1) and their WebSocket and Unix socket framings. Used by the server too |
| `Workspace`, `TerminalRow`, `GitState`, `GitChecks` | The `workspaces` state part of the control channel |
| `GroupList`, `GroupItem` | The `groups` state part of the control channel (2.2.0) |
| `JobWorkspace`, `JobRow`, `JobState`, `JobKind`, `JobRef`, `LogChunk` | The `jobs` state part of the control channel, the name of one process, test or check, and the `log` message (2.3.0) |
| `WorkspaceConfigState`, `ProcessDefinition`, `TestDefinition`, `CheckDefinition`, `AgentRowDefinition`, `TerminalRowDefinition`, `ProcessValue`, `TestValue`, `CheckValue`, `ConfigItemValue`, `ConfigRowKind` and the `Config...Params` | The `config` state part of the control channel (what each workspace's `wietty.json` says, whether it is in sync and which lines wait for approval) and the params of the `config.*` methods (2.4.0) |
| `ServerSettings`, `CheckIntervalsValue`, `RemoteAccessState`, `MCPState`, `SettingsUpdateParams`, `CheckIntervalsChange`, `RemoteAccessResult`, `AgentCreateParams`, `AgentCreateResult`, `AgentUpdateParams`, `AgentMoveParams`, `AgentParams` | The `settings` state part of the control channel (the serving Mac's scrollback, check intervals, notification source, remote access and MCP server) and the params and results of the `settings.*` and `agent.*` methods (2.5.0) |
| `ServerInfo` | Who serves, the `server` object of the `settings` part, and the name of the `server.stop` method (2.8.0) |
| `ServerNotice`, `NoticeParams` | The `notices` state part of the control channel (the failures of the serving Mac that nobody waits for) and the params of `notice.dismiss` (2.6.0) |
| `ControlMethod`, `ControlPart`, `ControlJSON`, and the params and results | The names of the methods and parts, what each method takes and answers, and the one JSON encoder and decoder for both sides |
| `ControlLink`, `WebSocketControlLink` | One connection of the control channel as a protocol, and the one over `WS /control` of another Mac |
| `ControlEvent`, `ProgramStatus`, `Agent` | What a server tells every connection as it happens (bell, notification, program status, attention cleared, show terminal), the status of a row's program, and one of the serving Mac's agents |
| `WorkspaceStore` | One Mac's workspaces, groups, agents, jobs, config, settings and events, the actions on their terminals and jobs, the management of workspaces and groups, the reading and editing of each workspace's config, and (for the serving Mac's own window) the reading and changing of its settings and its agents list and of the notices it keeps for that window, over a `ControlLink`: the handshake, the state, the requests, and the retry after a drop |
| `DirectoryBrowserModel` | What a folder picker needs to browse the serving Mac's folders and add one as a workspace (2.2.0), with no view in it |
| `LogFeed`, `LogLines`, `LogFeedLine` | A feed of one job's log for a view that shows it, and the rule of a `log` message as a plain value (2.3.0), with no view in it |
| `WorkspaceStoresController` | Maps saved connections to live `WorkspaceStore`s |
| `StreamMessage`, `StreamCodec`, `StreamFrameReader` | The terminal stream's messages (protocol version 2) and their WebSocket and Unix socket framings. Used by the server too; the Unix socket framing only between the macOS app's server and its own pane |
| `TerminalStreamConnection` | One session's `/attach` stream, in both directions, bound to no actor. Accepts messages up to `StreamProtocol.maxMessageSize` (64 MiB) |
| `GridOwnership` | Whether this viewer's claim is the grid in force, counted from the claims sent and the resizes received |
| `RemoteTerminalConnection` | The same stream for a terminal view on the main actor, in repaint mode. The iPadOS client uses it; the macOS app uses `TerminalStreamConnection` directly |
| `RemoteConnection`, `RemoteConnectionsStore`, `SecretStore` | Saved connections, with tokens in the Keychain |
| `TerminalProfileSettings` | The params of `terminal.set_profile`: what this Mac's window says a terminal answers a program with (2.7.0). The server validates it |

The protocol itself is documented in the macOS repo, at `docs/remote-access.md`.

## Requirements

iOS 17, macOS 14. Nothing outside Foundation, Observation, and Security, so the package
builds for either platform without conditionals.

## Tests

```sh
swift test
```

## SwiftUI note

`WorkspaceStore`, `WorkspaceStoresController`, `RemoteConnectionsStore`, `DirectoryBrowserModel` and
`LogFeed` use the `@Observable` macro. A view that reads one of them is redrawn when what it read
changes, also when it reached a store through `WorkspaceStoresController.stores`, so no subview per
store is needed. Hold one with `@State` or pass it as a plain property. `@ObservedObject`,
`@StateObject` and `@EnvironmentObject` do not accept these types: `RemoteConnectionsStore` was an
`ObservableObject` before 2.0.0, and a consumer that held it that way has to change.

## Consuming this package

A few things are easy to get wrong because nothing in the type system enforces them.

The control channel (`WorkspaceStore`):

- `workspaces` is the last state the store was sent, and it is current only while `state` is
  `.connected` on a store that runs. A drop does not clear it. `stop()` leaves both `state` and
  `workspaces` as they were, so on a stopped store both are stale, also a `state` that still
  reads `.connected`. Gate any UI that acts on `workspaces` on `state`, and do not show a store
  you stopped, or a Mac that is gone shows its terminals as live.
- `connecting` is the first connect's (and a probing store's), not a retry's of a store with no
  probe: such a store says `unreachable` at its drop and keeps it until a retry's handshake
  completes.
- Call `WorkspaceStoresController.sync()` once at launch and again after every add, edit, or
  remove of a connection. Nothing enforces this, and a missed call fails silently.
- Every action is `async throws` and waits for the server's answer. It throws a `ControlError`:
  the server's own (`not-found`, `invalid`, `failed`, `unknown-method`, with a message worth
  showing as it is), or one the store makes, `timeout` after 15 seconds with no answer,
  `connection-lost` when the link closed first or there is none, and `invalid` for a request too
  large to send or an answer that could not be read. When an action returns, `workspaces` (and,
  for a group action, `groups`) already holds the state the action produced.
- Cancelling the task that awaits an action does not withdraw the request. The server still
  carries it out, and the action returns with the response, or throws when the request times
  out or the connection is lost.
- Do not have more than 64 requests waiting on one store. The server handles one request of
  a connection at a time, and at most 64 more may wait behind one whose handler suspends. One
  more and the server closes the connection with no answer to any of them: every request in
  flight throws `connection-lost` and the store connects again as after any drop. The store
  does not cap or queue what it sends, so an action over many terminals at once has to
  throttle its own calls.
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
- `events` (2.1.0) is one `AsyncStream<ControlEvent>` per store, made once and finished when the
  store is deinitialized, so it outlives links and reconnects. Give it one reader. It buffers
  the newest 256 events while nobody reads, so a client that does not read it costs nothing. Both
  apps read it: the Mac's window and the iPad app turn events into notifications. An event is not state and a reconnect replays none: what is still open shows as
  `needs_attention` and `status` on the rows. The server sends the state an event follows before
  the event, so read `workspaces` when an event arrives, not what the event carries beyond its
  row. An event of a name or value this version cannot read is skipped.
- `agents` (2.1.0) is the serving Mac's agent list, replaced by every `agents` part and kept
  across a drop. It may be empty against a Mac of 2.0.0, which sends none. Only the
  `workspaces` part makes the store `.connected`, never `agents`.
- `openTerminal(in:kind:agent:arguments:)` takes an agent and its arguments (nil arguments are
  the agent's defaults, an empty string the bare command), and `rename(terminal:to:)`,
  `send(terminal:text:)` and `clearAttention(terminal:)` are new. `send` throws `invalid` for
  text that would not fit the 4 MiB message limit, and sends nothing.
- `groups` (2.2.0) is the `groups` part: the groups in the server's order and the selected one
  (`nil` is All). It is nil until a part arrives, replaced by every part, and kept across a drop
  and a reconnect, as `agents` is. Only the `workspaces` part makes the store `.connected`.
- `supportsManagement` (2.2.0) is true once a `groups` part has arrived, which only a server of
  2.2.0 or later sends. Offer nothing that adds, deletes, renames, moves or groups a workspace, or
  that browses folders, unless it is true. A 2.1.0 server answers those requests with
  `unknown-method`, and its rows decode with `path` empty, `group` nil, `collapsed` false and
  `customName` false. A client that asks anyway handles the `ControlError` like any other.
- A management request throws a `ControlError` with the server's own words. Do not look for the
  path or the name you sent in the message: the server does not quote them, except that `fs.list`
  may name the folder it was asked for.
- Cancelling the task that reads `ControlLink.events` ends the stream without `.closed` and does
  not close the link. Whoever owns a link closes it with `stop()`.
- `supportsJobs` (2.3.0) is true once a `jobs` part has arrived, which only a server of 2.3.0 or
  later sends, and `jobs` is kept across a drop, as `groups` is. Offer no process, test, check or
  log unless it is true. A 2.2.0 server answers the `job.*` and `log.*` requests with
  `unknown-method`, and a `LogFeed` of a store without it sends nothing and is never `loading`.
- Stop a `LogFeed` you no longer show. A feed that is released while started unsubscribes too, but
  only on the main actor's next turn, and a view that keeps a feed it hides keeps its subscription
  and its traffic. `stop()` unsubscribes at once, and a second call does nothing.
- Have at most 8 started feeds on one store. The server holds at most 8 log subscriptions per
  connection (`ControlProtocol.maxLogSubscriptions`), and every feed of a store shares its
  connection. The ninth is refused with `invalid`, and that feed's `error` holds the server's
  message. The store does not count them for you. A feed stopped and started again before the
  answer to its first subscribe holds two subscriptions for a moment, until that answer arrives
  and the store lets go of it.
- `supportsConfig` (2.4.0) is true once a `config` part has arrived, which only a server of 2.4.0 or
  later sends, and `config` is kept across a drop, as `jobs` is. Gate everything of config on it:
  the markers, the approval sheet and every `config.*` request. A 2.3.0 server answers those
  requests with `unknown-method`.
- A workspace whose `config(of:)` has `pending` that is not empty has definitions that are not the
  file's: the lines that wait for approval are not what runs. Edit nothing while `pending` is not
  empty. An edit throws `invalid`, with the server's own words, while sync is off, while approval
  is pending and when the file cannot be read (`error`). Do not look for a name or a line you sent
  in the message.
- Approve with the lines you showed: `approveConfig(of:commands:)` takes `pending` as the user saw
  it, and the server approves exactly those. A line that came into `pending` after you showed it
  stays pending.
- `ControlMessage` (2.3.0) has a new case, `log`, so a switch over it with no default must handle
  it. Code that only builds against the store is unaffected.
- `settings` (2.5.0) is the serving Mac's settings, and `supportsSettings` is true once a `settings`
  part has arrived. Gate everything of settings on `supportsSettings`, which only the store of the
  serving Mac's own window has (its Unix socket). A store of another Mac, over a WebSocket, never
  gets the part and has its requests answered `unknown-method`. That holds for the four agent
  requests too (`createAgent`, `updateAgent`, `moveAgent`, `deleteAgent`): every client gets the
  `agents` part, but only where `supportsSettings` may it offer to change the list. A port that is in use is a success
  of the request and an error in the state: `updateSettings(_:)` returns, and the failure shows in
  `settings.remote.error` or in `settings.mcp` with `status` `failed` and its `message`.
  `restartMCP()` returns at once, before the restart is done, so read its outcome from
  `settings.mcp` as well. A change is saved before it takes effect: when the server cannot write
  its settings file the request throws `failed` and nothing changed, so put the control back to
  what the state says. A number out of range is clamped by the server and answered as a success,
  so draw the value of the `settings` part, not the one that was sent. The part a change causes
  arrives before the request returns.
- `notices` (2.6.0) is the serving Mac's open notices, a failure nobody waits for, and
  `supportsNotices` is true once a `notices` part has arrived (an empty list is a part). Gate
  everything of notices on `supportsNotices`, which only the store of the serving Mac's own window
  has (its Unix socket). A store of another Mac never gets the part and has `dismissNotice(_:)`
  answered `unknown-method`. Show a notice until it is dismissed, and dismiss it with
  `dismissNotice(_:)`. `TerminalRow.ended` is true when the row's terminal has ended (the serving
  Mac sends an empty `jobName`). It is not `exited`, which is also true for an agent that is back
  at its shell.
- `settings.server` (2.8.0) says who serves: a `ServerInfo` with the server's `build` identity and
  its `setupError`, or nil. Read a nil as unknown, which is what a server before 2.8.0 sends.
  `stopServer()` asks the serving process to stop and throws the server's `ControlError`
  unchanged. Like the rest of settings it is for the store of the serving Mac's own window only.

The terminal stream:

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

## Added in 2.1.0

Everything is an addition, and nothing public is removed. The control channel stays at protocol
version 1, and a 2.0.0 client keeps working against a Mac that sends the new parts: it skips the
frames and fields it does not know.

- The `event` message and `ControlEvent`: what the server tells every connection as it happens
  (bell, notification, program status, attention cleared, show terminal).
- A row's `status`, of the type `ProgramStatus`.
- The `agents` part and `Agent`: the serving Mac's agent list.
- The methods `terminal.rename`, `terminal.send` and `terminal.clear_attention`, and
  `terminal.open` with an agent and its arguments.
- On `WorkspaceStore`: `agents`, `events`, and the four requests `rename(terminal:to:)`,
  `send(terminal:text:)`, `clearAttention(terminal:)` and `openTerminal(in:kind:agent:arguments:)`.
  The notes on them are under the control channel above.

One change can break a build: `ControlMessage` has a new case, `event`, so a client that switches
over `ControlMessage` exhaustively without a default must handle it. Code that only builds against
the store, as the iPad app does, is unaffected.

## Added in 2.2.0

Everything is an addition, and nothing public is removed. The control channel stays at protocol
version 1. A 2.1.0 client decodes a 2.2.0 server's state, skipping the part and the fields it does
not know, and a 2.2.0 client decodes a 2.1.0 server's state, with the defaults below.

- Twelve methods, with their params and results: `workspace.create`, `workspace.delete`,
  `workspace.rename`, `workspace.move`, `workspace.set_collapsed`, `workspace.set_group`,
  `group.create`, `group.rename`, `group.delete`, `group.move`, `group.select` and `fs.list`.
  A nil optional param is left out on the wire, and it means something: a rename with no `name`
  resets the name, a move with no `before` moves to the end, a `set_group` with no `group` removes
  the workspace from its group, and a `group.select` with no `group` selects All. `workspace.create`
  and `fs.list` take a leading `~`, which the server expands.
- The `groups` part: `GroupList` holds the `GroupItem`s in the server's order and the selected
  group's id (`nil` is All).
- Four fields on `Workspace`: `path` (the folder on the serving Mac), `group` (the group's id),
  `collapsed` and `customName` (the name was set by a rename). Against a 2.1.0 server, which sends
  none of them, they read `""`, `nil`, `false` and `false`. On the wire `customName` is
  `custom_name`, because `ControlJSON` writes snake case keys.
- On `WorkspaceStore`: `groups`, `supportsManagement`, and the twelve requests
  `createWorkspace(at:)`, `deleteWorkspace(_:)`, `renameWorkspace(_:to:)`,
  `moveWorkspace(_:before:)`, `setCollapsed(_:_:)`, `setGroup(of:to:)`, `createGroup(named:)`,
  `renameGroup(_:to:)`, `deleteGroup(_:)`, `moveGroup(_:before:)`, `selectGroup(_:)` and
  `listDirectory(_:hidden:)`. The two creates answer with the new id, and `listDirectory`
  with a `DirectoryListing` of the folders (`DirectoryEntry`: its name, whether it holds a `.git`
  or a `wietty.json`, and the workspace already at that path).
- `DirectoryBrowserModel`, for both apps' folder pickers. It holds the `listing`, the last `error`
  (the server's message, cleared by the next call that succeeds), `loading`, the `selection` (an
  entry's name, or nil for the folder itself), the `typedPath` of the path field and `showsHidden`
  (a change lists the folder again). `start()`, `open(_:)`, `enter(_:)`, `up()` and `goToTyped()`
  list; `add()` creates a workspace at `target` (the selected entry, else the listed folder) and
  answers with its id, or sets `error` and answers nil. It also answers nil, asking the server
  nothing, when `canAdd` is false. `canAdd` is false while loading or adding, with no listing, for a
  selection that names no entry, and for a folder the listings seen so far showed as a workspace or
  this model added. An answer to a listing that comes after a later one was asked for is dropped.
  The model is made with two closures, or with `init(store:)`, which wires them to
  `listDirectory(_:hidden:)` and `createWorkspace(at:)`. It is `@MainActor` and imports no UI
  framework.

Nothing breaks a build: no case was added to an existing enum.

## Added in 2.3.0

Everything is an addition, and nothing public is removed. The control channel stays at protocol
version 1. A 2.2.0 client decodes a 2.3.0 server's state, skipping the `jobs` part, and never
receives a `log` message, because it never subscribes. A 2.3.0 client against a 2.2.0 server gets
no `jobs` part, so `supportsJobs` is false and it offers nothing of this release.

- The `jobs` part (`ControlPart.jobs`): one `JobWorkspace` per workspace of the `workspaces` part,
  in its order, with its `processes`, `tests` and `checks`, each a list of `JobRow`. A workspace
  whose `wietty.json` is not approved, or has none, has three empty lists. A row has its `name`
  (the definition's key in `wietty.json`), its `state` (`JobState`: `idle`, `starting`, `running`,
  `stopping`, `finished`, `failed` or `orphaned`; a state this version does not know reads as
  `idle`), `exitCode` (only with `failed`, and -1 for a launch that was blocked or refused), `kind`
  (processes only: `long_running`, `daemon` or `short_running`), `logEnd` (the number after the
  last line of its log, so a client sees new output without subscribing; while only a log moves, a
  server sends the part at most four times a second, so `logEnd` can be up to 250 ms behind a
  `log` message), and, for a check,
  `actionNeeded`, `message` and `detail` (all nil before its first run). `JobRef` names one
  definition by its `workspace`, its `kind` (`JobKind`: `process`, `test` or `check`) and its
  `name`. It never carries a command, and no method does.
- Eight methods, with their params and results. `job.start`, `job.stop`, `job.restart`,
  `job.kill` and `job.clear_log` take a `JobRef` and answer `{}`. `job.run_all_tests` takes
  `WorkspaceJobsParams` and answers `RunAllTestsResult`, the number of tests it started.
  `log.subscribe` takes a `JobRef` and answers `LogSubscribeResult`, the subscription's id, unique
  per connection. `log.unsubscribe` takes `LogUnsubscribeParams` and answers `{}`, or `not-found`
  for an id it does not know. `not-found` on a `job.*` method means the workspace or the
  definition does not exist; `invalid` is a start of something running, a restart of a test or a
  check, or a ninth subscription. The messages are the server's own words and never repeat the
  name that was sent.
- The `log` message (`ControlMessage.log`, `LogChunk`): `subscription`, `first`, `from`, `lines` and
  `gone` (absent on the wire unless true). The rule: a client holds lines numbered from `first` on,
  and on each message it drops every line below `first`, then replaces every line from `from` on
  with `lines` (`lines[0]` is line `from`). That one rule covers the history (the first message
  after the response, with `from` equal to `first`), appended output, the overwritten open line, the
  trimming of the oldest lines and a clear. A line keeps its number for the life of the job on the
  serving Mac, a clear included, so `logEnd` only grows. A message with `gone` is the last of its
  subscription: the job no longer exists, and the server has dropped the subscription. A client
  changes no lines for it and keeps what it held. The JSON of one message stays under 1 MiB
  (`ControlProtocol.maxLogMessageSize`), so the history and a burst of output come as many messages
  as that takes, in order. A connection holds at most 8 subscriptions
  (`ControlProtocol.maxLogSubscriptions`), and every subscription ends with its connection.
- On `WorkspaceStore`: `jobs` (nil until a `jobs` part arrives, replaced by every part and kept
  across a drop), `jobs(of:)` (the entry of one workspace), `supportsJobs`, the six requests
  `startJob(_:)`, `stopJob(_:)`, `restartJob(_:)`, `killJob(_:)`, `clearLog(of:)` and
  `runAllTests(in:)` (which answers how many tests it started), and `log(of:)`.
- `LogFeed`, made by `log(of:)` and held weakly by its store. It does nothing until `start()`.
  Started, it subscribes whenever the store is `.connected` to a Mac with `supportsJobs`: at once,
  or when the store connects, also when its `jobs` part comes after the store connected. It holds
  `lines` (`LogFeedLine`, whose `id` is the line's number), `loading`, `gone` (a `log` with `gone`,
  which changes no lines, or `not-found` on subscribing; the feed does not subscribe again) and
  `error` (the server's message when it refused the subscription for another reason, as the ninth
  one; cleared when the feed tries again). `loading` is true while the feed waits for the first
  `log` message of a subscription: from `start()` on a store that has a `jobs` part, and again after
  a drop until the next subscription's first message. It is false once that message arrived, after a
  refusal, when `gone`, after `stop()`, and on a store that has no `jobs` part (also one that has
  not connected yet). After a drop the feed keeps its lines on screen, is `loading` again, and
  subscribes again once the store is `.connected`, also after a refusal. A `timeout` on subscribing
  takes the connection with it and is handled as a drop. After `WorkspaceStore.stop()` a started
  feed keeps what it showed, `loading` included, as the store keeps its state, so a view gates on
  the store's state first. The first message of every subscription replaces the lines it held, so a
  Mac that restarted and numbers from 0 again shows only its own lines. `stop()` unsubscribes, also
  a subscribe whose answer has not arrived yet, which is unsubscribed when it does. The feed is
  `@MainActor` and imports no UI framework. `LogLines` is the rule of a `log` message as a plain
  value, which `LogFeed` applies and nothing else.

One change can break a build: `ControlMessage` has a new case, `log`, so a client that switches
over `ControlMessage` exhaustively without a default must handle it. Code that only builds against
the store, as the iPad app does, is unaffected.

## Added in 2.4.0

Everything is an addition, and nothing public is removed or changes its signature. The control
channel stays at protocol version 1. A 2.3.0 client decodes a 2.4.0 server's state, skipping the
`config` part, `local_only` and `needs_approval`. A 2.4.0 client against a 2.3.0 server gets no
`config` part, so `supportsConfig` is false and it offers nothing of this release.

- The `config` part (`ControlPart.config`): one `WorkspaceConfigState` per workspace of the
  `workspaces` part, in its order. Its fields: `workspace`; `sync` (the workspace's `wietty.json`
  exists); `changed` (the file on disk differs from what was last applied or written, so apply
  would change something); `pending` (the lines of the file that wait for approval, empty when none do);
  `error` (why the file could not be read, left out when it can); `shell_init` (the workspace's
  lines run before a command); `processes`, `tests` and `checks` (each sorted by name, with the
  `name` beside the keys of its value); `agents` (`AgentRowDefinition`: `row`, `slot`, `type`,
  `prefix` and `fixed_naming`, in row order) and `terminals` (`TerminalRowDefinition`: `row` and
  `slot`, in row order). Every field but `workspace` reads its default when absent. A process
  (`ProcessValue`) has `command`, `kind`, `stop`, `status`, `auto_start`, `auto_restart`,
  `restart_when_changed`, `env`, `allow_empty_vars` and `shell_init`; a test (`TestValue`) has
  `command`, `env`, `allow_empty_vars` and `shell_init`; a check (`CheckValue`) has `command`,
  `message` and `watch`. The keys of `env` are the user's and are never converted. The part never
  connects the store.
- Ten methods, each answering `{}`: `config.approve` (`ConfigApproveParams`: `workspace`,
  `commands`), `config.enable_sync` (which takes a `wietty.json` already in the folder as it is and answers `{}`) and `config.apply` (`WorkspaceParams`), `config.item.set`
  (`ConfigItemSetParams`: `workspace`, `kind`, `name`, `original_name` when it replaces an item,
  and `value`, whose keys depend on `kind`), `config.item.remove` (a `JobRef`), `config.row.add`
  (`ConfigRowAddParams`: `workspace`, `kind` (`agent` or `terminal`), `slot`, and for an agent
  `type`, `prefix` and `fixed_naming`), `config.row.update` (`ConfigRowUpdateParams`: `workspace`, `row`, `slot`, and for an agent
  `type`, `prefix` and `fixed_naming`, where a field that is not sent keeps its value and an
  empty string clears it),
  `config.row.remove` (`ConfigRowParams`: `workspace`, `row`), `config.row.move`
  (`ConfigRowMoveParams`: `workspace`, `row`, `to`, the row's index among the rows of its kind
  after the move) and `config.set_shell_init` (`ConfigShellInitParams`: `workspace`, `lines`).
  The errors are the existing codes: `not-found` for a workspace, row or item that does not exist,
  `invalid` for the cases listed above, for an empty or taken name or slot, for a position that
  does not exist and for an item that was renamed or removed meanwhile, and `failed` for a file
  that could not be written.
- `TerminalRow.localOnly` (`local_only`, written only when true, absent reads false): the row
  exists only on the serving Mac and is not in its `wietty.json`.
- `WorkspaceCreateResult.needsApproval` (`needs_approval`, absent reads false): the new
  workspace's file left lines waiting for approval.
- On `WorkspaceStore`: `config` (nil until a `config` part arrives, replaced only when the decoded
  value differs, and kept across a drop), `config(of:)`, `supportsConfig`, and the requests
  `approveConfig(of:commands:)`, `enableConfigSync(for:)`, `applyConfig(of:)`,
  `setConfigItem(in:name:replacing:value:)`, `removeConfigItem(_:)`, `addConfigRow(in:kind:slot:type:prefix:fixedNaming:)`,
  `updateConfigRow(_:in:slot:type:prefix:fixedNaming:)`, `removeConfigRow(_:in:)`,
  `moveConfigRow(_:in:to:)` and `setShellInit(_:in:)`. A request throws the server's `ControlError`
  unchanged.
- `addWorkspace(at:)` sends `workspace.create` and answers the whole `WorkspaceCreateResult`.
  `createWorkspace(at:)` stays and returns its `workspace`.
- `DirectoryBrowserModel.lastAdded` is the result of the last `add()` that succeeded (nil before
  one did, and kept by a failed one). `init(store:)` is wired to `addWorkspace(at:)`, so a folder
  picker can tell that the workspace it added needs approval. `init(list:create:)` stays, and its
  result says `needsApproval` false; `init(list:add:)` takes a closure that answers the result.

Nothing breaks a build: no case was added to an existing enum.

## Added in 2.5.0

Everything is an addition, and nothing public is removed or changes its signature. The control
channel stays at protocol version 1. A 2.4.0 client never sees the `settings` part and has no use
for the new methods. A 2.5.0 client against an older server, or against a WebSocket connection,
gets no `settings` part, so `supportsSettings` is false and it offers nothing of this release.

- The `settings` part (`ControlPart.settings`): one `ServerSettings`. Every field is required except the three named below as left out.
  `scrollback_lines`; `check_intervals` (`CheckIntervalsValue`: `fast`, `normal`, `slow`, in
  seconds); `notification_source` (`osc-9-777` or `osc-7501`, kept as sent); `remote`
  (`RemoteAccessState`: `enabled`, `port`, and `error` when the server could not listen, left out
  otherwise); and `mcp` (`MCPState`: `port`, the configured one; `status`, one of `stopped`,
  `starting`, `running` and `failed`, kept as sent; `status_port`, the port the status speaks of,
  left out for `stopped`; and `message`, the reason of `failed`, left out otherwise). The part never
  connects the store.
- Seven methods. `settings.update` (`SettingsUpdateParams`: `scrollback_lines`, `check_intervals`
  (`CheckIntervalsChange`: `fast`, `normal`, `slow`), `notification_source`, `remote_enabled`,
  `remote_port` and `mcp_port`, each optional and left out when nil, so that the setting is kept;
  an empty change is sent as it is) answers `{}`. `settings.restart_mcp` takes `{}` and answers
  `{}`. `settings.remote_access` takes `{}` and answers a `RemoteAccessResult` whose `url` is
  always written, as null when the server has no address to give. The URL holds the access token,
  so show it only where the user asked for it, and keep no copy. `agent.create`
  (`AgentCreateParams`: `name`, `command`, `default_arguments`, which reads empty when absent)
  answers an `AgentCreateResult` with the new agent's id. `agent.update` (`AgentUpdateParams`:
  `agent` and the optional `name`, `command` and `default_arguments`, where a field that is not
  sent keeps its value and an empty `default_arguments` clears it), `agent.move` (`AgentMoveParams`:
  `agent`, and `to`, the agent's index after the move) and `agent.delete` (`AgentParams`: `agent`)
  answer `{}`. The errors are the existing
  codes: `invalid`, `not-found` and `failed`, and `unknown-method` for all seven on a connection
  that is not the local socket.
- All of it is served on the Unix socket of the serving Mac only. A WebSocket client is answered
  `unknown-method` and nothing changes. The `agents` part is unchanged and goes to every client.
- On `WorkspaceStore`: `settings` (nil until a `settings` part arrives, replaced only when the
  decoded value differs, and kept across a drop), `supportsSettings`, and the requests
  `updateSettings(_:)`, `restartMCP()`, `remoteAccessURL()` (answers the URL or nil, and is stored
  nowhere), `createAgent(name:command:defaultArguments:)` (answers the new agent's id),
  `updateAgent(_:name:command:defaultArguments:)`, `moveAgent(_:to:)` and `deleteAgent(_:)`. A
  request throws the server's `ControlError` unchanged.

Nothing breaks a build: no case was added to an existing enum.

## Added in 2.6.0

Everything is an addition, and nothing public is removed or changes its signature. The control
channel stays at protocol version 1. A 2.5.0 client never sees the `notices` part and has no use
for the new method. A 2.6.0 client against an older server, or against a WebSocket connection,
gets no `notices` part, so `supportsNotices` is false and it offers nothing of this release.

- The `notices` part (`ControlPart.notices`): a list of `ServerNotice`, each with an `id` and a
  `message`, both required. An empty list is a part. The part never connects the store. The
  list is oldest first. The server keeps at most 20 open, and a failure whose sentence equals an
  open notice's raises no second one, so the same failure after a dismissal has a new id.
- One method. `notice.dismiss` (`NoticeParams`: `notice`, the id) answers `{}`, also for an id
  that is not in the list: the notice is gone, which is what was asked. The errors are `invalid`
  for params that do not decode, and `unknown-method` on a connection that is not the local
  socket.
- Served on the Unix socket of the serving Mac only. A WebSocket client is answered
  `unknown-method` and nothing changes.
- On `WorkspaceStore`: `notices` (nil until a `notices` part arrives, replaced only when the
  decoded value differs, and kept across a drop), `supportsNotices` and `dismissNotice(_:)`, which
  throws the server's `ControlError` unchanged. A dismissal the server never received (a lost
  connection, a timeout) leaves the notice in the state. The Mac's window keeps such an id
  hidden for as long as the state lists it and does not send the dismissal again.
- On `TerminalRow`: `ended`, true only for a `jobName` that is the empty string.

Nothing breaks a build: no case was added to an existing enum.

## Added in 2.7.0

Everything is an addition, and nothing public is removed or changes its signature. The control
channel stays at protocol version 1.

- One method. `terminal.set_profile` (`TerminalProfileSettings`: `primary_attributes`,
  `secondary_attributes`, `xtversion`, `enquiry` in base64, `color_scheme` as `light` or `dark`,
  `foreground`, `background`, an optional `cursor`, `palette`, an optional `cell_pixels`
  (`width`, `height`), `grapheme_clustering` and `desktop_notifications`) answers `{}`. This
  Mac's window sends what its ghostty configuration resolves to, and the server answers a
  terminal's queries from it. The type validates nothing, the server does.
- Served on the Unix socket of the serving Mac only. A WebSocket client is answered
  `unknown-method` and nothing changes.
- On `WorkspaceStore`: `setTerminalProfile(_:)`, which throws the server's `ControlError`
  unchanged.

## Added in 2.8.0

Everything is an addition, and nothing public is removed or changes its signature. The control
channel stays at protocol version 1. `ServerSettings.init` gained a last parameter with a default,
so a caller that builds one still compiles.

- The `settings` part carries a `server` object (`ServerInfo`): `build`, the server's build
  identity, and `setup_error`, the reason the server can open no terminal, left out when there is
  none. The object itself is left out when nil. A 2.7.0 client skips it, and a 2.8.0 client reads a
  missing `server` as unknown (`ServerSettings.server` is nil).
- One method. `server.stop` takes `{}` and answers `{}`, then the serving process closes every
  terminal and exits. Served on the Unix socket of the serving Mac only. A WebSocket client is
  answered `unknown-method` and nothing changes. A server whose process is not its own to end
  answers `failed`, "This server cannot be stopped by request.".
- On `WorkspaceStore`: `stopServer()`, which throws the server's `ControlError` unchanged.

## Fixed in 2.8.1

A `WorkspaceStore` made with no probe keeps `unreachable` through its retries, and goes from
`unreachable` straight to `connected` when a retry's handshake completes. Nothing else changed,
and a store with a probe behaves as before.

## Removed in 2.0.0

The client of the old control socket and of the REST actions is gone, because the Mac no longer
serves them. A consumer that still names one of these has to move to the control channel:

| Removed | Use instead |
| --- | --- |
| `RemoteWorkspaceStore`, `RemoteConnectionState` | `WorkspaceStore`, `WorkspaceStoreState` |
| `RemoteWorkspacesController` | `WorkspaceStoresController` |
| `RemoteWorkspace`, `RemoteSession`, `RemoteSessionKind` | `Workspace`, `TerminalRow` (its `kind` is a string) |
| `RemoteGit`, `RemoteBase`, `RemoteChecks`, `RemoteChecksStatus` | `GitState`, `GitChecks` |
| `RemoteSnapshotDecoder` | Nothing. The store decodes the `workspaces` part itself |
| `RemoteEndpoints.workspaces`, `openTerminal(workspaceId:)`, `openClaude(workspaceId:)`, `activate(refId:)`, `restart(sessionId:)`, `stop(sessionId:)`, `close(sessionId:)` | The actions of `WorkspaceStore`, which name a row by its id |
| `RemoteEndpoints.control` as the old socket's URL (no `protocol` in the query) | Nothing. `control` is now the control channel's URL |

Renamed: `RemoteEndpoints.controlChannel` is `RemoteEndpoints.control`. The name is the one the
old socket's URL had, so a caller of the old `control` still compiles and now gets the URL with
`&protocol=1`. The package no longer imports Combine.
