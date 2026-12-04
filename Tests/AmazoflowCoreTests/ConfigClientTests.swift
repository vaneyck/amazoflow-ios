import Foundation
import XCTest
@testable import AmazoflowCore

/// Port of test/config_client_test.dart (all tests). The Dart `_ThrowingStore` case is ported with
/// a store that drops everything: the seam methods do not throw.
final class ConfigClientTests: XCTestCase {

    private let publishableKey = "pk_test_abcdefghijklmnopqrstuvwx"

    /// The `/config` body used by the Dart tests.
    private var body: AFJSON {
        [
            "configVersion": "m2-1",
            "deepLinks": [
                "domains": ["hidetheword.app"],
                "schemes": ["htw"],
            ],
            "app": [
                "id": "app_htw",
                "name": "Hide the Word",
                "iosBundleId": "app.hidetheword.ios",
                "androidPackage": "app.hidetheword.android",
            ],
        ]
    }

    private func okResponse(etag: String? = "\"v1\"") -> AFHTTPResponse {
        var headers: [String: String] = [:]
        if let etag = etag { headers["etag"] = etag }
        return jsonResponse(body, status: 200, headers: headers)
    }

    private func makeClient(_ transport: ConfigFakeTransport, store: AFStateStore,
                            override: AFDeepLinkAllowlist? = nil) -> AFConfigClient {
        AFConfigClient(host: "https://example.test", publishableKey: publishableKey,
                       installationId: "inst-1", store: store, deepLinkAllowlist: override,
                       transport: transport)
    }

    /// The cached `remoteConfig` entry of the store.
    private func cachedEntry(_ store: AFStateStore) async -> [String: Any]? {
        let state = await store.load()
        return state[AFConfigClient.stateKey] as? [String: Any]
    }

    // MARK: - Tests

    func test200ParsesDeepLinksAndAppAndCachesBodyAndETag() async {
        let store = AFMemoryStateStore()
        let transport = ConfigFakeTransport { _, _ in self.okResponse() }
        let client = makeClient(transport, store: store)

        let config = await client.fetch()

        XCTAssertNotNil(config)
        XCTAssertEqual(client.deepLinks?.domains, ["hidetheword.app"])
        XCTAssertEqual(client.deepLinks?.schemes, ["htw"])
        XCTAssertEqual(client.app?.id, "app_htw")
        XCTAssertEqual(client.app?.androidPackage, "app.hidetheword.android")

        XCTAssertEqual(transport.requests.count, 1)
        let request = transport.requests[0]
        XCTAssertEqual(request.url.absoluteString, "https://example.test/api/sdk/v1/config")
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.headers["Authorization"], "Bearer " + publishableKey)
        XCTAssertEqual(request.headers["X-AF-Installation"], "inst-1")
        XCTAssertNil(request.headers["If-None-Match"])

        let cached = await cachedEntry(store)
        XCTAssertEqual(cached?["etag"] as? String, "\"v1\"")
        XCTAssertEqual(AFProfile.canonicalJSON(cached?["body"]), AFProfile.canonicalJSON(body))
    }

    func testSecondFetchSendsIfNoneMatchAndServesTheCacheOn304() async {
        let store = AFMemoryStateStore()
        let transport = ConfigFakeTransport { _, index in
            index == 0 ? self.okResponse() : AFHTTPResponse(status: 304)
        }
        let client = makeClient(transport, store: store)

        _ = await client.fetch()
        let config = await client.fetch()

        XCTAssertEqual(transport.requests[1].headers["If-None-Match"], "\"v1\"")
        XCTAssertEqual(config?.deepLinks.domains, ["hidetheword.app"])
        XCTAssertEqual(client.app?.name, "Hide the Word")
        // The 304 does not rewrite the cache.
        let cached = await cachedEntry(store)
        XCTAssertEqual(cached?["etag"] as? String, "\"v1\"")
    }

    func testANewClientOnTheSameStoreServesTheCacheOffline() async {
        let store = AFMemoryStateStore()
        _ = await makeClient(ConfigFakeTransport { _, _ in self.okResponse() }, store: store).fetch()

        let offline = ConfigFakeTransport { _, _ in throw ConfigTestError.noNetwork }
        let client = makeClient(offline, store: store)
        XCTAssertNil(client.deepLinks, "nothing served before a fetch")

        let config = await client.fetch()

        XCTAssertEqual(config?.deepLinks.schemes, ["htw"])
        XCTAssertEqual(client.deepLinks?.domains, ["hidetheword.app"])
        XCTAssertEqual(offline.requests.count, 1)
        XCTAssertEqual(offline.requests[0].headers["If-None-Match"], "\"v1\"")
    }

    func testNetworkErrorWithNoCacheReturnsNilAndExposesNothing() async {
        let client = makeClient(ConfigFakeTransport { _, _ in throw ConfigTestError.noNetwork },
                                store: AFMemoryStateStore())

        let config = await client.fetch()
        XCTAssertNil(config)
        XCTAssertNil(client.deepLinks)
        XCTAssertNil(client.app)
    }

    func test500AndAMalformedBodyBothFallBackToTheCache() async {
        let store = AFMemoryStateStore()
        _ = await makeClient(ConfigFakeTransport { _, _ in self.okResponse() }, store: store).fetch()

        let bad = ConfigFakeTransport { _, index in
            index == 0
                ? AFHTTPResponse(status: 500, body: Data("oops".utf8))
                : AFHTTPResponse(status: 200, body: Data("not json".utf8))
        }
        let client = makeClient(bad, store: store)

        let first = await client.fetch()
        XCTAssertEqual(first?.deepLinks.domains, ["hidetheword.app"])
        let second = await client.fetch()
        XCTAssertEqual(second?.deepLinks.domains, ["hidetheword.app"])
        XCTAssertEqual(bad.requests.count, 2)
    }

    func test200WithoutAnETagIsCachedAndTheNextFetchIsUnconditional() async {
        let store = AFMemoryStateStore()
        let transport = ConfigFakeTransport { _, _ in self.okResponse(etag: nil) }
        let client = makeClient(transport, store: store)

        _ = await client.fetch()
        _ = await client.fetch()

        XCTAssertNil(transport.requests[1].headers["If-None-Match"])
        let cached = await cachedEntry(store)
        XCTAssertTrue(cached?["etag"] is NSNull, "a missing ETag is stored as null")
        XCTAssertEqual(AFProfile.canonicalJSON(cached?["body"]), AFProfile.canonicalJSON(body))
    }

    func testAnAbsentDeepLinksBlockMeansNothingIsAllowed() async {
        let transport = ConfigFakeTransport { _, _ in
            jsonResponse(["configVersion": "m1-1"])
        }
        let client = makeClient(transport, store: AFMemoryStateStore())

        _ = await client.fetch()

        XCTAssertEqual(client.deepLinks?.domains, [])
        XCTAssertEqual(client.deepLinks?.schemes, [])
        XCTAssertNil(client.app)
    }

    func testANew200ReplacesTheCachedAllowlist() async {
        let store = AFMemoryStateStore()
        var version = 0
        let transport = ConfigFakeTransport { _, _ in
            version += 1
            return jsonResponse([
                "deepLinks": [
                    "domains": ["v\(version).example"],
                    "schemes": [String](),
                ],
            ], etag: "\"v\(version)\"")
        }
        let client = makeClient(transport, store: store)

        _ = await client.fetch()
        _ = await client.fetch()

        XCTAssertEqual(client.deepLinks?.domains, ["v2.example"])
        XCTAssertEqual(transport.requests[1].headers["If-None-Match"], "\"v1\"")
    }

    func testDeepLinkAllowlistOverridesTheCachedAllowlist() async {
        let store = AFMemoryStateStore()
        _ = await makeClient(ConfigFakeTransport { _, _ in self.okResponse() }, store: store).fetch()

        let override = AFDeepLinkAllowlist(domains: ["host.example"])
        let client = makeClient(ConfigFakeTransport { _, _ in throw ConfigTestError.noNetwork },
                                store: store, override: override)

        XCTAssertEqual(client.deepLinks, override, "the override is served before any fetch")
        _ = await client.fetch()
        XCTAssertEqual(client.deepLinks?.domains, ["host.example"])
        XCTAssertEqual(client.deepLinks?.schemes, [], "replaced as a whole")
        XCTAssertEqual(client.app?.id, "app_htw", "the app still comes from the config")
    }

    func testAStoreThatDropsEverythingStillServesAFreshConfig() async {
        let transport = ConfigFakeTransport { _, _ in self.okResponse() }
        let client = makeClient(transport, store: NullConfigStateStore())

        let config = await client.fetch()

        XCTAssertEqual(config?.deepLinks.domains, ["hidetheword.app"])
        XCTAssertEqual(client.deepLinks?.schemes, ["htw"])
    }

    func testLoadCachedServesTheCacheWithoutARequest() async {
        let store = AFMemoryStateStore()
        _ = await makeClient(ConfigFakeTransport { _, _ in self.okResponse() }, store: store).fetch()

        let transport = ConfigFakeTransport { _, _ in throw ConfigTestError.mustNotBeCalled }
        let client = makeClient(transport, store: store)

        let config = await client.loadCached()

        XCTAssertEqual(config?.app?.name, "Hide the Word")
        XCTAssertEqual(client.deepLinks?.domains, ["hidetheword.app"])
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: - Parsing (AFRemoteConfig)

    func testFromJSONSkipsNonStringEntriesAndReadsTheRawBody() {
        let config = AFRemoteConfig.fromJSON([
            "deepLinks": ["domains": ["a.example", 3, "b.example"], "schemes": "htw"],
            "app": ["id": "x", "name": 7],
        ])

        XCTAssertEqual(config.deepLinks.domains, ["a.example", "b.example"])
        XCTAssertEqual(config.deepLinks.schemes, [], "a non-list schemes value means none")
        XCTAssertNil(config.app, "an app without a string name is ignored")
        XCTAssertNotNil(config.raw["app"])
    }
}

// MARK: - Fakes

fileprivate enum ConfigTestError: Error {
    case noNetwork
    case mustNotBeCalled
}

/// Builds a JSON response with lower-cased header names, as the transport seam requires.
fileprivate func jsonResponse(_ body: Any, status: Int = 200, etag: String? = nil) -> AFHTTPResponse {
    jsonResponse(body, status: status, headers: etag.map { ["etag": $0] } ?? [:])
}

fileprivate func jsonResponse(_ body: Any, status: Int, headers: [String: String]) -> AFHTTPResponse {
    let data = (try? JSONSerialization.data(withJSONObject: body, options: [])) ?? Data()
    return AFHTTPResponse(status: status, headers: headers, body: data)
}

/// Scriptable transport. The handler gets the request and its zero-based index; each request is
/// recorded. A handler that throws simulates a network failure.
fileprivate final class ConfigFakeTransport: AFHTTPTransport, @unchecked Sendable {
    typealias Handler = (AFHTTPRequest, Int) throws -> AFHTTPResponse

    private let lock = NSLock()
    private let handler: Handler
    private var recorded: [AFHTTPRequest] = []

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [AFHTTPRequest] {
        locked { recorded }
    }

    func send(_ request: AFHTTPRequest) async throws -> AFHTTPResponse {
        let index = locked { () -> Int in
            recorded.append(request)
            return recorded.count - 1
        }
        return try handler(request, index)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// A state store that keeps nothing (the Dart `_ThrowingStore` case, with no throwing seam).
fileprivate final class NullConfigStateStore: AFStateStore {
    func load() async -> AFJSON { [:] }
    func save(_ state: AFJSON) async {}
}
