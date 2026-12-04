import UIKit
import SwiftUI
import AmazoflowSDK

/// App entry point. Uses the UIApplicationDelegate window setup (no SceneDelegate), which keeps the
/// sample at iOS 13 without the iOS 14 `App` protocol.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Replace the placeholder with the publishable key from the AmazoFlow dashboard.
        Amazoflow.initialize(publishableKey: "pk_test_REPLACE_ME",
                             options: AmazoflowOptions(debugLogging: true))
        // Installs the notification delegate and forwards to any delegate already set.
        Amazoflow.installNotificationSupport()

        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: ContentView())
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
