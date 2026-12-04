import Foundation

/// The production `AFPendingEventSource` on iOS: drains the UserDefaults-backed `AFPendingStore`.
///
/// Each drained event is returned in its property-list dictionary form (`AFPendingEvent.dictionary`),
/// oldest first. The store is cleared by the drain. Never throws: an empty or unreadable store
/// gives an empty list.
public final class AFNativePendingEventSource: AFPendingEventSource {
    private let store: AFPendingStore

    /// Wraps `store`. The default store is `UserDefaults.standard` under `af_pending_events`.
    public init(store: AFPendingStore = AFPendingStore()) {
        self.store = store
    }

    /// Returns the pending events as dictionaries, oldest first, and clears them from the store.
    public func drainPendingEvents() async -> [AFJSON] {
        store.drain().map { $0.dictionary }
    }
}
