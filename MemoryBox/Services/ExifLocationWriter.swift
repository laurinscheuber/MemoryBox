import Foundation
import ImageIO
import Observation

struct ExifGeoWriteProgress: Sendable, Equatable {
    var currentFilename: String
    var completedCount: Int
    var totalCount: Int

    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }
}

struct ExifGeoWriteReport: Identifiable, Sendable {
    let id = UUID()
    let updatedItemsCount: Int
    let exifWrittenCount: Int
    let metadataOnlyCount: Int
    let errors: [String]
}

@MainActor
@Observable
final class ExifLocationWriter {
    private(set) var isRunning: Bool = false
    private(set) var progress: ExifGeoWriteProgress?
    var lastReport: ExifGeoWriteReport?

    /// Applies coordinates to a batch of items (losslessly writes EXIF GPS for JPEG/HEIC/PNG/TIFF and persists in `trip-data.json` for all formats).
    func writeCoordinates(
        assignments: [(item: LibraryMediaItem, latitude: Double, longitude: Double, elevation: Double?)],
        writeToExifFiles: Bool,
        tripStore: TripStore
    ) {
        guard !isRunning, !assignments.isEmpty else { return }
        isRunning = true

        Task { [weak self] in
            guard let self else { return }
            var updated = 0
            var exifWritten = 0
            var metadataOnly = 0
            var errors: [String] = []
            let total = assignments.count

            for (index, entry) in assignments.enumerated() {
                self.progress = ExifGeoWriteProgress(
                    currentFilename: entry.item.filename,
                    completedCount: index,
                    totalCount: total
                )

                var wroteExif = false
                if writeToExifFiles && entry.item.mediaKind == .photo && !entry.item.isRaw {
                    wroteExif = await Task.detached(priority: .userInitiated) {
                        Self.writePhotoExifGPSLossless(
                            at: entry.item.url,
                            latitude: entry.latitude,
                            longitude: entry.longitude,
                            elevation: entry.elevation
                        )
                    }.value
                    if !wroteExif {
                        errors.append("\(entry.item.filename): EXIF-GPS konnte nicht direkt geschrieben werden (in trip-data.json gespeichert).")
                    }
                }

                tripStore.updateItemCoordinates(
                    latitude: entry.latitude,
                    longitude: entry.longitude,
                    for: entry.item.relativePath
                )

                updated += 1
                if wroteExif {
                    exifWritten += 1
                } else {
                    metadataOnly += 1
                }

                self.progress = ExifGeoWriteProgress(
                    currentFilename: entry.item.filename,
                    completedCount: index + 1,
                    totalCount: total
                )
            }

            tripStore.flushSaveImmediately()
            self.isRunning = false
            self.progress = nil
            self.lastReport = ExifGeoWriteReport(
                updatedItemsCount: updated,
                exifWrittenCount: exifWritten,
                metadataOnlyCount: metadataOnly,
                errors: errors
            )
        }
    }

    /// Losslessly writes EXIF GPS metadata into JPEG/HEIC/PNG/TIFF via `CGImageDestinationCopyImageSource` (zero re-compression).
    nonisolated static func writePhotoExifGPSLossless(
        at url: URL,
        latitude: Double,
        longitude: Double,
        elevation: Double? = nil
    ) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let uti = CGImageSourceGetType(source)
        else {
            return false
        }

        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(UUID().uuidString).memorybox-gps")
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        guard let destination = CGImageDestinationCreateWithURL(tempURL as CFURL, uti, 1, nil) else {
            return false
        }

        var gpsDict: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(latitude),
            kCGImagePropertyGPSLatitudeRef: latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude: abs(longitude),
            kCGImagePropertyGPSLongitudeRef: longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSMapDatum: "WGS-84",
        ]
        if let elevation {
            gpsDict[kCGImagePropertyGPSAltitude] = abs(elevation)
            gpsDict[kCGImagePropertyGPSAltitudeRef] = elevation >= 0 ? 0 : 1
        }

        let options: [CFString: Any] = [
            kCGImageDestinationMergeMetadata: true,
            kCGImagePropertyGPSDictionary: gpsDict,
        ]

        var cfError: Unmanaged<CFError>?
        let copied = CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &cfError)
        guard copied else {
            _ = cfError?.takeRetainedValue()
            return false
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path),
              let newSize = (attrs[.size] as? NSNumber)?.int64Value,
              newSize > 0
        else {
            return false
        }

        let originalAttrs = try? FileManager.default.attributesOfItem(atPath: url.path)

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            if let creation = originalAttrs?[.creationDate] as? Date,
               let mod = originalAttrs?[.modificationDate] as? Date
            {
                try? FileManager.default.setAttributes(
                    [.creationDate: creation, .modificationDate: mod],
                    ofItemAtPath: url.path
                )
            }
            return true
        } catch {
            return false
        }
    }
}
