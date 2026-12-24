import Foundation
import SwiftUI

enum DeviceTransportKind: String, Sendable, Hashable {
    case ptp
    case volume

    var displayLabel: String {
        switch self {
        case .ptp:
            return "USB-C Kamera (PTP)"
        case .volume:
            return "Speichermedium (DCIM)"
        }
    }
}

enum IngestDecision: String, CaseIterable, Identifiable, Sendable, Hashable {
    case importItem
    case deleteFromDevice
    case skip

    var id: String { rawValue }

    var label: String {
        switch self {
        case .importItem:
            return "Importieren"
        case .deleteFromDevice:
            return "Auf Kamera löschen"
        case .skip:
            return "Überspringen"
        }
    }

    var shortLabel: String {
        switch self {
        case .importItem:
            return "Importieren"
        case .deleteFromDevice:
            return "Löschen"
        case .skip:
            return "Überspringen"
        }
    }

    var shortcutHint: String {
        switch self {
        case .importItem: return "K"
        case .deleteFromDevice: return "X"
        case .skip: return "S"
        }
    }

    var systemImage: String {
        switch self {
        case .importItem: return "checkmark.circle.fill"
        case .deleteFromDevice: return "trash.circle.fill"
        case .skip: return "minus.circle.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .importItem: return .green
        case .deleteFromDevice: return .red
        case .skip: return .secondary
        }
    }
}

enum IngestFilter: String, CaseIterable, Identifiable, Sendable {
    case onlyNew
    case all
    case photosOnly
    case videosOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .onlyNew: return "Nur neue"
        case .all: return "Alle"
        case .photosOnly: return "Nur Fotos"
        case .videosOnly: return "Nur Videos"
        }
    }
}

enum DeviceHistoryStatus: Sendable, Hashable {
    case new
    case alreadyImported
    case previouslyIgnored

    var isKnown: Bool {
        self != .new
    }

    var badgeText: String? {
        switch self {
        case .new: return "NEU"
        case .alreadyImported: return "Importiert"
        case .previouslyIgnored: return "Ignoriert"
        }
    }
}

struct ConnectedDevice: Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    let transport: DeviceTransportKind
    let volumeURL: URL?
    let dcimURL: URL?
    var isCataloging: Bool
    var catalogProgress: Int
    var isEjectable: Bool

    var systemImage: String {
        let lower = name.lowercased()
        if lower.contains("osmo") || lower.contains("dji") || lower.contains("action") {
            return "video.fill"
        }
        switch transport {
        case .ptp:
            return "camera.fill"
        case .volume:
            return "sdcard.fill"
        }
    }
}

struct DeviceMediaItem: Identifiable, Hashable, Sendable {
    let id: String
    let deviceID: String
    let filename: String
    let fileSize: Int64
    let captureDate: Date?
    let mediaKind: MediaKind
    let duration: Double?
    let width: Int?
    let height: Int?
    let isRaw: Bool
    let cameraModel: String?
    let sourceURL: URL?
    let ptpObjectHandle: UInt32?
    let importKey: String

    var isPTP: Bool {
        sourceURL == nil && ptpObjectHandle != nil
    }
}

/// Represents a visual unit in `IngestView`: either a single media file or a paired JPEG/HEIC + RAW shot.
struct IngestDisplayGroup: Identifiable, Hashable, Sendable {
    var id: String { primaryItem.id }
    let primaryItem: DeviceMediaItem
    let pairedRawItem: DeviceMediaItem?

    var allItems: [DeviceMediaItem] {
        if let pairedRawItem {
            return [primaryItem, pairedRawItem]
        }
        return [primaryItem]
    }

    var isRawJpegPair: Bool {
        pairedRawItem != nil
    }

    var combinedFileSize: Int64 {
        primaryItem.fileSize + (pairedRawItem?.fileSize ?? 0)
    }

    var formatBadge: String? {
        if let raw = pairedRawItem {
            let rawExt = (raw.filename as NSString).pathExtension.uppercased()
            return "\(rawExt)+JPG"
        }
        return MediaKind.rawFormatBadge(filename: primaryItem.filename)
    }
}

enum ImportKeyBuilder {
    static func makeKey(filename: String, fileSize: Int64, captureDate: Date?) -> String {
        let normalizedName = filename.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let dateString: String
        if let captureDate {
            dateString = DateFormatters.keyTimestampString(from: captureDate)
        } else {
            dateString = "unknown"
        }
        return "\(normalizedName)|\(fileSize)|\(dateString)"
    }
}

struct IngestProgress: Sendable, Equatable {
    enum Phase: String, Sendable {
        case copying
        case verifying
        case applePhotos
        case deleting

        var label: String {
            switch self {
            case .copying: return "Kopiere Dateien…"
            case .verifying: return "Prüfe Dateigrösse…"
            case .applePhotos: return "In Apple Fotos importieren…"
            case .deleting: return "Lösche auf Gerät…"
            }
        }
    }

    var phase: Phase
    var currentFilename: String
    var completedCount: Int
    var totalCount: Int

    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }
}

struct IngestReport: Identifiable, Sendable {
    let id = UUID()
    let importedCount: Int
    let verifiedCount: Int
    let applePhotosImportedCount: Int
    let ignoredCount: Int
    let deletedCount: Int
    let wasCancelled: Bool
    let importedFileURLs: [URL]
    let errors: [String]
}

struct PendingDeletionBatch: Identifiable, Sendable {
    let id = UUID()
    let device: ConnectedDevice
    let markedForDeletion: [DeviceMediaItem]
    let verifiedImportedForDeletion: [DeviceMediaItem]
    let importedCount: Int
    let applePhotosImportedCount: Int
    let ignoredCount: Int
    let importedFileURLs: [URL]
    let copyErrors: [String]

    var allItemsToDelete: [DeviceMediaItem] {
        var seen = Set<String>()
        var combined: [DeviceMediaItem] = []
        for item in markedForDeletion + verifiedImportedForDeletion {
            if seen.insert(item.id).inserted {
                combined.append(item)
            }
        }
        return combined
    }

    var totalDeleteCount: Int {
        allItemsToDelete.count
    }
}
