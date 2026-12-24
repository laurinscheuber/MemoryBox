import AVFoundation
import AVKit
import SwiftUI

struct VideoPlayerView: NSViewRepresentable {
    let url: URL
    var applyDLogMLut: Bool = false

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.updatesNowPlayingInfoCenter = false
        context.coordinator.load(url: url, applyDLogMLut: applyDLogMLut, into: playerView)
        return playerView
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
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
        private var lutTask: Task<Void, Never>?

        func load(url: URL, applyDLogMLut: Bool, into playerView: AVPlayerView) {
            lutTask?.cancel()
            player?.pause()
            currentURL = url
            currentDLogM = applyDLogMLut

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            let newPlayer = AVPlayer(playerItem: item)
            player = newPlayer
            playerView.player = newPlayer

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
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            currentURL = nil
            currentDLogM = false
            playerView.player = nil
        }
    }
}
