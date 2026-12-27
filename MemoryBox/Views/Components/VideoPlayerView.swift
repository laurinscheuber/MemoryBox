import AVFoundation
import AVKit
import Observation
import os
import Photos
import SwiftUI

@MainActor
@Observable
final class VideoPlaybackController {
    private(set) var isPlaying: Bool = false
    private(set) var isMuted: Bool = false
    private(set) var isLoadingFromCloud: Bool = false
    private(set) var cloudLoadProgress: Double?
    private(set) var loadErrorMessage: String?
    fileprivate weak var player: AVPlayer?

    func attach(_ player: AVPlayer?) {
        self.player = player
        syncState()
    }

    func setCloudLoading(_ loading: Bool, progress: Double? = nil, error: String? = nil) {
        isLoadingFromCloud = loading
        cloudLoadProgress = progress
        loadErrorMessage = error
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
    let url: URL?
    let applePhotosAssetID: String?
    var applyDLogMLut: Bool = false
    var controller: VideoPlaybackController? = nil

    init(url: URL, applyDLogMLut: Bool = false, controller: VideoPlaybackController? = nil) {
        self.url = url
        self.applePhotosAssetID = nil
        self.applyDLogMLut = applyDLogMLut
        self.controller = controller
    }

    init(applePhotosAssetID: String, applyDLogMLut: Bool = false, controller: VideoPlaybackController? = nil) {
        self.url = nil
        self.applePhotosAssetID = applePhotosAssetID
        self.applyDLogMLut = applyDLogMLut
        self.controller = controller
    }

    private var sourceKey: String {
        if let applePhotosAssetID { return "pk:\(applePhotosAssetID)" }
        return "url:\(url?.path ?? "")"
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let playerView = AVPlayerView()
        playerView.controlsStyle = .inline
        playerView.showsFullScreenToggleButton = true
        playerView.updatesNowPlayingInfoCenter = false
        context.coordinator.controller = controller
        context.coordinator.load(
            url: url,
            applePhotosAssetID: applePhotosAssetID,
            sourceKey: sourceKey,
            applyDLogMLut: applyDLogMLut,
            into: playerView
        )
        return playerView
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        context.coordinator.controller = controller
        if context.coordinator.currentSourceKey != sourceKey {
            context.coordinator.load(
                url: url,
                applePhotosAssetID: applePhotosAssetID,
                sourceKey: sourceKey,
                applyDLogMLut: applyDLogMLut,
                into: nsView
            )
        } else if context.coordinator.currentDLogM != applyDLogMLut {
            context.coordinator.updateLUT(applyDLogMLut: applyDLogMLut)
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        coordinator.teardown(playerView: nsView)
    }

    @MainActor
    final class Coordinator {
        var currentSourceKey: String?
        var currentDLogM: Bool = false
        var player: AVPlayer?
        weak var controller: VideoPlaybackController?
        private var lutTask: Task<Void, Never>?
        private var photoKitLookupTask: Task<Void, Never>?
        private var rateObservation: NSKeyValueObservation?
        private var activePhotoKitRequestID: PHImageRequestID?

        func load(
            url: URL?,
            applePhotosAssetID: String?,
            sourceKey: String,
            applyDLogMLut: Bool,
            into playerView: AVPlayerView
        ) {
            cancelPendingRequests()
            rateObservation?.invalidate()
            player?.pause()
            currentSourceKey = sourceKey
            currentDLogM = applyDLogMLut

            if let assetID = applePhotosAssetID {
                loadFromPhotoKit(assetID: assetID, applyDLogMLut: applyDLogMLut, into: playerView)
                return
            }

            controller?.setCloudLoading(false)
            guard let url else {
                playerView.player = nil
                controller?.attach(nil)
                return
            }

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            attachPlayerItem(item, applyDLogMLut: applyDLogMLut, into: playerView)
        }

        private func loadFromPhotoKit(assetID: String, applyDLogMLut: Bool, into playerView: AVPlayerView) {
            playerView.player = nil
            controller?.attach(nil)
            controller?.setCloudLoading(true, progress: nil, error: nil)

            let expectedKey = currentSourceKey
            photoKitLookupTask = Task { @MainActor [weak self, weak playerView] in
                let asset: PHAsset? = await Task.detached(priority: .userInitiated) {
                    if Task.isCancelled { return nil }
                    return PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
                }.value

                guard !Task.isCancelled, let self, self.currentSourceKey == expectedKey, let playerView else { return }

                guard let asset else {
                    self.controller?.setCloudLoading(false, progress: nil, error: "Video wurde in Apple Fotos nicht gefunden.")
                    return
                }

                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .automatic
                options.version = .current
                options.progressHandler = { [weak self] progress, _, _, _ in
                    Task { @MainActor [weak self] in
                        self?.controller?.setCloudLoading(true, progress: progress, error: nil)
                    }
                }

                let delivered = OSAllocatedUnfairLock(initialState: false)
                let reqID = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { [weak self, weak playerView] playerItem, info in
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isCancelled { return }
                    let shouldHandle = delivered.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    guard shouldHandle else { return }

                    let errorDesc = (info?[PHImageErrorKey] as? Error)?.localizedDescription
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.currentSourceKey == expectedKey, let playerView else { return }
                            self.activePhotoKitRequestID = nil
                            if let playerItem {
                                self.controller?.setCloudLoading(false, progress: nil, error: nil)
                                self.attachPlayerItem(playerItem, applyDLogMLut: applyDLogMLut, into: playerView)
                            } else {
                                self.controller?.setCloudLoading(
                                    false,
                                    progress: nil,
                                    error: errorDesc ?? "Video konnte nicht aus iCloud gestreamt werden. Prüfe deine Internetverbindung."
                                )
                            }
                        }
                    }
                }
                self.activePhotoKitRequestID = reqID
            }
        }

        private func attachPlayerItem(_ item: AVPlayerItem, applyDLogMLut: Bool, into playerView: AVPlayerView) {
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
                applyLUTAsync(to: item, asset: item.asset)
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

        private func cancelPendingRequests() {
            lutTask?.cancel()
            lutTask = nil
            photoKitLookupTask?.cancel()
            photoKitLookupTask = nil
            if let reqID = activePhotoKitRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
                activePhotoKitRequestID = nil
            }
        }

        func teardown(playerView: AVPlayerView) {
            cancelPendingRequests()
            rateObservation?.invalidate()
            rateObservation = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            controller?.attach(nil)
            controller?.setCloudLoading(false)
            currentSourceKey = nil
            currentDLogM = false
            playerView.player = nil
        }
    }
}
