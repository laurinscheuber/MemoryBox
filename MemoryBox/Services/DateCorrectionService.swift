import AVFoundation
import Foundation
import ImageIO
import Observation
import Photos

enum DateCorrectionMode: String, CaseIterable, Identifiable, Sendable {
    case shiftByReference
    case shiftRelative
    case setFixed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .shiftByReference:
            return "Nach Referenzfoto korrigieren"
        case .shiftRelative:
            return "Relativ verschieben (±)"
        case .setFixed:
            return "Festes Datum & Zeit setzen"
        }
    }
}

struct DateCorrectionProgress: Sendable, Equatable {
    var currentFilename: String
    var completedCount: Int
    var totalCount: Int

    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }
}

struct DateCorrectionReport: Identifiable, Sendable {
    let id = UUID()
    let updatedCount: Int
    let embeddedMetadataUpdatedCount: Int
    let rawOverrideCount: Int
    let movedFolderCount: Int
    let wasCancelled: Bool
    let errors: [String]
}

@MainActor
@Observable
final class DateCorrectionService {
    private(set) var isRunning: Bool = false
    private(set) var progress: DateCorrectionProgress?
    var lastReport: DateCorrectionReport?

    private var cancelRequested = false
    private var activeTask: Task<Void, Never>?

    func cancel() {
        cancelRequested = true
        activeTask?.cancel()
    }

    func applyCorrection(
        items: [LibraryMediaItem],
        dateTransform: @escaping @Sendable (LibraryMediaItem, Int) -> Date,
        writeEmbeddedMetadata: Bool,
        moveToDayFolders: Bool,
        tripStore: TripStore
    ) {
        guard !isRunning, !items.isEmpty, let rootURL = tripStore.targetFolderURL else { return }

        isRunning = true
        cancelRequested = false

        activeTask = Task { [weak self] in
            guard let self else { return }
            let report = await self.runBatch(
                items: items,
                dateTransform: dateTransform,
                writeEmbeddedMetadata: writeEmbeddedMetadata,
                moveToDayFolders: moveToDayFolders,
                rootURL: rootURL,
                tripStore: tripStore
            )
            self.isRunning = false
            self.progress = nil
            self.lastReport = report
        }
    }

    private func runBatch(
        items: [LibraryMediaItem],
        dateTransform: @escaping @Sendable (LibraryMediaItem, Int) -> Date,
        writeEmbeddedMetadata: Bool,
        moveToDayFolders: Bool,
        rootURL: URL,
        tripStore: TripStore
    ) async -> DateCorrectionReport {
        var updated = 0
        var embeddedUpdated = 0
        var rawOverrides = 0
        var movedFolders = 0
        var errors: [String] = []
        var wasCancelled = false
        var touchedOldDirectories = Set<URL>()

        let sortedItems = items.sorted { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return lhs.captureDate < rhs.captureDate
            }
            return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
        }

        let total = sortedItems.count

        for (index, item) in sortedItems.enumerated() {
            if cancelRequested || Task.isCancelled {
                wasCancelled = true
                break
            }

            progress = DateCorrectionProgress(
                currentFilename: item.filename,
                completedCount: index,
                totalCount: total
            )

            let newDate = dateTransform(item, index)

            if let assetID = item.applePhotosAssetID {
                var photoKitUpdated = false
                if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject,
                   asset.canPerform(.properties)
                {
                    do {
                        try await PHPhotoLibrary.shared().performChanges {
                            let req = PHAssetChangeRequest(for: asset)
                            req.creationDate = newDate
                        }
                        photoKitUpdated = true
                        embeddedUpdated += 1
                    } catch {
                        // Fall back cleanly to MemoryBox customCaptureDate override
                    }
                }
                if !photoKitUpdated {
                    rawOverrides += 1
                }
                tripStore.setCustomCaptureDate(newDate, for: item.relativePath)
                updated += 1
                progress = DateCorrectionProgress(
                    currentFilename: item.filename,
                    completedCount: index + 1,
                    totalCount: total
                )
                continue
            }

            do {
                var currentURL = item.url
                var newRelativePath = item.relativePath
                var embeddedSuccess = false

                // 1. Rewrite embedded EXIF / QuickTime date losslessly when requested & supported
                if writeEmbeddedMetadata {
                    embeddedSuccess = await Self.rewriteEmbeddedDateIfSupported(
                        at: currentURL,
                        kind: item.mediaKind,
                        isRaw: item.isRaw,
                        newDate: newDate
                    )
                    if embeddedSuccess {
                        embeddedUpdated += 1
                    }
                }

                // 2. Always update filesystem timestamps
                try FileManager.default.setAttributes(
                    [.creationDate: newDate, .modificationDate: newDate],
                    ofItemAtPath: currentURL.path
                )

                // 3. Optionally move file into the corrected `YYYY-MM-DD/` day folder
                if moveToDayFolders {
                    let targetDayKey = DateFormatters.dayKey(from: newDate)
                    let currentFolderName = currentURL.deletingLastPathComponent().lastPathComponent
                    if currentFolderName != targetDayKey {
                        let oldDir = currentURL.deletingLastPathComponent()
                        let destDir = rootURL.appendingPathComponent(targetDayKey, isDirectory: true)
                        let movedURL = try await Task.detached(priority: .userInitiated) {
                            try Self.moveFileSafely(from: currentURL, toDirectory: destDir)
                        }.value
                        touchedOldDirectories.insert(oldDir)
                        currentURL = movedURL
                        newRelativePath = "\(targetDayKey)/\(movedURL.lastPathComponent)"
                        movedFolders += 1

                        try? FileManager.default.setAttributes(
                            [.creationDate: newDate, .modificationDate: newDate],
                            ofItemAtPath: currentURL.path
                        )
                    }
                }

                // 4. Update TripStore metadata (and store customCaptureDate override for RAWs or when EXIF wasn't rewritten)
                let needsOverride = !embeddedSuccess
                if needsOverride {
                    rawOverrides += 1
                }
                tripStore.migrateItemAfterDateCorrection(
                    oldRelativePath: item.relativePath,
                    newRelativePath: newRelativePath,
                    customCaptureDate: needsOverride ? newDate : nil
                )
                if embeddedSuccess {
                    // Clear any stale override now that the file itself carries the authoritative date
                    tripStore.setCustomCaptureDate(nil, for: newRelativePath)
                }

                updated += 1
            } catch {
                errors.append("\(item.filename): \(error.localizedDescription)")
            }

            progress = DateCorrectionProgress(
                currentFilename: item.filename,
                completedCount: index + 1,
                totalCount: total
            )
        }

        // Remove any emptied old `YYYY-MM-DD` folders cleanly
        if moveToDayFolders {
            for dir in touchedOldDirectories {
                Self.removeDirectoryIfEmptyDayFolder(dir, rootURL: rootURL)
            }
        }

        tripStore.flushSaveImmediately()
        if updated > 0 {
            tripStore.scanLibrary()
        }

        return DateCorrectionReport(
            updatedCount: updated,
            embeddedMetadataUpdatedCount: embeddedUpdated,
            rawOverrideCount: rawOverrides,
            movedFolderCount: movedFolders,
            wasCancelled: wasCancelled,
            errors: errors
        )
    }

    // MARK: - Lossless Embedded Date Rewriting (ImageIO & AVFoundation)

    /// Rewrites embedded EXIF (JPEG/HEIC/PNG/TIFF) or QuickTime (MP4/MOV) capture dates losslessly.
    /// Returns `false` for vendor RAW files (e.g. Nikon NEF, DNG) so RAW originals are never altered destructively.
    nonisolated static func rewriteEmbeddedDateIfSupported(
        at url: URL,
        kind: MediaKind,
        isRaw: Bool,
        newDate: Date
    ) async -> Bool {
        switch kind {
        case .photo:
            guard !isRaw else { return false }
            return await Task.detached(priority: .userInitiated) {
                Self.rewritePhotoExifDateLossless(at: url, newDate: newDate)
            }.value
        case .video:
            return await rewriteVideoCreationDateLossless(at: url, newDate: newDate)
        }
    }

    private nonisolated static func rewritePhotoExifDateLossless(at url: URL, newDate: Date) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let uti = CGImageSourceGetType(source)
        else {
            return false
        }

        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(UUID().uuidString).memorybox-exif")
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        guard let destination = CGImageDestinationCreateWithURL(tempURL as CFURL, uti, 1, nil) else {
            return false
        }

        let exifDateStr = DateFormatters.exifDateString(from: newDate)
        let options: [CFString: Any] = [
            kCGImageDestinationDateTime: exifDateStr
        ]

        var cfError: Unmanaged<CFError>?
        let copied = CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &cfError)
        guard copied else {
            _ = cfError?.takeRetainedValue()
            return false
        }

        // Verify output is non-empty before replacing original
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path),
              let newSize = (attrs[.size] as? NSNumber)?.int64Value,
              newSize > 0
        else {
            return false
        }

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            return true
        } catch {
            return false
        }
    }

    @available(macOS, deprecated: 15.0, message: "Maintains macOS 14.0 deployment compatibility")
    private nonisolated static func rewriteVideoCreationDateLossless(at url: URL, newDate: Date) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            return false
        }

        let ext = url.pathExtension.lowercased()
        let fileType: AVFileType
        switch ext {
        case "mov": fileType = .mov
        case "m4v": fileType = .m4v
        default: fileType = .mp4
        }

        guard exportSession.supportedFileTypes.contains(fileType) else {
            return false
        }

        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        let existingMetadata = (try? await asset.load(.metadata)) ?? []
        var updatedMetadata: [AVMetadataItem] = existingMetadata.filter { item in
            item.commonKey != .commonKeyCreationDate
                && item.identifier != .commonIdentifierCreationDate
                && item.identifier != .quickTimeMetadataCreationDate
        }

        let dateItem = AVMutableMetadataItem()
        dateItem.identifier = .commonIdentifierCreationDate
        dateItem.value = DateFormatters.iso8601DateString(from: newDate) as NSString
        dateItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        updatedMetadata.append(dateItem)

        exportSession.outputURL = tempURL
        exportSession.outputFileType = fileType
        exportSession.metadata = updatedMetadata

        nonisolated(unsafe) let box = exportSession
        let succeeded: Bool = await withCheckedContinuation { continuation in
            box.exportAsynchronously {
                continuation.resume(returning: box.status == .completed)
            }
        }

        guard succeeded,
              let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path),
              let newSize = (attrs[.size] as? NSNumber)?.int64Value,
              newSize > 0
        else {
            return false
        }

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Folder Move Helpers

    private nonisolated static func moveFileSafely(from sourceURL: URL, toDirectory destDir: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let filename = sourceURL.lastPathComponent
        var candidate = destDir.appendingPathComponent(filename, isDirectory: false)
        if fm.fileExists(atPath: candidate.path) {
            let ns = filename as NSString
            let stem = ns.deletingPathExtension
            let ext = ns.pathExtension
            var suffix = 2
            while fm.fileExists(atPath: candidate.path) {
                let nextName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
                candidate = destDir.appendingPathComponent(nextName, isDirectory: false)
                suffix += 1
            }
        }

        try fm.moveItem(at: sourceURL, to: candidate)
        return candidate
    }

    private nonisolated static func removeDirectoryIfEmptyDayFolder(_ dir: URL, rootURL: URL) {
        let stdDir = dir.standardizedFileURL.path
        let stdRoot = rootURL.standardizedFileURL.path
        guard stdDir != stdRoot, stdDir.hasPrefix(stdRoot + "/") else { return }
        guard DateFormatters.date(fromDayKey: dir.lastPathComponent) != nil else { return }

        if let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ), contents.isEmpty {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Formats a human-readable Swiss-German summary of a time shift (e.g. «+2548 Tage, +3 Std., -15 Min.»).
    static func formatTimeOffset(_ seconds: TimeInterval) -> String {
        let rounded = Int(seconds.rounded())
        if rounded == 0 { return "Keine Verschiebung (0 Min.)" }
        let sign = rounded >= 0 ? "+" : "-"
        let absSecs = abs(rounded)
        let days = absSecs / 86_400
        let hours = (absSecs % 86_400) / 3600
        let minutes = (absSecs % 3600) / 60
        let secs = absSecs % 60

        var parts: [String] = []
        if days > 0 { parts.append("\(days) \(days == 1 ? "Tag" : "Tage")") }
        if hours > 0 { parts.append("\(hours) Std.") }
        if minutes > 0 { parts.append("\(minutes) Min.") }
        if parts.isEmpty && secs > 0 { parts.append("\(secs) Sek.") }
        return sign + parts.joined(separator: ", ")
    }
}
