import AVKit
import SwiftUI

struct VideoPlayerView: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.updatesNowPlayingInfoCenter = false
        context.coordinator.load(url: url, into: playerView)
        return playerView
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.load(url: url, into: nsView)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.teardown(playerView: nsView)
    }

    @MainActor
    final class Coordinator {
        var currentURL: URL?
        var player: AVPlayer?

        func load(url: URL, into playerView: AVPlayerView) {
            player?.pause()
            currentURL = url
            let newPlayer = AVPlayer(url: url)
            player = newPlayer
            playerView.player = newPlayer
        }

        func teardown(playerView: AVPlayerView) {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            currentURL = nil
            playerView.player = nil
        }
    }
}
