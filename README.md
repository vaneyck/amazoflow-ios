# amazoflow-ios

Native iOS SDK for [AmazoFlow](https://amazoflow.com): user identity, events, device profile, a durable offline outbox with batch sync, and push-open attribution. Swift, SwiftUI-friendly, iOS 13+.

This repository is the native core. The Flutter plugin in `vaneyck/amazoflow-flutter` reuses it.

> The repository is private. Xcode and CocoaPods need GitHub credentials that can read it (see [Install](#install)).

## Contents

- [Install](#install)
- [Quick start](#quick-start)
- [Identify, track, user properties, screens](#identify-track-user-properties-screens)
- [Flush](#flush)
- [Push token (APNs to FCM)](#push-token-apns-to-fcm)
- [Notification opens](#notification-opens)
- [Options](#options)
- [Behaviour](#behaviour)
- [Module layout](#module-layout)
- [Build and test](#build-and-test)
- [Known limitations](#known-limitations)

## Install

### Swift Package Manager

In Xcode, choose File > Add Package Dependencies and enter the repository URL, or add it to `Package.swift`:

```swift
.package(url: "https://github.com/vaneyck/amazoflow-ios.git", from: "0.1.0")
```

Add the `AmazoflowSDK` product to your app target. `AmazoflowSDK` re-exports `AmazoflowCore`, so `import AmazoflowSDK` is enough.

Because the repository is private, Xcode must be able to authenticate to GitHub: sign in under Xcode > Settings > Accounts with a GitHub account that can read the repository, or use a token with read access to it.

### CocoaPods

```ruby
pod 'AmazoflowSDK', :git => 'https://github.com/vaneyck/amazoflow-ios.git', :tag => '0.1.0'
```

The podspec is `AmazoflowSDK.podspec` at the repository root. It compiles the logic and the platform glue as one module, `AmazoflowSDK`. Git authentication applies here too, because CocoaPods clones the repository with your local git credentials.

## Quick start

Initialize the SDK and install the notification support in `didFinishLaunching`. The sample app in `Examples/SampleApp` shows the full setup, including a window built without a SceneDelegate.

```swift
import UIKit
import AmazoflowSDK

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Amazoflow.initialize(publishableKey: "pk_live_...")
        Amazoflow.installNotificationSupport()
        return true
    }
}
```

`initialize` returns at once. Calls made before it completes are queued and replayed in order, so you do not need to wait for it. If you need to know when it has finished, use the async overload:

```swift
await Amazoflow.initialize(publishableKey: "pk_live_...", options: AmazoflowOptions())
```

## Identify, track, user properties, screens

```swift
Amazoflow.identify("user-123", traits: ["plan": "pro"])   // repeating the current user does nothing
Amazoflow.setUserProperties(["locale": "en-US"])
Amazoflow.track("checkout_started", properties: ["items": 3])
Amazoflow.screenView("settings")                           // manual screen view
Amazoflow.reset()                                          // clears the identified user
```

`traits` and `properties` are `[String: Any]`. Values must be JSON-encodable.

### Screen views in SwiftUI

```swift
struct SettingsView: View {
    var body: some View {
        List { /* ... */ }
            .amazoflowScreen("settings")   // records a screen_view when the view appears
    }
}
```

`amazoflowScreen` uses `onAppear` only, so it works on iOS 13. It calls `Amazoflow.screenView(_:)`, so it honours `autocaptureScreens`. In UIKit, call `Amazoflow.screenView(_:)` from `viewDidAppear`.

### Installation id

```swift
let id = Amazoflow.installationId   // nil until initialize has completed, or when the SDK is disabled
```

## Flush

Queued events are sent on a timer (`flushInterval`) and when the queue reaches `batchSize`. To send them now:

```swift
await Amazoflow.flush()   // returns when the flush has finished
```

Call it where you need the events sent before the app goes away, for example from a background task.

## Push token (APNs to FCM)

If your push provider is Firebase Cloud Messaging, pass the FCM registration token to AmazoFlow. The SDK does not read the APNs token itself.

```swift
// In Firebase Messaging's delegate, whenever the token changes:
func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
    Amazoflow.setPushToken(fcmToken)   // pass nil to clear it, e.g. on sign-out
}
```

## Notification opens

AmazoFlow pushes carry an `af` payload. The SDK records an open when the user taps the notification or one of its action buttons. Pick the option that matches who owns `UNUserNotificationCenterDelegate` in your app.

### Option A: the SDK installs the delegate (default)

```swift
Amazoflow.installNotificationSupport()   // in didFinishLaunching; idempotent
```

This sets the notification delegate and registers the `af_default` category. Any delegate already set on the notification center is kept: the SDK forwards `willPresent` and `didReceive` to it.

### Option B: your app owns the delegate

Do not call `installNotificationSupport()`. Forward the response yourself from `userNotificationCenter(_:didReceive:withCompletionHandler:)`:

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter,
                            didReceive response: UNNotificationResponse,
                            withCompletionHandler completionHandler: @escaping () -> Void) {
    _ = Amazoflow.handleNotificationResponse(response)   // true when the response was an AmazoFlow push
    completionHandler()
}
```

### Reading opens

`Amazoflow.notifications` works with no UI. It offers three ways to read opens:

```swift
// 1. Every open from now on. The handler runs on the main queue.
let subscription = Amazoflow.notifications.onOpened { open in
    route(deepLink: open.deepLink)
}
subscription.cancel()   // stop delivery

// 2. A stream of opens from now on. Elements arrive on the emitting thread, not main.
for await open in Amazoflow.notifications.openedStream {
    handle(open)
}

// 3. The open that launched the app, returned once. Waits until the launch has completed.
if let open = await Amazoflow.notifications.getInitialOpen() {
    route(deepLink: open.deepLink)
}
```

`AFNotificationOpen` carries `nid` (the notification id), `type`, `at`, `actionId` (set when an action button was tapped), `deepLink` and `metadata`.

`deepLink` is passed through as sent. Validate it before you navigate with it.

## Options

Pass `AmazoflowOptions` to `initialize`. Every field has a default, so you set only what you change.

| Option | Default | Meaning |
|---|---|---|
| `host` | `https://amazoflow.com` | Base host, without `/api/sdk/v1`. Override for local testing. |
| `flushInterval` | `30` (seconds) | Interval between flushes of queued items while the app runs. |
| `batchSize` | `50` | Number of queued items that triggers a flush. |
| `maxQueue` | `10_000` | Maximum items kept on disk. When full, the oldest non-identify items are evicted first. |
| `autocaptureLifecycle` | `true` | Sends `app_installed`, `app_updated`, `app_open`, `session_start` and `session_end`. |
| `autocaptureScreens` | `true` | Sends `screen_view` for screens shown through the SDK (`amazoflowScreen`, `screenView`). |
| `debugLogging` | `false` | Emits SDK diagnostics through the SDK logger. |
| `enabled` | `true` | When `false`, the SDK does nothing and sends nothing. |
| `deepLinkAllowlist` | `nil` | `AFDeepLinkAllowlist(domains:schemes:)`. When set, replaces the allowlist cached from `/config`, domains and schemes together. |
| `sdkWrapper` | `ios` | Internal. Reported as `sdk.wrapper`. The Flutter plugin sets `flutter`. |

Example:

```swift
Amazoflow.initialize(
    publishableKey: "pk_live_...",
    options: AmazoflowOptions(
        flushInterval: 15,
        autocaptureScreens: false,
        debugLogging: true
    )
)
```

## Behaviour

- **Pre-initialize calls.** Calls made before `initialize` completes are queued with the time they were made, up to 1000 calls; calls beyond that are dropped. Queued calls are replayed in order once the SDK has started. Calls made after a disabled `initialize` are dropped.
- **Offline outbox.** Events are written to disk (`outbox.jsonl`) and removed once the server accepts them, so they survive app restarts and offline periods. Failed sends retry with exponential backoff and jitter, from 1 second up to 10 minutes.
- **Sessions.** A session starts on activity. It ends after 30 minutes of inactivity, counted from when the app went to the background. `session_start` and `session_end` are sent when `autocaptureLifecycle` is on.
- **Threading.** Public calls return at once and never block the caller, so they are safe from any thread, including main. Work happens on the SDK's own serial path. `notifications.onOpened` handlers run on the main queue. `openedStream` elements arrive on the emitting thread.
- **Never throws.** No public call throws. Failures are logged when `debugLogging` is on.
- **Storage.** State and the outbox live in `Library/Application Support/amazoflow/`. Timestamps on the wire are ISO-8601 UTC with three fractional digits. Batch bodies are gzip-compressed.
- **Privacy manifest.** The SDK ships `PrivacyInfo.xcprivacy`. It declares UserDefaults use (reason CA92.1), no tracking domains and no collected data types.

## Module layout

| Path | Contents |
|---|---|
| `Sources/AmazoflowCore` | Foundation-only logic: UUID, validation, ISO time, state store, outbox, sync client and engine, gzip, profile, remote config, push payload and pending store. |
| `Sources/AmazoflowSDK` | Platform glue and the public facade: `Amazoflow`, `AmazoflowNotifications`, device info (UIKit, UserNotifications), app lifecycle, `amazoflowScreen` (SwiftUI). Platform imports sit behind `canImport` checks. |
| `Tests/AmazoflowCoreTests` | Conformance tests ported from the Dart suite, with fixtures. |
| `Tests/AmazoflowSDKTests` | Facade and notification tests. |
| `Examples/SampleApp` | SwiftUI sample app, described by an XcodeGen `project.yml`. |
| `AmazoflowSDK.podspec` | CocoaPods spec: one module, `AmazoflowSDK`. |

## Build and test

Package build and tests:

```bash
swift build
swift test
```

Sample app (macOS with Xcode):

```bash
brew install xcodegen
cd Examples/SampleApp
xcodegen generate      # writes SampleApp.xcodeproj; the project is not checked in
open SampleApp.xcodeproj
```

Replace `pk_test_REPLACE_ME` in `Examples/SampleApp/SampleApp/SampleApp.swift` with your publishable key before running.

Command-line build of the sample, as CI runs it:

```bash
xcodebuild -project Examples/SampleApp/SampleApp.xcodeproj -scheme SampleApp \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## Known limitations

- The cold-start notification tap path (the app launched by tapping a notification) has not been re-checked for the same launch race that was addressed on Android. Verify `getInitialOpen()` after a tap from a killed app on a device.
- The sample app uses the UIApplicationDelegate window setup. Newer SDKs may require the UIScene lifecycle; if so, add a SceneDelegate and keep the same `Amazoflow` calls.
- The sample app does not request notification permission or register for remote notifications. The host app does that.
- The CocoaPods spec is not linted in CI. `pod lib lint` needs macOS and CocoaPods on the runner.
