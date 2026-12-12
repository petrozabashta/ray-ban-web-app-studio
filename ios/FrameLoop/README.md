# Glasses Zoom

Native iOS proof of concept for Meta Wearables Device Access Toolkit (DAT), with a local video-file simulator for the bounded image pipeline.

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
6. To test without glasses, tap **Выбрать видео** in the simulator section. The selected local video is decoded into a latest-frame pipeline and rendered in a `600×600` preview. Use the slider or pinch gesture for a 1–10× ROI zoom; mode, layout, contrast, brightness, and send pacing are adjustable while running.
7. For the DAT proof of concept, tap **Connect app in Meta AI** and finish registration. Then tap **Начать DAT-тест camera → display**. If camera permission has not been granted, the app requests it through Meta AI after the explicit start action.
8. Keep the DAT app in the foreground. Stop the test from the phone before leaving it.

The DAT PoC requests a `720×1280` raw stream at 15 FPS. Its display updates are serialized, and newer source frames replace the single pending frame. The simulator also uses a one-frame newest buffer and a serialized, paced sink. Metrics report send-call completion; they do not claim that a frame was physically shown.

The interface supports English and Russian using the iOS app language.

## Privacy and limitations

- Camera/video processing and display payloads stay in app memory; the app does not save frames or send them to a custom server.
- The simulator reads only a video file explicitly selected by the user. It is labelled `DEMO / MOCK` and does not emulate DAT connectivity.
- DAT telemetry opt-out is enabled in `Info.plist`. The app adds no analytics.
- DAT camera/display and the video-file simulator share the same bounded `FramePipeline`. The image path uses Core Image ROI crop, Lanczos scaling, and light sharpening; these operations interpolate existing pixels and do not add sensor detail.
- `Quality` currently falls back to Core Image because no Core ML SR model is bundled. `Balanced` uses spatial denoising only; optical-flow stabilisation and multi-frame SR remain future work.
- This is a developer-preview prototype, not an App Store release.
- Physical glasses and an iPhone are required to validate the camera-to-display loop. The repository's Windows environment cannot build or run this Xcode project.
- Display API throughput, actual displayed frame rate, and latency are not guaranteed or measured here. Each display update replaces the full view.
- Before recording people in public, follow applicable German and EU privacy, image-rights, and data-protection rules. Obtain consent where required and avoid recording bystanders.
