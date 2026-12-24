import Foundation

struct SavedTrip: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var folderPath: String
    var lastOpenedAt: Date

    init(id: UUID = UUID(), name: String, folderPath: String, lastOpenedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.folderPath = folderPath
        self.lastOpenedAt = lastOpenedAt
    }

    var folderURL: URL {
        URL(fileURLWithPath: folderPath, isDirectory: true)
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
        backupFolderPath: String? = nil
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
    }
}

struct DayMetadata: Codable, Sendable, Equatable {
    var location: String
    var title: String
    var note: String

    init(location: String = "", title: String = "", note: String = "") {
        self.location = location
        self.title = title
        self.note = note
    }

    var isEmpty: Bool {
        location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case location
        case title
        case note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.location = try container.decodeIfPresent(String.self, forKey: .location) ?? ""
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

struct MediaItemMetadata: Codable, Sendable, Equatable {
    var isFavorite: Bool
    var note: String
    var customCaptureDate: Date?

    init(isFavorite: Bool = false, note: String = "", customCaptureDate: Date? = nil) {
        self.isFavorite = isFavorite
        self.note = note
        self.customCaptureDate = customCaptureDate
    }

    var isEmpty: Bool {
        !isFavorite
            && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && customCaptureDate == nil
    }

    private enum CodingKeys: String, CodingKey {
        case isFavorite
        case note
        case customCaptureDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        self.customCaptureDate = try container.decodeIfPresent(Date.self, forKey: .customCaptureDate)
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
