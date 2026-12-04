# amazoflow-ios

Native iOS SDK for [AmazoFlow](https://amazoflow.com): user identity, events, device profile, durable offline outbox and batch sync, and push-open attribution. Swift, SwiftUI-friendly, iOS 13+.

This is the native core. The Flutter plugin in `vaneyck/amazoflow-flutter` will reuse it.

## Status

Work in progress. Ported from the Dart implementation behaviour for behaviour (see `docs/plans/native-port.md` in `amazoflow-flutter`).

| Target | Contents | State |
|---|---|---|
| `AmazoflowCore` | Foundation-only logic: UUID, validation, ISO time, state store, outbox, sync client and engine, gzip, profile, config client, push payload and pending store | done, tested on Linux |
| `AmazoflowSDK` | UIKit and UserNotifications glue, the `Amazoflow` facade, SwiftUI helpers | not yet |

## Install

```swift
.package(url: "https://github.com/vaneyck/amazoflow-ios.git", branch: "main")
```

## Tests

```bash
swift test
```
