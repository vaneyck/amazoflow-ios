import Foundation
import XCTest
@testable import AmazoflowCore

// Port of the "SyncClient requests" group in test/sync_client_test.dart. The shared helpers in this
// file (fake transport, fixtures, deterministic randomness) are also used by BackoffTests and
// SyncEngineTests.

/// 2026-12-02T18:00:03.120Z, the fixed "now" of the sync tests.
let afTestNow = AFISO8601.parse("2026-12-02T18:00:03.120Z") ?? Date(timeIntervalSince1970: 0)

/// Clock that always answers `afTestNow`.
let afTestClock: AFClock = { afTestNow }

/// Port of `eventItem` from test/support/fakes.dart.
func afTestItem(_ id: String, name: String = "e", ts: String = "2026-12-02T18:00:00.000Z",
                kind: String = "event") -> AFJSON {
    var item: AFJSON = ["messageId": id, "kind": kind, "ts": ts]
    if kind == "event" { item["name"] = name }
    if kind == "identify" { item["userId"] = "u" }
    return item
}

/// Canonical bytes of a JSON object, for comparing decoded values.
func afTestCanonical(_ object: Any) -> Data {
    return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
}

/// Response with a JSON body and lower-cased headers.
func afTestJSONResponse(_ object: Any, status: Int = 200,
                        headers: [String: String] = [:]) -> AFHTTPResponse {
    let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    var lowered: [String: String] = ["content-type": "application/json"]
    for (name, value) in headers {
        lowered[name.lowercased()] = value
    }
    return AFHTTPResponse(status: status, headers: lowered, body: body)
}

/// Client wired to `transport`, with the Dart test's inputs. `sdkWrapper` is `flutter` because the
/// Dart expectations were written for the Flutter build; the native default is `ios`.
func afTestClient(_ transport: AFHTTPTransport, gzip: Bool = true,
                  clock: @escaping AFClock = afTestClock) -> AFSyncClient {
    return AFSyncClient(host: "https://example.test",
                        publishableKey: "pk_test_abcdefghijklmnopqrstuvwx",
                        installationId: "inst-1", transport: transport, clock: clock,
                        gzip: gzip, sdkWrapper: "flutter")
}

/// A request as the fake received it, with the body decoded (gunzipped when gzip encoded).
struct AFRecordedRequest {
    let request: AFHTTPRequest
    /// Body bytes exactly as sent.
    let body: [UInt8]
    /// The decoded JSON object, or nil when the body is not one.
    let json: AFJSON?

    var path: String { request.url.path }
    var headers: [String: String] { request.headers }
    var items: [AFJSON] { (json?["items"] as? [AFJSON]) ?? [] }

    init(_ request: AFHTTPRequest) {
        self.request = request
        let raw = [UInt8](request.body ?? Data())
        body = raw
        let plain: [UInt8]? = request.headers["Content-Encoding"] == "gzip"
            ? (try? afTestGunzip(raw)) : raw
        json = plain.flatMap { bytes -> AFJSON? in
            (try? JSONSerialization.jsonObject(with: Data(bytes))) as? AFJSON
        }
    }
}

/// Answers a request. `index` counts the requests received so far, from 0.
typealias AFFakeResponder = (AFRecordedRequest, Int) throws -> AFHTTPResponse

/// Scriptable `AFHTTPTransport` that records every request. By default every batch item is `ok`
/// and `/devices` answers 201 (port of `FakeServer` in test/support/fakes.dart). A responder that
/// throws simulates a network failure.
final class AFFakeTransport: AFHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [AFRecordedRequest] = []
    private var currentResponder: AFFakeResponder

    init(_ responder: @escaping AFFakeResponder = AFFakeTransport.defaultResponder) {
        currentResponder = responder
    }

    /// The responder used for the next request.
    var responder: AFFakeResponder {
        get { locked { currentResponder } }
        set { locked { currentResponder = newValue } }
    }

    var requests: [AFRecordedRequest] { locked { recorded } }

    var batches: [AFRecordedRequest] { requests.filter { $0.path.hasSuffix("/batch") } }

    var devices: [AFRecordedRequest] { requests.filter { $0.path.hasSuffix("/devices") } }

    static func defaultResponder(_ request: AFRecordedRequest, _ index: Int) throws
        -> AFHTTPResponse {
        if request.path.hasSuffix("/devices") {
            return afTestJSONResponse(["installationId": "x", "versions": ["config": "m1-1"]],
                                      status: 201)
        }
        let results: [AFJSON] = (0..<request.items.count).map { ["i": $0, "status": "ok"] }
        return afTestJSONResponse(["results": results, "versions": ["config": "m1-1"]])
    }

    func send(_ request: AFHTTPRequest) async throws -> AFHTTPResponse {
        let record = AFRecordedRequest(request)
        let (responderNow, index): (AFFakeResponder, Int) = locked {
            recorded.append(record)
            return (currentResponder, recorded.count - 1)
        }
        return try responderNow(record, index)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// Deterministic pseudo-random numbers in `[0, 1)` (linear congruential), for injected jitter.
final class AFTestRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    func next() -> Double {
        state = (state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407)
        return Double(state >> 11) / Double(UInt64(1) << 53)
    }
}

final class SyncClientTests: XCTestCase {
    func testBatchIsGzipEncodedWithTheContractHeaders() async throws {
        let transport = AFFakeTransport()
        let res = await afTestClient(transport).sendBatch([afTestItem("aaaaaaaa1")])
        XCTAssertEqual(res.status, .ok)

        XCTAssertEqual(transport.batches.count, 1)
        let r = try XCTUnwrap(transport.batches.first)
        XCTAssertEqual(r.request.url.absoluteString, "https://example.test/api/sdk/v1/batch")
        XCTAssertEqual(r.headers["Content-Encoding"], "gzip")
        XCTAssertTrue(r.headers["Content-Type"]?.hasPrefix("application/json") == true)
        XCTAssertEqual(r.headers["Authorization"], "Bearer pk_test_abcdefghijklmnopqrstuvwx")
        XCTAssertEqual(r.headers["X-AF-Installation"], "inst-1")
        XCTAssertEqual(Array(r.body.prefix(2)), [0x1f, 0x8b]) // gzip magic
        XCTAssertEqual(r.json?["installationId"] as? String, "inst-1")
        XCTAssertEqual(afTestCanonical((r.json?["sdk"] as? AFJSON) ?? [:]),
                       afTestCanonical(["v": "0.1.0", "wrapper": "flutter"]))
        XCTAssertEqual(r.json?["sentAt"] as? String, "2026-12-02T18:00:03.120Z")
        XCTAssertEqual(r.items.count, 1)
        XCTAssertEqual(r.items.first?["messageId"] as? String, "aaaaaaaa1")
    }

    func testBatchCanBeSentWithoutGzip() async throws {
        let transport = AFFakeTransport()
        _ = await afTestClient(transport, gzip: false).sendBatch([afTestItem("aaaaaaaa1")])
        let r = try XCTUnwrap(transport.batches.first)
        XCTAssertNil(r.headers["Content-Encoding"])
        XCTAssertEqual(r.items.count, 1)
    }

    func testDevicesPostsProfileAndAcceptsCreated() async throws {
        let transport = AFFakeTransport()
        let profile: AFJSON = ["app": ["appId": "a"]]
        let res = await afTestClient(transport).registerDevice(profile)
        XCTAssertEqual(res.status, .ok)
        XCTAssertEqual(res.httpStatus, 201)
        let d = try XCTUnwrap(transport.devices.first)
        XCTAssertEqual(d.path, "/api/sdk/v1/devices")
        XCTAssertEqual(afTestCanonical(d.json ?? [:]), afTestCanonical(["profile": profile]))
        XCTAssertTrue(d.headers["Authorization"]?.hasPrefix("Bearer ") == true)
        XCTAssertNil(d.headers["Content-Encoding"]) // /devices is never gzipped
    }

    func testParsesPerItemResults() async {
        let transport = AFFakeTransport { _, _ in
            afTestJSONResponse(["results": [
                ["i": 0, "status": "ok"],
                ["i": 1, "status": "duplicate"],
                ["i": 2, "status": "rejected", "code": "invalid"],
                ["i": 3, "status": "retry"],
            ]])
        }
        let items = (0..<4).map { afTestItem("aaaaaaa\($0)") }
        let res = await afTestClient(transport).sendBatch(items)
        XCTAssertEqual(res.results.map { $0.status }, [.ok, .duplicate, .rejected, .retry])
        XCTAssertEqual(res.results[2].code, "invalid")
    }

    func testMapsHTTPFailures() async {
        func send(_ code: Int, _ headers: [String: String] = [:]) async -> AFSendResult {
            let transport = AFFakeTransport { _, _ in
                afTestJSONResponse(["error": "x"], status: code, headers: headers)
            }
            return await afTestClient(transport).sendBatch([afTestItem("aaaaaaaa1")])
        }
        let unauthorized = await send(401)
        XCTAssertEqual(unauthorized.status, .unauthorized)
        let tooLarge = await send(413)
        XCTAssertEqual(tooLarge.status, .tooLarge)
        let badRequest = await send(400)
        XCTAssertEqual(badRequest.status, .badRequest)
        let unavailable = await send(503)
        XCTAssertEqual(unavailable.status, .retry)
        let limited = await send(429, ["retry-after": "42"])
        XCTAssertEqual(limited.status, .retry)
        XCTAssertEqual(limited.retryAfter, 42)
        XCTAssertEqual(limited.httpStatus, 429)
    }

    func testNetworkErrorsAreRetryable() async {
        let transport = AFFakeTransport { _, _ in throw URLError(.notConnectedToInternet) }
        let res = await afTestClient(transport).sendBatch([afTestItem("aaaaaaaa1")])
        XCTAssertEqual(res.status, .retry)
        XCTAssertNil(res.httpStatus)
    }
}
