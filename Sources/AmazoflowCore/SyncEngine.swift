import Foundation

/// Drains the outbox through an `AFSyncAPI`: one flush at a time, per-item result handling,
/// backoff, halving on 413/400 and a pause on 401 (port of `SyncEngine` in sync_engine.dart).
///
/// Thread-safe: every public method may be called from any thread. Public calls never throw.
/// State is guarded by a lock, which is never held across an `await` or a call into the outbox,
/// the API, the clock or the timer factory.
public final class AFSyncEngine {
    private let outbox: AFOutboxStore
    private let api: AFSyncAPI
    private let ensureRegistered: (() async -> AFSendResult)?
    private let clock: AFClock
    private let log: AFLog
    private let timerFactory: AFTimerFactory

    private let lock = NSLock()
    private var backoff: AFBackoff
    private var currentSize: Int
    private var inFlight: Task<Void, Never>?
    private var again = false
    private var retryHandle: AFCancellable?
    /// Bumped whenever the pending retry is replaced or cleared, so a timer that fires after it
    /// was cancelled (or after a newer schedule) does nothing.
    private var retryGeneration = 0
    private var attemptAt: Date?
    private var lastDelay: TimeInterval?
    private var isPaused = false
    private var isDisposed = false

    /// - Parameters:
    ///   - outbox: The queue to drain.
    ///   - api: Sends `/devices` and `/batch`.
    ///   - batchSize: Items per batch, clamped to `1...500`.
    ///   - ensureRegistered: Runs at the start of every flush, before the first batch. Its result
    ///     is handled like a batch result (a failure blocks the flush).
    ///   - backoff: Retry delay schedule.
    ///   - clock: Source of the current time, for backoff deadlines.
    ///   - log: Debug logger.
    ///   - timerFactory: Schedules retries.
    public init(outbox: AFOutboxStore, api: AFSyncAPI, batchSize: Int,
                ensureRegistered: (() async -> AFSendResult)? = nil,
                backoff: AFBackoff = AFBackoff(),
                clock: @escaping AFClock = AFSystemClock,
                log: AFLog = AFLog(),
                timerFactory: AFTimerFactory = AFDispatchTimerFactory()) {
        self.outbox = outbox
        self.api = api
        self.ensureRegistered = ensureRegistered
        self.backoff = backoff
        self.clock = clock
        self.log = log
        self.timerFactory = timerFactory
        self.currentSize = min(max(batchSize, 1), 500)
    }

    /// True after a 401. Nothing is sent until the app restarts.
    public var paused: Bool { locked { isPaused } }

    /// The batch size in use; halved after a 413 or 400.
    public var currentBatchSize: Int { locked { currentSize } }

    /// When the pending retry is due, or nil.
    public var nextAttemptAt: Date? { locked { attemptAt } }

    /// True while a retry is pending and its time has not yet come.
    public var inBackoff: Bool { locked { inBackoffLocked() } }

    /// The most recent retry delay in seconds, or nil.
    public var lastBackoff: TimeInterval? { locked { lastDelay } }

    /// Flushes the outbox. Callers pass `force` to ignore backoff. Returns when the flush (this one,
    /// or the one already running that this call joined) has finished. Never throws.
    public func flush(force: Bool = false) async {
        enum Action {
            case skip
            case join(Task<Void, Never>)
            case start(Task<Void, Never>)
        }
        let action: Action = locked { () -> Action in
            if isDisposed || isPaused { return .skip }
            if !force && inBackoffLocked() { return .skip }
            if let running = inFlight {
                again = true
                return .join(running)
            }
            let task = Task { [self] in
                await self.runLoop()
                self.finishRun()
            }
            inFlight = task
            return .start(task)
        }
        switch action {
        case .skip:
            return
        case .join(let task), .start(let task):
            await task.value
        }
    }

    /// Stops the engine: no more flushes, and the pending retry timer is cancelled.
    public func dispose() {
        let handle: AFCancellable? = locked {
            isDisposed = true
            retryGeneration += 1
            let pending = retryHandle
            retryHandle = nil
            return pending
        }
        handle?.cancel()
    }

    // MARK: - Private

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Must be called with the lock held.
    private func inBackoffLocked() -> Bool {
        guard let due = attemptAt else { return false }
        return clock() < due
    }

    private func finishRun() {
        locked { inFlight = nil }
    }

    /// Dart `_run`: repeats while a flush was requested during the run, unless paused, disposed or
    /// a retry is pending.
    private func runLoop() async {
        repeat {
            locked { again = false }
            await drain()
        } while locked({ again && !isPaused && !isDisposed && attemptAt == nil })
    }

    /// Dart `_drain`.
    private func drain() async {
        if let register = ensureRegistered {
            let result = await register()
            if !handleFailure(result) { return }
        }
        while !locked({ isDisposed }) {
            let size = locked { currentSize }
            let items = await outbox.peek(size)
            if items.isEmpty {
                resetBackoffAndClear()
                return
            }
            let result = await api.sendBatch(items)
            switch result.status {
            case .ok:
                var done: [String] = []
                var seen = Set<Int>()
                var retained = 0
                for item in result.results {
                    guard item.index >= 0, item.index < items.count else { continue }
                    seen.insert(item.index)
                    if item.status == .retry {
                        retained += 1
                    } else {
                        done.append(dartText(items[item.index]["messageId"]))
                        if item.status == .rejected {
                            log.d("item rejected: \(dartText(items[item.index]["kind"])) "
                                  + "\(item.code ?? "")")
                        }
                    }
                }
                // Items the server did not report on are kept, as in Dart.
                retained += items.count - seen.count
                await outbox.remove(done)
                if retained > 0 {
                    scheduleRetry(nil)
                    return
                }
                resetBackoffAndClear()
                if items.count < locked({ currentSize }) { return }

            case .unauthorized:
                locked { isPaused = true }
                log.d("401 from the server: publishable key is invalid or revoked; "
                      + "the SDK is paused until the app restarts")
                return

            case .tooLarge, .badRequest:
                let size = locked { currentSize }
                if size > 1 {
                    let halved = min(max(size / 2, 1), 500)
                    locked { currentSize = halved }
                    log.d("batch refused (\(httpText(result))); batch size now \(halved)")
                } else {
                    log.d("dropping item refused with \(httpText(result)): "
                          + dartText(items[0]["kind"]))
                    await outbox.remove([dartText(items[0]["messageId"])])
                }

            case .retry:
                scheduleRetry(result.retryAfter)
                return
            }
        }
    }

    /// Dart `_handleFailure`. Returns true when the flush may continue.
    private func handleFailure(_ result: AFSendResult) -> Bool {
        switch result.status {
        case .ok, .badRequest:
            return true
        case .unauthorized:
            locked { isPaused = true }
            log.d("401 from the server: publishable key is invalid or revoked")
            return false
        case .tooLarge, .retry:
            scheduleRetry(result.retryAfter)
            return false
        }
    }

    /// Dart `_scheduleRetry`. Never called with the lock held (it calls the timer factory).
    private func scheduleRetry(_ retryAfter: TimeInterval?) {
        let plan: (generation: Int, delay: TimeInterval)? = locked { () -> (Int, TimeInterval)? in
            if isDisposed { return nil }
            let delay = backoff.next(retryAfter: retryAfter)
            lastDelay = delay
            attemptAt = clock().addingTimeInterval(delay)
            retryGeneration += 1
            let previous = retryHandle
            retryHandle = nil
            previous?.cancel()
            return (retryGeneration, delay)
        }
        guard let plan = plan else { return }

        let handle = timerFactory.schedule(after: plan.delay) { [weak self] in
            self?.retryFired(plan.generation)
        }
        let kept: Bool = locked {
            if isDisposed || plan.generation != retryGeneration { return false }
            retryHandle = handle
            return true
        }
        if !kept { handle.cancel() }
        log.d("will retry in \(Int((plan.delay * 1000).rounded())) ms")
    }

    /// Timer callback: a non-forced flush, as `unawaited(flush())` in Dart.
    private func retryFired(_ generation: Int) {
        let fire: Bool = locked {
            guard generation == retryGeneration, !isDisposed else { return false }
            retryHandle = nil
            return true
        }
        guard fire else { return }
        Task { [self] in
            await self.flush()
        }
    }

    /// Dart `_backoff.reset(); _clearRetry();`.
    private func resetBackoffAndClear() {
        locked { backoff.reset() }
        clearRetry()
    }

    /// Dart `_clearRetry`: cancels the pending timer and forgets the deadline.
    private func clearRetry() {
        let handle: AFCancellable? = locked {
            retryGeneration += 1
            let pending = retryHandle
            retryHandle = nil
            attemptAt = nil
            return pending
        }
        handle?.cancel()
    }

    /// Text of a value the way Dart string interpolation renders it (`null` for missing).
    private func dartText(_ value: Any?) -> String {
        guard let value = value, !(value is NSNull) else { return "null" }
        if let text = value as? String { return text }
        return "\(value)"
    }

    private func httpText(_ result: AFSendResult) -> String {
        guard let status = result.httpStatus else { return "null" }
        return "\(status)"
    }
}
