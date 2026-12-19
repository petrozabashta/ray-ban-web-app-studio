# Glasses Zoom Handoff

Updated: 2026-12-19

## Current state

- The local-video-to-glasses implementation is committed as `d71a672` (`Stream local video frames to DAT display`) on `ci/ios-build`, and the branch points to `origin/ci/ios-build`.
- The app lets the user choose a video file in the iOS file picker and send decoded frames to the DAT Display image pipeline. It does not upload the file or request camera access for this route.
- DAT `VideoPlayer` is not used: the local file is decoded on iPhone with AVFoundation and sent as image updates.
- A file's supported audio track plays separately through the selected iOS Bluetooth A2DP output using `AVPlayer`; the app verifies the current route. Audio is not sent as DAT display content, and audio/video synchronization is not guaranteed. DRM-protected files and formats iOS cannot decode are unsupported. A reconnect starts reading the selected file from the beginning.
- Frame delivery uses a bounded latest-frame queue and a default 100 ms minimum send interval. A completed DAT `send()` call does not prove that the glasses physically displayed the frame or guarantee a refresh rate.

## Verification

GitHub Actions run [50427280084](https://github.com/petrozabashta/ray-ban-web-app-studio/actions/runs/50427280084) passed for commit `d71a67232924448653fae0ac42c82a8d3344c4ef`.

- iOS Simulator build succeeded; 16 app tests passed with 0 failures.
- `FrameLoopCore`: 19 tests passed with 0 failures.
- Localization, unsigned-IPA configuration, and unsigned-IPA packaging jobs passed.
- CI validated that the IPA contains exactly `Payload/GlassesZoom.app`, its `Info.plist` and executable, and no `embedded.mobileprovision`; Bluetooth Classic `Info.plist` configuration also passed validation.

The downloadable artifact is [GlassesZoom-unsigned-ipa](https://github.com/petrozabashta/ray-ban-web-app-studio/actions/runs/50427280084/artifacts/17285580111). The artifact contains the unsigned `GlassesZoom-unsigned.ipa`.

- IPA SHA-256: `d55e794e7b1b57cb774434894cd78fb17a8a7f0bed620c136e5b7671f829dfaf`
- Uploaded artifact ZIP SHA-256: `9de80d55614660cf94f3516967d59b19a583bc2fc4739981071b9890d4cf8530`

## Not verified

- The IPA has not been signed or installed on an iPhone.
- Camera/display transport, video playback, physical display refresh rate, and latency have not been verified on Meta Ray-Ban Display hardware.
- Green CI confirms builds and automated tests only; it is not evidence that the video is working on the glasses.

## Next owner action

Download the artifact while it is available, extract the IPA, sign/install it on Windows using the existing Sideloadly instructions, then manually check video transfer with the iPhone and glasses. Report the exact error text if a step fails; do not share Apple ID credentials, certificates, or personal video.

## Workspace note

At handoff time, the working tree also contains unrelated web-project changes. They were not included in the iOS commit and must be preserved unless their owner explicitly requests otherwise.
