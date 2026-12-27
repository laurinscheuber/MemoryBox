import Foundation

struct SavedTrip: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var folderPath: String
    var lastOpenedAt: Date
    var coverImagePath: String?
    var coverApplePhotosAssetID: String?

    init(
        id: UUID = UUID(),
        name: String,
        folderPath: String,
        lastOpenedAt: Date = Date(),
        coverImagePath: String? = nil,
        coverApplePhotosAssetID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folderPath = folderPath
        self.lastOpenedAt = lastOpenedAt
        self.coverImagePath = coverImagePath
        self.coverApplePhotosAssetID = coverApplePhotosAssetID
    }

    var folderURL: URL {
        URL(fileURLWithPath: folderPath, isDirectory: true)
    }

    var coverImageURL: URL? {
        guard let coverImagePath, !coverImagePath.isEmpty else { return nil }
        return URL(fileURLWithPath: coverImagePath)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case folderPath
        case lastOpenedAt
        case coverImagePath
        case coverApplePhotosAssetID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.folderPath = try container.decode(String.self, forKey: .folderPath)
        self.lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt) ?? Date()
        self.coverImagePath = try container.decodeIfPresent(String.self, forKey: .coverImagePath)
        self.coverApplePhotosAssetID = try container.decodeIfPresent(String.self, forKey: .coverApplePhotosAssetID)
    }
}

enum ApplePhotosPullSourceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled
    case album
    case dateRange

    var id: String { rawValue }

    var label: String {
        switch self {
        case .disabled: return "Aus"
        case .album: return "Album / Geteiltes Album"
        case .dateRange: return "Datumsbereich (Mediathek)"
        }
    }
}

enum ApplePhotosStorageMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case streamDirect
    case downloadLocal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .streamDirect: return "Direkt streamen (spart Speicher)"
        case .downloadLocal: return "Lokal im Ordner speichern (Offline)"
        }
    }

    var shortLabel: String {
        switch self {
        case .streamDirect: return "iCloud-Stream"
        case .downloadLocal: return "Lokal"
        }
    }
}

struct ApplePhotosPullConfig: Codable, Sendable, Equatable {
    var mode: ApplePhotosPullSourceMode
    var storageMode: ApplePhotosStorageMode
    var sourceAlbumIdentifier: String?
    var sourceAlbumTitle: String?
    var sourceAlbumIsShared: Bool
    var startDate: Date?
    var endDate: Date?
    var autoSyncEnabled: Bool

    init(
        mode: ApplePhotosPullSourceMode = .disabled,
        storageMode: ApplePhotosStorageMode = .downloadLocal,
        sourceAlbumIdentifier: String? = nil,
        sourceAlbumTitle: String? = nil,
        sourceAlbumIsShared: Bool = false,
        startDate: Date? = nil,
        endDate: Date? = nil,
        autoSyncEnabled: Bool = false
    ) {
        self.mode = mode
        self.storageMode = storageMode
        self.sourceAlbumIdentifier = sourceAlbumIdentifier
        self.sourceAlbumTitle = sourceAlbumTitle
        self.sourceAlbumIsShared = sourceAlbumIsShared
        self.startDate = startDate
        self.endDate = endDate
        self.autoSyncEnabled = autoSyncEnabled
    }

    var isConfigured: Bool {
        switch mode {
        case .disabled:
            return false
        case .album:
            return (sourceAlbumIdentifier?.isEmpty == false) || (sourceAlbumTitle?.isEmpty == false)
        case .dateRange:
            return startDate != nil && endDate != nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case mode
        case storageMode
        case sourceAlbumIdentifier
        case sourceAlbumTitle
        case sourceAlbumIsShared
        case startDate
        case endDate
        case autoSyncEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = try container.decodeIfPresent(ApplePhotosPullSourceMode.self, forKey: .mode) ?? .disabled
        self.storageMode = try container.decodeIfPresent(ApplePhotosStorageMode.self, forKey: .storageMode) ?? .downloadLocal
        self.sourceAlbumIdentifier = try container.decodeIfPresent(String.self, forKey: .sourceAlbumIdentifier)
        self.sourceAlbumTitle = try container.decodeIfPresent(String.self, forKey: .sourceAlbumTitle)
        self.sourceAlbumIsShared = try container.decodeIfPresent(Bool.self, forKey: .sourceAlbumIsShared) ?? false
        self.startDate = try container.decodeIfPresent(Date.self, forKey: .startDate)
        self.endDate = try container.decodeIfPresent(Date.self, forKey: .endDate)
        self.autoSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? false
    }
}

enum ApplePhotosRawMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case pairRawWithJpeg
    case skipRaw
    case importAllSeparately

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pairRawWithJpeg:
            return "RAW+JPEG bündeln"
        case .skipRaw:
            return "RAW überspringen (nur JPEG/HEIC & Videos)"
        case .importAllSeparately:
            return "Alle einzeln importieren"
        }
    }

    var shortLabel: String {
        switch self {
        case .pairRawWithJpeg: return "RAW+JPEG bündeln"
        case .skipRaw: return "Ohne RAW"
        case .importAllSeparately: return "Alle einzeln"
        }
    }
}

enum FilmLookPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case warmFilm
    case vividTravel
    case cinemaTeal
    case classicBW

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "Original"
        case .warmFilm: return "Warm Film"
        case .vividTravel: return "Vivid Travel"
        case .cinemaTeal: return "Kino"
        case .classicBW: return "Schwarz-Weiss"
        }
    }
}

struct PhotoEditState: Codable, Sendable, Equatable, Hashable {
    var rotationSteps: Int
    var straightenDegrees: Double
    var autoEnhanced: Bool
    var exposureEV: Double
    var warmthShift: Double
    var filmLook: FilmLookPreset

    init(
        rotationSteps: Int = 0,
        straightenDegrees: Double = 0,
        autoEnhanced: Bool = false,
        exposureEV: Double = 0,
        warmthShift: Double = 0,
        filmLook: FilmLookPreset = .none
    ) {
        self.rotationSteps = ((rotationSteps % 4) + 4) % 4
        self.straightenDegrees = straightenDegrees
        self.autoEnhanced = autoEnhanced
        self.exposureEV = exposureEV
        self.warmthShift = warmthShift
        self.filmLook = filmLook
    }

    var isIdentity: Bool {
        (rotationSteps % 4) == 0
            && abs(straightenDegrees) < 0.05
            && !autoEnhanced
            && abs(exposureEV) < 0.02
            && abs(warmthShift) < 0.02
            && filmLook == .none
    }

    private enum CodingKeys: String, CodingKey {
        case rotationSteps
        case straightenDegrees
        case autoEnhanced
        case exposureEV
        case warmthShift
        case filmLook
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rotationSteps = ((try container.decodeIfPresent(Int.self, forKey: .rotationSteps) ?? 0) % 4 + 4) % 4
        self.straightenDegrees = try container.decodeIfPresent(Double.self, forKey: .straightenDegrees) ?? 0
        self.autoEnhanced = try container.decodeIfPresent(Bool.self, forKey: .autoEnhanced) ?? false
        self.exposureEV = try container.decodeIfPresent(Double.self, forKey: .exposureEV) ?? 0
        self.warmthShift = try container.decodeIfPresent(Double.self, forKey: .warmthShift) ?? 0
        self.filmLook = try container.decodeIfPresent(FilmLookPreset.self, forKey: .filmLook) ?? .none
    }
}

struct GPXTrackPoint: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double
    let elevation: Double?
    let timestamp: Date?
}

struct GPXTrackRecord: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var sourceFilename: String
    var importedAt: Date
    var distanceMeters: Double
    var elevationGainMeters: Double
    var startDate: Date?
    var endDate: Date?
    var points: [GPXTrackPoint]

    init(
        id: UUID = UUID(),
        name: String,
        sourceFilename: String,
        importedAt: Date = Date(),
        distanceMeters: Double,
        elevationGainMeters: Double,
        startDate: Date? = nil,
        endDate: Date? = nil,
        points: [GPXTrackPoint]
    ) {
        self.id = id
        self.name = name
        self.sourceFilename = sourceFilename
        self.importedAt = importedAt
        self.distanceMeters = distanceMeters
        self.elevationGainMeters = elevationGainMeters
        self.startDate = startDate
        self.endDate = endDate
        self.points = points
    }

    var distanceKilometersText: String {
        if distanceMeters >= 1000 {
            return String(format: "%.1f km", distanceMeters / 1000.0)
        }
        return "\(Int(distanceMeters.rounded())) m"
    }

    var elevationGainText: String? {
        guard elevationGainMeters >= 10 else { return nil }
        return "+\(Int(elevationGainMeters.rounded())) hm"
    }
}

struct TripData: Codable, Sendable, Equatable {
    var version: Int
    var days: [String: DayMetadata]
    var items: [String: MediaItemMetadata]
    var importedKeys: [String]
    var ignoredKeys: [String]
    var applePhotosSyncedPaths: [String]
    var applePhotosUploadedAssetIDs: [String]
    var applePhotosPulledAssetIDs: [String]
    var additionalApplePhotosAssetIDs: [String]
    var applePhotosAlbumName: String?
    var applePhotosRawMode: ApplePhotosRawMode
    var applePhotosPullConfig: ApplePhotosPullConfig
    var syncFavoritesWithApplePhotos: Bool
    var backupFolderPath: String?
    var coverImageRelativePath: String?
    var coverCustomImagePath: String?
    var coverApplePhotosAssetID: String?
    var autoCoverImageRelativePath: String?
    var autoCoverApplePhotosAssetID: String?
    var gpxTracks: [GPXTrackRecord]

    init(
        version: Int = 1,
        days: [String: DayMetadata] = [:],
        items: [String: MediaItemMetadata] = [:],
        importedKeys: [String] = [],
        ignoredKeys: [String] = [],
        applePhotosSyncedPaths: [String] = [],
        applePhotosUploadedAssetIDs: [String] = [],
        applePhotosPulledAssetIDs: [String] = [],
        additionalApplePhotosAssetIDs: [String] = [],
        applePhotosAlbumName: String? = nil,
        applePhotosRawMode: ApplePhotosRawMode = .pairRawWithJpeg,
        applePhotosPullConfig: ApplePhotosPullConfig = ApplePhotosPullConfig(),
        syncFavoritesWithApplePhotos: Bool = true,
        backupFolderPath: String? = nil,
        coverImageRelativePath: String? = nil,
        coverCustomImagePath: String? = nil,
        coverApplePhotosAssetID: String? = nil,
        autoCoverImageRelativePath: String? = nil,
        autoCoverApplePhotosAssetID: String? = nil,
        gpxTracks: [GPXTrackRecord] = []
    ) {
        self.version = version
        self.days = days
        self.items = items
        self.importedKeys = importedKeys
        self.ignoredKeys = ignoredKeys
        self.applePhotosSyncedPaths = applePhotosSyncedPaths
        self.applePhotosUploadedAssetIDs = applePhotosUploadedAssetIDs
        self.applePhotosPulledAssetIDs = applePhotosPulledAssetIDs
        self.additionalApplePhotosAssetIDs = additionalApplePhotosAssetIDs
        self.applePhotosAlbumName = applePhotosAlbumName
        self.applePhotosRawMode = applePhotosRawMode
        self.applePhotosPullConfig = applePhotosPullConfig
        self.syncFavoritesWithApplePhotos = syncFavoritesWithApplePhotos
        self.backupFolderPath = backupFolderPath
        self.coverImageRelativePath = coverImageRelativePath
        self.coverCustomImagePath = coverCustomImagePath
        self.coverApplePhotosAssetID = coverApplePhotosAssetID
        self.autoCoverImageRelativePath = autoCoverImageRelativePath
        self.autoCoverApplePhotosAssetID = autoCoverApplePhotosAssetID
        self.gpxTracks = gpxTracks
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case days
        case items
        case importedKeys
        case ignoredKeys
        case applePhotosSyncedPaths
        case applePhotosUploadedAssetIDs
        case applePhotosPulledAssetIDs
        case additionalApplePhotosAssetIDs
        case applePhotosAlbumName
        case applePhotosRawMode
        case applePhotosPullConfig
        case syncFavoritesWithApplePhotos
        case backupFolderPath
        case coverImageRelativePath
        case coverCustomImagePath
        case coverApplePhotosAssetID
        case autoCoverImageRelativePath
        case autoCoverApplePhotosAssetID
        case gpxTracks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.days = try container.decodeIfPresent([String: DayMetadata].self, forKey: .days) ?? [:]
        self.items = try container.decodeIfPresent([String: MediaItemMetadata].self, forKey: .items) ?? [:]
        self.importedKeys = try container.decodeIfPresent([String].self, forKey: .importedKeys) ?? []
        self.ignoredKeys = try container.decodeIfPresent([String].self, forKey: .ignoredKeys) ?? []
        self.applePhotosSyncedPaths = try container.decodeIfPresent([String].self, forKey: .applePhotosSyncedPaths) ?? []
        self.applePhotosUploadedAssetIDs = try container.decodeIfPresent([String].self, forKey: .applePhotosUploadedAssetIDs) ?? []
        self.applePhotosPulledAssetIDs = try container.decodeIfPresent([String].self, forKey: .applePhotosPulledAssetIDs) ?? []
        self.additionalApplePhotosAssetIDs = try container.decodeIfPresent([String].self, forKey: .additionalApplePhotosAssetIDs) ?? []
        self.applePhotosAlbumName = try container.decodeIfPresent(String.self, forKey: .applePhotosAlbumName)
        self.applePhotosRawMode = try container.decodeIfPresent(ApplePhotosRawMode.self, forKey: .applePhotosRawMode) ?? .pairRawWithJpeg
        self.applePhotosPullConfig = try container.decodeIfPresent(ApplePhotosPullConfig.self, forKey: .applePhotosPullConfig) ?? ApplePhotosPullConfig()
        self.syncFavoritesWithApplePhotos = try container.decodeIfPresent(Bool.self, forKey: .syncFavoritesWithApplePhotos) ?? true
        self.backupFolderPath = try container.decodeIfPresent(String.self, forKey: .backupFolderPath)
        self.coverImageRelativePath = try container.decodeIfPresent(String.self, forKey: .coverImageRelativePath)
        self.coverCustomImagePath = try container.decodeIfPresent(String.self, forKey: .coverCustomImagePath)
        self.coverApplePhotosAssetID = try container.decodeIfPresent(String.self, forKey: .coverApplePhotosAssetID)
        self.autoCoverImageRelativePath = try container.decodeIfPresent(String.self, forKey: .autoCoverImageRelativePath)
        self.autoCoverApplePhotosAssetID = try container.decodeIfPresent(String.self, forKey: .autoCoverApplePhotosAssetID)
        self.gpxTracks = try container.decodeIfPresent([GPXTrackRecord].self, forKey: .gpxTracks) ?? []
    }
}

struct DayMetadata: Codable, Sendable, Equatable {
    var location: String
    var title: String
    var note: String
    var latitude: Double?
    var longitude: Double?

    init(
        location: String = "",
        title: String = "",
        note: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.location = location
        self.title = title
        self.note = note
        self.latitude = latitude
        self.longitude = longitude
    }

    var hasCoordinates: Bool {
        guard let latitude, let longitude else { return false }
        return abs(latitude) > 0.0001 || abs(longitude) > 0.0001
    }

    var isEmpty: Bool {
        location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !hasCoordinates
    }

    private enum CodingKeys: String, CodingKey {
        case location
        case title
        case note
        case latitude
        case longitude
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.location = try container.decodeIfPresent(String.self, forKey: .location) ?? ""
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.latitude = try container.decodeIfPresent(Double.self, forKey: .latitude)
        self.longitude = try container.decodeIfPresent(Double.self, forKey: .longitude)
    }
}

struct MediaItemMetadata: Codable, Sendable, Equatable {
    var isFavorite: Bool
    var rating: Int
    var note: String
    var customCaptureDate: Date?
    var customLatitude: Double?
    var customLongitude: Double?
    var editState: PhotoEditState?
    var applePhotosAssetID: String?

    init(
        isFavorite: Bool = false,
        rating: Int = 0,
        note: String = "",
        customCaptureDate: Date? = nil,
        customLatitude: Double? = nil,
        customLongitude: Double? = nil,
        editState: PhotoEditState? = nil,
        applePhotosAssetID: String? = nil
    ) {
        self.isFavorite = isFavorite
        self.rating = min(5, max(0, rating))
        self.note = note
        self.customCaptureDate = customCaptureDate
        self.customLatitude = customLatitude
        self.customLongitude = customLongitude
        self.editState = editState
        self.applePhotosAssetID = applePhotosAssetID
    }

    var hasCustomCoordinates: Bool {
        guard let customLatitude, let customLongitude else { return false }
        return abs(customLatitude) > 0.0001 || abs(customLongitude) > 0.0001
    }

    var hasActiveEdit: Bool {
        guard let editState else { return false }
        return !editState.isIdentity
    }

    var isEmpty: Bool {
        !isFavorite
            && rating == 0
            && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && customCaptureDate == nil
            && !hasCustomCoordinates
            && !hasActiveEdit
            && (applePhotosAssetID?.isEmpty ?? true)
    }

    private enum CodingKeys: String, CodingKey {
        case isFavorite
        case rating
        case note
        case customCaptureDate
        case customLatitude
        case customLongitude
        case editState
        case applePhotosAssetID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.rating = min(5, max(0, try container.decodeIfPresent(Int.self, forKey: .rating) ?? 0))
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.customCaptureDate = try container.decodeIfPresent(Date.self, forKey: .customCaptureDate)
        self.customLatitude = try container.decodeIfPresent(Double.self, forKey: .customLatitude)
        self.customLongitude = try container.decodeIfPresent(Double.self, forKey: .customLongitude)
        self.editState = try container.decodeIfPresent(PhotoEditState.self, forKey: .editState)
        self.applePhotosAssetID = try container.decodeIfPresent(String.self, forKey: .applePhotosAssetID)
    }
}

struct TripMapDayStop: Identifiable, Hashable, Sendable {
    var id: String { dayKey }
    let dayKey: String
    let dayNumber: Int
    let formattedDate: String
    let locationName: String
    let title: String
    let latitude: Double
    let longitude: Double
    let isFromDayPin: Bool
    let items: [LibraryMediaItem]

    var coverItem: LibraryMediaItem? {
        items.first { $0.mediaKind == .photo } ?? items.first
    }
}

struct MediaExifInfo: Sendable, Hashable {
    var captureDate: Date?
    var cameraMake: String?
    var cameraModel: String?
    var displayCameraName: String?
    var lensModel: String?
    var focalLength: String?
    var aperture: String?
    var shutterSpeed: String?
    var iso: Int?
    var width: Int?
    var height: Int?
    var duration: Double?
    var latitude: Double?
    var longitude: Double?

    var resolutionText: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width) × \(height) px"
    }

    var exposureSummary: String? {
        let parts = [focalLength, aperture, shutterSpeed, iso.map { "ISO \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    var gpsSummary: String? {
        guard let latitude, let longitude else { return nil }
        let latDir = latitude >= 0 ? "N" : "S"
        let lonDir = longitude >= 0 ? "O" : "W"
        return String(format: "%.5f° %@, %.5f° %@", abs(latitude), latDir, abs(longitude), lonDir)
    }
}

struct LibraryMediaItem: Identifiable, Hashable, Sendable {
    let id: String
    let relativePath: String
    let url: URL
    let filename: String
    let fileSize: Int64
    let mediaKind: MediaKind
    let isRaw: Bool
    let captureDate: Date
    let dayKey: String
    let exif: MediaExifInfo
    let applePhotosAssetID: String?

    var isCloudStreamed: Bool {
        applePhotosAssetID != nil
    }

    init(
        id: String,
        relativePath: String,
        url: URL,
        filename: String,
        fileSize: Int64,
        mediaKind: MediaKind,
        isRaw: Bool,
        captureDate: Date,
        dayKey: String,
        exif: MediaExifInfo,
        applePhotosAssetID: String? = nil
    ) {
        self.id = id
        self.relativePath = relativePath
        self.url = url
        self.filename = filename
        self.fileSize = fileSize
        self.mediaKind = mediaKind
        self.isRaw = isRaw
        self.captureDate = captureDate
        self.dayKey = dayKey
        self.exif = exif
        self.applePhotosAssetID = applePhotosAssetID
    }
}

struct DayGroup: Identifiable, Hashable, Sendable {
    var id: String { dayKey }
    let dayKey: String
    let date: Date?
    let formattedDate: String
    let items: [LibraryMediaItem]

    var photoCount: Int {
        items.reduce(0) { $0 + ($1.mediaKind == .photo ? 1 : 0) }
    }

    var videoCount: Int {
        items.reduce(0) { $0 + ($1.mediaKind == .video ? 1 : 0) }
    }

    var mediaSummary: String {
        var parts: [String] = []
        if photoCount > 0 {
            parts.append(photoCount == 1 ? "1 Foto" : "\(photoCount) Fotos")
        }
        if videoCount > 0 {
            parts.append(videoCount == 1 ? "1 Video" : "\(videoCount) Videos")
        }
        return parts.isEmpty ? "Keine Medien" : parts.joined(separator: ", ")
    }
}

enum LibraryMediaFilter: String, CaseIterable, Identifiable, Sendable {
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

enum DaySortOrder: String, CaseIterable, Identifiable, Sendable {
    case newestFirst
    case oldestFirst

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newestFirst: return "Neueste zuerst"
        case .oldestFirst: return "Älteste zuerst"
        }
    }
}

enum SidebarDestination: Hashable, Sendable {
    case timeline
    case favorites
    case map
    case device(String)
}
