# Glasses Zoom: video and sound on Meta Ray-Ban Display

This quick guide is for the Windows, iPhone, Meta AI, and glasses workflow. It does not require Mac or Xcode. Follow the full [Windows installation guide](https://github.com/petrozabashta/ray-ban-web-app-studio/blob/ci/ios-build/docs/install-without-mac.md) if you have not installed Glasses Zoom before.

## What this build does

- The iPhone reads a video file selected in the iOS file picker. Video frames are processed locally and sent to the glasses as DAT Display image updates.
- If the file contains an audio track that iOS can play, Glasses Zoom plays that track separately through the selected Bluetooth A2DP output. Use the iOS audio-output picker to choose the Meta glasses.
- The app does not upload the selected file or save video frames. It does not request camera access for local-file playback.
- This is not native full-motion video playback on the glasses. Frames can be skipped or appear slowly, and audio/video synchronization is not guaranteed.
- “Any video” cannot be guaranteed: the file must be available to iOS and decodable by AVFoundation. DRM-protected streaming downloads and unsupported codecs may not work. MP4 with H.264 video and AAC audio is a practical format to try first, not a guarantee for every file.

## 1. Install the latest build on Windows

1. Open the repository’s [Build Unsigned iOS IPA workflow](https://github.com/petrozabashta/ray-ban-web-app-studio/actions/workflows/build-unsigned-ipa.yml).
2. Open the latest successful run on branch `ci/ios-build`. Download its `GlassesZoom-unsigned-ipa` artifact and extract `GlassesZoom-unsigned.ipa` from the ZIP.
3. If you want to verify the file, compare its SHA-256 with the IPA hash printed by that run. In PowerShell, from the folder containing the IPA, run:

   ```powershell
   Get-FileHash .\GlassesZoom-unsigned.ipa -Algorithm SHA256
   ```

4. Install the current Sideloadly version from its official site. Connect the iPhone to Windows by USB, unlock it, and trust the computer when iOS asks.
5. In Sideloadly, select the iPhone and IPA, then sign/install with your Apple ID on your own computer. Never send your Apple ID, password, 2FA code, certificate, or provisioning profile to anyone.
6. If iOS asks, trust the signing profile under **Settings → General → VPN & Device Management**. The free signing profile expires after about 7 days; reinstall with the same Apple ID and Bundle ID before/after expiry as required by Sideloadly. Do not let Sideloadly silently change the Bundle ID; it must remain registered in Meta.

## 2. Prepare the iPhone and glasses

1. Pair the glasses with Meta AI and confirm they connect normally.
2. Enable Apple **Developer Mode** on the iPhone if Sideloadly/iOS requires it. This is separate from Meta Developer Mode.
3. In Meta AI, enable Meta Developer Mode and ensure Glasses Zoom is registered as an app connection. DAT registration and Developer Mode availability depend on Meta’s account and device requirements.
4. Keep the glasses nearby and charged. Open Glasses Zoom and leave it in the foreground.

## 3. Put a video file on the iPhone

1. If your video is in Photos, use the iOS share/export action to save it to **Files**. Wait for any iCloud download to finish.
2. If the file came from a streaming service, it may be DRM-protected and unavailable to this app. Do not try to bypass DRM; choose a file you are authorized to play that iOS can decode.
3. A video with no audio track will still send its frames, but it will be silent. The app uses the file’s normal audio track; it does not extract every alternate language track or subtitle stream.

## 4. Choose the glasses as the sound output

1. In Glasses Zoom, find **Передать видеофайл на очки** / **Send a video file to the glasses**.
2. In **Audio output**, tap the system route-picker button.
3. Select **Meta Ray-Ban Display** (the exact label may differ). If it is not listed, check iPhone Bluetooth settings and the Meta AI connection, then reopen the route picker.
4. The app checks whether iOS currently reports a Bluetooth A2DP output. That confirms a Bluetooth media route, not the identity of the selected device; visually make sure the route picker names your Meta glasses.

## 5. Send the video and sound

1. Tap **Выбрать видео для очков** / **Choose video for glasses** and select the file in Files.
2. Check the displayed filename. Tap **Отправить видео на очки** / **Send video to glasses**.
3. If the app says to select an audio output, open the route picker, choose the glasses, and tap **Send video** again.
4. Keep Glasses Zoom in the foreground. The app starts the local video-frame pipeline and, when an audio track and A2DP route are available, starts audio playback over Bluetooth.
5. Confirm the result on both devices yourself: the iPhone preview/counters indicate processing, but only seeing images on the glasses confirms that the display showed them. Listen for audio at the glasses; the app’s route status alone cannot confirm audible output.
6. To stop, tap **Остановить передачу видео** / **Stop video transfer**. Backgrounding the app stops the session.

## If something does not work

- **No sound / route is not ready:** select the glasses in the system route picker, then retry. If Bluetooth disconnects during playback, reconnect the route and tap **Resume sound**. The video image stream may continue while sound is paused.
- **Video is silent:** check that the source file has an audio track and is playable by iOS. The app reports files without audio tracks and does not play DRM-protected media.
- **No frames or DAT error:** check Meta AI pairing, Developer Mode, the app connection, DAT availability, and Bluetooth. Stop the session and start it again. Keep the app open in the foreground.
- **Video looks choppy or sound is out of sync:** this image-update path does not promise a fixed refresh rate or synchronization. Smaller, iOS-compatible files may behave better; no real-glasses throughput has been measured by CI.
- **App does not open after several days:** the free signing profile may have expired. Re-sign and reinstall using Sideloadly with the same Apple ID and Bundle ID.

The app and this CI build have not been verified on your physical iPhone and glasses. Do not treat a successful build or completed `send()` call as proof of on-device playback.

## Official references

- [Meta DAT iOS Display and VideoPlayer](https://wearables.developer.meta.com/docs/develop/dat/display-ios/)
- [Meta DAT audio and speaker routing](https://wearables.developer.meta.com/docs/develop/dat/microphones-and-speakers/)
- [Apple AVRoutePickerView](https://developer.apple.com/documentation/avkit/avroutepickerview)
