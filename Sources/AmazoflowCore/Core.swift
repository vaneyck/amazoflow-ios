import Foundation

/// Subscription to notification opens. Cancelling stops the handler; cancelling twice is harmless.
///
/// Port of the Dart `StreamSubscription` returned by `AmazoflowNotifications.onOpened`.
public final class AFSubscription {
    private let lock = NSLock()
    private var onCancel: (() -> Void)?

    /// - Parameter onCancel: Runs once, on the first `cancel()`.
    init(_ onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    /// Stops delivery to the handler. Idempotent.
    public func cancel() {
        lock.lock()
        let action = onCancel
        onCancel = nil
        lock.unlock()
        action?()
    }
}

/// Broadcast of notification opens to any number of subscribers, in subscription order. Each
/// subscriber gets every open emitted after it subscribed. Handlers run synchronously in `emit`.
/// Once `finish()` has run, new subscriptions get no opens and streams end (Dart `StreamController`
/// broadcast, closed by `dispose`).
///
/// Internal: the core and the runtime each own one. The lock is never held while a handler runs.
final class AFOpenHub: @unchecked Sendable {
    typealias Handler = @Sendable (AFNotificationOpen) -> Void

    private let lock = NSLock()
    private var nextKey = 0
    private var handlers: [(key: Int, handler: Handler)] = []
    private var streams: [(key: Int, continuation: AsyncStream<AFNotificationOpen>.Continuation)] = []
    private var finished = false

    /// Delivers `open` to every current subscriber.
    func emit(_ open: AFNotificationOpen) {
        let (handlersNow, streamsNow) = locked { (handlers.map { $0.handler }, streams.map { $0.continuation }) }
        for handler in handlersNow {
            handler(open)
        }
        for continuation in streamsNow {
            continuation.yield(open)
        }
    }

    /// Subscribes a callback. The subscription ends on `cancel()`.
    func addHandler(_ handler: @escaping Handler) -> AFSubscription {
        let key: Int = locked {
            nextKey += 1
            if !finished {
                handlers.append((key: nextKey, handler: handler))
            }
            return nextKey
        }
        return AFSubscription { [weak self] in
            self?.removeHandler(key)
        }
    }

    /// A stream of later opens. Ends when the hub finishes, or when the consumer stops iterating.
    func makeStream() -> AsyncStream<AFNotificationOpen> {
        AsyncStream { continuation in
            let key: Int? = locked {
                if finished { return nil }
                nextKey += 1
                streams.append((key: nextKey, continuation: continuation))
                return nextKey
            }
            guard let key = key else {
                continuation.finish()
                return
            }
            continuation.onTermination = { [weak self] _ in
                self?.removeStream(key)
            }
        }
    }

    /// Ends every stream and drops every handler. Later subscriptions see nothing.
    func finish() {
        let streamsNow: [AsyncStream<AFNotificationOpen>.Continuation] = locked {
            finished = true
            handlers.removeAll()
            let current = streams.map { $0.continuation }
            streams.removeAll()
            return current
        }
        for continuation in streamsNow {
            continuation.finish()
        }
    }

    private func removeHandler(_ key: Int) {
        locked { handlers.removeAll { $0.key == key } }
    }

    private func removeStream(_ key: Int) {
        locked { streams.removeAll { $0.key == key } }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// The SDK instance behind the public facade (port of `AmazoflowCore` in core.dart).
///
/// It has no platform dependency of its own: device facts, storage, transport, time, ids and
/// timers all come in through the injected seams. Every public operation is guarded: it never
/// throws and logs failures through `AFLog`.
///
/// Serialisation: state saves run one at a time, in call order (the Dart `_stateTail`), and
/// notification drains run one at a time (the Dart `_notificationTail`). Both chains are tasks;
/// each public operation awaits its own link, so the caller sees the save or drain finish.
public actor AFCore {
    /// Inactivity after which a session ends: 30 minutes (Dart `sessionTimeout`).
    public static let sessionTimeout: TimeInterval = 30 * 60

    /// The publishable key sent as `Authorization: Bearer`.
    public let publishableKey: String
    /// The options this core was created with.
    public let options: AmazoflowOptions

    private let outbox: AFOutboxStore
    private let stateStore: AFStateStore
    private let deviceInfo: AFDeviceInfoSource
    private let transport: AFHTTPTransport
    private let clock: AFClock
    private let uuid: @Sendable () -> String
    private let timerFactory: AFTimerFactory
    private let backoff: AFBackoff
    private let pendingEvents: AFPendingEventSource?
    private let log: AFLog

    private var state: AFJSON = [:]
    private var stateTail: Task<Void, Never> = Task {}
    private var notificationTail: Task<Void, Never> = Task {}
    private var seenReceiptIds = Set<String>()
    private var started = false
    private var disposed = false
    private var flushTimer: AFCancellable?
    private var syncEngine: AFSyncEngine?
    private var profileTracker: AFProfileTracker?
    private var backgroundedAt: Date?
    private var sessionStart: Date?
    private var screen: String?

    /// The installation id, set by `start()`.
    public private(set) var installationId: String?
    /// The identified user, or nil.
    public private(set) var userId: String?
    /// The current session id, or nil when no session is open.
    public private(set) var sessionId: String?
    /// The open that launched the app: the newest open found by the start drain, or nil.
    public private(set) var launchOpen: AFNotificationOpen?

    /// Opens are broadcast here. Nonisolated, so subscribing works before `start()`.
    nonisolated private let opens = AFOpenHub()

    /// The sync engine. Available after `start()`; calling it earlier is a programming error.
    public var engine: AFSyncEngine {
        guard let engine = syncEngine else {
            preconditionFailure("AFCore.engine used before start()")
        }
        return engine
    }

    /// The profile tracker. Available after `start()`; calling it earlier is a programming error.
    public var profile: AFProfileTracker {
        guard let tracker = profileTracker else {
            preconditionFailure("AFCore.profile used before start()")
        }
        return tracker
    }

    /// - Parameters:
    ///   - publishableKey: The publishable key.
    ///   - options: SDK options. `options.host` and `options.sdkWrapper` configure the sync client.
    ///   - outbox: Durable queue of wire items.
    ///   - stateStore: Persists the state object (installation id, user, session, profile, ...).
    ///   - deviceInfo: Reads device facts for the profile and `app_updated` detection.
    ///   - transport: HTTP for `/devices` and `/batch`.
    ///   - clock: Source of the current time.
    ///   - uuid: Makes message ids, installation ids and session ids.
    ///   - timerFactory: Schedules the periodic flush and retries.
    ///   - backoff: Retry delay schedule.
    ///   - pendingEvents: Native pending notification events. Nil disables the drain.
    public init(publishableKey: String,
                options: AmazoflowOptions,
                outbox: AFOutboxStore,
                stateStore: AFStateStore,
                deviceInfo: AFDeviceInfoSource,
                transport: AFHTTPTransport = AFURLSessionTransport(),
                clock: @escaping AFClock = AFSystemClock,
                uuid: @escaping @Sendable () -> String = AFUUID.v4,
                timerFactory: AFTimerFactory = AFDispatchTimerFactory(),
                backoff: AFBackoff = AFBackoff(),
                pendingEvents: AFPendingEventSource? = nil) {
        self.publishableKey = publishableKey
        self.options = options
        self.outbox = outbox
        self.stateStore = stateStore
        self.deviceInfo = deviceInfo
        self.transport = transport
        self.clock = clock
        self.uuid = uuid
        self.timerFactory = timerFactory
        self.backoff = backoff
        self.pendingEvents = pendingEvents
        self.log = AFLog(enabled: options.debugLogging)
    }

    // MARK: - Start and stop

    /// Loads state, sets up the sync engine, runs the launch lifecycle and drains pending
    /// notifications (the launch drain). Idempotent: a second call does nothing.
    public func start() async {
        if started { return }
        started = true

        state = await stateStore.load()
        var working = state
        let id = await AFInstallation.ensureId(state: &working, store: stateStore, generate: uuid)
        state = working
        installationId = id
        userId = state["userId"] as? String
        if state["firstOpenAt"] == nil || state["firstOpenAt"] is NSNull {
            state["firstOpenAt"] = AFISO8601.string(clock())
            await persist()
        }

        let client = AFSyncClient(host: options.host, publishableKey: publishableKey,
                                  installationId: id, transport: transport, clock: clock,
                                  gzip: true, timeout: 30, sdkWrapper: options.sdkWrapper,
                                  log: log)
        let tracker = AFProfileTracker(
            collector: AFProfileCollector(source: deviceInfo, sdkWrapper: options.sdkWrapper, log: log),
            initialSent: state["profile"] as? AFJSON,
            initialHash: state["profileHash"] as? String,
            api: client,
            enqueueDelta: { [weak self] delta in
                await self?.enqueueProfileDelta(delta)
            },
            persist: { [weak self] profile, hash in
                await self?.persistProfile(profile, hash)
            },
            pushToken: state["pushToken"] as? String,
            firstOpenAt: state["firstOpenAt"] as? String,
            log: log)
        profileTracker = tracker
        syncEngine = AFSyncEngine(
            outbox: outbox,
            api: client,
            batchSize: options.batchSize,
            ensureRegistered: { await tracker.ensureRegistered() },
            backoff: backoff,
            clock: clock,
            log: log,
            timerFactory: timerFactory)
        armFlushTimer()

        await launch()
        await drainNotifications(launch: true)
    }

    /// Stops the periodic flush and the engine's retries, and ends the open streams. Operations
    /// after dispose still run; they only stop being observed through streams and handlers.
    public func dispose() {
        disposed = true
        flushTimer?.cancel()
        flushTimer = nil
        syncEngine?.dispose()
        opens.finish()
    }

    // MARK: - Open streams

    /// A stream of notification opens. Each subscriber gets every open emitted after it
    /// subscribed; the stream ends on `dispose()`.
    public nonisolated func openedStream() -> AsyncStream<AFNotificationOpen> {
        opens.makeStream()
    }

    /// Calls `handler` for every notification open emitted after this call, until the returned
    /// subscription is cancelled.
    public nonisolated func addOpenedHandler(
        _ handler: @escaping @Sendable (AFNotificationOpen) -> Void) -> AFSubscription {
        opens.addHandler(handler)
    }

    // MARK: - Public operations

    /// Queues a custom event. Invalid names or properties are dropped and logged.
    /// - Parameter at: Time of the event; defaults to now. The pre-initialize queue passes the
    ///   time of the call.
    public func track(_ name: String, properties: AFJSON? = nil, at: Date? = nil) async {
        await guarded("track") {
            if let bad = AFValidation.eventName(name) ?? AFValidation.properties(properties) {
                self.log.d("dropped event \"\(name)\": \(bad)")
                return
            }
            await self.event(name, at: at ?? self.clock(), properties: properties)
        }
    }

    /// Identifies the user. Repeating the current user does nothing. Only the `email`, `name` and
    /// `photoUrl` traits are sent.
    public func identify(_ userId: String, traits: AFJSON? = nil, at: Date? = nil) async {
        await guarded("identify") {
            if let bad = AFValidation.userId(userId) {
                self.log.d("dropped identify: \(bad)")
                return
            }
            if self.userId == userId { return }
            let filtered = AFValidation.filterTraits(traits)
            let kept = filtered?.count ?? 0
            if let traits = traits, traits.count != kept {
                self.log.d("identify: only email, name and photoUrl traits are sent")
            }
            var extra: AFJSON = ["userId": userId]
            if let filtered = filtered { extra["traits"] = filtered }
            await self.enqueue(self.item("identify", at: at ?? self.clock(), extra))
            self.userId = userId
            self.state["userId"] = userId
            await self.persist()
        }
    }

    /// Clears the user. Does nothing while anonymous, so a logged-out app that calls reset on
    /// every launch sends no items.
    public func reset(at: Date? = nil) async {
        await guarded("reset") {
            guard self.userId != nil else { return }
            await self.enqueue(self.item("reset", at: at ?? self.clock(), [:]))
            self.userId = nil
            self.state.removeValue(forKey: "userId")
            await self.persist()
        }
    }

    /// Queues user properties. Empty or non-scalar values are rejected.
    public func setUserProperties(_ properties: AFJSON, at: Date? = nil) async {
        await guarded("setUserProperties") {
            if let bad = AFValidation.userProperties(properties) {
                self.log.d("dropped user properties: \(bad)")
                return
            }
            await self.enqueue(self.item("user_properties", at: at ?? self.clock(),
                                         ["properties": properties]))
        }
    }

    /// Sets or clears (nil or empty) the push token, and sends the profile change when it differs.
    public func setPushToken(_ token: String?) async {
        await guarded("setPushToken") {
            guard let profile = self.profileTracker else {
                throw AFCoreError.notStarted
            }
            let next: String? = (token == nil || token?.isEmpty == true) ? nil : token
            if next == profile.pushToken { return }
            profile.pushToken = next
            if let next = next {
                self.state["pushToken"] = next
            } else {
                self.state.removeValue(forKey: "pushToken")
            }
            await self.persist()
            await profile.refresh()
        }
    }

    /// Records a screen view and makes it the screen of later events. Does nothing when screen
    /// autocapture is off, or when the route is nil or empty.
    public func screenView(_ route: String?, at: Date? = nil) async {
        await guarded("screen_view") {
            guard self.options.autocaptureScreens else { return }
            guard let route = route, !route.isEmpty else { return }
            self.screen = route
            await self.event("screen_view", at: at ?? self.clock(),
                             properties: ["route": route], implicit: true, screenOverride: route)
        }
    }

    /// Sends the outbox now, registering the device first if needed. Ignores backoff.
    public func flush() async {
        await guarded("flush") {
            await self.syncEngine?.flush(force: true)
        }
    }

    // MARK: - Notifications

    /// Drains the native pending store: queues one receipt per distinct messageId, then emits the
    /// opens. Drains run one at a time and never throw. With `launch`, the newest open becomes
    /// `launchOpen`. Does nothing before `start()` or without a pending source.
    public func drainNotifications(launch: Bool = false) async {
        let previous = notificationTail
        let run = Task {
            await previous.value
            await self.guarded("notification drain") {
                try await self.drainPendingOnce(launch: launch)
            }
        }
        notificationTail = run
        await run.value
    }

    /// One drain (Dart `_drainNotifications`). Throws only when a receipt id cannot be built; the
    /// caller logs it, as the Dart outer `catch` does.
    private func drainPendingOnce(launch: Bool) async throws {
        guard let source = pendingEvents, let installId = installationId else { return }
        let raw = await source.drainPendingEvents()
        if raw.isEmpty { return }

        var queuedIds = Set<String>()
        let total = await outbox.count()
        for queued in await outbox.peek(total) where (queued["kind"] as? String) == "receipt" {
            if let id = queued["messageId"] as? String {
                queuedIds.insert(id)
            }
        }

        let now = clock()
        var opensFound: [AFNotificationOpen] = []
        var queuedAny = false
        for event in raw {
            guard let parsed = AFPendingEventParser.parse(event, fallbackAt: now) else {
                log.d("dropped a pending notification event")
                continue
            }
            let messageId = try AFUUID.receiptMessageId(nid: parsed.nid, installationId: installId,
                                                        type: parsed.type, actionId: parsed.actionId)
            if seenReceiptIds.contains(messageId) || queuedIds.contains(messageId) {
                continue
            }
            seenReceiptIds.insert(messageId)
            var receipt: AFJSON = [
                "messageId": messageId,
                "kind": "receipt",
                "ts": AFISO8601.string(parsed.at),
                "nid": parsed.nid,
                "type": parsed.type,
                "origin": "push",
            ]
            if let actionId = parsed.actionId { receipt["actionId"] = actionId }
            if let metadata = parsed.metadata { receipt["m"] = metadata }
            await enqueue(receipt)
            queuedAny = true
            if parsed.isOpen {
                opensFound.append(parsed.toOpen())
            }
        }
        if queuedAny { kickFlush() }
        if launch, let last = opensFound.last {
            launchOpen = last
        }
        for open in opensFound {
            opens.emit(open)
        }
    }

    // MARK: - Lifecycle

    /// The app moved to the background: saves the session's last activity and flushes.
    public func onBackground() async {
        await guarded("background") {
            let now = self.clock()
            self.backgroundedAt = now
            if let id = self.sessionId, let start = self.sessionStart {
                self.state["session"] = [
                    "id": id,
                    "start": AFISO8601.string(start),
                    "lastActive": AFISO8601.string(now),
                ]
                await self.persist()
            }
            self.kickFlush()
        }
    }

    /// The app returned to the foreground: drains notifications, then applies the session timeout
    /// and sends `app_open`, and refreshes the profile. Does nothing more unless the app was
    /// backgrounded first.
    public func onForeground() async {
        await guarded("foreground") {
            await self.drainNotifications()
            guard let background = self.backgroundedAt else { return }
            self.backgroundedAt = nil
            let now = self.clock()
            if self.options.autocaptureLifecycle {
                if now.timeIntervalSince(background) >= AFCore.sessionTimeout, self.sessionId != nil {
                    let start = self.sessionStart ?? background
                    await self.event("session_end", at: background,
                                     properties: ["durationSec": Int(background.timeIntervalSince(start))],
                                     implicit: true)
                    self.sessionId = nil
                }
                await self.event("app_open", at: now, implicit: true, sessionOverride: self.sessionId)
                if self.sessionId == nil {
                    await self.startSession(now)
                }
            }
            await self.profileTracker?.refresh()
        }
    }

    // MARK: - Private: launch and sessions

    /// Launch lifecycle (Dart `_launch`): install and update detection, the stored session, and
    /// `app_open`. Stores the app version.
    private func launch() async {
        await guarded("launch") {
            let now = self.clock()
            let raw = await self.deviceInfo.read()
            let version = AFCore.versionString(raw)
            let stored = self.state["appVersion"] as? String

            if self.options.autocaptureLifecycle {
                if let version = version {
                    if stored == nil {
                        await self.event("app_installed", at: now, implicit: true)
                    } else if stored != version {
                        await self.event("app_updated", at: now,
                                         properties: ["from": stored ?? "", "to": version],
                                         implicit: true)
                    }
                }
                await self.resumeStoredSession(now)
                await self.event("app_open", at: now, implicit: true)
                if self.sessionId == nil {
                    await self.startSession(now)
                }
            }
            if let version = version, stored != version {
                self.state["appVersion"] = version
                await self.persist()
            }
        }
    }

    /// `version`, or `version+build` when the build is present. Nil when there is no version.
    private static func versionString(_ raw: AFRawDeviceInfo) -> String? {
        guard let version = raw.appVersion, !version.isEmpty else { return nil }
        guard let build = raw.appBuild, !build.isEmpty else { return version }
        return "\(version)+\(build)"
    }

    /// Restores the session saved by `onBackground`, or ends it when it was idle too long.
    private func resumeStoredSession(_ now: Date) async {
        guard let saved = state["session"] as? AFJSON else { return }
        let id = saved["id"] as? String
        let start = (saved["start"] as? String).flatMap { AFISO8601.parseLenient($0) }
        let last = (saved["lastActive"] as? String).flatMap { AFISO8601.parseLenient($0) }
        state.removeValue(forKey: "session")
        guard let savedId = id, let savedStart = start, let savedLast = last else { return }
        if now.timeIntervalSince(savedLast) >= AFCore.sessionTimeout {
            await event("session_end", at: savedLast,
                        properties: ["durationSec": Int(savedLast.timeIntervalSince(savedStart))],
                        implicit: true, sessionOverride: savedId)
        } else {
            sessionId = savedId
            sessionStart = savedStart
        }
    }

    private func startSession(_ now: Date) async {
        sessionId = "s_" + uuid().replacingOccurrences(of: "-", with: "")
        sessionStart = now
        await event("session_start", at: now, implicit: true)
    }

    // MARK: - Private: items

    /// Builds a wire item (Dart `_item`): messageId, kind, ISO ts, then the extra keys.
    private func item(_ kind: String, at: Date, _ extra: AFJSON) -> AFJSON {
        var result: AFJSON = [
            "messageId": uuid(),
            "kind": kind,
            "ts": AFISO8601.string(at),
        ]
        for (key, value) in extra {
            result[key] = value
        }
        return result
    }

    /// Builds and queues an `event` item (Dart `_event`).
    private func event(_ name: String, at: Date, properties: AFJSON? = nil, implicit: Bool = false,
                       sessionOverride: String? = nil, screenOverride: String? = nil) async {
        let session = sessionOverride ?? sessionId
        let currentScreen = screenOverride ?? screen
        var extra: AFJSON = ["name": name]
        if implicit { extra["implicit"] = true }
        if let properties = properties, !properties.isEmpty { extra["properties"] = properties }
        if let session = session { extra["sessionId"] = session }
        if let currentScreen = currentScreen { extra["screen"] = currentScreen }
        await enqueue(item("event", at: at, extra))
    }

    /// Appends to the outbox and flushes once the queue reaches `batchSize` (Dart `_enqueue`).
    private func enqueue(_ item: AFJSON) async {
        await outbox.add(item)
        if await outbox.count() >= options.batchSize {
            kickFlush()
        }
    }

    private func enqueueProfileDelta(_ delta: AFJSON) async {
        await enqueue(item("profile", at: clock(), ["set": delta]))
    }

    /// Starts a flush without waiting for it (Dart `unawaited(engine.flush())`).
    private func kickFlush() {
        guard let engine = syncEngine else { return }
        Task {
            await engine.flush()
        }
    }

    private func armFlushTimer() {
        flushTimer = timerFactory.schedule(after: options.flushInterval) { [weak self] in
            Task {
                await self?.flushTimerFired()
            }
        }
    }

    /// Periodic tick: flushes, then schedules the next tick (Dart `Timer.periodic`).
    private func flushTimerFired() {
        guard !disposed else { return }
        kickFlush()
        armFlushTimer()
    }

    private func persistProfile(_ profile: AFJSON, _ hash: String) async {
        state["profile"] = profile
        state["profileHash"] = hash
        await persist()
    }

    // MARK: - Private: state and guards

    /// Saves a snapshot of the state, after every earlier save (Dart `_persist`).
    private func persist() async {
        let snapshot = state
        let store = stateStore
        let previous = stateTail
        let save = Task {
            await previous.value
            await store.save(snapshot)
        }
        stateTail = save
        await save.value
    }

    /// Runs `body`; a thrown error is logged and dropped (Dart `_guard`).
    private func guarded(_ what: String, _ body: () async throws -> Void) async {
        do {
            try await body()
        } catch {
            log.d("\(what) failed: \(error)")
        }
    }
}

/// Errors inside the core that are logged and dropped, never thrown to the host.
enum AFCoreError: Error, CustomStringConvertible {
    /// An operation needed state that only `start()` creates.
    case notStarted

    var description: String {
        switch self {
        case .notStarted: return "the core has not started"
        }
    }
}
