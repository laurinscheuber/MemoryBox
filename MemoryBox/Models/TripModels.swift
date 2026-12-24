import Foundation

struct SavedTrip: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var folderPath: String
    var lastOpenedAt: Date
    var coverImagePath: String?

    init(
        id: UUID = UUID(),
        name: String,
        folderPath: String,
        lastOpenedAt: Date = Date(),
        coverImagePath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folderPath = folderPath
        self.lastOpenedAt = lastOpenedAt
        self.coverImagePath = coverImagePath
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
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.folderPath = try container.decode(String.self, forKey: .folderPath)
        self.lastOpenedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedAt) ?? Date()
        self.coverImagePath = try container.decodeIfPresent(String.self, forKey: .coverImagePath)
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

struct ApplePhotosPullConfig: Codable, Sendable, Equatable {
    var mode: ApplePhotosPullSourceMode
    var sourceAlbumIdentifier: String?
    var sourceAlbumTitle: String?
    var sourceAlbumIsShared: Bool
    var startDate: Date?
    var endDate: Date?
    var autoSyncEnabled: Bool

    init(
        mode: ApplePhotosPullSourceMode = .disabled,
        sourceAlbumIdentifier: String? = nil,
        sourceAlbumTitle: String? = nil,
        sourceAlbumIsShared: Bool = false,
        startDate: Date? = nil,
        endDate: Date? = nil,
        autoSyncEnabled: Bool = false
    ) {
        self.mode = mode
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

struct TripData: Codable, Sendable, Equatable {
    var version: Int
    var days: [String: DayMetadata]
    var items: [String: MediaItemMetadata]
    var importedKeys: [String]
    var ignoredKeys: [String]
    var applePhotosSyncedPaths: [String]
    var applePhotosUploadedAssetIDs: [String]
    var applePhotosPulledAssetIDs: [String]
    var applePhotosAlbumName: String?
    var applePhotosRawMode: ApplePhotosRawMode
    var applePhotosPullConfig: ApplePhotosPullConfig
    var backupFolderPath: String?
    var coverImageRelativePath: String?
    var coverCustomImagePath: String?

    init(
        version: Int = 1,
        days: [String: DayMetadata] = [:],
        items: [String: MediaItemMetadata] = [:],
        importedKeys: [String] = [],
        ignoredKeys: [String] = [],
        applePhotosSyncedPaths: [String] = [],
        applePhotosUploadedAssetIDs: [String] = [],
        applePhotosPulledAssetIDs: [String] = [],
        applePhotosAlbumName: String? = nil,
        applePhotosRawMode: ApplePhotosRawMode = .pairRawWithJpeg,
        applePhotosPullConfig: ApplePhotosPullConfig = ApplePhotosPullConfig(),
        backupFolderPath: String? = nil,
        coverImageRelativePath: String? = nil,
        coverCustomImagePath: String? = nil
    ) {
        self.version = version
        self.days = days
        self.items = items
        self.importedKeys = importedKeys
        self.ignoredKeys = ignoredKeys
        self.applePhotosSyncedPaths = applePhotosSyncedPaths
        self.applePhotosUploadedAssetIDs = applePhotosUploadedAssetIDs
        self.applePhotosPulledAssetIDs = applePhotosPulledAssetIDs
        self.applePhotosAlbumName = applePhotosAlbumName
        self.applePhotosRawMode = applePhotosRawMode
        self.applePhotosPullConfig = applePhotosPullConfig
        self.backupFolderPath = backupFolderPath
        self.coverImageRelativePath = coverImageRelativePath
        self.coverCustomImagePath = coverCustomImagePath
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
        case applePhotosAlbumName
        case applePhotosRawMode
        case applePhotosPullConfig
        case backupFolderPath
        case coverImageRelativePath
        case coverCustomImagePath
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
        self.applePhotosAlbumName = try container.decodeIfPresent(String.self, forKey: .applePhotosAlbumName)
        self.applePhotosRawMode = try container.decodeIfPresent(ApplePhotosRawMode.self, forKey: .applePhotosRawMode) ?? .pairRawWithJpeg
        self.applePhotosPullConfig = try container.decodeIfPresent(ApplePhotosPullConfig.self, forKey: .applePhotosPullConfig) ?? ApplePhotosPullConfig()
        self.backupFolderPath = try container.decodeIfPresent(String.self, forKey: .backupFolderPath)
        self.coverImageRelativePath = try container.decodeIfPresent(String.self, forKey: .coverImageRelativePath)
        self.coverCustomImagePath = try container.decodeIfPresent(String.self, forKey: .coverCustomImagePath)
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
    var note: String
    var customCaptureDate: Date?
    var customLatitude: Double?
    var customLongitude: Double?

    init(
        isFavorite: Bool = false,
        note: String = "",
        customCaptureDate: Date? = nil,
        customLatitude: Double? = nil,
        customLongitude: Double? = nil
    ) {
        self.isFavorite = isFavorite
        self.note = note
        self.customCaptureDate = customCaptureDate
        self.customLatitude = customLatitude
        self.customLongitude = customLongitude
    }

    var hasCustomCoordinates: Bool {
        guard let customLatitude, let customLongitude else { return false }
        return abs(customLatitude) > 0.0001 || abs(customLongitude) > 0.0001
    }

    var isEmpty: Bool {
        !isFavorite
            && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && customCaptureDate == nil
            && !hasCustomCoordinates
    }

    private enum CodingKeys: String, CodingKey {
        case isFavorite
        case note
        case customCaptureDate
        case customLatitude
        case customLongitude
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.customCaptureDate = try container.decodeIfPresent(Date.self, forKey: .customCaptureDate)
        self.customLatitude = try container.decodeIfPresent(Double.self, forKey: .customLatitude)
        self.customLongitude = try container.decodeIfPresent(Double.self, forKey: .customLongitude)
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
