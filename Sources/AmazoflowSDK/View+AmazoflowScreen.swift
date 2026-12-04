#if canImport(SwiftUI)
import SwiftUI

public extension View {
    /// Records a screen view for `route` when the view appears. Honours `autocaptureScreens`, like
    /// `Amazoflow.screenView(_:)`, which it calls. iOS 13 safe (`onAppear` only).
    func amazoflowScreen(_ route: String) -> some View {
        onAppear {
            Amazoflow.screenView(route)
        }
    }
}
#endif
