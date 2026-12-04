import XCTest
@testable import AmazoflowSDK
@testable import AmazoflowCore

/// Open source backed by a real `AFOpenHub`, so tests can emit opens from any thread.
private final class HubSource: AFOpenSource, @unchecked Sendable {
    let hub = AFOpenHub()

    func addOpenedHandler(_ handler: @escaping @Sendable (AFNotificationOpen) -> Void) -> AFSubscription {
        hub.addHandler(handler)
    }

    func openedStream() -> AsyncStream<AFNotificationOpen> {
        hub.makeStream()
    }

    func getInitialOpen() async -> AFNotificationOpen? {
        nil
    }
}

final class AmazoflowNotificationsTests: XCTestCase {
    private let open = AFNotificationOpen(nid: "n_abcdefghijklmnopqrst", type: "opened",
                                          at: Date(timeIntervalSince1970: 1_700_000_000),
                                          deepLink: "https://example.com/offer")

    func testOnOpenedHandlerRunsOnMainQueueWhenEmittedOffMain() {
        let source = HubSource()
        let notifications = AmazoflowNotifications(source: source)
        let delivered = expectation(description: "handler called")
        var handlerRanOnMain = false

        let subscription = notifications.onOpened { received in
            handlerRanOnMain = Thread.isMainThread
            XCTAssertEqual(received.nid, "n_abcdefghijklmnopqrst")
            delivered.fulfill()
        }

        let emitted = open
        DispatchQueue.global().async {
            source.hub.emit(emitted)
        }
        wait(for: [delivered], timeout: 5)
        XCTAssertTrue(handlerRanOnMain)
        subscription.cancel()
    }

    func testCancelledSubscriptionReceivesNoMoreOpens() {
        let source = HubSource()
        let notifications = AmazoflowNotifications(source: source)
        let unexpected = expectation(description: "handler must not run")
        unexpected.isInverted = true

        let subscription = notifications.onOpened { _ in
            unexpected.fulfill()
        }
        subscription.cancel()
        source.hub.emit(open)

        wait(for: [unexpected], timeout: 0.5)
    }

    func testOpenedStreamReceivesOpensEmittedAfterAccess() async {
        let source = HubSource()
        let notifications = AmazoflowNotifications(source: source)
        let stream = notifications.openedStream

        source.hub.emit(open)

        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first?.nid, "n_abcdefghijklmnopqrst")
        XCTAssertEqual(first?.deepLink, "https://example.com/offer")
    }

    func testGetInitialOpenIsForwardedFromSource() async {
        let notifications = AmazoflowNotifications(source: HubSource())
        let initial = await notifications.getInitialOpen()
        XCTAssertNil(initial)
    }
}
