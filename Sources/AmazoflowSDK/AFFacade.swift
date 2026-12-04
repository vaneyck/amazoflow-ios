import Foundation

/// Serial, ordered path for facade calls. Each call is an operation on `Target`. One task runs the
/// operations in the order they were enqueued, awaiting each one before the next.
///
/// `AsyncStream.Continuation.yield` appends synchronously, so calls made one after another (on any
/// thread) run in that order. This is what keeps `identify(...)` before `track(...)` in AFRuntime.
/// `enqueue` never blocks the caller.
final class AFCallQueue<Target: Sendable>: Sendable {
    typealias Operation = @Sendable (Target) async -> Void

    private let continuation: AsyncStream<Operation>.Continuation

    /// Starts the consumer task. Operations run against `target`.
    init(target: Target) {
        var captured: AsyncStream<Operation>.Continuation?
        let stream = AsyncStream<Operation>(bufferingPolicy: .unbounded) { continuation in
            captured = continuation
        }
        continuation = captured!
        Task {
            for await operation in stream {
                await operation(target)
            }
        }
    }

    /// Adds an operation to the end of the queue. Returns at once.
    func enqueue(_ operation: @escaping Operation) {
        continuation.yield(operation)
    }
}

/// The facade's state and its ordered call path. `Amazoflow` forwards to `AFFacade.shared`. Tests
/// build their own instances with a fake core factory.
final class AFFacade: @unchecked Sendable {
    typealias CoreFactory = (String, AmazoflowOptions) async throws -> AFCore

    static let shared = AFFacade(runtime: AFRuntime(), makeCore: AFProductionCore.make)

    let runtime: AFRuntime
    let notifications: AmazoflowNotifications

    private let queue: AFCallQueue<AFRuntime>
    private let makeCore: CoreFactory
    private let lock = NSLock()
    private var installationIdValue: String?
    private var core: AFCore?

    init(runtime: AFRuntime, makeCore: @escaping CoreFactory) {
        self.runtime = runtime
        self.makeCore = makeCore
        queue = AFCallQueue(target: runtime)
        notifications = AmazoflowNotifications(source: runtime)
    }

    /// The installation id. Nil until an initialize has completed.
    var installationId: String? {
        locked { installationIdValue }
    }

    /// Adds an operation to the ordered path. Every facade call goes through here.
    func enqueue(_ operation: @escaping AFCallQueue<AFRuntime>.Operation) {
        queue.enqueue(operation)
    }

    /// Initializes in order with the other calls; returns at once.
    func initialize(publishableKey: String, options: AmazoflowOptions) {
        enqueue { runtime in
            await self.performInitialize(publishableKey, options, runtime)
        }
    }

    /// Initializes in order with the other calls; returns when the start is done.
    func initializeAndWait(publishableKey: String, options: AmazoflowOptions) async {
        await withCheckedContinuation { continuation in
            enqueue { runtime in
                await self.performInitialize(publishableKey, options, runtime)
                continuation.resume()
            }
        }
    }

    /// Flushes in order with the other calls; returns when the flush is done.
    func flushAndWait() async {
        await withCheckedContinuation { continuation in
            enqueue { runtime in
                await runtime.flush()
                continuation.resume()
            }
        }
    }

    /// Asks the live core to drain the native pending store now. Runs after any initialize already
    /// queued, and does nothing before the core exists (its start drain picks the events up).
    func requestNotificationDrain() {
        enqueue { _ in
            let current = self.locked { self.core }
            await current?.drainNotifications()
        }
    }

    private func performInitialize(_ publishableKey: String, _ options: AmazoflowOptions,
                                   _ runtime: AFRuntime) async {
        await runtime.initialize(publishableKey: publishableKey, options: options,
                                 coreFactory: { key, opts in
            let made = try await self.makeCore(key, opts)
            self.locked { self.core = made }
            return made
        })
        let id = await runtime.installationId
        locked { installationIdValue = id }
        AFAppLifecycle.install(
            onForeground: { self.enqueue { await $0.appDidEnterForeground() } },
            onBackground: { self.enqueue { await $0.appDidEnterBackground() } })
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// The production core: file-backed stores under Application Support, the platform device source,
/// the native pending store and the URLSession transport (the AFCore default).
enum AFProductionCore {
    static func make(publishableKey: String, options: AmazoflowOptions) throws -> AFCore {
        let directory = try storageDirectory()
        return AFCore(
            publishableKey: publishableKey,
            options: options,
            outbox: AFFileOutboxStore(url: directory.appendingPathComponent("outbox.jsonl"),
                                      maxQueue: options.maxQueue),
            stateStore: AFFileStateStore(url: directory.appendingPathComponent("state.json")),
            deviceInfo: AFPlatformDeviceInfo(),
            pendingEvents: AFNativePendingEventSource(store: AFNotificationSupport.pendingStore))
    }

    /// `Library/Application Support/amazoflow/` (the on-disk location the plan fixes for both platforms).
    static func storageDirectory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return support.appendingPathComponent("amazoflow", isDirectory: true)
    }
}
