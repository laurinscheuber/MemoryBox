import Foundation
import ImageCaptureCore

enum IngestError: LocalizedError {
    case missingSource(String)
    case sizeVerificationFailed(filename: String, expected: Int64, actual: Int64)
    case cancelled
    case ptpDeviceUnavailable
    case deleteFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingSource(let name):
            return "Quelldatei «\(name)» ist nicht mehr verfügbar."
        case .sizeVerificationFailed(let filename, let expected, let actual):
            return "Grössenprüfung fehlgeschlagen für «\(filename)» (erwartet: \(expected) Bytes, kopiert: \(actual) Bytes)."
        case .cancelled:
            return "Vorgang wurde abgebrochen."
        case .ptpDeviceUnavailable:
            return "Die USB-Kamera ist nicht mehr verbunden."
        case .deleteFailed(let detail):
            return "Löschen fehlgeschlagen: \(detail)"
        }
    }
}

struct CopiedMediaFile: Sendable {
    let item: DeviceMediaItem
    let destinationURL: URL
    let relativePath: String
    let captureDate: Date
}

struct CopyPhaseOutcome: Sendable {
    let verifiedImportedItems: [DeviceMediaItem]
    let copiedFiles: [CopiedMediaFile]
    let ignoredItems: [DeviceMediaItem]
    let wasCancelled: Bool
    let errors: [String]
}

struct DeletePhaseOutcome: Sendable {
    let deletedItemIDs: Set<String>
    let wasCancelled: Bool
    let errors: [String]
}

@MainActor
final class IngestService {
    private var activeProgress: Progress?
    private var isCancelRequested = false

    func cancelCurrentOperation() {
        isCancelRequested = true
        activeProgress?.cancel()
    }

    // MARK: - Phase 1: Copy & Verify

    func copyAndVerify(
        itemsToImport: [DeviceMediaItem],
        newlyIgnoredItems: [DeviceMediaItem],
        targetFolderURL: URL,
        cameraClockOffsetSeconds: TimeInterval = 0,
        deviceMonitor: DeviceMonitorService,
        tripStore: TripStore,
        onProgress: @escaping @MainActor (IngestProgress) -> Void
    ) async -> CopyPhaseOutcome {
        isCancelRequested = false
        activeProgress = nil

        var verifiedItems: [DeviceMediaItem] = []
        var copiedFiles: [CopiedMediaFile] = []
        var errors: [String] = []
        var wasCancelled = false

        let total = itemsToImport.count
        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryBoxStaging-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stagingRoot)
            activeProgress = nil
        }

        for (index, item) in itemsToImport.enumerated() {
            if isCancelRequested || Task.isCancelled {
                wasCancelled = true
                break
            }

            onProgress(
                IngestProgress(
                    phase: .copying,
                    currentFilename: item.filename,
                    completedCount: index,
                    totalCount: max(1, total)
                )
            )

            do {
                let copiedFile: CopiedMediaFile
                if let sourceURL = item.sourceURL {
                    copiedFile = try await copyAndVerifyVolumeItem(
                        item: item,
                        sourceURL: sourceURL,
                        targetFolderURL: targetFolderURL,
                        clockOffsetSeconds: cameraClockOffsetSeconds,
                        onVerifying: {
                            onProgress(
                                IngestProgress(
                                    phase: .verifying,
                                    currentFilename: item.filename,
                                    completedCount: index,
                                    totalCount: max(1, total)
                                )
                            )
                        }
                    )
                } else if let cameraFile = deviceMonitor.cameraFile(for: item.id) {
                    copiedFile = try await downloadAndVerifyPTPItem(
                        item: item,
                        cameraFile: cameraFile,
                        stagingRoot: stagingRoot,
                        targetFolderURL: targetFolderURL,
                        clockOffsetSeconds: cameraClockOffsetSeconds,
                        onVerifying: {
                            onProgress(
                                IngestProgress(
                                    phase: .verifying,
                                    currentFilename: item.filename,
                                    completedCount: index,
                                    totalCount: max(1, total)
                                )
                            )
                        }
                    )
                } else {
                    throw IngestError.missingSource(item.filename)
                }

                // If the user configured a camera clock correction, apply it to the local copy (never touching camera card)
                if abs(cameraClockOffsetSeconds) >= 1 {
                    let rewritten = await DateCorrectionService.rewriteEmbeddedDateIfSupported(
                        at: copiedFile.destinationURL,
                        kind: item.mediaKind,
                        isRaw: item.isRaw,
                        newDate: copiedFile.captureDate
                    )
                    try? FileManager.default.setAttributes(
                        [.creationDate: copiedFile.captureDate, .modificationDate: copiedFile.captureDate],
                        ofItemAtPath: copiedFile.destinationURL.path
                    )
                    if !rewritten {
                        tripStore.setCustomCaptureDate(copiedFile.captureDate, for: copiedFile.relativePath)
                    }
                }

                verifiedItems.append(item)
                copiedFiles.append(copiedFile)
                tripStore.recordImportedKeys([item.importKey])
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch IngestError.cancelled {
                wasCancelled = true
                break
            } catch {
                errors.append("\(item.filename): \(error.localizedDescription)")
            }

            onProgress(
                IngestProgress(
                    phase: .copying,
                    currentFilename: item.filename,
                    completedCount: index + 1,
                    totalCount: max(1, total)
                )
            )
        }

        if !wasCancelled && !newlyIgnoredItems.isEmpty {
            tripStore.recordIgnoredKeys(newlyIgnoredItems.map(\.importKey))
        }

        return CopyPhaseOutcome(
            verifiedImportedItems: verifiedItems,
            copiedFiles: copiedFiles,
            ignoredItems: wasCancelled ? [] : newlyIgnoredItems,
            wasCancelled: wasCancelled,
            errors: errors
        )
    }

    // MARK: - Phase 2: Delete from Device (after confirmation)

    func deleteFromDevice(
        device: ConnectedDevice,
        itemsToDelete: [DeviceMediaItem],
        deviceMonitor: DeviceMonitorService,
        onProgress: @escaping @MainActor (IngestProgress) -> Void
    ) async -> DeletePhaseOutcome {
        guard !itemsToDelete.isEmpty else {
            return DeletePhaseOutcome(deletedItemIDs: [], wasCancelled: false, errors: [])
        }

        isCancelRequested = false
        activeProgress = nil
        defer { activeProgress = nil }

        switch device.transport {
        case .volume:
            return await deleteVolumeItems(itemsToDelete, onProgress: onProgress)
        case .ptp:
            return await deletePTPItems(
                device: device,
                itemsToDelete: itemsToDelete,
                deviceMonitor: deviceMonitor,
                onProgress: onProgress
            )
        }
    }

    // MARK: - Volume Copy + Exact Byte Verification

    private func copyAndVerifyVolumeItem(
        item: DeviceMediaItem,
        sourceURL: URL,
        targetFolderURL: URL,
        clockOffsetSeconds: TimeInterval,
        onVerifying: @escaping @MainActor () -> Void
    ) async throws -> CopiedMediaFile {
        let baseDate: Date
        if let existing = item.captureDate {
            baseDate = existing
        } else {
            let meta = await MetadataService.extractMetadata(for: sourceURL, kind: item.mediaKind)
            baseDate = meta.captureDate ?? MetadataService.fallbackFileDate(for: sourceURL) ?? Date()
        }
        let captureDate = baseDate.addingTimeInterval(clockOffsetSeconds)

        let dayFolderName = DateFormatters.dayKey(from: captureDate)
        let dayFolderURL = targetFolderURL.appendingPathComponent(dayFolderName, isDirectory: true)
        let expectedSize = item.fileSize

        let finalURL: URL = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw IngestError.missingSource(item.filename)
            }
            let sourceSize = try Self.fileSizeBytes(at: sourceURL)
            let authoritativeExpectedSize = sourceSize > 0 ? sourceSize : expectedSize

            try fm.createDirectory(at: dayFolderURL, withIntermediateDirectories: true)

            let finalURL = Self.resolveDestinationURL(
                in: dayFolderURL,
                filename: item.filename,
                expectedSize: authoritativeExpectedSize
            )

            // If an identical-size file already exists at the target path, verify and accept safely
            if fm.fileExists(atPath: finalURL.path),
               let existingSize = try? Self.fileSizeBytes(at: finalURL),
               existingSize == authoritativeExpectedSize,
               existingSize > 0
            {
                return finalURL
            }

            let tempDestURL = dayFolderURL.appendingPathComponent(".\(UUID().uuidString).memorybox-tmp")
            defer {
                if fm.fileExists(atPath: tempDestURL.path) {
                    try? fm.removeItem(at: tempDestURL)
                }
            }

            try fm.copyItem(at: sourceURL, to: tempDestURL)

            await onVerifying()

            let copiedSize = try Self.fileSizeBytes(at: tempDestURL)
            guard copiedSize == authoritativeExpectedSize, copiedSize > 0 else {
                throw IngestError.sizeVerificationFailed(
                    filename: item.filename,
                    expected: authoritativeExpectedSize,
                    actual: copiedSize
                )
            }

            try fm.moveItem(at: tempDestURL, to: finalURL)

            let finalSize = try Self.fileSizeBytes(at: finalURL)
            guard finalSize == authoritativeExpectedSize else {
                throw IngestError.sizeVerificationFailed(
                    filename: item.filename,
                    expected: authoritativeExpectedSize,
                    actual: finalSize
                )
            }

            try? fm.setAttributes(
                [.creationDate: captureDate, .modificationDate: captureDate],
                ofItemAtPath: finalURL.path
            )
            return finalURL
        }.value

        return CopiedMediaFile(
            item: item,
            destinationURL: finalURL,
            relativePath: "\(dayFolderName)/\(finalURL.lastPathComponent)",
            captureDate: captureDate
        )
    }

    // MARK: - PTP Download + Exact Byte Verification

    private func downloadAndVerifyPTPItem(
        item: DeviceMediaItem,
        cameraFile: ICCameraFile,
        stagingRoot: URL,
        targetFolderURL: URL,
        clockOffsetSeconds: TimeInterval,
        onVerifying: @escaping @MainActor () -> Void
    ) async throws -> CopiedMediaFile {
        if isCancelRequested || Task.isCancelled {
            throw IngestError.cancelled
        }

        let tempFilename = "\(UUID().uuidString)_\(item.filename)"
        let downloadedURL: URL = try await withCheckedThrowingContinuation { continuation in
            let options: [ICDownloadOption: Any] = [
                .downloadsDirectoryURL: stagingRoot,
                .saveAsFilename: tempFilename,
                .overwrite: NSNumber(value: true)
            ]
            let progress = cameraFile.requestDownload(options: options) { savedName, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let actualName = savedName ?? tempFilename
                let url = stagingRoot.appendingPathComponent(actualName, isDirectory: false)
                continuation.resume(returning: url)
            }
            self.activeProgress = progress
        }
        self.activeProgress = nil

        if isCancelRequested || Task.isCancelled {
            try? FileManager.default.removeItem(at: downloadedURL)
            throw IngestError.cancelled
        }

        onVerifying()

        let expectedSize = item.fileSize > 0 ? item.fileSize : Int64(cameraFile.fileSize)
        let stagedSize = try Self.fileSizeBytes(at: downloadedURL)
        if expectedSize > 0 && stagedSize != expectedSize {
            try? FileManager.default.removeItem(at: downloadedURL)
            throw IngestError.sizeVerificationFailed(
                filename: item.filename,
                expected: expectedSize,
                actual: stagedSize
            )
        }

        // Read authoritative EXIF/QuickTime date from the downloaded file
        let metadata = await MetadataService.extractMetadata(for: downloadedURL, kind: item.mediaKind)
        let baseDate = metadata.captureDate ?? item.captureDate ?? Date()
        let captureDate = baseDate.addingTimeInterval(clockOffsetSeconds)
        let dayFolderName = DateFormatters.dayKey(from: captureDate)
        let dayFolderURL = targetFolderURL.appendingPathComponent(dayFolderName, isDirectory: true)

        let finalURL: URL = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: dayFolderURL, withIntermediateDirectories: true)

            let finalURL = Self.resolveDestinationURL(
                in: dayFolderURL,
                filename: item.filename,
                expectedSize: stagedSize
            )

            if fm.fileExists(atPath: finalURL.path),
               let existingSize = try? Self.fileSizeBytes(at: finalURL),
               existingSize == stagedSize,
               existingSize > 0
            {
                try? fm.removeItem(at: downloadedURL)
                return finalURL
            }

            try fm.moveItem(at: downloadedURL, to: finalURL)

            let finalSize = try Self.fileSizeBytes(at: finalURL)
            guard finalSize == stagedSize && (expectedSize <= 0 || finalSize == expectedSize) else {
                try? fm.removeItem(at: finalURL)
                throw IngestError.sizeVerificationFailed(
                    filename: item.filename,
                    expected: expectedSize > 0 ? expectedSize : stagedSize,
                    actual: finalSize
                )
            }

            try? fm.setAttributes(
                [.creationDate: captureDate, .modificationDate: captureDate],
                ofItemAtPath: finalURL.path
            )
            return finalURL
        }.value

        return CopiedMediaFile(
            item: item,
            destinationURL: finalURL,
            relativePath: "\(dayFolderName)/\(finalURL.lastPathComponent)",
            captureDate: captureDate
        )
    }

    // MARK: - Deletion Implementations

    private func deleteVolumeItems(
        _ items: [DeviceMediaItem],
        onProgress: @escaping @MainActor (IngestProgress) -> Void
    ) async -> DeletePhaseOutcome {
        var deletedIDs = Set<String>()
        var errors: [String] = []
        var wasCancelled = false
        let total = items.count

        for (index, item) in items.enumerated() {
            if isCancelRequested || Task.isCancelled {
                wasCancelled = true
                break
            }

            onProgress(
                IngestProgress(
                    phase: .deleting,
                    currentFilename: item.filename,
                    completedCount: index,
                    totalCount: max(1, total)
                )
            )

            guard let url = item.sourceURL else {
                errors.append("\(item.filename): Kein Dateipfad vorhanden.")
                continue
            }

            do {
                try await Task.detached(priority: .userInitiated) {
                    if FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.removeItem(at: url)
                    }
                }.value
                deletedIDs.insert(item.id)
            } catch {
                errors.append("Löschen von \(item.filename) fehlgeschlagen: \(error.localizedDescription)")
            }

            onProgress(
                IngestProgress(
                    phase: .deleting,
                    currentFilename: item.filename,
                    completedCount: index + 1,
                    totalCount: max(1, total)
                )
            )
        }

        return DeletePhaseOutcome(deletedItemIDs: deletedIDs, wasCancelled: wasCancelled, errors: errors)
    }

    private func deletePTPItems(
        device: ConnectedDevice,
        itemsToDelete: [DeviceMediaItem],
        deviceMonitor: DeviceMonitorService,
        onProgress: @escaping @MainActor (IngestProgress) -> Void
    ) async -> DeletePhaseOutcome {
        guard let camera = deviceMonitor.cameraDevice(for: device.id) else {
            return DeletePhaseOutcome(
                deletedItemIDs: [],
                wasCancelled: false,
                errors: [IngestError.ptpDeviceUnavailable.localizedDescription]
            )
        }

        var cameraItems: [ICCameraItem] = []
        var idByObjectIdentifier: [ObjectIdentifier: String] = [:]
        var missingErrors: [String] = []

        for item in itemsToDelete {
            if let file = deviceMonitor.cameraFile(for: item.id) {
                cameraItems.append(file)
                idByObjectIdentifier[ObjectIdentifier(file)] = item.id
            } else {
                missingErrors.append("\(item.filename): Auf der Kamera nicht mehr gefunden.")
            }
        }

        guard !cameraItems.isEmpty else {
            return DeletePhaseOutcome(deletedItemIDs: [], wasCancelled: false, errors: missingErrors)
        }

        onProgress(
            IngestProgress(
                phase: .deleting,
                currentFilename: "\(cameraItems.count) Dateien auf \(device.name)",
                completedCount: 0,
                totalCount: cameraItems.count
            )
        )

        let lookup = idByObjectIdentifier
        let outcome: DeletePhaseOutcome = await withCheckedContinuation { continuation in
            var perItemFailures: [String] = []

            let progress = camera.requestDeleteFiles(
                cameraItems,
                deleteFailed: { errorDict in
                    for (_, failedItem) in errorDict {
                        let name = failedItem.name ?? "Unbekannt"
                        perItemFailures.append("Löschen von \(name) abgelehnt oder fehlgeschlagen.")
                    }
                },
                completion: { result, error in
                    var deletedIDs = Set<String>()
                    if let succeeded = result[.successful] {
                        for item in succeeded {
                            if let mappedID = lookup[ObjectIdentifier(item)] {
                                deletedIDs.insert(mappedID)
                            }
                        }
                    }

                    let canceledCount = result[.canceled]?.count ?? 0
                    var allErrors = missingErrors + perItemFailures
                    if let error, canceledCount == 0, deletedIDs.count < cameraItems.count {
                        allErrors.append(error.localizedDescription)
                    }

                    continuation.resume(
                        returning: DeletePhaseOutcome(
                            deletedItemIDs: deletedIDs,
                            wasCancelled: canceledCount > 0,
                            errors: allErrors
                        )
                    )
                }
            )
            self.activeProgress = progress
        }

        onProgress(
            IngestProgress(
                phase: .deleting,
                currentFilename: device.name,
                completedCount: cameraItems.count,
                totalCount: cameraItems.count
            )
        )

        return outcome
    }

    // MARK: - File Helpers

    private nonisolated static func fileSizeBytes(at url: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        if let number = attrs[.size] as? NSNumber {
            return number.int64Value
        }
        return 0
    }

    /// Returns `<dir>/<filename>` if free or identical-size; otherwise generates `<stem>_2.<ext>`, `<stem>_3.<ext>`, ...
    private nonisolated static func resolveDestinationURL(
        in directory: URL,
        filename: String,
        expectedSize: Int64
    ) -> URL {
        let fm = FileManager.default
        let primaryURL = directory.appendingPathComponent(filename, isDirectory: false)
        if !fm.fileExists(atPath: primaryURL.path) {
            return primaryURL
        }
        if let existingSize = try? fileSizeBytes(at: primaryURL),
           existingSize == expectedSize,
           expectedSize > 0
        {
            return primaryURL
        }

        let nsName = filename as NSString
        let stem = nsName.deletingPathExtension
        let ext = nsName.pathExtension

        var suffix = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
            let candidateURL = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fm.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
            if let existingSize = try? fileSizeBytes(at: candidateURL),
               existingSize == expectedSize,
               expectedSize > 0
            {
                return candidateURL
            }
            suffix += 1
        }
    }
}
