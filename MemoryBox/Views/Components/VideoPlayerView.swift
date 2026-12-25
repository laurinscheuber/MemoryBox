import AVFoundation
import AVKit
import Observation
import SwiftUI

@MainActor
@Observable
final class VideoPlaybackController {
    private(set) var isPlaying: Bool = false
    private(set) var isMuted: Bool = false
    fileprivate weak var player: AVPlayer?

    func attach(_ player: AVPlayer?) {
        self.player = player
        syncState()
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.timeControlStatus == .playing || player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            if let duration = player.currentItem?.duration,
               duration.isNumeric,
               CMTimeCompare(player.currentTime(), CMTimeSubtract(duration, CMTime(seconds: 0.2, preferredTimescale: 600))) >= 0
            {
                player.seek(to: .zero)
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(by deltaSeconds: Double) {
        guard let player else { return }
        let current = CMTimeGetSeconds(player.currentTime())
        guard current.isFinite else { return }
        let duration = player.currentItem.map { CMTimeGetSeconds($0.duration) } ?? .greatestFiniteMagnitude
        let clamped = max(0, min(duration.isFinite ? duration : .greatestFiniteMagnitude, current + deltaSeconds))
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func toggleMute() {
        guard let player else { return }
        player.isMuted.toggle()
        isMuted = player.isMuted
    }

    func syncState() {
        guard let player else {
            isPlaying = false
            isMuted = false
            return
        }
        isPlaying = player.timeControlStatus == .playing || player.rate > 0
        isMuted = player.isMuted
    }
}

struct VideoPlayerView: NSViewRepresentable {
    let url: URL
    var applyDLogMLut: Bool = false
    var controller: VideoPlaybackController? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.updatesNowPlayingInfoCenter = false
        context.coordinator.controller = controller
        context.coordinator.load(url: url, applyDLogMLut: applyDLogMLut, into: playerView)
        return playerView
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        context.coordinator.controller = controller
        if context.coordinator.currentURL != url {
            context.coordinator.load(url: url, applyDLogMLut: applyDLogMLut, into: nsView)
        } else if context.coordinator.currentDLogM != applyDLogMLut {
            context.coordinator.updateLUT(applyDLogMLut: applyDLogMLut)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.teardown(playerView: nsView)
    }

    @MainActor
    final class Coordinator {
        var currentURL: URL?
        var currentDLogM: Bool = false
        var player: AVPlayer?
        weak var controller: VideoPlaybackController?
        private var lutTask: Task<Void, Never>?
        private var rateObservation: NSKeyValueObservation?

        func load(url: URL, applyDLogMLut: Bool, into playerView: AVPlayerView) {
            lutTask?.cancel()
            rateObservation?.invalidate()
            player?.pause()
            currentURL = url
            currentDLogM = applyDLogMLut

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            let newPlayer = AVPlayer(playerItem: item)
            player = newPlayer
            playerView.player = newPlayer
            controller?.attach(newPlayer)

            rateObservation = newPlayer.observe(\.rate, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.controller?.syncState()
                }
            }

            if applyDLogMLut {
                applyLUTAsync(to: item, asset: asset)
            }
        }

        func updateLUT(applyDLogMLut: Bool) {
            lutTask?.cancel()
            currentDLogM = applyDLogMLut
            guard let item = player?.currentItem else { return }
            if applyDLogMLut {
                applyLUTAsync(to: item, asset: item.asset)
            } else {
                item.videoComposition = nil
            }
        }

        private func applyLUTAsync(to item: AVPlayerItem, asset: AVAsset) {
            lutTask = Task { @MainActor [weak self, weak item] in
                let composition = await QuickEditService.makeDLogMVideoComposition(for: asset)
                guard !Task.isCancelled, let self, self.currentDLogM, let item else { return }
                item.videoComposition = composition
            }
        }

        func teardown(playerView: AVPlayerView) {
            lutTask?.cancel()
            lutTask = nil
            rateObservation?.invalidate()
            rateObservation = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            controller?.attach(nil)
            currentURL = nil
            currentDLogM = false
            playerView.player = nil
        }
    }
}
