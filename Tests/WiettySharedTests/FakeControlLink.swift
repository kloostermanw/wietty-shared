import Foundation
@testable import WiettyShared

/// A `ControlLink` with nothing behind it, for the tests of what owns a link.
///
/// It keeps the contract of the real one: nothing is sent before `start()` or after the
/// link closed, there is exactly one `.closed` however the link ends (also for a link
/// stopped before it was started, or released without being stopped), the stream
/// finishes after it, and nothing is delivered after it.
///
/// A test plays the peer with `deliver`, `arriveEvent`, `deliverUnparsed` and `close`, and reads what
/// the owner sent from `sent`. `settled()` returns once the reader of `events` has dealt
/// with everything delivered so far, so a test can show that an event changed nothing
/// without waiting for time to pass.
final class FakeControlLink: ControlLink, @unchecked Sendable {
    private enum Phase { case idle, open, closed }

    let events: AsyncStream<ControlLinkEvent>
    /// Every message the owner sent while the link was open.
    let sent = TestLog<ControlMessage>()

    private let feed: Feed
    private let lock = NSLock()
    private var phase = Phase.idle
    private var _starts = 0
    private var _stops = 0

    init() {
        let feed = Feed()
        self.feed = feed
        // The stream holds the feed and not the link, as the real link's stream does
        // not hold the link either.
        events = AsyncStream(unfolding: { await feed.next() }, onCancel: { feed.readerCancelled() })
    }

    deinit {
        feed.push(.closed)
    }

    var starts: Int { lock.withLock { _starts } }
    var stops: Int { lock.withLock { _stops } }
    var isOpen: Bool { lock.withLock { phase == .open } }

    // MARK: ControlLink

    func start() {
        lock.withLock {
            _starts += 1
            if phase == .idle { phase = .open }
        }
    }

    func send(_ message: ControlMessage) {
        guard isOpen else { return }
        sent.append(message)
    }

    func stop() {
        lock.withLock { _stops += 1 }
        close()
    }

    // MARK: The peer

    /// A message of the peer. Dropped when the link is not open, as nothing arrives on
    /// a real link then.
    func deliver(_ message: ControlMessage) {
        guard isOpen else { return }
        feed.push(.message(message))
    }

    /// An `event` message of the peer, written the way a server writes it.
    func arriveEvent(_ event: ControlEvent) throws {
        deliver(try event.message())
    }

    func deliverUnparsed(_ text: String) {
        guard isOpen else { return }
        feed.push(.unparsed(text))
    }

    /// The peer closed, or the transport failed. The first of this and `stop()` makes
    /// the one `.closed`.
    func close() {
        lock.withLock { phase = .closed }
        feed.push(.closed)
    }

    /// Returns once the reader has taken every event delivered so far and has come back
    /// for the next, or has read the stream to its end.
    func settled() async {
        await feed.settled()
    }

    /// What the stream is made from. An event is handed out when the reader asks for
    /// one, so the feed knows when the reader has finished with the one before.
    private final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [ControlLinkEvent] = []
        /// `.closed` was pushed: nothing more is accepted.
        private var finished = false
        /// The reader was handed the end of the stream.
        private var ended = false
        private var parked: CheckedContinuation<ControlLinkEvent?, Never>?
        private var settleWaiters: [TestWaiter] = []

        func push(_ event: ControlLinkEvent) {
            let reader: CheckedContinuation<ControlLinkEvent?, Never>? = lock.withLock {
                guard !finished else { return nil }
                if event == .closed { finished = true }
                if let waiting = parked {
                    parked = nil
                    return waiting
                }
                queue.append(event)
                return nil
            }
            reader?.resume(returning: event)
        }

        func next() async -> ControlLinkEvent? {
            await withCheckedContinuation { continuation in
                lock.lock()
                if !queue.isEmpty {
                    let event = queue.removeFirst()
                    lock.unlock()
                    continuation.resume(returning: event)
                    return
                }
                let waiters = settleWaiters
                settleWaiters = []
                if finished || ended {
                    ended = true
                    lock.unlock()
                    continuation.resume(returning: nil)
                } else {
                    parked = continuation
                    lock.unlock()
                }
                for waiter in waiters { waiter.resume() }
            }
        }

        /// The task that reads was cancelled: the stream ends with no `.closed`.
        func readerCancelled() {
            let (reader, waiters) = lock.withLock {
                ended = true
                let reader = parked
                parked = nil
                let waiters = settleWaiters
                settleWaiters = []
                return (reader, waiters)
            }
            reader?.resume(returning: nil)
            for waiter in waiters { waiter.resume() }
        }

        func settled() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waiter = TestWaiter(continuation)
                lock.lock()
                if ended || (parked != nil && queue.isEmpty) {
                    lock.unlock()
                    waiter.resume()
                } else {
                    settleWaiters.append(waiter)
                    lock.unlock()
                    waiter.giveUpAfterTheLimit()
                }
            }
        }
    }
}

/// A list a test can wait on: `first(_:)` returns once it has that many elements.
final class TestLog<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var elements: [Element] = []
    private var waiters: [(count: Int, waiter: TestWaiter)] = []

    var all: [Element] { lock.withLock { elements } }
    var count: Int { all.count }

    func append(_ element: Element) {
        let ready: [TestWaiter] = lock.withLock {
            elements.append(element)
            let ready = waiters.filter { $0.count <= elements.count }.map(\.waiter)
            waiters.removeAll { $0.count <= elements.count }
            return ready
        }
        for waiter in ready { waiter.resume() }
    }

    /// The first `count` elements, waiting for them if they are not all there yet.
    /// Fewer when they did not come within `TestWaiter.limit`, so look at what you get.
    func first(_ count: Int) async -> [Element] {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiter = TestWaiter(continuation)
            lock.lock()
            if elements.count >= count {
                lock.unlock()
                waiter.resume()
            } else {
                waiters.append((count, waiter))
                lock.unlock()
                waiter.giveUpAfterTheLimit()
            }
        }
        return Array(all.prefix(count))
    }
}

/// One wait of a test, resumed once: by what it waits for, or by the limit.
///
/// The limit proves nothing and no test passes because of it. It is there so that a
/// wait for something that never comes ends, the test goes on to an expectation that
/// fails, and the run reports that instead of hanging: a task that is suspended on a
/// continuation cannot be ended by a suite's time limit.
final class TestWaiter: @unchecked Sendable {
    static let limit = DispatchTimeInterval.seconds(10)

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        let waiting = lock.withLock {
            let waiting = continuation
            continuation = nil
            return waiting
        }
        waiting?.resume()
    }

    func giveUpAfterTheLimit() {
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.limit) { self.resume() }
    }
}

/// A function the code under test awaits and the test answers: a sleep, a probe. Every
/// call is recorded with its input and stays suspended until the test answers it or the
/// calling task is cancelled.
final class ManualCalls<Input: Sendable, Output: Sendable>: @unchecked Sendable {
    /// The input of every call, in the order they were made.
    let inputs = TestLog<Input>()

    private let lock = NSLock()
    private var continuations: [Int: CheckedContinuation<Output?, Never>] = [:]
    private var _cancelled: Set<Int> = []
    private var made = 0
    private let honoursCancellation: Bool

    /// With `honoursCancellation` false a call stays suspended when its task is
    /// cancelled, and answers what the test answers: a sleep that wakes regardless.
    init(honoursCancellation: Bool = true) {
        self.honoursCancellation = honoursCancellation
    }

    /// The calls whose task was cancelled before they were answered, by their index.
    var cancelled: Set<Int> { lock.withLock { _cancelled } }

    /// The call itself. Nil when the calling task was cancelled. On the main actor, so a
    /// call made from there is recorded before the caller's job ends, and a test that
    /// looks afterwards sees it.
    @MainActor
    func call(_ input: Input) async -> Output? {
        let index = lock.withLock {
            made += 1
            return made - 1
        }
        inputs.append(input)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let gone = lock.withLock {
                    if honoursCancellation, _cancelled.contains(index) { return true }
                    continuations[index] = continuation
                    return false
                }
                if gone { continuation.resume(returning: nil) }
            }
        } onCancel: {
            let waiting = lock.withLock {
                _cancelled.insert(index)
                return honoursCancellation ? continuations.removeValue(forKey: index) : nil
            }
            waiting?.resume(returning: nil)
        }
    }

    /// Answers the call with that index. A call that was answered already, or cancelled
    /// where cancellation is honoured, is left alone.
    func answer(_ index: Int, with output: Output) {
        let waiting = lock.withLock { continuations.removeValue(forKey: index) }
        waiting?.resume(returning: output)
    }
}
