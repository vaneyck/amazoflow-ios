import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Port of storage.dart: the key-value state store and the installation id.

/// In-memory state store. Starts from `initial` and keeps the last saved object.
public final class AFMemoryStateStore: AFStateStore {
    private let lock = NSLock()
    private var state: AFJSON

    /// - Parameter initial: The state returned by `load()` until something is saved.
    public init(initial: AFJSON = [:]) {
        state = initial
    }

    /// Returns a copy of the stored state.
    public func load() async -> AFJSON {
        locked { state }
    }

    /// Replaces the stored state with a copy of `state`.
    public func save(_ state: AFJSON) async {
        locked { self.state = state }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// JSON object in a file, written atomically (temp file, flush, then replace). A missing or
/// corrupt file loads as an empty object. Saves run one at a time, in order.
public final class AFFileStateStore: AFStateStore {
    private let url: URL
    private let queue = AFSerialQueue()

    /// - Parameter url: The state file (`state.json`). Its parent directory is created on save.
    public init(url: URL) {
        self.url = url
    }

    /// Returns the stored object, or `[:]` when the file is missing, unreadable or not a JSON
    /// object.
    public func load() async -> AFJSON {
        await queue.run { [url] () -> AFJSON in
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONSerialization.jsonObject(with: data),
                  let object = decoded as? [String: Any] else {
                return [:]
            }
            return object
        }
    }

    /// Writes `state` to the file atomically. Failures are logged and dropped.
    public func save(_ state: AFJSON) async {
        await queue.run { [url] in
            guard JSONSerialization.isValidJSONObject(state),
                  let data = try? JSONSerialization.data(withJSONObject: state, options: []) else {
                afLogDebug("state is not encodable; not saved")
                return
            }
            do {
                try afEnsureParent(of: url)
                try afReplaceFile(at: url, with: data)
            } catch {
                afLogDebug("state save failed: \(error)")
            }
        }
    }
}

/// Installation id helpers.
public enum AFInstallation {
    /// The state key holding the installation id (`installationId`).
    public static let stateKey = "installationId"

    /// Returns the persisted installation id, creating it on first use.
    ///
    /// An existing string of at least 8 UTF-16 units is reused. Otherwise `generate()` makes a
    /// new id, which is stored in `state` and saved through `store`.
    ///
    /// - Parameters:
    ///   - state: The state the id is read from and written into.
    ///   - store: Where the updated state is saved.
    ///   - generate: Makes a new id (a UUID v4 in production).
    public static func ensureId(state: inout AFJSON, store: AFStateStore,
                                generate: () -> String = AFUUID.v4) async -> String {
        if let existing = state[stateKey] as? String, existing.utf16.count >= 8 {
            return existing
        }
        let id = generate()
        state[stateKey] = id
        await store.save(state)
        return id
    }
}
