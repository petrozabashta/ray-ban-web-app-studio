# Frame Loop

Minimal native iOS proof of concept for Meta Wearables Device Access Toolkit (DAT). It receives raw camera frames, previews the latest frame on the iPhone, and sends the latest available frame back to the glasses display as a local image with an incrementing `testN` caption.

## Requirements

- macOS with Xcode 26.4 or later
- iOS 17.2 or later
- Meta Ray-Ban Display glasses paired with the Meta AI app
- DAT SDK 1.1.1 (resolved by Swift Package Manager)
- Meta developer account and Developer Mode enabled

## Open and run

1. Open `FrameLoop.xcodeproj` in Xcode and let Swift Package Manager resolve the Meta DAT dependency.
2. Select your iPhone as the run destination, set your Apple development team, and use a unique bundle identifier registered with Meta.
3. Keep the `glassesframeloop` callback scheme in the app target and configure the same callback for your Developer Mode integration.
4. Install Device Access Toolkit on the display glasses from the Meta AI app.
5. Launch the app. No camera, microphone, or sensor permission is requested at launch.
6. Tap **Connect app in Meta AI** and finish registration. Then tap **Start camera → display test**. If the camera permission has not been granted, the app requests it through Meta AI after the explicit start action.
7. Keep the app in the foreground. Stop the test from the phone before leaving it.

The app requests a 720×1280 raw stream at 15 FPS. Display updates are serialized: while one `send()` is in flight, newer source frames replace the pending frame. This bounds queued images but does not guarantee a display refresh rate or end-to-end latency.

## Privacy and limitations

- Camera processing and the `UIImage` display payload stay in app memory; this proof of concept does not save frames or send them to a custom server.
- DAT telemetry opt-out is enabled in `Info.plist`. The app adds no analytics.
- This is a developer-preview prototype, not an App Store release.
- Physical glasses and an iPhone are required to validate the camera-to-display loop. The repository's Windows environment cannot build or run this Xcode project.
- Display API throughput, actual displayed frame rate, and latency are not guaranteed or measured here. Each display update replaces the full view.
