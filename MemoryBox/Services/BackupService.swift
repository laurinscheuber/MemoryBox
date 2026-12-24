import Foundation
import Observation

struct BackupProgress: Sendable, Equatable {
    var currentFilename: String
    var completedCount: Int
    var totalCount: Int

    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalCount)))
    }
}

struct BackupReport: Identifiable, Sendable {
    let id = UUID()
    let copiedCount: Int
    let skippedAlreadySyncedCount: Int
    let wasCancelled: Bool
    let destinationName: String
    let errors: [String]
}

@MainActor
@Observable
final class BackupService {
    private(set) var isBackingUp: Bool = false
    private(set) var progress: BackupProgress?
    var lastReport: BackupReport?

    private var cancelRequested = false
    private var backupTask: Task<Void, Never>?

    func startBackup(tripStore: TripStore) {
        guard !isBackingUp else { return }
        guard let sourceRoot = tripStore.targetFolderURL,
              let backupRoot = tripStore.backupFolderURL
        else { return }

        // Ensure latest trip-data.json is written before mirroring
        tripStore.flushSaveImmediately()

        isBackingUp = true
        cancelRequested = false

        backupTask = Task { [weak self] in
            guard let self else { return }
            let report = await self.performMirror(sourceRoot: sourceRoot, backupRoot: backupRoot)
            self.isBackingUp = false
            self.progress = nil
            self.lastReport = report
        }
    }

    func cancelBackup() {
        cancelRequested = true
        backupTask?.cancel()
    }

    private func performMirror(sourceRoot: URL, backupRoot: URL) async -> BackupReport {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: backupRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return BackupReport(
                copiedCount: 0,
                skippedAlreadySyncedCount: 0,
                wasCancelled: false,
                destinationName: backupRoot.lastPathComponent,
                errors: ["Der Backup-Ordner «\(backupRoot.path)» ist nicht erreichbar. Ist die Backup-SSD angeschlossen?"]
            )
        }

        let filesToCheck = await Task.detached(priority: .userInitiated) {
            Self.collectSourceFiles(in: sourceRoot)
        }.value

        let total = filesToCheck.count
        var copied = 0
        var skipped = 0
        var errors: [String] = []
        var wasCancelled = false

        for (index, entry) in filesToCheck.enumerated() {
            if cancelRequested || Task.isCancelled {
                wasCancelled = true
                break
            }

            let filename = entry.url.lastPathComponent
            progress = BackupProgress(
                currentFilename: filename,
                completedCount: index,
                totalCount: max(1, total)
            )

            let destURL = backupRoot.appendingPathComponent(entry.relativePath, isDirectory: false)
            let isMetadataJSON = (entry.relativePath == TripStore.dataFilename)

            do {
                let didCopy: Bool = try await Task.detached(priority: .userInitiated) {
                    try Self.copyIfNeeded(
                        sourceURL: entry.url,
                        destinationURL: destURL,
                        expectedSize: entry.fileSize,
                        alwaysOverwrite: isMetadataJSON
                    )
                }.value

                if didCopy {
                    copied += 1
                } else {
                    skipped += 1
                }
            } catch {
                errors.append("\(entry.relativePath): \(error.localizedDescription)")
            }

            progress = BackupProgress(
                currentFilename: filename,
                completedCount: index + 1,
                totalCount: max(1, total)
            )
        }

        return BackupReport(
            copiedCount: copied,
            skippedAlreadySyncedCount: skipped,
            wasCancelled: wasCancelled,
            destinationName: backupRoot.lastPathComponent,
            errors: errors
        )
    }

    private nonisolated static func collectSourceFiles(in rootURL: URL) -> [(url: URL, relativePath: String, fileSize: Int64)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isHiddenKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let rootPath = rootURL.standardizedFileURL.path
        var results: [(URL, String, Int64)] = []
        while let element = enumerator.nextObject() {
            guard let fileURL = element as? URL else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true
            else { continue }

            let name = fileURL.lastPathComponent
            let isTripData = (name == TripStore.dataFilename)
            guard isTripData || MediaKind.detect(from: name) != nil else { continue }

            let fullPath = fileURL.standardizedFileURL.path
            let relPath = fullPath.hasPrefix(rootPath + "/")
                ? String(fullPath.dropFirst(rootPath.count + 1))
                : name
            results.append((fileURL, relPath, Int64(values.fileSize ?? 0)))
        }
        return results
    }

    private nonisolated static func copyIfNeeded(
        sourceURL: URL,
        destinationURL: URL,
        expectedSize: Int64,
        alwaysOverwrite: Bool
    ) throws -> Bool {
        let fm = FileManager.default
        let parent = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        if !alwaysOverwrite, fm.fileExists(atPath: destinationURL.path) {
            if let attrs = try? fm.attributesOfItem(atPath: destinationURL.path),
               let destSize = (attrs[.size] as? NSNumber)?.int64Value,
               destSize == expectedSize,
               destSize > 0
            {
                return false
            }
        }

        let tempURL = parent.appendingPathComponent(".\(UUID().uuidString).memorybox-bak")
        defer {
            if fm.fileExists(atPath: tempURL.path) {
                try? fm.removeItem(at: tempURL)
            }
        }

        try fm.copyItem(at: sourceURL, to: tempURL)

        let copiedAttrs = try fm.attributesOfItem(atPath: tempURL.path)
        let copiedSize = (copiedAttrs[.size] as? NSNumber)?.int64Value ?? 0
        guard copiedSize == expectedSize else {
            throw NSError(
                domain: "MemoryBox.Backup",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Grössenprüfung fehlgeschlagen (erwartet \(expectedSize), kopiert \(copiedSize) Bytes)."]
            )
        }

        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempURL, to: destinationURL)
        return true
    }
}
