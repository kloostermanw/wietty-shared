import Foundation
import Observation

/// One line of a job's log, with its number: the same line keeps its number for the life
/// of the job on the serving Mac, so a list keyed by it never redraws a line that stayed.
public struct LogFeedLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let text: String

    public init(id: Int, text: String) {
        self.id = id
        self.text = text
    }
}

/// The lines a client holds of one log, and the rule of a `log` message. Pure.
///
/// The lines are numbered from `first` on. On each message every line below its `first` is
/// dropped, then every line from its `from` on is replaced with its `lines`. That one rule
/// covers the history, appended output, the overwritten open line, a trim and a clear.
public struct LogLines: Equatable, Sendable {
    public private(set) var first = 0
    public private(set) var texts: [String] = []

    public init() {}

    /// The number after the last line held.
    public var end: Int { first + texts.count }

    /// Applies one message. A `from` beyond the end (a gap, which a correct server never
    /// sends) drops what is held and starts at `from`; a `from` below `first` is treated as
    /// `first`. A message with a negative number, or whose lines would be numbered past
    /// `Int.max`, is ignored.
    public mutating func apply(_ chunk: LogChunk) {
        guard chunk.first >= 0, chunk.from >= 0,
              !max(first, chunk.first, chunk.from).addingReportingOverflow(chunk.lines.count).overflow
        else { return }
        if chunk.first > first {
            texts.removeFirst(min(chunk.first - first, texts.count))
            first = chunk.first
        }
        let from = max(chunk.from, first)
        if from > end {
            texts = []
            first = from
        } else {
            texts.removeSubrange((from - first)...)
        }
        texts.append(contentsOf: chunk.lines)
    }

    public var identified: [LogFeedLine] {
        texts.enumerated().map { LogFeedLine(id: first + $0.offset, text: $0.element) }
    }
}

/// A feed of one job's log, for a view that shows it, made by `WorkspaceStore.log(of:)`.
///
/// It does nothing until `start()`. From then on it subscribes whenever its store is
/// connected to a Mac that carries jobs, again after every reconnect, until `stop()` or
/// until the job is gone. Every subscription starts over from the history: its first
/// `log` message replaces the lines held. A drop keeps the lines on screen and sets
/// `loading` until the next subscription's first message.
///
/// The store holds a feed weakly. A feed released while started unsubscribes, so a view
/// may simply let go of it, but `stop()` says so at once. A store connection allows at
/// most `ControlProtocol.maxLogSubscriptions` (8) subscriptions; the ninth is refused and
/// its message is `error`.
@MainActor @Observable
public final class LogFeed {
    public let job: JobRef
    public private(set) var lines: [LogFeedLine] = []
    /// True while the feed waits for the first `log` message of a subscription: from
    /// `start()` on a store that has a `jobs` part, and again after a drop until the next
    /// subscription's first message. False once that message arrived, after a refusal, when
    /// `gone`, after `stop()`, and on a store that has no `jobs` part (also one that has not
    /// connected yet). After `WorkspaceStore.stop()` a started feed keeps what it showed,
    /// `loading` included, as the store keeps its state, so a view gates on the store's
    /// state first.
    public private(set) var loading = false
    /// The serving Mac no longer has this job (a `log` with `gone`, or `not-found` on
    /// subscribing). A `log` message with `gone` changes no lines: the feed keeps what it held.
    public private(set) var gone = false
    /// The server's words when it refused the subscription for another reason (the ninth one).
    public private(set) var error: String?

    @ObservationIgnored private let store: WorkspaceStore
    @ObservationIgnored private var log = LogLines()
    @ObservationIgnored private var started = false
    /// Raised by every subscribe and every stop, so the answer to a subscribe that is no
    /// longer wanted is known for one to let go of.
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var subscribing = false
    /// The live subscription on the store's current link. Read by `deinit`.
    @ObservationIgnored private var subscription: Int?
    /// No `log` message of the live subscription has arrived yet.
    @ObservationIgnored private var fresh = false

    init(job: JobRef, store: WorkspaceStore) {
        self.job = job
        self.store = store
    }

    deinit {
        guard let subscription else { return }
        let store = store
        Task { @MainActor [weak store] in
            store?.logFeedReleased(subscription: subscription)
        }
    }

    /// Subscribes, now if the store is connected and later if not. A second call does nothing.
    public func start() {
        guard !started else { return }
        started = true
        subscribeIfDue()
    }

    /// Unsubscribes. A subscribe still in flight is unsubscribed when its answer arrives.
    /// A second call does nothing.
    public func stop() {
        guard started else { return }
        started = false
        attempt += 1
        subscribing = false
        loading = false
        if let subscription {
            self.subscription = nil
            store.unsubscribeLog(subscription)
        }
    }

    // MARK: What the store tells it

    /// On `start()`, and whenever the store becomes connected.
    func subscribeIfDue() {
        guard started, !gone, subscription == nil, !subscribing else { return }
        guard store.state == .connected else {
            loading = store.supportsJobs
            return
        }
        guard store.supportsJobs else {
            loading = false
            return
        }
        loading = true
        error = nil
        attempt += 1
        do {
            try store.subscribeLog(self, attempt: attempt)
            subscribing = true
        } catch {
            refused(error as? ControlError ?? WorkspaceStore.notEncodable, attempt: attempt)
        }
    }

    /// The answer to the subscribe of `attempt`. False when that one is no longer wanted:
    /// the store then unsubscribes it.
    func subscribed(_ id: Int, attempt: Int) -> Bool {
        guard attempt == self.attempt else { return false }
        subscribing = false
        subscription = id
        fresh = true
        return true
    }

    func refused(_ refusal: ControlError, attempt: Int) {
        guard attempt == self.attempt else { return }
        subscribing = false
        switch refusal.code {
        case WorkspaceStore.connectionLost.code, WorkspaceStore.timedOut.code:
            // The link is gone or going; the store's reconnect subscribes again.
            return
        case "not-found":
            gone = true
        default:
            error = refusal.message
        }
        loading = false
    }

    /// A `log` message of the live subscription.
    func receive(_ chunk: LogChunk) {
        if chunk.gone {
            gone = true
            loading = false
            subscription = nil
            return
        }
        if fresh {
            log = LogLines()
            fresh = false
        }
        log.apply(chunk)
        lines = log.identified
        loading = false
    }

    /// The store let go of its link: the subscription is gone with it.
    func linkReleased() {
        subscription = nil
        subscribing = false
        if started, !gone { loading = store.supportsJobs }
    }
}
