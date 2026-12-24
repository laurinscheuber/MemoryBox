import Foundation
import Observation

struct QuickDropReport: Identifiable, Sendable {
    let id = UUID()
    let importedMediaCount: Int
    let importedGPXCount: Int
    let skippedDuplicateCount: Int
    let errors: [String]
}

@MainActor
@Observable
final class QuickDropImportService {
    private(set) var isImporting: Bool = false
    private(set) var statusText: String = ""
    var lastReport: QuickDropReport?

    func importDroppedURLs(_ urls: [URL], into tripStore: TripStore) {
        guard !isImporting, !urls.isEmpty else { return }
        guard let targetRoot = tripStore.targetFolderURL else {
            lastReport = QuickDropReport(
                importedMediaCount: 0,
                importedGPXCount: 0,
                skippedDuplicateCount: 0,
                errors: ["Bitte wähle zuerst links eine Reise-Ablage aus, bevor du Dateien hineinziehst."]
            )
            return
        }

        isImporting = true
        statusText = "Prüfe abgelegte Dateien…"

        Task { [weak self] in
            guard let self else { return }
            let collected = await Task.detached(priority: .userInitiated) {
                Self.collectFiles(from: urls)
            }.value

            var importedMedia = 0
            var importedGPX = 0
            var skippedDuplicates = 0
            var errors: [String] = []
            var importedKeys: [String] = []

            for gpxURL in collected.gpxFiles {
                self.statusText = "Importiere GPX-Track \(gpxURL.lastPathComponent)…"
                do {
                    let track = try GPXService.parseGPX(at: gpxURL)
                    tripStore.addGPXTrack(track)
                    importedGPX += 1
                } catch {
                    errors.append("\(gpxURL.lastPathComponent): \(error.localizedDescription)")
                }
            }

            let rootPath = targetRoot.standardizedFileURL.path + "/"
            for (idx, entry) in collected.mediaFiles.enumerated() {
                self.statusText = "Importiere \(idx + 1)/\(collected.mediaFiles.count): \(entry.url.lastPathComponent)"
                if entry.url.standardizedFileURL.path.hasPrefix(rootPath) {
                    skippedDuplicates += 1
                    continue
                }

                let meta = await MetadataService.extractMetadata(for: entry.url, kind: entry.kind)
                let captureDate = meta.captureDate ?? MetadataService.fallbackFileDate(for: entry.url) ?? Date()
                let key = ImportKeyBuilder.makeKey(
                    filename: entry.url.lastPathComponent,
                    fileSize: entry.fileSize,
                    captureDate: captureDate
                )

                if tripStore.isKnown(importKey: key) {
                    skippedDuplicates += 1
                    continue
                }

                let dayFolderName = DateFormatters.dayKey(from: captureDate)
                let destDir = targetRoot.appendingPathComponent(dayFolderName, isDirectory: true)

                do {
                    let copiedOK = try await Task.detached(priority: .userInitiated) {
                        try Self.copyAndVerifyFile(
                            from: entry.url,
                            expectedSize: entry.fileSize,
                            toDirectory: destDir,
                            captureDate: captureDate
                        )
                    }.value
                    if copiedOK {
                        importedKeys.append(key)
                        importedMedia += 1
                    }
                } catch {
                    errors.append("\(entry.url.lastPathComponent): \(error.localizedDescription)")
                }
            }

            if !importedKeys.isEmpty {
                tripStore.recordImportedKeys(importedKeys)
            }
            if importedMedia > 0 {
                tripStore.scanLibrary()
            }

            self.isImporting = false
            self.statusText = ""
            self.lastReport = QuickDropReport(
                importedMediaCount: importedMedia,
                importedGPXCount: importedGPX,
                skippedDuplicateCount: skippedDuplicates,
                errors: errors
            )
        }
    }

    private nonisolated static func collectFiles(from droppedURLs: [URL]) -> (mediaFiles: [(url: URL, kind: MediaKind, fileSize: Int64)], gpxFiles: [URL]) {
        let fm = FileManager.default
        var mediaFiles: [(URL, MediaKind, Int64)] = []
        var gpxFiles: [URL] = []

        func inspectFile(_ fileURL: URL) {
            let ext = fileURL.pathExtension.lowercased()
            if ext == "gpx" {
                gpxFiles.append(fileURL)
                return
            }
            guard let kind = MediaKind.detect(from: fileURL.lastPathComponent) else { return }
            let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            mediaFiles.append((fileURL, kind, size))
        }

        for url in droppedURLs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    while let next = enumerator.nextObject() as? URL {
                        if (try? next.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                            inspectFile(next)
                        }
                    }
                }
            } else {
                inspectFile(url)
            }
        }
        return (mediaFiles, gpxFiles)
    }

    private nonisolated static func copyAndVerifyFile(
        from sourceURL: URL,
        expectedSize: Int64,
        toDirectory destDir: URL,
        captureDate: Date
    ) throws -> Bool {
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let filename = sourceURL.lastPathComponent
        var destURL = destDir.appendingPathComponent(filename, isDirectory: false)
        if fm.fileExists(atPath: destURL.path) {
            let ns = filename as NSString
            let stem = ns.deletingPathExtension
            let ext = ns.pathExtension
            var suffix = 2
            while fm.fileExists(atPath: destURL.path) {
                let candidateName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
                destURL = destDir.appendingPathComponent(candidateName, isDirectory: false)
                suffix += 1
            }
        }

        try fm.copyItem(at: sourceURL, to: destURL)
        let copiedSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? NSNumber)?.int64Value ?? -1
        guard copiedSize == expectedSize else {
            try? fm.removeItem(at: destURL)
            throw NSError(
                domain: "MemoryBox.DropImport",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Dateigrösse nach dem Kopieren stimmt nicht überein."]
            )
        }

        try? fm.setAttributes(
            [.creationDate: captureDate, .modificationDate: captureDate],
            ofItemAtPath: destURL.path
        )
        return true
    }
}
