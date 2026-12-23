import AppKit
import Foundation
import Observation
import Photos

struct ApplePhotosUploadItem: Sendable, Hashable {
    let url: URL
    let relativePath: String
    let mediaKind: MediaKind
    let isRaw: Bool
    let captureDate: Date?
}

struct ApplePhotosSyncProgress: Sendable, Equatable {
    var currentFilename: String
    var completedCount: Int
    var totalCount: Int

    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }
}

struct ApplePhotosUploadOutcome: Identifiable, Sendable {
    let id = UUID()
    let importedAssetCount: Int
    let syncedRelativePaths: [String]
    let skippedRawCount: Int
    let albumName: String?
    let wasCancelled: Bool
    let errors: [String]
}

private struct PreparedPhotoAsset: Sendable {
    let displayFilename: String
    let mediaKind: MediaKind
    let primaryURL: URL
    let alternateRawURL: URL?
    let captureDate: Date?
    let coveredRelativePaths: [String]
}

@MainActor
@Observable
final class ApplePhotosService {
    private(set) var authorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var availableAlbums: [String] = []
    private(set) var isUploading: Bool = false
    private(set) var uploadProgress: ApplePhotosSyncProgress?
    var lastUploadReport: ApplePhotosUploadOutcome?

    private var cancelRequested = false
    private var uploadTask: Task<Void, Never>?

    init() {
        refreshAuthorizationStatus()
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    var authorizationStatusLabel: String {
        switch authorizationStatus {
        case .authorized:
            return "Verbunden"
        case .limited:
            return "Eingeschränkter Zugriff"
        case .notDetermined:
            return "Noch nicht freigegeben"
        case .denied, .restricted:
            return "Zugriff verweigert (in Systemeinstellungen aktivieren)"
        @unknown default:
            return "Unbekannter Status"
        }
    }

    func refreshAuthorizationStatus() {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if isAuthorized {
            loadRegularAlbums()
        }
    }

    func requestAccessIfNeeded() async -> Bool {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authorizationStatus = current

        if current == .authorized || current == .limited {
            loadRegularAlbums()
            return true
        }

        if current == .denied || current == .restricted {
            return false
        }

        let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        authorizationStatus = granted
        let ok = (granted == .authorized || granted == .limited)
        if ok {
            loadRegularAlbums()
        }
        return ok
    }

    func loadRegularAlbums() {
        guard isAuthorized else {
            availableAlbums = []
            return
        }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "localizedTitle", ascending: true)]
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)

        var names: [String] = []
        var seen = Set<String>()
        result.enumerateObjects { collection, _, _ in
            if let title = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty,
               seen.insert(title).inserted
            {
                names.append(title)
            }
        }
        availableAlbums = names
    }

    func cancelCurrentUpload() {
        cancelRequested = true
        uploadTask?.cancel()
    }

    /// Starts a standalone Apple Photos upload from the Timeline / Lightbox UI with live progress reporting.
    func startLibraryUpload(
        items: [LibraryMediaItem],
        tripStore: TripStore
    ) {
        guard !isUploading else { return }

        let unsynced = tripStore.unsyncedApplePhotosItems(from: items)
        guard !unsynced.isEmpty else {
            lastUploadReport = ApplePhotosUploadOutcome(
                importedAssetCount: 0,
                syncedRelativePaths: [],
                skippedRawCount: 0,
                albumName: tripStore.effectiveApplePhotosAlbumName,
                wasCancelled: false,
                errors: []
            )
            return
        }

        let uploadItems = unsynced.map {
            ApplePhotosUploadItem(
                url: $0.url,
                relativePath: $0.relativePath,
                mediaKind: $0.mediaKind,
                isRaw: $0.isRaw,
                captureDate: $0.captureDate
            )
        }

        isUploading = true
        cancelRequested = false

        uploadTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.importFiles(
                uploadItems,
                albumName: tripStore.effectiveApplePhotosAlbumName,
                rawMode: tripStore.applePhotosRawMode,
                tripStore: tripStore
            ) { progress in
                self.uploadProgress = progress
            }

            self.isUploading = false
            self.uploadProgress = nil
            self.lastUploadReport = outcome
        }
    }

    /// Core PhotoKit import routine usable both from `IngestView` (after verified copy) and `TimelineView`.
    func importFiles(
        _ items: [ApplePhotosUploadItem],
        albumName: String?,
        rawMode: ApplePhotosRawMode,
        tripStore: TripStore,
        onProgress: @escaping @MainActor (ApplePhotosSyncProgress) -> Void
    ) async -> ApplePhotosUploadOutcome {
        guard !items.isEmpty else {
            return ApplePhotosUploadOutcome(
                importedAssetCount: 0,
                syncedRelativePaths: [],
                skippedRawCount: 0,
                albumName: albumName,
                wasCancelled: false,
                errors: []
            )
        }

        let authorized = await requestAccessIfNeeded()
        guard authorized else {
            return ApplePhotosUploadOutcome(
                importedAssetCount: 0,
                syncedRelativePaths: [],
                skippedRawCount: 0,
                albumName: albumName,
                wasCancelled: false,
                errors: ["Kein Zugriff auf Apple Fotos. Bitte erlaube den Zugriff unter Systemeinstellungen → Datenschutz & Sicherheit → Fotos."]
            )
        }

        cancelRequested = false
        let (preparedAssets, skippedRawCount) = Self.prepareAssets(from: items, rawMode: rawMode)
        guard !preparedAssets.isEmpty else {
            return ApplePhotosUploadOutcome(
                importedAssetCount: 0,
                syncedRelativePaths: [],
                skippedRawCount: skippedRawCount,
                albumName: albumName,
                wasCancelled: false,
                errors: []
            )
        }

        var errors: [String] = []
        let targetAlbumIdentifier: String?
        let cleanedAlbumName = albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanedAlbumName, !cleanedAlbumName.isEmpty {
            do {
                targetAlbumIdentifier = try await findOrCreateRegularAlbum(named: cleanedAlbumName)
                loadRegularAlbums()
            } catch {
                targetAlbumIdentifier = nil
                errors.append("Album «\(cleanedAlbumName)» konnte nicht erstellt werden (Medien werden trotzdem in die Mediathek importiert): \(error.localizedDescription)")
            }
        } else {
            targetAlbumIdentifier = nil
        }

        var importedAssets = 0
        var syncedPaths: [String] = []
        var wasCancelled = false
        let total = preparedAssets.count

        for (index, asset) in preparedAssets.enumerated() {
            if cancelRequested || Task.isCancelled {
                wasCancelled = true
                break
            }

            onProgress(
                ApplePhotosSyncProgress(
                    currentFilename: asset.displayFilename,
                    completedCount: index,
                    totalCount: total
                )
            )

            do {
                try await performSingleAssetImport(asset, albumLocalIdentifier: targetAlbumIdentifier)
                importedAssets += 1
                syncedPaths.append(contentsOf: asset.coveredRelativePaths)
                tripStore.recordApplePhotosSynced(relativePaths: asset.coveredRelativePaths)
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch {
                errors.append("Apple Fotos (\(asset.displayFilename)): \(error.localizedDescription)")
            }

            onProgress(
                ApplePhotosSyncProgress(
                    currentFilename: asset.displayFilename,
                    completedCount: index + 1,
                    totalCount: total
                )
            )
        }

        return ApplePhotosUploadOutcome(
            importedAssetCount: importedAssets,
            syncedRelativePaths: syncedPaths,
            skippedRawCount: skippedRawCount,
            albumName: cleanedAlbumName?.isEmpty == false ? cleanedAlbumName : nil,
            wasCancelled: wasCancelled,
            errors: errors
        )
    }

    func openApplePhotosApp() {
        let photosAppURL = URL(fileURLWithPath: "/System/Applications/Photos.app")
        if FileManager.default.fileExists(atPath: photosAppURL.path) {
            NSWorkspace.shared.open(photosAppURL)
        } else if let schemeURL = URL(string: "photos://") {
            NSWorkspace.shared.open(schemeURL)
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Selects optimal URLs for macOS Shared Albums (prefers JPEG/HEIC over RAW when a RAW+JPEG pair exists).
    nonisolated static func shareableURLs(from urls: [URL]) -> [URL] {
        var nonRawPhotoStems = Set<String>()
        for url in urls {
            let filename = url.lastPathComponent
            if MediaKind.detect(from: filename) == .photo && !MediaKind.isRawPhoto(filename: filename) {
                nonRawPhotoStems.insert(stemKey(for: url))
            }
        }

        return urls.filter { url in
            let filename = url.lastPathComponent
            if MediaKind.isRawPhoto(filename: filename) && nonRawPhotoStems.contains(stemKey(for: url)) {
                return false
            }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    // MARK: - Private PhotoKit Operations

    private func findOrCreateRegularAlbum(named title: String) async throws -> String {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", title)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
        if let first = existing.firstObject {
            return first.localIdentifier
        }

        var createdIdentifier: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            createdIdentifier = request.placeholderForCreatedAssetCollection.localIdentifier
        }

        guard let createdIdentifier else {
            throw NSError(
                domain: "MemoryBox.ApplePhotos",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Album-ID konnte nicht ermittelt werden."]
            )
        }
        return createdIdentifier
    }

    private func performSingleAssetImport(
        _ asset: PreparedPhotoAsset,
        albumLocalIdentifier: String?
    ) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            if let captureDate = asset.captureDate {
                creationRequest.creationDate = captureDate
            }

            let primaryOptions = PHAssetResourceCreationOptions()
            primaryOptions.originalFilename = asset.primaryURL.lastPathComponent
            primaryOptions.shouldMoveFile = false

            switch asset.mediaKind {
            case .photo:
                creationRequest.addResource(with: .photo, fileURL: asset.primaryURL, options: primaryOptions)
                if let alternateRawURL = asset.alternateRawURL {
                    let rawOptions = PHAssetResourceCreationOptions()
                    rawOptions.originalFilename = alternateRawURL.lastPathComponent
                    rawOptions.shouldMoveFile = false
                    creationRequest.addResource(with: .alternatePhoto, fileURL: alternateRawURL, options: rawOptions)
                }
            case .video:
                creationRequest.addResource(with: .video, fileURL: asset.primaryURL, options: primaryOptions)
            }

            if let albumLocalIdentifier,
               let placeholder = creationRequest.placeholderForCreatedAsset,
               let album = PHAssetCollection.fetchAssetCollections(
                   withLocalIdentifiers: [albumLocalIdentifier],
                   options: nil
               ).firstObject,
               let albumChangeRequest = PHAssetCollectionChangeRequest(for: album)
            {
                albumChangeRequest.addAssets([placeholder] as NSArray)
            }
        }
    }

    // MARK: - RAW+JPEG Pairing

    private nonisolated static func prepareAssets(
        from items: [ApplePhotosUploadItem],
        rawMode: ApplePhotosRawMode
    ) -> (assets: [PreparedPhotoAsset], skippedRawCount: Int) {
        switch rawMode {
        case .skipRaw:
            var assets: [PreparedPhotoAsset] = []
            var skippedRaw = 0
            for item in items {
                if item.mediaKind == .photo && item.isRaw {
                    skippedRaw += 1
                    continue
                }
                assets.append(
                    PreparedPhotoAsset(
                        displayFilename: item.url.lastPathComponent,
                        mediaKind: item.mediaKind,
                        primaryURL: item.url,
                        alternateRawURL: nil,
                        captureDate: item.captureDate,
                        coveredRelativePaths: [item.relativePath]
                    )
                )
            }
            return (assets, skippedRaw)

        case .importAllSeparately:
            let assets = items.map { item in
                PreparedPhotoAsset(
                    displayFilename: item.url.lastPathComponent,
                    mediaKind: item.mediaKind,
                    primaryURL: item.url,
                    alternateRawURL: nil,
                    captureDate: item.captureDate,
                    coveredRelativePaths: [item.relativePath]
                )
            }
            return (assets, 0)

        case .pairRawWithJpeg:
            var primaryPhotoByStem: [String: ApplePhotosUploadItem] = [:]
            var rawPhotoByStem: [String: ApplePhotosUploadItem] = [:]
            var orderedStems: [String] = []
            var seenStems = Set<String>()
            var videos: [ApplePhotosUploadItem] = []

            for item in items {
                if item.mediaKind == .video {
                    videos.append(item)
                    continue
                }
                let key = stemKey(for: item.url)
                if seenStems.insert(key).inserted {
                    orderedStems.append(key)
                }
                if item.isRaw {
                    rawPhotoByStem[key] = item
                } else {
                    primaryPhotoByStem[key] = item
                }
            }

            var assets: [PreparedPhotoAsset] = []
            for key in orderedStems {
                let primary = primaryPhotoByStem[key]
                let raw = rawPhotoByStem[key]

                if let primary, let raw {
                    assets.append(
                        PreparedPhotoAsset(
                            displayFilename: "\(primary.url.lastPathComponent) + \(raw.url.pathExtension.uppercased())",
                            mediaKind: .photo,
                            primaryURL: primary.url,
                            alternateRawURL: raw.url,
                            captureDate: primary.captureDate ?? raw.captureDate,
                            coveredRelativePaths: [primary.relativePath, raw.relativePath]
                        )
                    )
                } else if let primary {
                    assets.append(
                        PreparedPhotoAsset(
                            displayFilename: primary.url.lastPathComponent,
                            mediaKind: .photo,
                            primaryURL: primary.url,
                            alternateRawURL: nil,
                            captureDate: primary.captureDate,
                            coveredRelativePaths: [primary.relativePath]
                        )
                    )
                } else if let raw {
                    assets.append(
                        PreparedPhotoAsset(
                            displayFilename: raw.url.lastPathComponent,
                            mediaKind: .photo,
                            primaryURL: raw.url,
                            alternateRawURL: nil,
                            captureDate: raw.captureDate,
                            coveredRelativePaths: [raw.relativePath]
                        )
                    )
                }
            }

            for video in videos {
                assets.append(
                    PreparedPhotoAsset(
                        displayFilename: video.url.lastPathComponent,
                        mediaKind: .video,
                        primaryURL: video.url,
                        alternateRawURL: nil,
                        captureDate: video.captureDate,
                        coveredRelativePaths: [video.relativePath]
                    )
                )
            }

            return (assets, 0)
        }
    }

    private nonisolated static func stemKey(for url: URL) -> String {
        let dir = url.deletingLastPathComponent().standardizedFileURL.path.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        return "\(dir)/\(stem)"
    }
}
