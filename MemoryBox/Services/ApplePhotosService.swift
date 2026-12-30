import AppKit
import Foundation
import ImageIO
import Observation
import os
import Photos
import UniformTypeIdentifiers

struct ApplePhotosAlbumOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let isShared: Bool
}

enum ApplePhotosPickerAlbumFilter: Hashable, Sendable {
    case allLibrary
    case favoritesOnly
    case album(id: String, title: String, isShared: Bool)
}

enum ApplePhotosPickerMediaFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case photos
    case videos
    case favorites

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Alle"
        case .photos: return "Fotos"
        case .videos: return "Videos"
        case .favorites: return "Favoriten"
        }
    }
}

struct ApplePhotosPickerCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let mediaKind: MediaKind
    let captureDate: Date
    let dayKey: String
    let duration: Double?
    let isFavorite: Bool
    let isAlreadyInTrip: Bool
    let pixelWidth: Int
    let pixelHeight: Int
    let filenameHint: String
}

struct ApplePhotosUploadItem: Sendable, Hashable {
    let url: URL
    let relativePath: String
    let mediaKind: MediaKind
    let isRaw: Bool
    let captureDate: Date?
    let isFavorite: Bool

    init(
        url: URL,
        relativePath: String,
        mediaKind: MediaKind,
        isRaw: Bool,
        captureDate: Date?,
        isFavorite: Bool = false
    ) {
        self.url = url
        self.relativePath = relativePath
        self.mediaKind = mediaKind
        self.isRaw = isRaw
        self.captureDate = captureDate
        self.isFavorite = isFavorite
    }
}

struct ApplePhotosSyncProgress: Sendable, Equatable {
    enum Direction: Sendable {
        case uploadToPhotos
        case pullFromPhotos
        case convertToCloudStream
        case convertToLocalArchive
        case stageForSharedAlbum

        var title: String {
            switch self {
            case .uploadToPhotos: return "Importiere in Apple Fotos"
            case .pullFromPhotos: return "Synchronisiere aus Apple Fotos"
            case .convertToCloudStream: return "Lagere nach Apple Fotos aus"
            case .convertToLocalArchive: return "Lade Reise lokal herunter"
            case .stageForSharedAlbum: return "Für Geteiltes Album bereitstellen"
            }
        }
    }

    var direction: Direction = .uploadToPhotos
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

struct ApplePhotosPullOutcome: Identifiable, Sendable {
    let id = UUID()
    let downloadedCount: Int
    let wasCancelled: Bool
    let errors: [String]
}

struct ApplePhotosFavoritesSyncOutcome: Identifiable, Sendable {
    let id = UUID()
    let importedFromPhotos: Int
    let exportedToPhotos: Int
    let matchedCount: Int
    let errorMessage: String?
}

enum LocalToPhotosTarget: Sendable, Equatable {
    case existingAlbum(id: String, title: String, isShared: Bool)
    case newAlbum(title: String)
}

struct ApplePhotosConversionOutcome: Identifiable, Sendable {
    enum Direction: Sendable {
        case localToCloudStream
        case cloudStreamToLocal
    }

    let id = UUID()
    let direction: Direction
    let processedCount: Int
    let uploadedCount: Int
    let freedLocalCount: Int
    let freedBytes: Int64
    let albumTitle: String?
    let wasCancelled: Bool
    let errors: [String]
}

struct SharedAlbumMissingSummary: Sendable, Equatable {
    let sharedAlbumID: String
    let sharedAlbumTitle: String
    let stagingAlbumName: String
    let missingItems: [LibraryMediaItem]
    let alreadyInSharedCount: Int
    let totalShareableLocalCount: Int
    let cleanedFromStagingCount: Int

    var missingCount: Int { missingItems.count }
}

struct SharedAlbumStagingOutcome: Identifiable, Sendable {
    let id = UUID()
    let sharedAlbumTitle: String
    let stagingAlbumName: String
    let stagedCount: Int
    let totalInStagingAlbum: Int
    let uploadedNewCount: Int
    let cleanedAlreadySharedCount: Int
    let wasCancelled: Bool
    let errors: [String]
}

private struct PreparedPhotoAsset: Sendable {
    let displayFilename: String
    let mediaKind: MediaKind
    let primaryURL: URL
    let alternateRawURL: URL?
    let captureDate: Date?
    let isFavorite: Bool
    let coveredRelativePaths: [String]
}

@MainActor
@Observable
final class ApplePhotosService: NSObject {
    private(set) var authorizationStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    private(set) var availableAlbums: [String] = []
    private(set) var regularAlbumOptions: [ApplePhotosAlbumOption] = []
    private(set) var sharedAlbumOptions: [ApplePhotosAlbumOption] = []
    private(set) var pendingPullCount: Int = 0
    private(set) var isUploading: Bool = false
    private(set) var isPulling: Bool = false
    private(set) var isStagingForSharedAlbum: Bool = false
    private(set) var isCheckingSharedAlbumDiff: Bool = false
    private(set) var isSyncingFavorites: Bool = false
    private(set) var isLoadingCloudStream: Bool = false
    private(set) var uploadProgress: ApplePhotosSyncProgress?
    private(set) var sharedAlbumMissingSummary: SharedAlbumMissingSummary?
    var lastUploadReport: ApplePhotosUploadOutcome?
    var lastPullReport: ApplePhotosPullOutcome?
    var lastConversionReport: ApplePhotosConversionOutcome?
    var lastSharedAlbumStagingReport: SharedAlbumStagingOutcome?
    var onSilentPullCompleted: (@MainActor (ApplePhotosPullOutcome) -> Void)?
    var onFavoritesSyncCompleted: (@MainActor (ApplePhotosFavoritesSyncOutcome) -> Void)?
    var onManualAddCompleted: (@MainActor (Int, ApplePhotosStorageMode) -> Void)?

    var isBusy: Bool {
        isUploading || isPulling || isStagingForSharedAlbum
    }

    private var cancelRequested = false
    private var uploadTask: Task<Void, Never>?
    private var pullTask: Task<Void, Never>?
    private var sharedDiffTask: Task<Void, Never>?
    private var cloudStreamTask: Task<Void, Never>?
    private var albumLoadTask: Task<Void, Never>?
    private var pendingCountTask: Task<Void, Never>?
    private var changeDebounceTask: Task<Void, Never>?
    private var isObservingLibrary = false
    private weak var observedTripStore: TripStore?
    private var failedPullAssetIDsThisSession = Set<String>()
    private var lastPullFinishedAt: Date?
    private var lastAlbumsLoadedAt: Date?
    private var lastCloudStreamFingerprint: String?
    private var autoSyncPausedUntil: Date?
    private static let autoSyncCooldownSeconds: TimeInterval = 45
    private static let postCancelAutoSyncPauseSeconds: TimeInterval = 600
    private static let albumReloadMinIntervalSeconds: TimeInterval = 30
    private nonisolated static let originalFilenameCache = OSAllocatedUnfairLock(initialState: [String: String]())

    override init() {
        super.init()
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

    func attachTripStore(_ tripStore: TripStore) {
        observedTripStore = tripStore
        lastCloudStreamFingerprint = nil
        refreshAuthorizationStatus()
        registerObserverIfPossible()
        let config = tripStore.applePhotosPullConfig
        let hasManualCloudLinks = !tripStore.additionalApplePhotosAssetIDs.isEmpty

        if isAuthorized && (tripStore.isDirectApplePhotosStreamMode || hasManualCloudLinks) {
            refreshCloudStreamItems(tripStore: tripStore, force: true)
        } else {
            cloudStreamTask?.cancel()
            tripStore.setCloudStreamItems([])
        }

        if config.isConfigured && config.storageMode == .streamDirect {
            pendingPullCount = 0
            return
        }

        refreshPendingPullCount(tripStore: tripStore)
        if config.autoSyncEnabled && config.isConfigured && isAuthorized {
            startPullFromApplePhotos(tripStore: tripStore, silent: true)
        }
    }

    /// Loads lightweight PhotoKit cloud-stream items directly from the configured Apple Photos album/date-range
    /// AND/OR any individually added `additionalApplePhotosAssetIDs` with 0 MB local disk copies.
    /// Runs completely off `@MainActor` using a single batch high-res library match so even 1,000+ Shared Album
    /// photos never block the UI thread.
    func refreshCloudStreamItems(tripStore: TripStore, force: Bool = true) {
        let config = tripStore.applePhotosPullConfig
        let streamFromConfig = config.isConfigured && config.storageMode == .streamDirect
        let manualIDs = tripStore.additionalApplePhotosAssetIDs

        guard isAuthorized, (streamFromConfig || !manualIDs.isEmpty) else {
            cloudStreamTask?.cancel()
            lastCloudStreamFingerprint = nil
            tripStore.setCloudStreamItems([])
            isLoadingCloudStream = false
            return
        }

        // Snapshot only lightweight value types on @MainActor before moving all PhotoKit XPC work to background
        var cloudMetaSnapshot: [String: MediaItemMetadata] = [:]
        for (path, meta) in tripStore.tripData.items where path.hasPrefix("photos://") {
            cloudMetaSnapshot[path] = meta
        }
        let syncFavorites = tripStore.syncFavoritesWithApplePhotos
        let previousFingerprint = force ? nil : lastCloudStreamFingerprint
        let targetTripID = tripStore.activeTripID
        let targetFolderPath = tripStore.targetFolderURL?.path

        cloudStreamTask?.cancel()
        if force || tripStore.cloudLibraryItems.isEmpty {
            isLoadingCloudStream = true
        }

        cloudStreamTask = Task.detached(priority: .userInitiated) { [weak self, weak tripStore] in
            let buildResult = Self.buildCloudStreamSnapshot(
                config: config,
                streamFromConfig: streamFromConfig,
                manualIDs: manualIDs,
                cloudMetaSnapshot: cloudMetaSnapshot,
                syncFavorites: syncFavorites,
                skipIfFingerprintMatches: previousFingerprint
            )
            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self, weak tripStore] in
                guard let self else { return }
                self.isLoadingCloudStream = false
                guard let tripStore,
                      tripStore.activeTripID == targetTripID,
                      tripStore.targetFolderURL?.path == targetFolderPath
                else { return }

                guard let result = buildResult else {
                    // Fingerprint unchanged (e.g. photoLibraryDidChange fired only for iCloud thumbnail caching)
                    return
                }
                self.lastCloudStreamFingerprint = result.fingerprint
                if !result.favoritesToImport.isEmpty {
                    tripStore.applyImportedFavoritesFromApplePhotos(for: result.favoritesToImport)
                }
                tripStore.setCloudStreamItems(result.items)
            }
        }
    }

    private struct CloudStreamBuildResult: Sendable {
        let items: [LibraryMediaItem]
        let favoritesToImport: [String]
        let fingerprint: String
    }

    private nonisolated static func buildCloudStreamSnapshot(
        config: ApplePhotosPullConfig,
        streamFromConfig: Bool,
        manualIDs: [String],
        cloudMetaSnapshot: [String: MediaItemMetadata],
        syncFavorites: Bool,
        skipIfFingerprintMatches: String?
    ) -> CloudStreamBuildResult? {
        var orderedAssets: [(asset: PHAsset, isFromSharedAlbum: Bool)] = []
        var seenIDs = Set<String>()

        if streamFromConfig {
            let rawAssets = fetchMatchingPullAssetsSync(config: config)
            // 1 single date-bounded query replaces hundreds of per-asset XPC round-trips!
            let highResBySharedID: [String: PHAsset] = config.sourceAlbumIsShared
                ? batchResolveHigherResolutionLibraryMatches(for: rawAssets)
                : [:]

            for rawAsset in rawAssets {
                let resolved = highResBySharedID[rawAsset.localIdentifier] ?? rawAsset
                if seenIDs.insert(resolved.localIdentifier).inserted {
                    orderedAssets.append((resolved, config.sourceAlbumIsShared))
                }
            }
        }

        if !manualIDs.isEmpty {
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: manualIDs, options: nil)
            fetched.enumerateObjects { asset, _, _ in
                if (asset.mediaType == .image || asset.mediaType == .video),
                   seenIDs.insert(asset.localIdentifier).inserted
                {
                    orderedAssets.append((asset, false))
                }
            }
        }

        // Fast fingerprint check before resolving filenames or building SwiftUI models
        var fpParts: [String] = []
        fpParts.reserveCapacity(orderedAssets.count + 2)
        fpParts.append("\(config.mode.rawValue)|\(config.sourceAlbumIdentifier ?? "")|\(manualIDs.count)")
        for entry in orderedAssets {
            let ts = Int(entry.asset.creationDate?.timeIntervalSince1970 ?? 0)
            fpParts.append("\(entry.asset.localIdentifier):\(ts):\(entry.asset.isFavorite ? 1 : 0)")
        }
        let fingerprint = fpParts.joined(separator: ";")
        if let skipIfFingerprintMatches, skipIfFingerprintMatches == fingerprint {
            return nil
        }

        var cloudItems: [LibraryMediaItem] = []
        cloudItems.reserveCapacity(orderedAssets.count)
        var favoritesToImport: [String] = []

        for (index, entry) in orderedAssets.enumerated() {
            if Task.isCancelled { return nil }
            let resolvedAsset = entry.asset
            let defaultCameraLabel = entry.isFromSharedAlbum ? "Apple Fotos (Geteilt)" : "Apple Fotos"
            let assetID = resolvedAsset.localIdentifier
            let relativePath = "photos://\(assetID)"
            let meta = cloudMetaSnapshot[relativePath] ?? MediaItemMetadata()
            let mediaKind: MediaKind = resolvedAsset.mediaType == .video ? .video : .photo

            let cachedName = cachedOriginalFilename(for: resolvedAsset)
            let fallbackExt = mediaKind == .video ? "MOV" : "JPG"
            let filename = cachedName.isEmpty ? "IMG_\(index + 1).\(fallbackExt)" : cachedName

            let captureDate = meta.customCaptureDate
                ?? resolvedAsset.creationDate
                ?? Date()
            let dayKey = DateFormatters.dayKey(from: captureDate)

            let coord = resolvedAsset.location?.coordinate
            let exifLat = meta.customLatitude ?? ((coord.map { abs($0.latitude) > 0.0001 || abs($0.longitude) > 0.0001 } == true) ? coord?.latitude : nil)
            let exifLon = meta.customLongitude ?? (exifLat != nil ? coord?.longitude : nil)

            let exif = MediaExifInfo(
                captureDate: captureDate,
                cameraMake: nil,
                cameraModel: nil,
                displayCameraName: defaultCameraLabel,
                lensModel: nil,
                focalLength: nil,
                aperture: nil,
                shutterSpeed: nil,
                iso: nil,
                width: resolvedAsset.pixelWidth > 0 ? resolvedAsset.pixelWidth : nil,
                height: resolvedAsset.pixelHeight > 0 ? resolvedAsset.pixelHeight : nil,
                duration: mediaKind == .video && resolvedAsset.duration > 0 ? resolvedAsset.duration : nil,
                latitude: exifLat,
                longitude: exifLon
            )

            let placeholderURL = URL(string: "memorybox-photos://asset/\(assetID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? UUID().uuidString)")
                ?? URL(fileURLWithPath: "/\(filename)")

            if resolvedAsset.isFavorite && syncFavorites && !meta.isFavorite {
                favoritesToImport.append(relativePath)
            }

            cloudItems.append(
                LibraryMediaItem(
                    id: relativePath,
                    relativePath: relativePath,
                    url: placeholderURL,
                    filename: filename,
                    fileSize: 0,
                    mediaKind: mediaKind,
                    isRaw: MediaKind.isRawPhoto(filename: filename),
                    captureDate: captureDate,
                    dayKey: dayKey,
                    exif: exif,
                    applePhotosAssetID: assetID
                )
            )
        }

        cloudItems.sort { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return lhs.captureDate < rhs.captureDate
            }
            let cmp = lhs.filename.localizedStandardCompare(rhs.filename)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        return CloudStreamBuildResult(
            items: cloudItems,
            favoritesToImport: favoritesToImport,
            fingerprint: fingerprint
        )
    }

    private nonisolated static func cachedOriginalFilename(for asset: PHAsset) -> String {
        let id = asset.localIdentifier
        if let hit = originalFilenameCache.withLock({ $0[id] }) {
            return hit
        }
        let name = selectPrimaryResource(for: asset)?.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        originalFilenameCache.withLock { cache in
            if cache.count > 12_000 {
                cache.removeAll(keepingCapacity: true)
            }
            cache[id] = name
        }
        return name
    }

    /// Replaces N per-asset SQL queries with 1 single date-bounded library fetch + O(1) timestamp-bucket lookup.
    private nonisolated static func batchResolveHigherResolutionLibraryMatches(for sharedAssets: [PHAsset]) -> [String: PHAsset] {
        let datedAssets = sharedAssets.compactMap { asset -> (PHAsset, Date)? in
            guard let dt = asset.creationDate else { return nil }
            return (asset, dt)
        }
        guard !datedAssets.isEmpty else { return [:] }

        var minDate = datedAssets[0].1
        var maxDate = datedAssets[0].1
        for (_, dt) in datedAssets {
            if dt < minDate { minDate = dt }
            if dt > maxDate { maxDate = dt }
        }

        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate <= %@",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue,
            minDate.addingTimeInterval(-3.0) as NSDate,
            maxDate.addingTimeInterval(3.0) as NSDate
        )
        let libraryResult = PHAsset.fetchAssets(with: options)
        guard libraryResult.count > 0 else { return [:] }

        var buckets: [Int64: [PHAsset]] = [:]
        buckets.reserveCapacity(min(libraryResult.count, 4096))
        libraryResult.enumerateObjects { candidate, _, _ in
            guard let dt = candidate.creationDate else { return }
            let bucket = Int64(floor(dt.timeIntervalSince1970 / 3.0))
            buckets[bucket, default: []].append(candidate)
        }

        var resolvedBySharedID: [String: PHAsset] = [:]
        for (sharedAsset, date) in datedAssets {
            let sharedArea = sharedAsset.pixelWidth * sharedAsset.pixelHeight
            let sharedAspect = sharedAsset.pixelHeight > 0
                ? Double(sharedAsset.pixelWidth) / Double(sharedAsset.pixelHeight)
                : 0
            let centerBucket = Int64(floor(date.timeIntervalSince1970 / 3.0))

            var bestCandidate: PHAsset?
            var bestArea = sharedArea

            for offset in -1...1 {
                guard let candidates = buckets[centerBucket + Int64(offset)] else { continue }
                for candidate in candidates {
                    guard candidate.mediaType == sharedAsset.mediaType,
                          candidate.localIdentifier != sharedAsset.localIdentifier,
                          let candDate = candidate.creationDate,
                          abs(candDate.timeIntervalSince(date)) <= 2.5
                    else { continue }
                    let area = candidate.pixelWidth * candidate.pixelHeight
                    guard area > bestArea else { continue }
                    if sharedAspect > 0 && candidate.pixelHeight > 0 {
                        let candAspect = Double(candidate.pixelWidth) / Double(candidate.pixelHeight)
                        guard abs(candAspect - sharedAspect) < 0.08 else { continue }
                    }
                    bestArea = area
                    bestCandidate = candidate
                }
            }
            if let bestCandidate {
                resolvedBySharedID[sharedAsset.localIdentifier] = bestCandidate
            }
        }

        return resolvedBySharedID
    }

    // MARK: - In-App Apple Photos Timeframe & Album Picker

    /// Async off-main-thread query for the interactive in-app Apple Photos picker sheet.
    func fetchPickerCandidatesAsync(
        startDate: Date,
        endDate: Date,
        useDateFilter: Bool,
        albumFilter: ApplePhotosPickerAlbumFilter,
        mediaFilter: ApplePhotosPickerMediaFilter,
        tripStore: TripStore
    ) async -> [ApplePhotosPickerCandidate] {
        guard isAuthorized else { return [] }

        var existingAssetIDs = tripStore.knownApplePhotosAssetIDSnapshot
        var localDatesByDay: [String: [Date]] = [:]
        for item in tripStore.libraryItems {
            if let assetID = item.applePhotosAssetID {
                existingAssetIDs.insert(assetID)
            }
            if let linkedID = tripStore.itemMetadata(for: item.relativePath).applePhotosAssetID {
                existingAssetIDs.insert(linkedID)
            }
            localDatesByDay[item.dayKey, default: []].append(item.captureDate)
        }
        let existingSnapshot = existingAssetIDs
        let localDatesSnapshot = localDatesByDay

        return await Task.detached(priority: .userInitiated) {
            Self.fetchPickerCandidatesSync(
                startDate: startDate,
                endDate: endDate,
                useDateFilter: useDateFilter,
                albumFilter: albumFilter,
                mediaFilter: mediaFilter,
                existingAssetIDs: existingSnapshot,
                localDatesByDay: localDatesSnapshot
            )
        }.value
    }

    private nonisolated static func fetchPickerCandidatesSync(
        startDate: Date,
        endDate: Date,
        useDateFilter: Bool,
        albumFilter: ApplePhotosPickerAlbumFilter,
        mediaFilter: ApplePhotosPickerMediaFilter,
        existingAssetIDs: Set<String>,
        localDatesByDay: [String: [Date]]
    ) -> [ApplePhotosPickerCandidate] {
        let cal = Calendar.current
        let lowerDate = cal.startOfDay(for: min(startDate, endDate))
        let upperDayStart = cal.startOfDay(for: max(startDate, endDate))
        let upperDate = cal.date(byAdding: DateComponents(day: 1, second: -1), to: upperDayStart) ?? max(startDate, endDate)

        let options = PHFetchOptions()
        var predicates: [NSPredicate] = []
        switch mediaFilter {
        case .all:
            predicates.append(NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            ))
        case .photos:
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
        case .videos:
            predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
        case .favorites:
            predicates.append(NSPredicate(
                format: "(mediaType == %d OR mediaType == %d) AND favorite == YES",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            ))
        }

        if case .favoritesOnly = albumFilter {
            predicates.append(NSPredicate(format: "favorite == YES"))
        }

        if useDateFilter {
            predicates.append(NSPredicate(
                format: "creationDate >= %@ AND creationDate <= %@",
                lowerDate as NSDate,
                upperDate as NSDate
            ))
        }

        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        let fetchResult: PHFetchResult<PHAsset>
        switch albumFilter {
        case .allLibrary, .favoritesOnly:
            fetchResult = PHAsset.fetchAssets(with: options)
        case .album(let albumID, _, _):
            if let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject {
                fetchResult = PHAsset.fetchAssets(in: collection, options: options)
            } else {
                return []
            }
        }

        var candidates: [ApplePhotosPickerCandidate] = []
        candidates.reserveCapacity(min(fetchResult.count, 1500))

        fetchResult.enumerateObjects { asset, idx, _ in
            guard asset.mediaType == .image || asset.mediaType == .video else { return }
            let captureDate = asset.creationDate ?? Date()
            let dayKey = DateFormatters.dayKey(from: captureDate)
            let kind: MediaKind = asset.mediaType == .video ? .video : .photo

            var alreadyPresent = existingAssetIDs.contains(asset.localIdentifier)
            if !alreadyPresent, let dayDates = localDatesByDay[dayKey] {
                alreadyPresent = dayDates.contains { abs($0.timeIntervalSince(captureDate)) <= 2.5 }
            }

            let filenameHint = asset.mediaType == .video ? "Video \(idx + 1)" : "Foto \(idx + 1)"
            candidates.append(
                ApplePhotosPickerCandidate(
                    id: asset.localIdentifier,
                    mediaKind: kind,
                    captureDate: captureDate,
                    dayKey: dayKey,
                    duration: kind == .video && asset.duration > 0 ? asset.duration : nil,
                    isFavorite: asset.isFavorite,
                    isAlreadyInTrip: alreadyPresent,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    filenameHint: filenameHint
                )
            )
        }

        return candidates
    }

    /// Adds user-picked Apple Photos assets into the active trip — either as 0 MB iCloud-Stream links
    /// OR downloaded at full resolution into `YYYY-MM-DD/`.
    func addPickedAssetsToTrip(
        assetIDs: [String],
        storageMode: ApplePhotosStorageMode,
        tripStore: TripStore
    ) {
        guard !assetIDs.isEmpty else { return }

        if storageMode == .streamDirect {
            let addedCount = tripStore.addAdditionalApplePhotosAssetIDs(assetIDs)
            refreshCloudStreamItems(tripStore: tripStore)
            onManualAddCompleted?(addedCount, .streamDirect)
            return
        }

        // Download full-res copies locally into YYYY-MM-DD/
        guard !isBusy, let targetFolderURL = tripStore.targetFolderURL else { return }
        isPulling = true
        cancelRequested = false

        pullTask = Task { [weak self] in
            guard let self else { return }
            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.isPulling = false
                return
            }

            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: assetIDs, options: nil)
            var assets: [PHAsset] = []
            fetched.enumerateObjects { asset, _, _ in
                if asset.mediaType == .image || asset.mediaType == .video {
                    assets.append(asset)
                }
            }

            var downloaded = 0
            var errors: [String] = []
            var wasCancelled = false
            let total = assets.count

            for (index, rawAsset) in assets.enumerated() {
                if self.cancelRequested || Task.isCancelled {
                    wasCancelled = true
                    break
                }

                let bestAsset = self.findHigherResolutionLibraryMatch(for: rawAsset) ?? rawAsset
                let preferredResource = Self.selectPrimaryResource(for: bestAsset)
                let fallbackFilename = preferredResource?.originalFilename ?? ""
                let displayName = fallbackFilename.isEmpty ? "IMG_\(index + 1).JPG" : fallbackFilename

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .pullFromPhotos,
                    currentFilename: displayName,
                    completedCount: index,
                    totalCount: max(1, total)
                )

                do {
                    let result = try await Self.exportAssetFullResolutionToTripFolder(
                        asset: bestAsset,
                        fallbackResource: preferredResource,
                        assetCreationDate: bestAsset.creationDate ?? rawAsset.creationDate,
                        targetFolderURL: targetFolderURL
                    )
                    let coord = bestAsset.location?.coordinate ?? rawAsset.location?.coordinate
                    let lat: Double? = (coord.map { abs($0.latitude) > 0.0001 || abs($0.longitude) > 0.0001 } == true) ? coord?.latitude : nil
                    let lon: Double? = (lat != nil) ? coord?.longitude : nil
                    let isFavFromPhotos = bestAsset.isFavorite || rawAsset.isFavorite
                    tripStore.recordApplePhotosPulled(
                        assetID: rawAsset.localIdentifier,
                        relativePath: result.relativePath,
                        importKey: result.importKey,
                        latitude: lat,
                        longitude: lon,
                        linkedLibraryAssetID: bestAsset.canPerform(.properties) ? bestAsset.localIdentifier : nil,
                        isFavoriteFromPhotos: isFavFromPhotos
                    )
                    downloaded += 1
                } catch is CancellationError {
                    wasCancelled = true
                    break
                } catch {
                    errors.append("\(displayName): \(error.localizedDescription)")
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .pullFromPhotos,
                    currentFilename: displayName,
                    completedCount: index + 1,
                    totalCount: max(1, total)
                )
            }

            self.isPulling = false
            self.uploadProgress = nil
            self.lastPullFinishedAt = Date()
            if downloaded > 0 {
                tripStore.scanLibrary()
            }
            if errors.isEmpty {
                self.onManualAddCompleted?(downloaded, .downloadLocal)
            } else {
                self.lastPullReport = ApplePhotosPullOutcome(
                    downloadedCount: downloaded,
                    wasCancelled: wasCancelled,
                    errors: errors
                )
            }
        }
    }

    // MARK: - Bidirectional Conversion: Local Trip <-> Apple Photos Cloud Stream

    /// Converts a trip with local files into a storage-saving Apple Photos Direct-Stream trip:
    /// 1. Ensures every local file exists in Apple Photos (reusing existing matches or uploading missing files into the target album).
    /// 2. Verifies each PHAsset exists in Apple Photos before touching any local file.
    /// 3. Migrates all MemoryBox metadata (favorites, ratings, notes, edits, cover) to `photos://<assetID>`.
    /// 4. Optionally moves verified local copies safely into the macOS Trash to free SSD storage, and switches the trip to `.streamDirect`.
    func convertLocalTripToApplePhotosStream(
        tripStore: TripStore,
        target: LocalToPhotosTarget,
        freeLocalSpaceAfterVerify: Bool
    ) {
        guard !isBusy else { return }
        let localItems = tripStore.localLibraryItems
        isUploading = true
        cancelRequested = false

        uploadTask = Task { [weak self] in
            guard let self else { return }
            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.isUploading = false
                self.lastConversionReport = ApplePhotosConversionOutcome(
                    direction: .localToCloudStream,
                    processedCount: 0,
                    uploadedCount: 0,
                    freedLocalCount: 0,
                    freedBytes: 0,
                    albumTitle: nil,
                    wasCancelled: false,
                    errors: ["Kein Zugriff auf Apple Fotos. Bitte erlaube den Zugriff unter Systemeinstellungen → Datenschutz & Sicherheit → Fotos."]
                )
                return
            }

            var errors: [String] = []
            let resolvedAlbumID: String?
            let resolvedAlbumTitle: String
            let resolvedIsShared: Bool

            switch target {
            case .existingAlbum(let id, let title, let isShared):
                resolvedAlbumID = id
                resolvedAlbumTitle = title
                resolvedIsShared = isShared
            case .newAlbum(let rawTitle):
                let cleaned = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = cleaned.isEmpty ? tripStore.targetFolderName : cleaned
                do {
                    resolvedAlbumID = try await self.findOrCreateRegularAlbum(named: finalTitle)
                    self.loadAllAlbums()
                } catch {
                    self.isUploading = false
                    self.lastConversionReport = ApplePhotosConversionOutcome(
                        direction: .localToCloudStream,
                        processedCount: 0,
                        uploadedCount: 0,
                        freedLocalCount: 0,
                        freedBytes: 0,
                        albumTitle: finalTitle,
                        wasCancelled: false,
                        errors: ["Album «\(finalTitle)» konnte nicht erstellt werden: \(error.localizedDescription)"]
                    )
                    return
                }
                resolvedAlbumTitle = finalTitle
                resolvedIsShared = false
            }

            // Index assets already inside the target album (if existing) so we never re-upload duplicates
            var albumAssetIDs = Set<String>()
            var albumAssetsByDay: [String: [PHAsset]] = [:]
            if let resolvedAlbumID,
               let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [resolvedAlbumID], options: nil).firstObject
            {
                let res = PHAsset.fetchAssets(in: col, options: nil)
                res.enumerateObjects { asset, _, _ in
                    albumAssetIDs.insert(asset.localIdentifier)
                    if let dt = asset.creationDate {
                        albumAssetsByDay[DateFormatters.dayKey(from: dt), default: []].append(asset)
                    }
                }
            }

            var uploadedCount = 0
            var verifiedPairs: [(localItem: LibraryMediaItem, verifiedAssetID: String)] = []
            var wasCancelled = false
            let total = localItems.count

            for (index, item) in localItems.enumerated() {
                if self.cancelRequested || Task.isCancelled {
                    wasCancelled = true
                    break
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .convertToCloudStream,
                    currentFilename: item.filename,
                    completedCount: index,
                    totalCount: max(1, total)
                )

                // 1. Check if this local file is already matched in Apple Photos (either target album or personal library)
                let storedID = tripStore.itemMetadata(for: item.relativePath).applePhotosAssetID
                var matchedAsset: PHAsset? = nil

                if let storedID, !storedID.isEmpty,
                   let direct = PHAsset.fetchAssets(withLocalIdentifiers: [storedID], options: nil).firstObject
                {
                    matchedAsset = direct
                }

                if matchedAsset == nil {
                    let targetMediaType: PHAssetMediaType = item.mediaKind == .video ? .video : .image
                    let albumDayMatches = (albumAssetsByDay[item.dayKey] ?? []).filter { cand in
                        guard cand.mediaType == targetMediaType, let dt = cand.creationDate else { return false }
                        return abs(dt.timeIntervalSince(item.captureDate)) <= 3.0
                    }
                    if let hit = self.pickBestMatchingAsset(candidates: albumDayMatches, for: item) {
                        matchedAsset = hit
                    } else if let personalHit = self.resolveModifiableLibraryAsset(for: item, storedAssetID: nil) {
                        matchedAsset = personalHit
                    }
                }

                if let matchedAsset {
                    // If converting to a regular album and the personal-library asset isn't in that album yet, add it!
                    if !resolvedIsShared,
                       let resolvedAlbumID,
                       !albumAssetIDs.contains(matchedAsset.localIdentifier),
                       let albumCol = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [resolvedAlbumID], options: nil).firstObject
                    {
                        try? await PHPhotoLibrary.shared().performChanges {
                            if let req = PHAssetCollectionChangeRequest(for: albumCol) {
                                req.addAssets([matchedAsset] as NSArray)
                            }
                        }
                        albumAssetIDs.insert(matchedAsset.localIdentifier)
                    }
                    verifiedPairs.append((item, matchedAsset.localIdentifier))
                } else {
                    // Not yet in Apple Photos — upload it now!
                    if resolvedIsShared {
                        errors.append("\(item.filename): Neuere lokale Dateien können über PhotoKit nicht direkt in ein Geteiltes Album hochgeladen werden (lokale Kopie wurde sicher behalten).")
                    } else {
                        let prepared = PreparedPhotoAsset(
                            displayFilename: item.filename,
                            mediaKind: item.mediaKind,
                            primaryURL: item.url,
                            alternateRawURL: nil,
                            captureDate: item.captureDate,
                            isFavorite: tripStore.isFavorite(relativePath: item.relativePath),
                            coveredRelativePaths: [item.relativePath]
                        )
                        do {
                            if let createdID = try await self.performSingleAssetImport(prepared, albumLocalIdentifier: resolvedAlbumID) {
                                uploadedCount += 1
                                albumAssetIDs.insert(createdID)
                                verifiedPairs.append((item, createdID))
                            }
                        } catch is CancellationError {
                            wasCancelled = true
                            break
                        } catch {
                            errors.append("\(item.filename): \(error.localizedDescription)")
                        }
                    }
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .convertToCloudStream,
                    currentFilename: item.filename,
                    completedCount: index + 1,
                    totalCount: max(1, total)
                )
            }

            // 2. Verify assets exist in PhotoKit, migrate metadata, and optionally move verified local copies to Trash
            var freedCount = 0
            var freedBytes: Int64 = 0
            var trashedLocalPaths = Set<String>()

            if !verifiedPairs.isEmpty {
                let idsToVerify = verifiedPairs.map(\.verifiedAssetID)
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: idsToVerify, options: nil)
                var confirmedIDs = Set<String>()
                fetched.enumerateObjects { asset, _, _ in
                    confirmedIDs.insert(asset.localIdentifier)
                }

                let fm = FileManager.default
                for pair in verifiedPairs {
                    guard confirmedIDs.contains(pair.verifiedAssetID) else { continue }
                    let cloudPath = "photos://\(pair.verifiedAssetID)"
                    tripStore.migrateItemMetadata(
                        from: pair.localItem.relativePath,
                        to: cloudPath,
                        linkedAssetID: pair.verifiedAssetID
                    )

                    if freeLocalSpaceAfterVerify {
                        do {
                            var resultingURL: NSURL?
                            try fm.trashItem(at: pair.localItem.url, resultingItemURL: &resultingURL)
                            trashedLocalPaths.insert(pair.localItem.relativePath)
                            freedCount += 1
                            freedBytes += max(0, pair.localItem.fileSize)
                        } catch {
                            errors.append("Lokale Kopie \(pair.localItem.filename) konnte nicht freigegeben werden: \(error.localizedDescription)")
                        }
                    }
                }

                if !trashedLocalPaths.isEmpty {
                    tripStore.finalizeLocalFilesOffloadedToCloud(trashedLocalPaths: trashedLocalPaths)
                }
            }

            // 3. Point trip's Apple Photos config to the chosen album in Direct Stream mode
            if !wasCancelled, let resolvedAlbumID {
                var newConfig = tripStore.applePhotosPullConfig
                newConfig.mode = .album
                newConfig.storageMode = .streamDirect
                newConfig.sourceAlbumIdentifier = resolvedAlbumID
                newConfig.sourceAlbumTitle = resolvedAlbumTitle
                newConfig.sourceAlbumIsShared = resolvedIsShared
                newConfig.autoSyncEnabled = true
                tripStore.updateApplePhotosPullConfig(newConfig)
                if !resolvedIsShared {
                    tripStore.setApplePhotosAlbumName(resolvedAlbumTitle)
                }
                self.refreshCloudStreamItems(tripStore: tripStore)
            }

            self.isUploading = false
            self.uploadProgress = nil
            self.lastConversionReport = ApplePhotosConversionOutcome(
                direction: .localToCloudStream,
                processedCount: verifiedPairs.count,
                uploadedCount: uploadedCount,
                freedLocalCount: freedCount,
                freedBytes: freedBytes,
                albumTitle: resolvedAlbumTitle,
                wasCancelled: wasCancelled,
                errors: errors
            )
        }
    }

    /// Converts a Direct-Stream Apple Photos trip into a full Local Offline Archive:
    /// downloads all cloud-streamed items in full resolution to `YYYY-MM-DD/` and migrates all metadata losslessly.
    func convertApplePhotosStreamToLocal(tripStore: TripStore) {
        guard !isBusy else { return }
        guard let targetFolderURL = tripStore.targetFolderURL else { return }
        let cloudItems = tripStore.cloudLibraryItems

        isPulling = true
        cancelRequested = false

        pullTask = Task { [weak self] in
            guard let self else { return }
            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.isPulling = false
                self.lastConversionReport = ApplePhotosConversionOutcome(
                    direction: .cloudStreamToLocal,
                    processedCount: 0,
                    uploadedCount: 0,
                    freedLocalCount: 0,
                    freedBytes: 0,
                    albumTitle: tripStore.applePhotosPullConfig.sourceAlbumTitle,
                    wasCancelled: false,
                    errors: ["Kein Zugriff auf Apple Fotos."]
                )
                return
            }

            var downloadedCount = 0
            var errors: [String] = []
            var wasCancelled = false
            let total = cloudItems.count

            for (index, cloudItem) in cloudItems.enumerated() {
                if self.cancelRequested || Task.isCancelled {
                    wasCancelled = true
                    break
                }
                guard let assetID = cloudItem.applePhotosAssetID,
                      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
                else { continue }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .convertToLocalArchive,
                    currentFilename: cloudItem.filename,
                    completedCount: index,
                    totalCount: max(1, total)
                )

                let preferredResource = Self.selectPrimaryResource(for: asset)
                do {
                    let result = try await Self.exportAssetFullResolutionToTripFolder(
                        asset: asset,
                        fallbackResource: preferredResource,
                        assetCreationDate: cloudItem.captureDate,
                        targetFolderURL: targetFolderURL
                    )
                    let coord = asset.location?.coordinate
                    let lat: Double? = (coord.map { abs($0.latitude) > 0.0001 || abs($0.longitude) > 0.0001 } == true) ? coord?.latitude : nil
                    let lon: Double? = (lat != nil) ? coord?.longitude : nil

                    tripStore.migrateItemMetadata(
                        from: cloudItem.relativePath,
                        to: result.relativePath,
                        linkedAssetID: assetID
                    )
                    tripStore.recordApplePhotosPulled(
                        assetID: assetID,
                        relativePath: result.relativePath,
                        importKey: result.importKey,
                        latitude: lat,
                        longitude: lon,
                        linkedLibraryAssetID: asset.canPerform(.properties) ? assetID : nil,
                        isFavoriteFromPhotos: asset.isFavorite
                    )
                    downloadedCount += 1
                } catch is CancellationError {
                    wasCancelled = true
                    break
                } catch {
                    errors.append("\(cloudItem.filename): \(error.localizedDescription)")
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .convertToLocalArchive,
                    currentFilename: cloudItem.filename,
                    completedCount: index + 1,
                    totalCount: max(1, total)
                )
            }

            if !wasCancelled {
                var newConfig = tripStore.applePhotosPullConfig
                newConfig.storageMode = .downloadLocal
                tripStore.updateApplePhotosPullConfig(newConfig)
                tripStore.clearAdditionalApplePhotosAssetIDs()
                tripStore.setCloudStreamItems([])
            }

            self.isPulling = false
            self.uploadProgress = nil
            self.lastPullFinishedAt = Date()
            tripStore.scanLibrary()
            self.refreshPendingPullCount(tripStore: tripStore)

            self.lastConversionReport = ApplePhotosConversionOutcome(
                direction: .cloudStreamToLocal,
                processedCount: downloadedCount,
                uploadedCount: 0,
                freedLocalCount: 0,
                freedBytes: 0,
                albumTitle: tripStore.applePhotosPullConfig.sourceAlbumTitle,
                wasCancelled: wasCancelled,
                errors: errors
            )
        }
    }

    private func pickBestMatchingAsset(candidates: [PHAsset], for item: LibraryMediaItem) -> PHAsset? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        let stem = (item.filename as NSString).deletingPathExtension.lowercased()
        if let stemMatch = candidates.first(where: { cand in
            PHAssetResource.assetResources(for: cand).contains {
                ($0.originalFilename as NSString).deletingPathExtension.lowercased() == stem
            }
        }) {
            return stemMatch
        }
        return candidates.min { a, b in
            let da = abs((a.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
            let db = abs((b.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
            return da < db
        }
    }

    func refreshAuthorizationStatus() {
        authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if isAuthorized {
            loadAllAlbums()
            registerObserverIfPossible()
        }
    }

    func requestAccessIfNeeded() async -> Bool {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        authorizationStatus = current

        if current == .authorized || current == .limited {
            loadAllAlbums()
            registerObserverIfPossible()
            return true
        }

        if current == .denied || current == .restricted {
            return false
        }

        let granted = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        authorizationStatus = granted
        let ok = (granted == .authorized || granted == .limited)
        if ok {
            loadAllAlbums()
            registerObserverIfPossible()
            if let tripStore = observedTripStore {
                refreshPendingPullCount(tripStore: tripStore)
            }
        }
        return ok
    }

    func loadAllAlbums(force: Bool = false) {
        guard isAuthorized else {
            albumLoadTask?.cancel()
            availableAlbums = []
            regularAlbumOptions = []
            sharedAlbumOptions = []
            return
        }

        if !force,
           let lastLoaded = lastAlbumsLoadedAt,
           Date().timeIntervalSince(lastLoaded) < Self.albumReloadMinIntervalSeconds,
           (!regularAlbumOptions.isEmpty || !sharedAlbumOptions.isEmpty)
        {
            return
        }

        albumLoadTask?.cancel()
        albumLoadTask = Task.detached(priority: .utility) { [weak self] in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "localizedTitle", ascending: true)]

            let regularResult = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
            var regularList: [ApplePhotosAlbumOption] = []
            var names: [String] = []
            var seenNames = Set<String>()

            regularResult.enumerateObjects { collection, _, _ in
                guard let title = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty
                else { return }
                regularList.append(
                    ApplePhotosAlbumOption(id: collection.localIdentifier, title: title, isShared: false)
                )
                if seenNames.insert(title).inserted {
                    names.append(title)
                }
            }

            let sharedResult = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumCloudShared, options: options)
            var sharedList: [ApplePhotosAlbumOption] = []
            sharedResult.enumerateObjects { collection, _, _ in
                guard let title = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty
                else { return }
                sharedList.append(
                    ApplePhotosAlbumOption(id: collection.localIdentifier, title: title, isShared: true)
                )
            }

            guard !Task.isCancelled else { return }
            let regOut = regularList
            let sharedOut = sharedList
            let namesOut = names
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.lastAlbumsLoadedAt = Date()
                if self.regularAlbumOptions != regOut { self.regularAlbumOptions = regOut }
                if self.sharedAlbumOptions != sharedOut { self.sharedAlbumOptions = sharedOut }
                if self.availableAlbums != namesOut { self.availableAlbums = namesOut }
            }
        }
    }

    func cancelCurrentUpload() {
        cancelRequested = true
        autoSyncPausedUntil = Date().addingTimeInterval(Self.postCancelAutoSyncPauseSeconds)
        uploadTask?.cancel()
        pullTask?.cancel()
    }

    // MARK: - Shared Album Diff & 1-Click Staging Handoff Workflow

    nonisolated static func stagingAlbumName(forSharedAlbumTitle title: String) -> String {
        "→ Teilen: \(title)"
    }

    /// Resolves the trip's active Shared Album (if configured as source) or the sole available Shared Album.
    func defaultSharedAlbumOption(for tripStore: TripStore) -> ApplePhotosAlbumOption? {
        let config = tripStore.applePhotosPullConfig
        if config.mode == .album && config.sourceAlbumIsShared {
            if let id = config.sourceAlbumIdentifier,
               let byID = sharedAlbumOptions.first(where: { $0.id == id })
            {
                return byID
            }
            if let title = config.sourceAlbumTitle,
               let byTitle = sharedAlbumOptions.first(where: { $0.title == title })
            {
                return byTitle
            }
            if let id = config.sourceAlbumIdentifier, let title = config.sourceAlbumTitle, !title.isEmpty {
                return ApplePhotosAlbumOption(id: id, title: title, isShared: true)
            }
        }
        return sharedAlbumOptions.first
    }

    /// Compares the trip's local shareable photos/videos against the target Shared Album completely off `@MainActor`,
    /// and automatically removes already-shared items from the staging album so it stays clean.
    func refreshSharedAlbumDiff(
        tripStore: TripStore,
        sharedAlbumID: String,
        sharedAlbumTitle: String
    ) {
        guard isAuthorized, !sharedAlbumID.isEmpty else {
            sharedAlbumMissingSummary = nil
            isCheckingSharedAlbumDiff = false
            return
        }

        let localItems = tripStore.localLibraryItems
        let rawMode = tripStore.applePhotosRawMode
        var linkedIDByPath: [String: String] = [:]
        for item in localItems {
            if let linked = tripStore.itemMetadata(for: item.relativePath).applePhotosAssetID, !linked.isEmpty {
                linkedIDByPath[item.relativePath] = linked
            }
        }
        let linkedSnapshot = linkedIDByPath

        sharedDiffTask?.cancel()
        isCheckingSharedAlbumDiff = true

        sharedDiffTask = Task.detached(priority: .userInitiated) { [weak self] in
            let diff = Self.computeSharedAlbumDiffSync(
                localItems: localItems,
                rawMode: rawMode,
                linkedAssetIDByPath: linkedSnapshot,
                sharedAlbumID: sharedAlbumID,
                sharedAlbumTitle: sharedAlbumTitle
            )
            guard !Task.isCancelled else { return }

            // Auto-clean items in the staging album that have already been dragged into the Shared Album
            var cleanedCount = 0
            if let diff {
                cleanedCount = await Self.cleanupAlreadySharedInStagingAlbum(
                    stagingAlbumName: diff.stagingAlbumName,
                    sharedIDs: diff.sharedIDs,
                    sharedBuckets: diff.sharedBuckets
                )
            }
            guard !Task.isCancelled else { return }

            let summary = diff.map {
                SharedAlbumMissingSummary(
                    sharedAlbumID: sharedAlbumID,
                    sharedAlbumTitle: sharedAlbumTitle,
                    stagingAlbumName: $0.stagingAlbumName,
                    missingItems: $0.missingItems,
                    alreadyInSharedCount: $0.alreadyInSharedCount,
                    totalShareableLocalCount: $0.totalShareableLocalCount,
                    cleanedFromStagingCount: cleanedCount
                )
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.sharedAlbumMissingSummary = summary
                self.isCheckingSharedAlbumDiff = false
            }
        }
    }

    /// Collects ONLY the trip's local photos & videos that are NOT yet inside `sharedAlbumTitle`,
    /// reuses already-uploaded Apple Photos originals (zero duplicates!), uploads any missing ones,
    /// places them in the clean staging album `→ Teilen: <SharedAlbumTitle>`, and opens Apple Photos.
    func stageMissingForSharedAlbum(
        tripStore: TripStore,
        sharedAlbumID: String,
        sharedAlbumTitle: String,
        openPhotosWhenDone: Bool = true
    ) {
        guard !isBusy else { return }
        isStagingForSharedAlbum = true
        cancelRequested = false

        let localItems = tripStore.localLibraryItems
        let rawMode = tripStore.applePhotosRawMode
        let regularTargetAlbumName = tripStore.effectiveApplePhotosAlbumName
        var linkedIDByPath: [String: String] = [:]
        for item in localItems {
            if let linked = tripStore.itemMetadata(for: item.relativePath).applePhotosAssetID, !linked.isEmpty {
                linkedIDByPath[item.relativePath] = linked
            }
        }
        let linkedSnapshot = linkedIDByPath

        uploadTask = Task { [weak self] in
            guard let self else { return }
            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.isStagingForSharedAlbum = false
                self.lastSharedAlbumStagingReport = SharedAlbumStagingOutcome(
                    sharedAlbumTitle: sharedAlbumTitle,
                    stagingAlbumName: Self.stagingAlbumName(forSharedAlbumTitle: sharedAlbumTitle),
                    stagedCount: 0,
                    totalInStagingAlbum: 0,
                    uploadedNewCount: 0,
                    cleanedAlreadySharedCount: 0,
                    wasCancelled: false,
                    errors: ["Kein Zugriff auf Apple Fotos."]
                )
                return
            }

            self.uploadProgress = ApplePhotosSyncProgress(
                direction: .stageForSharedAlbum,
                currentFilename: "Vergleiche mit «\(sharedAlbumTitle)»…",
                completedCount: 0,
                totalCount: max(1, localItems.count)
            )

            let diff = await Task.detached(priority: .userInitiated) {
                Self.computeSharedAlbumDiffSync(
                    localItems: localItems,
                    rawMode: rawMode,
                    linkedAssetIDByPath: linkedSnapshot,
                    sharedAlbumID: sharedAlbumID,
                    sharedAlbumTitle: sharedAlbumTitle
                )
            }.value

            guard let diff else {
                self.isStagingForSharedAlbum = false
                self.uploadProgress = nil
                self.lastSharedAlbumStagingReport = SharedAlbumStagingOutcome(
                    sharedAlbumTitle: sharedAlbumTitle,
                    stagingAlbumName: Self.stagingAlbumName(forSharedAlbumTitle: sharedAlbumTitle),
                    stagedCount: 0,
                    totalInStagingAlbum: 0,
                    uploadedNewCount: 0,
                    cleanedAlreadySharedCount: 0,
                    wasCancelled: false,
                    errors: ["Das Geteilte Album «\(sharedAlbumTitle)» wurde in Apple Fotos nicht gefunden."]
                )
                return
            }

            let stagingName = diff.stagingAlbumName
            let cleanedCount = await Self.cleanupAlreadySharedInStagingAlbum(
                stagingAlbumName: stagingName,
                sharedIDs: diff.sharedIDs,
                sharedBuckets: diff.sharedBuckets
            )

            guard !diff.missingItems.isEmpty else {
                self.isStagingForSharedAlbum = false
                self.uploadProgress = nil
                self.sharedAlbumMissingSummary = SharedAlbumMissingSummary(
                    sharedAlbumID: sharedAlbumID,
                    sharedAlbumTitle: sharedAlbumTitle,
                    stagingAlbumName: stagingName,
                    missingItems: [],
                    alreadyInSharedCount: diff.alreadyInSharedCount,
                    totalShareableLocalCount: diff.totalShareableLocalCount,
                    cleanedFromStagingCount: cleanedCount
                )
                self.lastSharedAlbumStagingReport = SharedAlbumStagingOutcome(
                    sharedAlbumTitle: sharedAlbumTitle,
                    stagingAlbumName: stagingName,
                    stagedCount: 0,
                    totalInStagingAlbum: 0,
                    uploadedNewCount: 0,
                    cleanedAlreadySharedCount: cleanedCount,
                    wasCancelled: false,
                    errors: []
                )
                return
            }

            var errors: [String] = []
            let stagingAlbumID: String
            do {
                stagingAlbumID = try await self.findOrCreateRegularAlbum(named: stagingName)
            } catch {
                self.isStagingForSharedAlbum = false
                self.uploadProgress = nil
                self.lastSharedAlbumStagingReport = SharedAlbumStagingOutcome(
                    sharedAlbumTitle: sharedAlbumTitle,
                    stagingAlbumName: stagingName,
                    stagedCount: 0,
                    totalInStagingAlbum: 0,
                    uploadedNewCount: 0,
                    cleanedAlreadySharedCount: cleanedCount,
                    wasCancelled: false,
                    errors: ["Übergabe-Album «\(stagingName)» konnte nicht erstellt werden: \(error.localizedDescription)"]
                )
                return
            }

            let regularAlbumID: String?
            if let cleaned = regularTargetAlbumName?.trimmingCharacters(in: .whitespacesAndNewlines), !cleaned.isEmpty {
                regularAlbumID = try? await self.findOrCreateRegularAlbum(named: cleaned)
            } else {
                regularAlbumID = nil
            }

            // Snapshot what's already inside the staging album + 1-shot batch index of personal library matches
            let missingItems = diff.missingItems
            let (existingStagedIDs, personalMatchIDByRelPath) = await Task.detached(priority: .userInitiated) {
                Self.indexPersonalMatchesForStagingSync(
                    missingItems: missingItems,
                    linkedAssetIDByPath: linkedSnapshot,
                    stagingAlbumID: stagingAlbumID
                )
            }.value

            var assetIDsToAddToStaging: [String] = []
            var uploadedNewCount = 0
            var wasCancelled = false
            let total = missingItems.count

            for (idx, item) in missingItems.enumerated() {
                if self.cancelRequested || Task.isCancelled {
                    wasCancelled = true
                    break
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .stageForSharedAlbum,
                    currentFilename: item.filename,
                    completedCount: idx,
                    totalCount: total
                )

                if let matchedID = personalMatchIDByRelPath[item.relativePath] {
                    tripStore.setApplePhotosAssetID(matchedID, for: item.relativePath)
                    if !existingStagedIDs.contains(matchedID) {
                        assetIDsToAddToStaging.append(matchedID)
                    }
                } else {
                    // Not yet in Apple Photos at all -> upload once cleanly (without creating duplicates)
                    let prepared = PreparedPhotoAsset(
                        displayFilename: item.filename,
                        mediaKind: item.mediaKind,
                        primaryURL: item.url,
                        alternateRawURL: nil,
                        captureDate: item.captureDate,
                        isFavorite: tripStore.isFavorite(relativePath: item.relativePath),
                        coveredRelativePaths: [item.relativePath]
                    )
                    do {
                        if let createdID = try await self.performSingleAssetImport(prepared, albumLocalIdentifier: regularAlbumID) {
                            uploadedNewCount += 1
                            tripStore.recordApplePhotosSynced(
                                relativePaths: [item.relativePath],
                                uploadedAssetIDs: [createdID]
                            )
                            assetIDsToAddToStaging.append(createdID)
                        }
                    } catch is CancellationError {
                        wasCancelled = true
                        break
                    } catch {
                        errors.append("\(item.filename): \(error.localizedDescription)")
                    }
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .stageForSharedAlbum,
                    currentFilename: item.filename,
                    completedCount: idx + 1,
                    totalCount: total
                )
            }

            // Add all collected missing PHAssets to the staging album in one fast PhotoKit batch transaction
            var addedToStagingCount = 0
            if !assetIDsToAddToStaging.isEmpty {
                let uniqueToAdd = Array(NSOrderedSet(array: assetIDsToAddToStaging)) as? [String] ?? assetIDsToAddToStaging
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        guard let stagingCol = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [stagingAlbumID], options: nil).firstObject,
                              let changeReq = PHAssetCollectionChangeRequest(for: stagingCol)
                        else { return }
                        let assets = PHAsset.fetchAssets(withLocalIdentifiers: uniqueToAdd, options: nil)
                        if assets.count > 0 {
                            changeReq.addAssets(assets)
                        }
                    }
                    addedToStagingCount = uniqueToAdd.count
                } catch {
                    errors.append("Hinzufügen zum Übergabe-Album fehlgeschlagen: \(error.localizedDescription)")
                }
            }

            let finalTotalInStaging: Int = await Task.detached(priority: .utility) {
                guard let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [stagingAlbumID], options: nil).firstObject else {
                    return 0
                }
                return PHAsset.fetchAssets(in: col, options: nil).count
            }.value

            self.loadAllAlbums(force: true)
            self.isStagingForSharedAlbum = false
            self.uploadProgress = nil
            self.sharedAlbumMissingSummary = SharedAlbumMissingSummary(
                sharedAlbumID: sharedAlbumID,
                sharedAlbumTitle: sharedAlbumTitle,
                stagingAlbumName: stagingName,
                missingItems: diff.missingItems,
                alreadyInSharedCount: diff.alreadyInSharedCount,
                totalShareableLocalCount: diff.totalShareableLocalCount,
                cleanedFromStagingCount: cleanedCount
            )
            self.lastSharedAlbumStagingReport = SharedAlbumStagingOutcome(
                sharedAlbumTitle: sharedAlbumTitle,
                stagingAlbumName: stagingName,
                stagedCount: addedToStagingCount,
                totalInStagingAlbum: finalTotalInStaging,
                uploadedNewCount: uploadedNewCount,
                cleanedAlreadySharedCount: cleanedCount,
                wasCancelled: wasCancelled,
                errors: errors
            )

            if openPhotosWhenDone && !wasCancelled && finalTotalInStaging > 0 {
                self.openApplePhotosApp()
            }
        }
    }

    private struct SharedAssetSignature: Sendable {
        let mediaKind: MediaKind
        let date: Date
        let aspect: Double
        let duration: Double
    }

    private struct SharedAlbumDiffPayload: Sendable {
        let stagingAlbumName: String
        let missingItems: [LibraryMediaItem]
        let alreadyInSharedCount: Int
        let totalShareableLocalCount: Int
        let sharedIDs: Set<String>
        let sharedBuckets: [Int64: [SharedAssetSignature]]
    }

    private nonisolated static func computeSharedAlbumDiffSync(
        localItems: [LibraryMediaItem],
        rawMode: ApplePhotosRawMode,
        linkedAssetIDByPath: [String: String],
        sharedAlbumID: String,
        sharedAlbumTitle: String
    ) -> SharedAlbumDiffPayload? {
        guard let sharedCollection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [sharedAlbumID], options: nil).firstObject else {
            return nil
        }

        let sharedFetch = PHAsset.fetchAssets(in: sharedCollection, options: nil)
        var sharedAssets: [PHAsset] = []
        sharedAssets.reserveCapacity(sharedFetch.count)
        sharedFetch.enumerateObjects { asset, _, _ in
            if asset.mediaType == .image || asset.mediaType == .video {
                sharedAssets.append(asset)
            }
        }

        let highResBySharedID = batchResolveHigherResolutionLibraryMatches(for: sharedAssets)

        var sharedIDs = Set<String>()
        sharedIDs.reserveCapacity(sharedAssets.count * 2)
        var sharedBuckets: [Int64: [SharedAssetSignature]] = [:]
        sharedBuckets.reserveCapacity(sharedAssets.count)

        for asset in sharedAssets {
            sharedIDs.insert(asset.localIdentifier)
            if let highRes = highResBySharedID[asset.localIdentifier] {
                sharedIDs.insert(highRes.localIdentifier)
            }
            if let dt = asset.creationDate {
                let bucket = Int64(floor(dt.timeIntervalSince1970 / 3.0))
                let kind: MediaKind = asset.mediaType == .video ? .video : .photo
                let aspect = asset.pixelHeight > 0 ? Double(asset.pixelWidth) / Double(asset.pixelHeight) : 0
                sharedBuckets[bucket, default: []].append(
                    SharedAssetSignature(mediaKind: kind, date: dt, aspect: aspect, duration: asset.duration)
                )
            }
        }

        // Filter out duplicate RAW files alongside paired JPEGs (and skip RAWs when rawMode == .skipRaw)
        var nonRawPhotoKeys = Set<String>()
        for item in localItems where item.mediaKind == .photo && !item.isRaw {
            let stem = (item.filename as NSString).deletingPathExtension.lowercased()
            nonRawPhotoKeys.insert("\(item.dayKey)|\(stem)")
        }

        var shareableLocals: [LibraryMediaItem] = []
        shareableLocals.reserveCapacity(localItems.count)
        for item in localItems {
            if item.mediaKind == .photo && item.isRaw {
                if rawMode == .skipRaw { continue }
                let stem = (item.filename as NSString).deletingPathExtension.lowercased()
                if nonRawPhotoKeys.contains("\(item.dayKey)|\(stem)") { continue }
            }
            shareableLocals.append(item)
        }

        var missing: [LibraryMediaItem] = []
        var alreadyInShared = 0

        for item in shareableLocals {
            if let linkedID = linkedAssetIDByPath[item.relativePath], sharedIDs.contains(linkedID) {
                alreadyInShared += 1
                continue
            }

            let centerBucket = Int64(floor(item.captureDate.timeIntervalSince1970 / 3.0))
            let itemAspect: Double = {
                if let w = item.exif.width, let h = item.exif.height, w > 0, h > 0 {
                    return Double(w) / Double(h)
                }
                return 0
            }()
            let itemDuration = item.exif.duration ?? 0

            var matched = false
            for offset in -1...1 {
                guard let candidates = sharedBuckets[centerBucket + Int64(offset)] else { continue }
                for sig in candidates {
                    guard sig.mediaKind == item.mediaKind else { continue }
                    guard abs(sig.date.timeIntervalSince(item.captureDate)) <= 4.0 else { continue }
                    if item.mediaKind == .video {
                        if sig.duration > 0 && itemDuration > 0 && abs(sig.duration - itemDuration) > 1.8 {
                            continue
                        }
                    } else if sig.aspect > 0 && itemAspect > 0 {
                        // Allow rotated or minor crop variance
                        let directDiff = abs(sig.aspect - itemAspect)
                        let invertedDiff = abs(sig.aspect - (1.0 / itemAspect))
                        if min(directDiff, invertedDiff) > 0.14 {
                            continue
                        }
                    }
                    matched = true
                    break
                }
                if matched { break }
            }

            if matched {
                alreadyInShared += 1
            } else {
                missing.append(item)
            }
        }

        return SharedAlbumDiffPayload(
            stagingAlbumName: stagingAlbumName(forSharedAlbumTitle: sharedAlbumTitle),
            missingItems: missing,
            alreadyInSharedCount: alreadyInShared,
            totalShareableLocalCount: shareableLocals.count,
            sharedIDs: sharedIDs,
            sharedBuckets: sharedBuckets
        )
    }

    private nonisolated static func cleanupAlreadySharedInStagingAlbum(
        stagingAlbumName: String,
        sharedIDs: Set<String>,
        sharedBuckets: [Int64: [SharedAssetSignature]]
    ) async -> Int {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", stagingAlbumName)
        guard let stagingCol = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject else {
            return 0
        }

        let stagedFetch = PHAsset.fetchAssets(in: stagingCol, options: nil)
        guard stagedFetch.count > 0 else { return 0 }

        var toRemoveFromAlbum: [PHAsset] = []
        stagedFetch.enumerateObjects { asset, _, _ in
            if sharedIDs.contains(asset.localIdentifier) {
                toRemoveFromAlbum.append(asset)
                return
            }
            guard let dt = asset.creationDate else { return }
            let kind: MediaKind = asset.mediaType == .video ? .video : .photo
            let aspect = asset.pixelHeight > 0 ? Double(asset.pixelWidth) / Double(asset.pixelHeight) : 0
            let centerBucket = Int64(floor(dt.timeIntervalSince1970 / 3.0))

            for offset in -1...1 {
                guard let candidates = sharedBuckets[centerBucket + Int64(offset)] else { continue }
                let hit = candidates.contains { sig in
                    guard sig.mediaKind == kind, abs(sig.date.timeIntervalSince(dt)) <= 4.0 else { return false }
                    if kind == .video {
                        return sig.duration <= 0 || asset.duration <= 0 || abs(sig.duration - asset.duration) <= 1.8
                    }
                    if sig.aspect > 0 && aspect > 0 {
                        return min(abs(sig.aspect - aspect), abs(sig.aspect - (1.0 / aspect))) <= 0.14
                    }
                    return true
                }
                if hit {
                    toRemoveFromAlbum.append(asset)
                    return
                }
            }
        }

        guard !toRemoveFromAlbum.isEmpty else { return 0 }
        let removeIDs = toRemoveFromAlbum.map(\.localIdentifier)
        let stagingID = stagingCol.localIdentifier
        do {
            try await PHPhotoLibrary.shared().performChanges {
                guard let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [stagingID], options: nil).firstObject,
                      let req = PHAssetCollectionChangeRequest(for: col)
                else { return }
                let targets = PHAsset.fetchAssets(withLocalIdentifiers: removeIDs, options: nil)
                if targets.count > 0 {
                    req.removeAssets(targets)
                }
            }
            return removeIDs.count
        } catch {
            return 0
        }
    }

    private nonisolated static func indexPersonalMatchesForStagingSync(
        missingItems: [LibraryMediaItem],
        linkedAssetIDByPath: [String: String],
        stagingAlbumID: String
    ) -> (existingStagedIDs: Set<String>, personalMatchIDByRelPath: [String: String]) {
        var existingStagedIDs = Set<String>()
        if let stagingCol = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [stagingAlbumID], options: nil).firstObject {
            let res = PHAsset.fetchAssets(in: stagingCol, options: nil)
            res.enumerateObjects { asset, _, _ in
                existingStagedIDs.insert(asset.localIdentifier)
            }
        }

        var matchedByRelPath: [String: String] = [:]
        guard !missingItems.isEmpty else { return (existingStagedIDs, matchedByRelPath) }

        // 1. Direct stored ID lookup first
        let storedIDs = missingItems.compactMap { linkedAssetIDByPath[$0.relativePath] }
        var validDirectIDs = Set<String>()
        if !storedIDs.isEmpty {
            let directRes = PHAsset.fetchAssets(withLocalIdentifiers: storedIDs, options: nil)
            directRes.enumerateObjects { asset, _, _ in
                if asset.canPerform(.properties) {
                    validDirectIDs.insert(asset.localIdentifier)
                }
            }
        }

        var unmatched: [LibraryMediaItem] = []
        for item in missingItems {
            if let linked = linkedAssetIDByPath[item.relativePath], validDirectIDs.contains(linked) {
                matchedByRelPath[item.relativePath] = linked
            } else {
                unmatched.append(item)
            }
        }

        guard !unmatched.isEmpty else { return (existingStagedIDs, matchedByRelPath) }

        // 2. Single date-bounded batch query across the user's personal Photos library
        let dates = unmatched.map(\.captureDate)
        let minDate = (dates.min() ?? Date()).addingTimeInterval(-5.0)
        let maxDate = (dates.max() ?? Date()).addingTimeInterval(5.0)

        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate <= %@",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue,
            minDate as NSDate,
            maxDate as NSDate
        )
        let libraryFetch = PHAsset.fetchAssets(with: options)
        var buckets: [Int64: [PHAsset]] = [:]
        libraryFetch.enumerateObjects { asset, _, _ in
            guard asset.canPerform(.properties), let dt = asset.creationDate else { return }
            let bucket = Int64(floor(dt.timeIntervalSince1970 / 3.0))
            buckets[bucket, default: []].append(asset)
        }

        for item in unmatched {
            let targetType: PHAssetMediaType = item.mediaKind == .video ? .video : .image
            let centerBucket = Int64(floor(item.captureDate.timeIntervalSince1970 / 3.0))
            let itemDuration = item.exif.duration ?? 0
            let stem = (item.filename as NSString).deletingPathExtension.lowercased()

            var candidates: [PHAsset] = []
            for offset in -1...1 {
                guard let list = buckets[centerBucket + Int64(offset)] else { continue }
                for cand in list where cand.mediaType == targetType {
                    guard let dt = cand.creationDate, abs(dt.timeIntervalSince(item.captureDate)) <= 3.5 else { continue }
                    if item.mediaKind == .video && itemDuration > 0 && cand.duration > 0 && abs(cand.duration - itemDuration) > 1.8 {
                        continue
                    }
                    candidates.append(cand)
                }
            }

            guard !candidates.isEmpty else { continue }
            if candidates.count == 1 {
                matchedByRelPath[item.relativePath] = candidates[0].localIdentifier
            } else if let nameHit = candidates.first(where: {
                (cachedOriginalFilename(for: $0) as NSString).deletingPathExtension.lowercased() == stem
            }) {
                matchedByRelPath[item.relativePath] = nameHit.localIdentifier
            } else if let closest = candidates.min(by: {
                abs(($0.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
                    < abs(($1.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
            }) {
                matchedByRelPath[item.relativePath] = closest.localIdentifier
            }
        }

        return (existingStagedIDs, matchedByRelPath)
    }

    // MARK: - Upload Local Files TO Apple Photos

    func startLibraryUpload(
        items: [LibraryMediaItem],
        tripStore: TripStore
    ) {
        guard !isBusy else { return }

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
                captureDate: $0.captureDate,
                isFavorite: tripStore.isFavorite(relativePath: $0.relativePath)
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
            self.refreshPendingPullCount(tripStore: tripStore)
        }
    }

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
                loadAllAlbums()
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
                    direction: .uploadToPhotos,
                    currentFilename: asset.displayFilename,
                    completedCount: index,
                    totalCount: total
                )
            )

            do {
                let createdAssetID = try await performSingleAssetImport(asset, albumLocalIdentifier: targetAlbumIdentifier)
                importedAssets += 1
                syncedPaths.append(contentsOf: asset.coveredRelativePaths)
                tripStore.recordApplePhotosSynced(
                    relativePaths: asset.coveredRelativePaths,
                    uploadedAssetIDs: createdAssetID.map { [$0] } ?? []
                )
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch {
                errors.append("Apple Fotos (\(asset.displayFilename)): \(error.localizedDescription)")
            }

            onProgress(
                ApplePhotosSyncProgress(
                    direction: .uploadToPhotos,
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

    // MARK: - Pull FROM Apple Photos (Shared Albums, Regular Albums, or Date Range) -> Local Trip Folder

    func refreshPendingPullCount(tripStore: TripStore) {
        guard isAuthorized, tripStore.targetFolderURL != nil else {
            pendingCountTask?.cancel()
            if pendingPullCount != 0 { pendingPullCount = 0 }
            return
        }
        let config = tripStore.applePhotosPullConfig
        guard config.isConfigured, config.storageMode == .downloadLocal else {
            pendingCountTask?.cancel()
            if pendingPullCount != 0 { pendingPullCount = 0 }
            return
        }

        let knownIDs = tripStore.knownApplePhotosAssetIDSnapshot
        pendingCountTask?.cancel()
        pendingCountTask = Task.detached(priority: .utility) { [weak self] in
            let assets = Self.fetchMatchingPullAssetsSync(config: config)
            guard !Task.isCancelled else { return }
            var pending = 0
            for asset in assets {
                if !knownIDs.contains(asset.localIdentifier) {
                    pending += 1
                }
            }
            let count = pending
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.pendingPullCount != count {
                    self.pendingPullCount = count
                }
            }
        }
    }

    func startPullFromApplePhotos(tripStore: TripStore, silent: Bool = false) {
        guard !isBusy else { return }
        guard let targetFolderURL = tripStore.targetFolderURL else { return }
        let config = tripStore.applePhotosPullConfig
        guard config.isConfigured else { return }

        if silent {
            if let pausedUntil = autoSyncPausedUntil, Date() < pausedUntil {
                return
            }
            if let lastFinished = lastPullFinishedAt,
               Date().timeIntervalSince(lastFinished) < Self.autoSyncCooldownSeconds
            {
                return
            }
        } else {
            // Manual sync explicitly retries previously failed assets and lifts any cancel pause
            failedPullAssetIDsThisSession.removeAll()
            autoSyncPausedUntil = nil
        }

        isPulling = true
        cancelRequested = false

        pullTask = Task { [weak self] in
            guard let self else { return }

            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.isPulling = false
                if !silent {
                    self.lastPullReport = ApplePhotosPullOutcome(
                        downloadedCount: 0,
                        wasCancelled: false,
                        errors: ["Kein Zugriff auf Apple Fotos. Bitte erlaube den Zugriff unter Systemeinstellungen → Datenschutz & Sicherheit → Fotos."]
                    )
                }
                return
            }

            let allMatching = self.fetchMatchingPullAssets(config: config)
            let newAssets = allMatching.filter { asset in
                if tripStore.isKnownApplePhotosAsset(localIdentifier: asset.localIdentifier) {
                    return false
                }
                if silent && self.failedPullAssetIDsThisSession.contains(asset.localIdentifier) {
                    return false
                }
                return true
            }

            guard !newAssets.isEmpty else {
                self.isPulling = false
                self.uploadProgress = nil
                self.pendingPullCount = 0
                self.lastPullFinishedAt = Date()
                if !silent {
                    self.lastPullReport = ApplePhotosPullOutcome(
                        downloadedCount: 0,
                        wasCancelled: false,
                        errors: []
                    )
                }
                return
            }

            var downloaded = 0
            var alreadyOnDiskMatched = 0
            var errors: [String] = []
            var wasCancelled = false
            let total = newAssets.count

            for (index, asset) in newAssets.enumerated() {
                if self.cancelRequested || Task.isCancelled {
                    wasCancelled = true
                    break
                }

                let bestAsset = config.sourceAlbumIsShared
                    ? (self.findHigherResolutionLibraryMatch(for: asset) ?? asset)
                    : asset
                let preferredResource = Self.selectPrimaryResource(for: bestAsset)
                let fallbackFilename = preferredResource?.originalFilename ?? ""
                let displayName = fallbackFilename.isEmpty ? "IMG_\(index + 1).JPG" : fallbackFilename

                // Prevent duplicate re-downloads if iCloud Shared Album rotated the asset localIdentifier
                // while an identical file already exists in the matching YYYY-MM-DD day folder.
                if let captureDate = bestAsset.creationDate ?? asset.creationDate,
                   !fallbackFilename.isEmpty,
                   let existingMatch = Self.findExistingLocalFile(
                       in: targetFolderURL,
                       captureDate: captureDate,
                       originalFilename: fallbackFilename
                   )
                {
                    let coord = bestAsset.location?.coordinate ?? asset.location?.coordinate
                    let lat: Double? = (coord.map { abs($0.latitude) > 0.0001 || abs($0.longitude) > 0.0001 } == true) ? coord?.latitude : nil
                    let lon: Double? = (lat != nil) ? coord?.longitude : nil
                    let importKey = ImportKeyBuilder.makeKey(
                        filename: existingMatch.filename,
                        fileSize: existingMatch.fileSize,
                        captureDate: captureDate
                    )
                    let isFavFromPhotos = bestAsset.isFavorite || asset.isFavorite
                    tripStore.recordApplePhotosPulled(
                        assetID: asset.localIdentifier,
                        relativePath: existingMatch.relativePath,
                        importKey: importKey,
                        latitude: lat,
                        longitude: lon,
                        linkedLibraryAssetID: bestAsset.canPerform(.properties) ? bestAsset.localIdentifier : nil,
                        isFavoriteFromPhotos: isFavFromPhotos
                    )
                    alreadyOnDiskMatched += 1
                    continue
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .pullFromPhotos,
                    currentFilename: displayName,
                    completedCount: index,
                    totalCount: total
                )

                do {
                    let result = try await Self.exportAssetFullResolutionToTripFolder(
                        asset: bestAsset,
                        fallbackResource: preferredResource,
                        assetCreationDate: bestAsset.creationDate ?? asset.creationDate,
                        targetFolderURL: targetFolderURL
                    )
                    let coord = bestAsset.location?.coordinate ?? asset.location?.coordinate
                    let lat: Double? = (coord.map { abs($0.latitude) > 0.0001 || abs($0.longitude) > 0.0001 } == true) ? coord?.latitude : nil
                    let lon: Double? = (lat != nil) ? coord?.longitude : nil
                    let isFavFromPhotos = bestAsset.isFavorite || asset.isFavorite
                    tripStore.recordApplePhotosPulled(
                        assetID: asset.localIdentifier,
                        relativePath: result.relativePath,
                        importKey: result.importKey,
                        latitude: lat,
                        longitude: lon,
                        linkedLibraryAssetID: bestAsset.canPerform(.properties) ? bestAsset.localIdentifier : nil,
                        isFavoriteFromPhotos: isFavFromPhotos
                    )
                    self.failedPullAssetIDsThisSession.remove(asset.localIdentifier)
                    downloaded += 1
                } catch is CancellationError {
                    wasCancelled = true
                    break
                } catch {
                    self.failedPullAssetIDsThisSession.insert(asset.localIdentifier)
                    errors.append("\(displayName): \(error.localizedDescription)")
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .pullFromPhotos,
                    currentFilename: displayName,
                    completedCount: index + 1,
                    totalCount: total
                )
            }

            self.isPulling = false
            self.uploadProgress = nil
            self.lastPullFinishedAt = Date()
            self.refreshPendingPullCount(tripStore: tripStore)

            if downloaded > 0 {
                tripStore.scanLibrary()
            }

            let outcome = ApplePhotosPullOutcome(
                downloadedCount: downloaded,
                wasCancelled: wasCancelled,
                errors: errors
            )

            if !silent {
                self.lastPullReport = outcome
            } else if downloaded > 0 {
                self.onSilentPullCompleted?(outcome)
            } else if alreadyOnDiskMatched > 0 {
                // Reconciled rotated iCloud IDs silently with zero user disturbance
            }
        }
    }

    /// Counts previously imported local photos that look like tiny Shared-Album thumbnails (`<= 640px`).
    func lowResolutionPhotos(in tripStore: TripStore) -> [LibraryMediaItem] {
        tripStore.localLibraryItems.filter { item in
            guard item.mediaKind == .photo, !item.isRaw else { return false }
            let maxDim = max(item.exif.width ?? 0, item.exif.height ?? 0)
            return maxDim > 0 && maxDim <= 640
        }
    }

    /// Re-downloads any tiny `<= 640px` Apple-Photos-pulled images at full iCloud resolution and replaces them in-place.
    func repairLowResolutionPhotos(tripStore: TripStore) {
        guard !isBusy else { return }
        let config = tripStore.applePhotosPullConfig
        guard config.isConfigured else { return }

        let candidates = lowResolutionPhotos(in: tripStore)
        guard !candidates.isEmpty else { return }

        isPulling = true
        cancelRequested = false

        pullTask = Task { [weak self] in
            guard let self else { return }
            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.isPulling = false
                return
            }

            let sourceAssets = self.fetchMatchingPullAssets(config: config).filter { $0.mediaType == .image }
            // Index assets by original filename stem (lowercased) & creation date
            var assetsByName: [String: [PHAsset]] = [:]
            for asset in sourceAssets {
                for res in PHAssetResource.assetResources(for: asset) {
                    let key = (res.originalFilename as NSString).deletingPathExtension.lowercased()
                    if !key.isEmpty {
                        assetsByName[key, default: []].append(asset)
                    }
                }
            }

            var upgraded = 0
            var errors: [String] = []
            var wasCancelled = false
            let total = candidates.count

            for (index, item) in candidates.enumerated() {
                if self.cancelRequested || Task.isCancelled {
                    wasCancelled = true
                    break
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .pullFromPhotos,
                    currentFilename: "Full-Res: \(item.filename)",
                    completedCount: index,
                    totalCount: total
                )

                let stem = (item.filename as NSString).deletingPathExtension.lowercased()
                let baseStem = stem.replacingOccurrences(of: #"_\d+$"#, with: "", options: .regularExpression)
                let matchedAsset: PHAsset? = {
                    if let byName = assetsByName[stem] ?? assetsByName[baseStem], !byName.isEmpty {
                        return byName.min { a, b in
                            let da = abs((a.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
                            let db = abs((b.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
                            return da < db
                        }
                    }
                    return sourceAssets.first { asset in
                        guard let dt = asset.creationDate else { return false }
                        return abs(dt.timeIntervalSince(item.captureDate)) <= 3.0
                    }
                }()

                guard let matchedAsset else { continue }
                let bestAsset = config.sourceAlbumIsShared
                    ? (self.findHigherResolutionLibraryMatch(for: matchedAsset) ?? matchedAsset)
                    : matchedAsset

                do {
                    let currentMaxDim = max(item.exif.width ?? 0, item.exif.height ?? 0)
                    let replaced = try await Self.replaceLowResPhotoInPlace(
                        at: item.url,
                        currentMaxDim: currentMaxDim,
                        from: bestAsset,
                        preserveDate: item.captureDate
                    )
                    if replaced {
                        upgraded += 1
                    }
                } catch is CancellationError {
                    wasCancelled = true
                    break
                } catch {
                    errors.append("\(item.filename): \(error.localizedDescription)")
                }

                self.uploadProgress = ApplePhotosSyncProgress(
                    direction: .pullFromPhotos,
                    currentFilename: "Full-Res: \(item.filename)",
                    completedCount: index + 1,
                    totalCount: total
                )
            }

            self.isPulling = false
            self.uploadProgress = nil
            if upgraded > 0 {
                ThumbnailService.shared.clearMemoryCaches()
                tripStore.scanLibrary()
            }
            self.lastPullReport = ApplePhotosPullOutcome(
                downloadedCount: upgraded,
                wasCancelled: wasCancelled,
                errors: errors
            )
        }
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

    // MARK: - Two-Way Favorites Sync (PHAsset.isFavorite)

    /// Live push: updates `PHAsset.isFavorite` in the user's personal Apple Photos library
    /// whenever the user toggles favorites in MemoryBox.
    func syncFavoriteChangeToApplePhotos(
        relativePaths: [String],
        isFavorite: Bool,
        tripStore: TripStore
    ) {
        guard isAuthorized, tripStore.syncFavoritesWithApplePhotos, !relativePaths.isEmpty else { return }

        let itemsByPath = Dictionary(uniqueKeysWithValues: tripStore.libraryItems.map { ($0.relativePath, $0) })
        let targets: [(item: LibraryMediaItem, storedAssetID: String?)] = relativePaths.compactMap { path in
            guard let item = itemsByPath[path] else { return nil }
            return (item, tripStore.itemMetadata(for: path).applePhotosAssetID)
        }
        guard !targets.isEmpty else { return }

        Task { [weak self] in
            guard let self else { return }
            var assetsToUpdate: [PHAsset] = []
            var newlyLinked: [(path: String, assetID: String)] = []

            for target in targets {
                if let asset = self.resolveModifiableLibraryAsset(for: target.item, storedAssetID: target.storedAssetID) {
                    if asset.isFavorite != isFavorite {
                        assetsToUpdate.append(asset)
                    }
                    if target.storedAssetID != asset.localIdentifier {
                        newlyLinked.append((target.item.relativePath, asset.localIdentifier))
                    }
                }
            }

            for link in newlyLinked {
                tripStore.setApplePhotosAssetID(link.assetID, for: link.path)
            }

            guard !assetsToUpdate.isEmpty else { return }
            let snapshot = assetsToUpdate
            try? await PHPhotoLibrary.shared().performChanges {
                for asset in snapshot {
                    let req = PHAssetChangeRequest(for: asset)
                    req.isFavorite = isFavorite
                }
            }
        }
    }

    /// Full 1-click two-way favorites sync across the entire active trip and the user's Apple Photos library.
    func syncAllFavoritesTwoWay(tripStore: TripStore) {
        guard !isSyncingFavorites else { return }
        let libraryItems = tripStore.libraryItems
        guard !libraryItems.isEmpty else {
            onFavoritesSyncCompleted?(
                ApplePhotosFavoritesSyncOutcome(
                    importedFromPhotos: 0,
                    exportedToPhotos: 0,
                    matchedCount: 0,
                    errorMessage: nil
                )
            )
            return
        }

        isSyncingFavorites = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isSyncingFavorites = false }

            let authorized = await self.requestAccessIfNeeded()
            guard authorized else {
                self.onFavoritesSyncCompleted?(
                    ApplePhotosFavoritesSyncOutcome(
                        importedFromPhotos: 0,
                        exportedToPhotos: 0,
                        matchedCount: 0,
                        errorMessage: "Kein Zugriff auf Apple Fotos."
                    )
                )
                return
            }

            // Build one fast date-bounded fetch of all modifiable assets in the user's personal Apple Photos library
            let dates = libraryItems.map(\.captureDate)
            let minDate = (dates.min() ?? Date()).addingTimeInterval(-86_400)
            let maxDate = (dates.max() ?? Date()).addingTimeInterval(86_400)

            let options = PHFetchOptions()
            options.predicate = NSPredicate(
                format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate <= %@",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue,
                minDate as NSDate,
                maxDate as NSDate
            )
            let fetchResult = PHAsset.fetchAssets(with: options)

            var assetsByID: [String: PHAsset] = [:]
            var assetsByDay: [String: [PHAsset]] = [:]
            fetchResult.enumerateObjects { asset, _, _ in
                guard asset.canPerform(.properties) else { return }
                assetsByID[asset.localIdentifier] = asset
                if let created = asset.creationDate {
                    let dayKey = DateFormatters.dayKey(from: created)
                    assetsByDay[dayKey, default: []].append(asset)
                }
            }

            // Also directly fetch any stored IDs outside the current date window (e.g. after date corrections)
            let storedIDs = libraryItems.compactMap { tripStore.itemMetadata(for: $0.relativePath).applePhotosAssetID }
                .filter { !$0.isEmpty && assetsByID[$0] == nil }
            if !storedIDs.isEmpty {
                let byID = PHAsset.fetchAssets(withLocalIdentifiers: storedIDs, options: nil)
                byID.enumerateObjects { asset, _, _ in
                    if asset.canPerform(.properties) {
                        assetsByID[asset.localIdentifier] = asset
                    }
                }
            }

            var importedFromPhotos = 0
            var assetsToFavoriteInPhotos: [PHAsset] = []
            var matchedCount = 0

            for item in libraryItems {
                let meta = tripStore.itemMetadata(for: item.relativePath)
                let matchedAsset: PHAsset? = {
                    if let savedID = meta.applePhotosAssetID, let direct = assetsByID[savedID] {
                        return direct
                    }
                    let targetMediaType: PHAssetMediaType = item.mediaKind == .video ? .video : .image
                    let candidates = (assetsByDay[item.dayKey] ?? []).filter { candidate in
                        guard candidate.mediaType == targetMediaType,
                              let dt = candidate.creationDate
                        else { return false }
                        return abs(dt.timeIntervalSince(item.captureDate)) <= 3.0
                    }
                    guard !candidates.isEmpty else { return nil }
                    if candidates.count == 1 { return candidates[0] }
                    let stem = (item.filename as NSString).deletingPathExtension.lowercased()
                    if let stemMatch = candidates.first(where: { cand in
                        PHAssetResource.assetResources(for: cand).contains {
                            ($0.originalFilename as NSString).deletingPathExtension.lowercased() == stem
                        }
                    }) {
                        return stemMatch
                    }
                    return candidates.min { a, b in
                        let da = abs((a.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
                        let db = abs((b.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
                        return da < db
                    }
                }()

                guard let matchedAsset else { continue }
                matchedCount += 1

                if meta.applePhotosAssetID != matchedAsset.localIdentifier {
                    tripStore.setApplePhotosAssetID(matchedAsset.localIdentifier, for: item.relativePath)
                }

                if matchedAsset.isFavorite && !meta.isFavorite {
                    tripStore.applyImportedFavoriteFromApplePhotos(for: item.relativePath)
                    importedFromPhotos += 1
                } else if meta.isFavorite && !matchedAsset.isFavorite {
                    assetsToFavoriteInPhotos.append(matchedAsset)
                }
            }

            var exportError: String?
            var exportedCount = 0
            if !assetsToFavoriteInPhotos.isEmpty {
                let batch = assetsToFavoriteInPhotos
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        for asset in batch {
                            let req = PHAssetChangeRequest(for: asset)
                            req.isFavorite = true
                        }
                    }
                    exportedCount = batch.count
                } catch {
                    exportError = error.localizedDescription
                }
            }

            self.onFavoritesSyncCompleted?(
                ApplePhotosFavoritesSyncOutcome(
                    importedFromPhotos: importedFromPhotos,
                    exportedToPhotos: exportedCount,
                    matchedCount: matchedCount,
                    errorMessage: exportError
                )
            )
        }
    }

    private func resolveModifiableLibraryAsset(for item: LibraryMediaItem, storedAssetID: String?) -> PHAsset? {
        if let storedAssetID, !storedAssetID.isEmpty,
           let direct = PHAsset.fetchAssets(withLocalIdentifiers: [storedAssetID], options: nil).firstObject,
           direct.canPerform(.properties)
        {
            return direct
        }

        let targetMediaType: PHAssetMediaType = item.mediaKind == .video ? .video : .image
        let start = item.captureDate.addingTimeInterval(-3.0)
        let end = item.captureDate.addingTimeInterval(3.0)
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "mediaType == %d AND creationDate >= %@ AND creationDate <= %@",
            targetMediaType.rawValue,
            start as NSDate,
            end as NSDate
        )
        let matches = PHAsset.fetchAssets(with: options)
        var candidates: [PHAsset] = []
        matches.enumerateObjects { asset, _, _ in
            if asset.canPerform(.properties) {
                candidates.append(asset)
            }
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }

        let stem = (item.filename as NSString).deletingPathExtension.lowercased()
        if let stemMatch = candidates.first(where: { cand in
            PHAssetResource.assetResources(for: cand).contains {
                ($0.originalFilename as NSString).deletingPathExtension.lowercased() == stem
            }
        }) {
            return stemMatch
        }
        return candidates.min { a, b in
            let da = abs((a.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
            let db = abs((b.creationDate ?? .distantPast).timeIntervalSince(item.captureDate))
            return da < db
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

    // MARK: - Private PhotoKit Helpers

    private func registerObserverIfPossible() {
        guard isAuthorized, !isObservingLibrary else { return }
        isObservingLibrary = true
        PHPhotoLibrary.shared().register(self)
    }

    private func handlePhotoLibraryDidChange() {
        // Ignore PhotoKit notifications triggered by our own iCloud downloads or uploads
        guard !isBusy else { return }

        changeDebounceTask?.cancel()
        changeDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5.0))
            guard !Task.isCancelled, let self, !self.isBusy else { return }
            self.loadAllAlbums(force: false)
            guard let tripStore = self.observedTripStore else { return }

            let config = tripStore.applePhotosPullConfig
            if tripStore.hasAnyCloudStreamSource {
                // Fingerprint-guarded background check: completely ignores iCloud thumbnail cache churn
                self.refreshCloudStreamItems(tripStore: tripStore, force: false)
            }
            if config.isConfigured && config.storageMode == .streamDirect {
                return
            }

            self.refreshPendingPullCount(tripStore: tripStore)

            guard config.autoSyncEnabled,
                  config.isConfigured
            else { return }

            if let pausedUntil = self.autoSyncPausedUntil, Date() < pausedUntil {
                return
            }
            if let lastFinished = self.lastPullFinishedAt,
               Date().timeIntervalSince(lastFinished) < Self.autoSyncCooldownSeconds
            {
                return
            }

            let knownIDs = tripStore.knownApplePhotosAssetIDSnapshot
            let failedIDs = self.failedPullAssetIDsThisSession
            let actionableCount = await Task.detached(priority: .utility) {
                Self.fetchMatchingPullAssetsSync(config: config).filter { asset in
                    !knownIDs.contains(asset.localIdentifier) && !failedIDs.contains(asset.localIdentifier)
                }.count
            }.value

            guard !Task.isCancelled, !self.isBusy else { return }
            if actionableCount > 0 {
                self.startPullFromApplePhotos(tripStore: tripStore, silent: true)
            }
        }
    }

    private nonisolated static func findExistingLocalFile(
        in targetFolderURL: URL,
        captureDate: Date,
        originalFilename: String
    ) -> (relativePath: String, filename: String, fileSize: Int64)? {
        let dayFolderName = DateFormatters.dayKey(from: captureDate)
        let dayDir = targetFolderURL.appendingPathComponent(dayFolderName, isDirectory: true)
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: dayDir.path) else { return nil }

        let targetLower = originalFilename.lowercased()
        let targetStem = (originalFilename as NSString).deletingPathExtension.lowercased()

        // Match exact filename first, or same stem (e.g. IMG_0511.HEIC vs IMG_0511.JPG) in the same day folder
        let matchedName = entries.first { $0.lowercased() == targetLower }
            ?? entries.first { ($0 as NSString).deletingPathExtension.lowercased() == targetStem }

        guard let matchedName else { return nil }
        let fullURL = dayDir.appendingPathComponent(matchedName)
        guard let attrs = try? fm.attributesOfItem(atPath: fullURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size >= 10_000
        else { return nil }

        return ("\(dayFolderName)/\(matchedName)", matchedName, size)
    }

    private func fetchMatchingPullAssets(config: ApplePhotosPullConfig) -> [PHAsset] {
        Self.fetchMatchingPullAssetsSync(config: config)
    }

    private nonisolated static func fetchMatchingPullAssetsSync(config: ApplePhotosPullConfig) -> [PHAsset] {
        switch config.mode {
        case .disabled:
            return []

        case .album:
            guard let collection = resolvePullAlbumCollectionSync(config: config) else { return [] }
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
            let result = PHAsset.fetchAssets(in: collection, options: options)
            var assets: [PHAsset] = []
            assets.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                if asset.mediaType == .image || asset.mediaType == .video {
                    assets.append(asset)
                }
            }
            return assets

        case .dateRange:
            guard let start = config.startDate, let end = config.endDate else { return [] }
            let cal = Calendar.current
            let rangeStart = cal.startOfDay(for: min(start, end))
            let endStart = cal.startOfDay(for: max(start, end))
            let rangeEnd = cal.date(byAdding: DateComponents(day: 1, second: -1), to: endStart) ?? max(start, end)

            let options = PHFetchOptions()
            options.predicate = NSPredicate(
                format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate <= %@",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue,
                rangeStart as NSDate,
                rangeEnd as NSDate
            )
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

            let result = PHAsset.fetchAssets(with: options)
            var assets: [PHAsset] = []
            assets.reserveCapacity(result.count)
            result.enumerateObjects { asset, _, _ in
                assets.append(asset)
            }
            return assets
        }
    }

    private nonisolated static func resolvePullAlbumCollectionSync(config: ApplePhotosPullConfig) -> PHAssetCollection? {
        if let id = config.sourceAlbumIdentifier, !id.isEmpty {
            if let byID = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
                return byID
            }
        }
        if let title = config.sourceAlbumTitle, !title.isEmpty {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "localizedTitle == %@", title)
            let primarySubtype: PHAssetCollectionSubtype = config.sourceAlbumIsShared ? .albumCloudShared : .albumRegular
            if let match = PHAssetCollection.fetchAssetCollections(with: .album, subtype: primarySubtype, options: options).firstObject {
                return match
            }
            let fallbackSubtype: PHAssetCollectionSubtype = config.sourceAlbumIsShared ? .albumRegular : .albumCloudShared
            return PHAssetCollection.fetchAssetCollections(with: .album, subtype: fallbackSubtype, options: options).firstObject
        }
        return nil
    }

    /// When pulling from a downscaled Shared Album, checks if the user's own main Photos library holds the full-resolution original.
    private func findHigherResolutionLibraryMatch(for sharedAsset: PHAsset) -> PHAsset? {
        guard let date = sharedAsset.creationDate else { return nil }
        let start = date.addingTimeInterval(-2.5)
        let end = date.addingTimeInterval(2.5)
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "mediaType == %d AND creationDate >= %@ AND creationDate <= %@",
            sharedAsset.mediaType.rawValue,
            start as NSDate,
            end as NSDate
        )
        let matches = PHAsset.fetchAssets(with: options)
        guard matches.count > 0 else { return nil }

        let sharedArea = sharedAsset.pixelWidth * sharedAsset.pixelHeight
        let sharedAspect = sharedAsset.pixelHeight > 0
            ? Double(sharedAsset.pixelWidth) / Double(sharedAsset.pixelHeight)
            : 0

        var bestCandidate: PHAsset?
        var bestArea = sharedArea

        matches.enumerateObjects { candidate, _, _ in
            guard candidate.localIdentifier != sharedAsset.localIdentifier else { return }
            let area = candidate.pixelWidth * candidate.pixelHeight
            guard area > bestArea else { return }
            if sharedAspect > 0 && candidate.pixelHeight > 0 {
                let candAspect = Double(candidate.pixelWidth) / Double(candidate.pixelHeight)
                guard abs(candAspect - sharedAspect) < 0.08 else { return }
            }
            bestArea = area
            bestCandidate = candidate
        }
        return bestCandidate
    }

    private nonisolated static func selectPrimaryResource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        let ranked = resources.sorted { lhs, rhs in
            let lPixels = lhs.pixelWidth * lhs.pixelHeight
            let rPixels = rhs.pixelWidth * rhs.pixelHeight
            if lPixels != rPixels { return lPixels > rPixels }
            let lPrimary = (lhs.type == .fullSizePhoto || lhs.type == .fullSizeVideo) ? 1 : 0
            let rPrimary = (rhs.type == .fullSizePhoto || rhs.type == .fullSizeVideo) ? 1 : 0
            return lPrimary > rPrimary
        }
        switch asset.mediaType {
        case .video:
            return ranked.first { $0.type == .fullSizeVideo }
                ?? ranked.first { $0.type == .video }
                ?? ranked.first
        case .image:
            return ranked.first { $0.type == .fullSizePhoto }
                ?? ranked.first { $0.type == .photo }
                ?? ranked.first { $0.type == .alternatePhoto }
                ?? ranked.first
        default:
            return nil
        }
    }

    /// Downloads the highest possible full-resolution photo data via `PHImageManager` (.highQualityFormat + iCloud download)
    /// so iCloud Shared Albums never silently yield `480×360` cached thumbnails.
    private nonisolated static func requestHighQualityImageData(for asset: PHAsset) async -> (data: Data, uti: String?)? {
        await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false

            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, dataUTI, _, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }

                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }

                if let data, !data.isEmpty {
                    continuation.resume(returning: (data, dataUTI))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private nonisolated static func imagePixelDimensions(of data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        return (w, h)
    }

    private nonisolated static func imagePixelDimensions(at url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        return (w, h)
    }

    private nonisolated static func replaceLowResPhotoInPlace(
        at existingURL: URL,
        currentMaxDim: Int,
        from asset: PHAsset,
        preserveDate: Date
    ) async throws -> Bool {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryBoxRepair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let tempURL = stagingDir.appendingPathComponent(existingURL.lastPathComponent)
        let downloaded = try await downloadFullResolutionImage(for: asset, fallbackResource: selectPrimaryResource(for: asset), to: tempURL)
        let newDims = imagePixelDimensions(at: downloaded)
        let newMaxDim = max(newDims.width, newDims.height)

        guard newMaxDim > currentMaxDim else {
            return false
        }

        // If replacing an existing .JPG/.JPEG file in-place with a HEIC/PNG original from the user's main library,
        // transcode cleanly to JPEG (preserving full EXIF/GPS/Orientation) so file extension and payload always match.
        var replacementURL = downloaded
        let existingExt = existingURL.pathExtension.lowercased()
        let downloadedExt = downloaded.pathExtension.lowercased()
        if (existingExt == "jpg" || existingExt == "jpeg"),
           downloadedExt != "jpg" && downloadedExt != "jpeg",
           let source = CGImageSourceCreateWithURL(downloaded as CFURL, nil)
        {
            let transcodedURL = stagingDir.appendingPathComponent("transcoded_\(existingURL.lastPathComponent)")
            if let dest = CGImageDestinationCreateWithURL(
                transcodedURL as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) {
                let options: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: 0.94
                ]
                CGImageDestinationAddImageFromSource(dest, source, 0, options as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    replacementURL = transcodedURL
                }
            }
        }

        _ = try FileManager.default.replaceItemAt(existingURL, withItemAt: replacementURL)
        try? FileManager.default.setAttributes(
            [.creationDate: preserveDate, .modificationDate: preserveDate],
            ofItemAtPath: existingURL.path
        )
        return true
    }

    private nonisolated static func downloadFullResolutionImage(
        for asset: PHAsset,
        fallbackResource: PHAssetResource?,
        to preferredTempURL: URL
    ) async throws -> URL {
        // 1. High-quality PHImageManager request (forces full iCloud Shared Album download!)
        let imageDataResult = await requestHighQualityImageData(for: asset)
        var bestData: Data?
        var bestMaxDim = 0
        var bestExtension: String?

        if let imageDataResult {
            let dims = imagePixelDimensions(of: imageDataResult.data)
            bestData = imageDataResult.data
            bestMaxDim = max(dims.width, dims.height)
            if let uti = imageDataResult.uti, let type = UTType(uti), let ext = type.preferredFilenameExtension {
                bestExtension = ext
            }
        }

        // 2. Also try PHAssetResource if imageData was missing OR smaller than the asset's reported resolution
        let reportedMaxDim = max(asset.pixelWidth, asset.pixelHeight)
        if (bestData == nil || bestMaxDim < min(reportedMaxDim, 1600)), let resource = fallbackResource {
            let resourceTempURL = preferredTempURL.deletingLastPathComponent()
                .appendingPathComponent("res_\(UUID().uuidString)_\(resource.originalFilename)")
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            let wroteResource: Bool = await withCheckedContinuation { continuation in
                PHAssetResourceManager.default().writeData(for: resource, toFile: resourceTempURL, options: options) { error in
                    continuation.resume(returning: error == nil)
                }
            }
            if wroteResource, let resData = try? Data(contentsOf: resourceTempURL), !resData.isEmpty {
                let resDims = imagePixelDimensions(of: resData)
                let resMaxDim = max(resDims.width, resDims.height)
                if resMaxDim > bestMaxDim || (resMaxDim == bestMaxDim && resData.count > (bestData?.count ?? 0)) {
                    bestData = resData
                    bestMaxDim = resMaxDim
                    let ext = (resource.originalFilename as NSString).pathExtension
                    if !ext.isEmpty { bestExtension = ext }
                }
            }
            try? FileManager.default.removeItem(at: resourceTempURL)
        }

        guard let finalData = bestData, !finalData.isEmpty else {
            throw NSError(
                domain: "MemoryBox.ApplePhotos",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Bild konnte nicht in voller Auflösung aus Apple Fotos geladen werden."]
            )
        }

        var outputURL = preferredTempURL
        if let bestExtension,
           !bestExtension.isEmpty,
           outputURL.pathExtension.lowercased() != bestExtension.lowercased()
        {
            // Keep extension matching actual binary payload (e.g. HEIC vs JPG) when downloading new files
            let stem = outputURL.deletingPathExtension().lastPathComponent
            outputURL = outputURL.deletingLastPathComponent().appendingPathComponent("\(stem).\(bestExtension.uppercased())")
        }
        try finalData.write(to: outputURL, options: [.atomic])
        return outputURL
    }

    private nonisolated static func exportAssetFullResolutionToTripFolder(
        asset: PHAsset,
        fallbackResource: PHAssetResource?,
        assetCreationDate: Date?,
        targetFolderURL: URL
    ) async throws -> (relativePath: String, importKey: String) {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryBoxPhotosPull-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let rawFilename = fallbackResource?.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let defaultExt = asset.mediaType == .video ? "MOV" : "JPG"
        let initialFilename = rawFilename.isEmpty ? "\(UUID().uuidString).\(defaultExt)" : rawFilename
        let stagedURL: URL

        if asset.mediaType == .image {
            let preferredTempURL = stagingDir.appendingPathComponent(initialFilename, isDirectory: false)
            stagedURL = try await downloadFullResolutionImage(
                for: asset,
                fallbackResource: fallbackResource,
                to: preferredTempURL
            )
        } else {
            guard let resource = fallbackResource else {
                throw NSError(
                    domain: "MemoryBox.ApplePhotos",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "Keine Video-Ressource in Apple Fotos gefunden."]
                )
            }
            let tempURL = stagingDir.appendingPathComponent(initialFilename, isDirectory: false)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                PHAssetResourceManager.default().writeData(for: resource, toFile: tempURL, options: options) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: ())
                    }
                }
            }
            stagedURL = tempURL
        }

        let filename = stagedURL.lastPathComponent
        let attrs = try FileManager.default.attributesOfItem(atPath: stagedURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            throw NSError(
                domain: "MemoryBox.ApplePhotos",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Heruntergeladene Datei ist leer."]
            )
        }

        let kind = MediaKind.detect(from: filename) ?? (asset.mediaType == .video ? .video : .photo)
        let meta = await MetadataService.extractMetadata(for: stagedURL, kind: kind)
        let captureDate = assetCreationDate ?? meta.captureDate ?? Date()
        let dayFolderName = DateFormatters.dayKey(from: captureDate)
        let dayFolderURL = targetFolderURL.appendingPathComponent(dayFolderName, isDirectory: true)

        let finalFilename: String = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: dayFolderURL, withIntermediateDirectories: true)

            let destURL = Self.uniqueDestinationURL(in: dayFolderURL, filename: filename, expectedSize: fileSize)
            if fm.fileExists(atPath: destURL.path) {
                return destURL.lastPathComponent
            }

            try fm.moveItem(at: stagedURL, to: destURL)
            try? fm.setAttributes(
                [.creationDate: captureDate, .modificationDate: captureDate],
                ofItemAtPath: destURL.path
            )
            return destURL.lastPathComponent
        }.value

        let relativePath = "\(dayFolderName)/\(finalFilename)"
        let importKey = ImportKeyBuilder.makeKey(filename: finalFilename, fileSize: fileSize, captureDate: captureDate)
        return (relativePath, importKey)
    }

    private nonisolated static func uniqueDestinationURL(in directory: URL, filename: String, expectedSize: Int64) -> URL {
        let fm = FileManager.default
        let primary = directory.appendingPathComponent(filename, isDirectory: false)
        if !fm.fileExists(atPath: primary.path) {
            return primary
        }
        if let attrs = try? fm.attributesOfItem(atPath: primary.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size == expectedSize
        {
            return primary
        }

        let ns = filename as NSString
        let stem = ns.deletingPathExtension
        let ext = ns.pathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem)_\(index)" : "\(stem)_\(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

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
    ) async throws -> String? {
        var createdAssetID: String?
        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            if let captureDate = asset.captureDate {
                creationRequest.creationDate = captureDate
            }
            if asset.isFavorite {
                creationRequest.isFavorite = true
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

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                createdAssetID = placeholder.localIdentifier
                if let albumLocalIdentifier,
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
        return createdAssetID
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
                        isFavorite: item.isFavorite,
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
                    isFavorite: item.isFavorite,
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
                            isFavorite: primary.isFavorite || raw.isFavorite,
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
                            isFavorite: primary.isFavorite,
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
                            isFavorite: raw.isFavorite,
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
                        isFavorite: video.isFavorite,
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

extension ApplePhotosService: PHPhotoLibraryChangeObserver {
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            self?.handlePhotoLibraryDidChange()
        }
    }
}
