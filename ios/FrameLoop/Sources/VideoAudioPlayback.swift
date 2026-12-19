import AVFoundation
import AVKit
import Observation
import SwiftUI
import UIKit

enum VideoAudioPreparationResult {
    case ready
    case noAudioTrack
    case bluetoothRouteRequired
    case failed(String)
}

@Observable
@MainActor
final class VideoAudioPlaybackController {
    private(set) var status = String(localized: "Choose the glasses as audio output before sending.")
    private(set) var hasBluetoothA2DPOutput = false
    private(set) var hasAudioTrack = false
    private(set) var isPreparing = false
    private(set) var isPlaying = false

    private var player: AVPlayer?
    private var preparedURL: URL?
    private var scopedURL: URL?
    private var hasScopedAccess = false
    private var audioSessionIsActive = false

    var canResumePlayback: Bool {
        guard let player,
              player.timeControlStatus == .paused,
              let item = player.currentItem
        else {
            return false
        }
        let duration = item.duration
        guard duration.isNumeric else { return true }
        return CMTimeCompare(player.currentTime(), duration) < 0
    }

    static func hasBluetoothA2DPOutput(_ portTypes: [AVAudioSession.Port]) -> Bool {
        portTypes.contains(.bluetoothA2DP)
    }

    func prepare(url: URL) async -> VideoAudioPreparationResult {
        if preparedURL == url {
            refreshRouteStatus()
            if hasAudioTrack {
                return hasBluetoothA2DPOutput ? .ready : .bluetoothRouteRequired
            }
            return .noAudioTrack
        }

        if player != nil || audioSessionIsActive {
            stop()
        }

        isPreparing = true
        defer { isPreparing = false }

        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let asset = AVURLAsset(url: url)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            preparedURL = url
            hasAudioTrack = !audioTracks.isEmpty

            guard hasAudioTrack else {
                status = String(
                    localized: "This video has no audio track; video will continue without sound."
                )
                return .noAudioTrack
            }

            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default, options: [])
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            audioSessionIsActive = true
            refreshRouteStatus()

            guard hasBluetoothA2DPOutput else {
                status = String(
                    localized: "Select the glasses in Audio Output, then tap Send again."
                )
                return .bluetoothRouteRequired
            }

            status = String(localized: "Bluetooth audio output is ready.")
            return .ready
        } catch {
            preparedURL = nil
            hasAudioTrack = false
            status = String(
                format: String(localized: "Audio playback could not start: %@"),
                error.localizedDescription
            )
            return .failed(status)
        }
    }

    @discardableResult
    func startPreparedPlayback(url: URL) -> Bool {
        guard preparedURL == url, hasAudioTrack else { return false }
        refreshRouteStatus()
        guard hasBluetoothA2DPOutput else {
            status = String(localized: "Select the glasses in Audio Output, then tap Send again.")
            return false
        }

        if player == nil {
            hasScopedAccess = url.startAccessingSecurityScopedResource()
            scopedURL = url
            player = AVPlayer(url: url)
        }

        player?.play()
        isPlaying = player?.timeControlStatus == .playing
        status = String(
            localized: "Starting sound over Bluetooth; video and sound synchronization is not guaranteed."
        )
        return true
    }

    func resumePlayback() {
        guard let player else { return }
        refreshRouteStatus()
        guard hasBluetoothA2DPOutput else {
            status = String(
                localized: "Bluetooth audio disconnected; sound paused. Reconnect output and resume."
            )
            return
        }

        player.play()
        isPlaying = player.timeControlStatus == .playing
        status = String(
            localized: "Starting sound over Bluetooth; video and sound synchronization is not guaranteed."
        )
    }

    func refreshRouteStatus() {
        let outputTypes = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        hasBluetoothA2DPOutput = Self.hasBluetoothA2DPOutput(outputTypes)

        guard let player else {
            guard hasAudioTrack else { return }
            status = hasBluetoothA2DPOutput
                ? String(localized: "Bluetooth audio output is ready.")
                : String(localized: "Select the glasses in Audio Output, then tap Send again.")
            return
        }

        guard hasBluetoothA2DPOutput else {
            player.pause()
            isPlaying = false
            status = String(
                localized: "Bluetooth audio disconnected; sound paused. Reconnect output and resume."
            )
            return
        }

        if let item = player.currentItem, item.status == .failed {
            player.pause()
            isPlaying = false
            status = String(
                format: String(localized: "Audio playback could not start: %@"),
                item.error?.localizedDescription ?? String(localized: "No error details were provided.")
            )
        } else if let item = player.currentItem,
                  item.duration.isNumeric,
                  CMTimeCompare(player.currentTime(), item.duration) >= 0 {
            isPlaying = false
            status = String(localized: "Audio playback ended.")
        } else if player.timeControlStatus == .playing {
            isPlaying = true
            status = String(
                localized: "Sound is playing over Bluetooth; video and sound synchronization is not guaranteed."
            )
        } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
            isPlaying = false
            status = String(
                localized: "Starting sound over Bluetooth; video and sound synchronization is not guaranteed."
            )
        } else {
            isPlaying = false
            status = String(localized: "Audio playback is paused.")
        }
    }

    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
        hasAudioTrack = false
        preparedURL = nil
        releaseScopedAccess()

        guard audioSessionIsActive else {
            status = String(localized: "Audio stopped.")
            return
        }

        do {
            try AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
            audioSessionIsActive = false
            status = String(localized: "Audio stopped.")
            refreshRouteStatus()
        } catch {
            status = String(
                format: String(localized: "Audio playback could not start: %@"),
                error.localizedDescription
            )
        }
    }

    private func releaseScopedAccess() {
        guard let scopedURL else { return }
        if hasScopedAccess {
            scopedURL.stopAccessingSecurityScopedResource()
        }
        self.scopedURL = nil
        hasScopedAccess = false
    }
}

struct GlassesAudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .label
        picker.activeTintColor = .systemBlue
        picker.accessibilityLabel = String(localized: "Choose audio output")
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}
