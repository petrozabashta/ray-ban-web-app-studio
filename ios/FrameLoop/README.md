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
4. The DAT SDK is included in the iOS app; do not install a separate DAT app on the glasses. Pair the glasses in Meta AI and enable Developer Mode.
5. Launch the app. No camera, microphone, or sensor permission is requested at launch.
6. To test without glasses, tap **Выбрать видео** in the simulator section. The selected local video is decoded into a latest-frame pipeline and rendered in a `600×600` preview. Use the slider or pinch gesture for a 1–10× ROI zoom; mode, layout, display profile, contrast, brightness, and send pacing are adjustable while running.
7. **Auto ROI** uses on-device Vision face and text detection on the latest in-memory frame; it neither uploads nor saves the image.
8. **Freeze best frame** stops the source, ranks up to three recent frames by edge-energy, then runs the Quality enhancer once. If no model is bundled or inference fails, the existing Balanced fallback is used. Start the source again to resume.
9. **Reading mode** runs local Vision OCR for supported English, German, and Russian text, then sends a high-contrast white-on-black `600×600` text view. The recognized text is not stored.
10. Display options include indoor/outdoor/high-contrast presets, optional monochrome and light edges on black, adjustable edge boost, and skipping nearly unchanged frames. A stable scene reduces enhancement to one frame in five; low battery/thermal pressure also lowers enhancement mode. These are local processing behaviors, not a guarantee of sunlight readability or physical display refresh.
11. DAT Inputs is beta and available only in development/beta release channels. When active, navigation up/down changes zoom, left/right cycles enhancement modes, and Select freezes the best frame. Phone controls remain available if Inputs is unavailable; no separate input permission prompt is requested.
12. An unexpected DAT disconnect triggers up to five reconnect attempts with 1, 2, 4, 8, and 16 second delays. Backgrounding stops the session and cancels retries; tap Start after returning to resume. Failed permission/capability setup does not retry automatically.
13. The device status screen shows the pinned SDK version, registration callback observed in this app session, camera permission status, connection state, thermal state, and battery. Explicit JSON export contains at most 200 in-memory numeric metric samples and status values; it never includes frames, video names, or personal identifiers.
14. First launch shows a three-page setup guide for Meta AI registration, Developer Mode, and starting a session. It can be reopened from the main screen. The native SwiftUI layout uses scalable text and accessible control labels; follow the on-device checklist to verify accessibility.
15. For the DAT proof of concept, tap **Connect app in Meta AI** and finish registration. Then tap **Начать DAT-тест camera → display**. If camera permission has not been granted, the app requests it through Meta AI after the explicit start action.
16. Keep the DAT app in the foreground. Stop the test from the phone before leaving it.
17. To send an iOS-supported video stored on the iPhone, tap **Выбрать видео для очков**, choose a video file in the iOS file picker, then tap **Отправить видео на очки**. If the clip is only in Photos, export it to Files first. For clips with an audio track, choose Meta Ray-Ban Display in the **Audio output** route picker before sending. The app decodes video locally and sends image updates through DAT; it does not use DAT `VideoPlayer`.
18. Audio plays separately from the local file through the iOS Bluetooth A2DP route. The app checks that the active output is Bluetooth A2DP before starting audio; it does not send audio as DAT display content. Files must be decodable by iOS, and DRM-protected files are unsupported. The file is not uploaded to a server and camera permission is not requested for this route.
19. Frames are processed into display images, with a default 100 ms minimum send interval and a bounded latest-frame queue. The physical display refresh rate, uninterrupted playback, and audio/video synchronization are not guaranteed. If the Bluetooth route disconnects, audio pauses; reconnect the route and resume sound. Stop the transfer from the phone; the app must remain in the foreground.

The DAT PoC configures Bluetooth Classic for the camera with Bluetooth LE for display and control. It requests `504×896` at 15 FPS by default; resolution (`720×1280`, `504×896`, `360×640`) and target frame rate (2, 7, 15, 24, or 30 FPS) are selectable before starting a session. DAT may adapt the actual stream to available Bluetooth Classic bandwidth. Diagnostics show the observed frame size and app-measured incoming FPS, but the SDK does not expose the active transport. Display updates are serialized, and newer source frames replace the single pending frame. Metrics report send-call completion; they do not confirm physical display refresh.

The public integration guide describes Wi-Fi as the default camera path and the repository's current integration notes describe External Accessory as an optional Bluetooth Classic path. The exact camera/display behavior with DAT 1.1.1 and Ray-Ban Display still requires confirmation on physical hardware. This project removes Wi-Fi entitlements and Wi-Fi discovery keys for its Classic-only configuration; see [`docs/audit.md`](../../docs/audit.md).

The interface supports English, German, and Russian using the iOS app language.

## Privacy and limitations

- Camera/video processing and display payloads stay in app memory; the app does not save frames or send them to a custom server.
- The simulator reads only a video file explicitly selected by the user. It is labelled `DEMO / MOCK` and does not emulate DAT connectivity.
- The app has no custom HTTP/cloud upload implementation or analytics. DAT telemetry opt-out is enabled in `Info.plist`; Meta DAT registration and device transport remain SDK-managed.
- `PrivacyInfo.xcprivacy` declares no app-collected data or tracking. It declares UserDefaults reason `CA92.1` only for the app-local onboarding-completion preference; DAT SDK privacy behavior is separate from the app's declaration.
- Benchmark values remain in memory and leave the app only after the user explicitly taps **Export benchmark** in the system share sheet. The export contains the selected video filename and timing/count metrics, never image frames.
- DAT camera/display and the video-file simulator share the same bounded `FramePipeline`. The image path uses Core Image ROI crop, Lanczos scaling, and light sharpening; these operations interpolate existing pixels and do not add sensor detail.
- `Quality` currently falls back to Core Image because no Core ML SR model is bundled. `Balanced` uses Vision translational registration and a bounded three-frame temporal denoising blend; it does not implement sub-pixel multi-frame super-resolution.
- This is a developer-preview prototype, not an App Store release.
- Physical glasses and an iPhone are required to validate the camera-to-display loop. The repository's Windows environment cannot build or run this Xcode project.
- Display API throughput, actual displayed frame rate, and latency are not guaranteed or measured here. Each display update replaces the full view.
- Before recording people in public, follow applicable German and EU privacy, image-rights, and data-protection rules. Obtain consent where required and avoid recording bystanders.
