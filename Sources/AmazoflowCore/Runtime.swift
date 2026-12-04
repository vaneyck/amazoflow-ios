import Foundation

/// Holds the SDK instance and the pre-initialize call queue (port of `AmazoflowRuntime` in
/// runtime.dart, without the Flutter lifecycle and navigator parts).
///
/// Calls made before `initialize` completes are queued with their call-time `Date` (up to
/// `maxPendingCalls`) and replayed in order once the core has started. Queued calls return at
/// once; only `getInitialOpen` waits. Calls made after a disabled initialize are dropped.
public actor AFRuntime {
    /// Queued calls beyond this are dropped (Dart `_maxPendingCalls`).
    public static let maxPendingCalls = 1000

    private let clock: AFClock
    /// Opens from the core are forwarded here. Nonisolated, so subscribing works before initialize.
    nonisolated private let opens = AFOpenHub()

    private var core: AFCore?
    private var initializing = false
    private var disabled = false
    private var draining = false
    private var pending: [(AFCore) async -> Void] = []
    private var launchDone = false
    private var launchWaiters: [CheckedContinuation<Void, Never>] = []
    private var initialOpen: AFNotificationOpen?
    private var opensSubscription: AFSubscription?

    /// - Parameter clock: Source of the call-time timestamp of queued calls.
    public init(clock: @escaping AFClock = AFSystemClock) {
        self.clock = clock
    }

    /// The installation id, or nil before the core has started (or when disabled).
    public var installationId: String? {
        get async { await core?.installationId }
    }

    /// Starts the SDK with the given core (production: built by the platform module). A second
    /// call is ignored. A disabled SDK drops everything and answers nil to `getInitialOpen`. A
    /// failing factory or start is logged; the queue is kept for a later `initialize`.
    ///
    /// - Parameters:
    ///   - publishableKey: The publishable key.
    ///   - options: SDK options. `enabled == false` disables the SDK.
    ///   - coreFactory: Builds the core. Called once per successful initialize.
    public func initialize(publishableKey: String,
                           options: AmazoflowOptions = AmazoflowOptions(),
                           coreFactory: (String, AmazoflowOptions) async throws -> AFCore) async {
        let log = AFLog(enabled: options.debugLogging)
        if core != nil || initializing {
            log.d("initialize called twice; ignoring")
            return
        }
        if !options.enabled {
            disabled = true
            completeLaunch()
            pending.removeAll()
            return
        }
        initializing = true
        do {
            let made = try await coreFactory(publishableKey, options)
            // Subscribe before start(): the start drain emits opens.
            let hub = opens
            opensSubscription = made.addOpenedHandler { open in
                hub.emit(open)
            }
            await made.start()
            let open = await made.launchOpen
            initialOpen = open
            completeLaunch()
            core = made
            await drainPending()
        } catch {
            log.d("initialize failed: \(error)")
            initializing = false
            opensSubscription?.cancel()
            opensSubscription = nil
            completeLaunch()
            // The queue stays so a later initialize can replay it.
        }
    }

    /// The open that launched the app, returned once. Waits for the start drain, so a call made
    /// before initialize completes is answered after it. Later calls return nil.
    public func getInitialOpen() async -> AFNotificationOpen? {
        if !launchDone {
            await withCheckedContinuation { continuation in
                launchWaiters.append(continuation)
            }
        }
        let open = initialOpen
        initialOpen = nil
        return open
    }

    /// A stream of notification opens, from any time (before or after initialize). Each subscriber
    /// gets every later open; the stream ends on `shutdown()`.
    public nonisolated func openedStream() -> AsyncStream<AFNotificationOpen> {
        opens.makeStream()
    }

    /// Calls `handler` for every notification open, from any time, until the subscription is
    /// cancelled.
    public nonisolated func addOpenedHandler(
        _ handler: @escaping @Sendable (AFNotificationOpen) -> Void) -> AFSubscription {
        opens.addHandler(handler)
    }

    /// Identifies the user, or queues the call until initialize.
    public func identify(_ userId: String, traits: AFJSON? = nil) async {
        await call { core, at in
            await core.identify(userId, traits: traits, at: at)
        }
    }

    /// Clears the user, or queues the call until initialize.
    public func reset() async {
        await call { core, at in
            await core.reset(at: at)
        }
    }

    /// Queues an event, or queues the call until initialize.
    public func track(_ name: String, properties: AFJSON? = nil) async {
        await call { core, at in
            await core.track(name, properties: properties, at: at)
        }
    }

    /// Queues user properties, or queues the call until initialize.
    public func setUserProperties(_ properties: AFJSON) async {
        await call { core, at in
            await core.setUserProperties(properties, at: at)
        }
    }

    /// Sets or clears the push token, or queues the call until initialize.
    public func setPushToken(_ token: String?) async {
        await call { core, _ in
            await core.setPushToken(token)
        }
    }

    /// Records a screen view, or queues the call until initialize.
    public func screenView(_ route: String?) async {
        await call { core, at in
            await core.screenView(route, at: at)
        }
    }

    /// Flushes, or queues the call until initialize.
    public func flush() async {
        await call { core, _ in
            await core.flush()
        }
    }

    /// The app moved to the foreground. Does nothing before the core is ready.
    public func appDidEnterForeground() async {
        guard core != nil else { return }
        await call { core, _ in
            await core.onForeground()
        }
    }

    /// The app moved to the background. Does nothing before the core is ready.
    public func appDidEnterBackground() async {
        guard core != nil else { return }
        await call { core, _ in
            await core.onBackground()
        }
    }

    /// Stops the core's timers and ends the open subscription. Test hook and host teardown.
    public func shutdown() async {
        opensSubscription?.cancel()
        opensSubscription = nil
        await core?.dispose()
    }

    // MARK: - Private

    /// Runs `action` now when the core is ready, otherwise queues it (Dart `_call`). The call-time
    /// date is taken here and passed to the action. While a replay is running, new calls queue
    /// behind it, so the order of calls is kept.
    private func call(_ action: @escaping (AFCore, Date) async -> Void) async {
        let at = clock()
        if let core = core, !draining {
            await action(core, at)
            return
        }
        if disabled || pending.count >= AFRuntime.maxPendingCalls {
            return
        }
        pending.append { core in
            await action(core, at)
        }
    }

    /// Replays queued calls in order, each awaited before the next (Dart `_drain`).
    private func drainPending() async {
        guard let core = core else { return }
        draining = true
        while !pending.isEmpty {
            let run = pending.removeFirst()
            await run(core)
        }
        draining = false
    }

    private func completeLaunch() {
        launchDone = true
        let waiters = launchWaiters
        launchWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
