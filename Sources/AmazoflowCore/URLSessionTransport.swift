import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Dispatch

/// `AFHTTPTransport` on `URLSession` with an ephemeral configuration (no cookies, no cache).
///
/// Uses `dataTask` wrapped in a checked continuation rather than `URLSession.data(for:)`, so it
/// runs on iOS 13. Response header names are lower-cased. Network failures and timeouts throw;
/// any HTTP status is returned.
public final class AFURLSessionTransport: AFHTTPTransport {
    private let session: URLSession

    /// Creates a transport with its own ephemeral session.
    public init() {
        session = URLSession(configuration: .ephemeral)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Sends `request` and returns the response. Throws on transport failure or timeout.
    public func send(_ request: AFHTTPRequest) async throws -> AFHTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method
        urlRequest.allHTTPHeaderFields = request.headers
        urlRequest.httpBody = request.body

        return try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<AFHTTPResponse, Error>) in
            let task = session.dataTask(with: urlRequest) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.resume(throwing: URLError(.badServerResponse))
                    return
                }
                var headers: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    guard let name = key as? String else { continue }
                    headers[name.lowercased()] = "\(value)"
                }
                continuation.resume(returning: AFHTTPResponse(
                    status: http.statusCode, headers: headers, body: data ?? Data()))
            }
            task.resume()
        }
    }
}

/// `AFTimerFactory` on `DispatchQueue.global`. A cancelled timer does not fire.
public struct AFDispatchTimerFactory: AFTimerFactory {
    /// Creates the factory.
    public init() {}

    /// Runs `fire` after `seconds` (never negative) unless the returned handle is cancelled first.
    public func schedule(after seconds: TimeInterval,
                         _ fire: @escaping @Sendable () -> Void) -> AFCancellable {
        let item = DispatchWorkItem(block: fire)
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return DispatchTimerHandle(item: item)
    }
}

/// Cancellation handle for `AFDispatchTimerFactory`.
private final class DispatchTimerHandle: AFCancellable {
    private let item: DispatchWorkItem

    init(item: DispatchWorkItem) {
        self.item = item
    }

    func cancel() {
        item.cancel()
    }
}
