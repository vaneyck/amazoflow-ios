import Dispatch
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Port of outbox.dart. An outbox entry is the wire item itself: a JSON object with at least
// `messageId`, `kind` and `ts`.

/// Default queue limit (Dart `defaultMaxQueue`).
public let afDefaultMaxQueue = 10000
/// Default maximum item age in seconds: 7 days (Dart `defaultMaxAge`).
public let afDefaultMaxAge: TimeInterval = 7 * 24 * 3600

/// The queue rules shared by the memory and the file store. Not thread-safe: callers own the
/// lock or the serial queue.
struct AFOutboxBuffer {
    let maxQueue: Int
    let maxAge: TimeInterval
    let clock: AFClock
    var items: [AFJSON] = []

    init(maxQueue: Int, maxAge: TimeInterval, clock: @escaping AFClock) {
        self.maxQueue = maxQueue
        self.maxAge = maxAge
        self.clock = clock
    }

    /// Evicts down to `maxQueue`: oldest non-identify first, then oldest. Returns true when
    /// something was evicted.
    mutating func evict() -> Bool {
        var evicted = false
        while items.count > maxQueue {
            var idx = items.firstIndex { ($0["kind"] as? String) != "identify" } ?? -1
            if idx < 0 { idx = 0 }
            items.remove(at: idx)
            evicted = true
        }
        return evicted
    }

    /// Drops items whose `ts` is older than `maxAge` relative to the clock. Items whose `ts` is
    /// missing or unparseable are kept. Returns true when something was dropped.
    mutating func expire() -> Bool {
        let cutoff = clock().addingTimeInterval(-maxAge)
        let before = items.count
        items.removeAll { item in
            guard let raw = item["ts"] as? String, let ts = AFISO8601.parseLenient(raw) else { return false }
            return ts < cutoff
        }
        return items.count != before
    }

    /// Removes the items with the given message ids. Returns true when something was removed.
    mutating func remove(_ messageIds: [String]) -> Bool {
        let ids = Set(messageIds)
        if ids.isEmpty { return false }
        let before = items.count
        items.removeAll { item in
            guard let id = item["messageId"] as? String else { return false }
            return ids.contains(id)
        }
        return items.count != before
    }
}

/// In-memory outbox store. Also the rule set behind `AFFileOutboxStore`.
public final class AFMemoryOutboxStore: AFOutboxStore {
    private let lock = NSLock()
    private var buffer: AFOutboxBuffer

    /// - Parameters:
    ///   - maxQueue: Items kept before eviction starts (oldest non-identify first).
    ///   - maxAge: Items older than this (by `ts`) are dropped on `peek`.
    ///   - clock: Source of the current time.
    public init(maxQueue: Int = afDefaultMaxQueue, maxAge: TimeInterval = afDefaultMaxAge,
                clock: @escaping AFClock = AFSystemClock) {
        buffer = AFOutboxBuffer(maxQueue: maxQueue, maxAge: maxAge, clock: clock)
    }

    /// Appends the item, then evicts down to the queue limit.
    public func add(_ item: AFJSON) async {
        locked {
            buffer.items.append(item)
            _ = buffer.evict()
        }
    }

    /// Returns up to `limit` of the oldest items, after dropping expired ones.
    public func peek(_ limit: Int) async -> [AFJSON] {
        locked {
            _ = buffer.expire()
            return Array(buffer.items.prefix(max(0, limit)))
        }
    }

    /// Removes the items with the given message ids.
    public func remove(_ messageIds: [String]) async {
        locked { _ = buffer.remove(messageIds) }
    }

    /// Number of queued items.
    public func count() async -> Int {
        locked { buffer.items.count }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// JSON-lines outbox file. Appends are a single write; removals and evictions rewrite the whole
/// file atomically (temp file then replace). Every operation runs on one serial queue, so calls
/// keep their order under concurrency. The file is read once, on first use.
public final class AFFileOutboxStore: AFOutboxStore {
    private let url: URL
    private let queue = AFSerialQueue()
    private var buffer: AFOutboxBuffer
    private var loaded = false

    /// - Parameters:
    ///   - url: The JSON-lines file (`outbox.jsonl`). Its parent directory is created on write.
    ///   - maxQueue: Items kept before eviction starts.
    ///   - maxAge: Items older than this (by `ts`) are dropped.
    ///   - clock: Source of the current time.
    public init(url: URL, maxQueue: Int = afDefaultMaxQueue, maxAge: TimeInterval = afDefaultMaxAge,
                clock: @escaping AFClock = AFSystemClock) {
        self.url = url
        buffer = AFOutboxBuffer(maxQueue: maxQueue, maxAge: maxAge, clock: clock)
    }

    /// Appends the item, evicting old items if the queue exceeds its limit.
    public func add(_ item: AFJSON) async {
        await queue.run {
            self.loadIfNeeded()
            self.buffer.items.append(item)
            if self.buffer.evict() {
                self.persistRewrite()
            } else {
                self.persistAppend(item)
            }
        }
    }

    /// Returns up to `limit` of the oldest items, after dropping expired ones.
    public func peek(_ limit: Int) async -> [AFJSON] {
        await queue.run {
            self.loadIfNeeded()
            if self.buffer.expire() { self.persistRewrite() }
            return Array(self.buffer.items.prefix(max(0, limit)))
        }
    }

    /// Removes the items with the given message ids.
    public func remove(_ messageIds: [String]) async {
        await queue.run {
            self.loadIfNeeded()
            if self.buffer.remove(messageIds) { self.persistRewrite() }
        }
    }

    /// Number of queued items.
    public func count() async -> Int {
        await queue.run {
            self.loadIfNeeded()
            return self.buffer.items.count
        }
    }

    // MARK: - File work (only ever called on the serial queue)

    /// Reads the file once. Corrupt lines are skipped. Then evicts and expires, rewriting the
    /// file if that changed anything.
    private func loadIfNeeded() {
        if loaded { return }
        loaded = true
        if let data = try? Data(contentsOf: url) {
            for line in afSplitLines(data) {
                if afIsBlank(line) { continue }
                if let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                    buffer.items.append(obj)
                }
            }
        }
        let evicted = buffer.evict()
        let expired = buffer.expire()
        if evicted || expired { persistRewrite() }
    }

    private func persistAppend(_ item: AFJSON) {
        guard let line = afEncodeLine(item) else { return }
        do {
            try afEnsureParent(of: url)
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { handle.closeFile() }
                handle.seekToEndOfFile()
                handle.write(line)
            } else {
                try line.write(to: url, options: [])
            }
        } catch {
            afLogDebug("outbox append failed: \(error)")
        }
    }

    private func persistRewrite() {
        var out = Data()
        for item in buffer.items {
            if let line = afEncodeLine(item) { out.append(line) }
        }
        do {
            try afEnsureParent(of: url)
            try afReplaceFile(at: url, with: out)
        } catch {
            afLogDebug("outbox rewrite failed: \(error)")
        }
    }
}

// MARK: - Shared file helpers (internal)

/// A serial FIFO queue for file work: operations run one at a time, in submission order, off the
/// caller's executor. Not public.
final class AFSerialQueue {
    private let queue = DispatchQueue(label: "com.amazoflow.sdk.core.storage")

    func run<T>(_ op: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: op()) }
        }
    }
}

/// One JSON object encoded as a line terminated by `\n`, or nil when it cannot be encoded.
func afEncodeLine(_ item: AFJSON) -> Data? {
    guard JSONSerialization.isValidJSONObject(item),
          var data = try? JSONSerialization.data(withJSONObject: item, options: []) else {
        afLogDebug("outbox item is not encodable; skipped")
        return nil
    }
    data.append(0x0A)
    return data
}

/// Creates the parent directory of `url` (recursively) when it is missing.
func afEnsureParent(of url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
}

/// Writes `data` to `<url>.tmp`, flushes it, then moves it over `url`. Leaves no temp file behind
/// on success.
func afReplaceFile(at url: URL, with data: Data) throws {
    let fm = FileManager.default
    let tmp = URL(fileURLWithPath: url.path + ".tmp")
    try? fm.removeItem(at: tmp)
    try afWriteSynced(data, to: tmp)
    #if canImport(Darwin)
    if fm.fileExists(atPath: url.path) {
        do {
            _ = try fm.replaceItemAt(url, withItemAt: tmp)
            return
        } catch {
            // Fall through to remove and move.
        }
    }
    #endif
    // Linux Foundation's replaceItemAt does not replace an existing file, so remove and move.
    // Between the two calls a crash leaves no file at `url`; loaders treat that as empty.
    if fm.fileExists(atPath: url.path) {
        try? fm.removeItem(at: url)
    }
    try fm.moveItem(at: tmp, to: url)
}

/// Creates `url` with `data` and flushes it to disk.
func afWriteSynced(_ data: Data, to url: URL) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { handle.closeFile() }
    handle.write(data)
    handle.synchronizeFile()
}

/// Splits file bytes on `\n` and `\r` (covers `\r\n` too), without the separators.
func afSplitLines(_ data: Data) -> [[UInt8]] {
    var lines: [[UInt8]] = []
    var current: [UInt8] = []
    for byte in data {
        if byte == 0x0A || byte == 0x0D {
            lines.append(current)
            current = []
        } else {
            current.append(byte)
        }
    }
    if !current.isEmpty { lines.append(current) }
    return lines
}

/// True when the line holds only whitespace (Dart `trim().isEmpty`).
func afIsBlank(_ line: [UInt8]) -> Bool {
    line.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0B || $0 == 0x0C }
}

/// Debug logging hook for the logic modules. Nothing here may throw, so failures are only noted.
/// The coordinator routes this to `AFLog` at debug level when merging.
func afLogDebug(_ message: @autoclosure () -> String) {
    _ = message
}

// MARK: - ISO-8601 parsing (private until AFISO8601 lands)


/// Days since 1970-01-01 for a proleptic Gregorian date (H. Hinnant's algorithm).
private func afDaysFromCivil(year: Int, month: Int, day: Int) -> Int {
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let mp = (month + 9) % 12
    let doy = (153 * mp + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + doe - 719468
}
