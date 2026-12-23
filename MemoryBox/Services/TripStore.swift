import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class TripStore {
    static let targetFolderDefaultsKey = "MemoryBox.targetFolderPath"
    static let dataFilename = "trip-data.json"

    private(set) var targetFolderURL: URL?
    private(set) var tripData: TripData = TripData()
    private(set) var libraryItems: [LibraryMediaItem] = []
    private(set) var isScanningLibrary: Bool = false
    private(set) var lastSaveError: String?
    private(set) var lastSavedAt: Date?

    private var importedKeySet: Set<String> = []
    private var ignoredKeySet: Set<String> = []
    private var applePhotosSyncedPathSet: Set<String> = []
    private var saveDebounceTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var terminateObserver: NSObjectProtocol?

    init() {
        restoreSavedTargetFolder()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushSaveImmediately()
            }
        }
    }

    var targetFolderName: String {
        targetFolderURL?.lastPathComponent ?? "Kein Zielordner gewählt"
    }

    var dataFileURL: URL? {
        targetFolderURL?.appendingPathComponent(Self.dataFilename, isDirectory: false)
    }

    var availableCameraModels: [String] {
        let models = Set(libraryItems.compactMap { $0.exif.displayCameraName })
        return models.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var favoriteCount: Int {
        libraryItems.reduce(0) { count, item in
            count + (isFavorite(relativePath: item.relativePath) ? 1 : 0)
        }
    }

    // MARK: - Target Folder Management

    func restoreSavedTargetFolder() {
        guard let savedPath = UserDefaults.standard.string(forKey: Self.targetFolderDefaultsKey),
              !savedPath.isEmpty
        else { return }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: savedPath, isDirectory: &isDir), isDir.boolValue {
            setTargetFolder(URL(fileURLWithPath: savedPath, isDirectory: true), persist: false)
        }
    }

    func chooseTargetFolder() {
        let panel = NSOpenPanel()
        panel.title = "Zielordner für Reise wählen"
        panel.message = "Wähle einen lokalen Projektordner (z. B. «Südafrika 2026»), in dem Fotos, Videos und trip-data.json gespeichert werden."
        panel.prompt = "Ordner wählen"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = targetFolderURL {
            panel.directoryURL = current
        }

        if panel.runModal() == .OK, let url = panel.url {
            setTargetFolder(url, persist: true)
        }
    }

    func setTargetFolder(_ url: URL, persist: Bool = true) {
        flushSaveImmediately()
        targetFolderURL = url
        if persist {
            UserDefaults.standard.set(url.path, forKey: Self.targetFolderDefaultsKey)
        }
        loadTripData()
        scanLibrary()
    }

    func revealTargetFolderInFinder() {
        guard let url = targetFolderURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Persistence (`trip-data.json`)

    func loadTripData() {
        guard let fileURL = dataFileURL else {
            tripData = TripData()
            rebuildKeySets()
            return
        }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            tripData = TripData()
            rebuildKeySets()
            return
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode(TripData.self, from: data)
            tripData = decoded
            rebuildKeySets()
            lastSaveError = nil
        } catch {
            lastSaveError = "Fehler beim Laden von \(Self.dataFilename): \(error.localizedDescription)"
            tripData = TripData()
            rebuildKeySets()
        }
    }

    func scheduleSave() {
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.writeTripDataToDisk()
        }
    }

    func flushSaveImmediately() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        guard targetFolderURL != nil else { return }
        writeTripDataToDisk()
    }

    private func writeTripDataToDisk() {
        guard let fileURL = dataFileURL else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(tripData)
            try data.write(to: fileURL, options: [.atomic])
            lastSaveError = nil
            lastSavedAt = Date()
        } catch {
            lastSaveError = "Speichern von \(Self.dataFilename) fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    private func rebuildKeySets() {
        importedKeySet = Set(tripData.importedKeys)
        ignoredKeySet = Set(tripData.ignoredKeys)
        applePhotosSyncedPathSet = Set(tripData.applePhotosSyncedPaths)
    }

    // MARK: - Apple Photos Sync Tracking & Preferences

    /// Returns the configured Apple Photos album name, defaulting to the trip folder name when unset (`nil`).
    /// Returns `nil` when explicitly set to empty string (Mediathek ohne Album).
    var effectiveApplePhotosAlbumName: String? {
        if let configured = tripData.applePhotosAlbumName {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return targetFolderURL?.lastPathComponent
    }

    var applePhotosRawMode: ApplePhotosRawMode {
        tripData.applePhotosRawMode
    }

    func setApplePhotosAlbumName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tripData.applePhotosAlbumName != trimmed else { return }
        tripData.applePhotosAlbumName = trimmed
        scheduleSave()
    }

    func setApplePhotosRawMode(_ mode: ApplePhotosRawMode) {
        guard tripData.applePhotosRawMode != mode else { return }
        tripData.applePhotosRawMode = mode
        scheduleSave()
    }

    func isSyncedToApplePhotos(relativePath: String) -> Bool {
        applePhotosSyncedPathSet.contains(relativePath)
    }

    func recordApplePhotosSynced(relativePaths: [String]) {
        var changed = false
        for path in relativePaths {
            if applePhotosSyncedPathSet.insert(path).inserted {
                changed = true
            }
        }
        guard changed else { return }
        tripData.applePhotosSyncedPaths = applePhotosSyncedPathSet.sorted()
        flushSaveImmediately()
    }

    func unsyncedApplePhotosItems(from items: [LibraryMediaItem]) -> [LibraryMediaItem] {
        items.filter { item in
            if applePhotosSyncedPathSet.contains(item.relativePath) {
                return false
            }
            if tripData.applePhotosRawMode == .skipRaw && item.mediaKind == .photo && item.isRaw {
                return false
            }
            return true
        }
    }

    // MARK: - Duplicate History

    func historyStatus(for importKey: String) -> DeviceHistoryStatus {
        if importedKeySet.contains(importKey) {
            return .alreadyImported
        }
        if ignoredKeySet.contains(importKey) {
            return .previouslyIgnored
        }
        return .new
    }

    func isKnown(importKey: String) -> Bool {
        importedKeySet.contains(importKey) || ignoredKeySet.contains(importKey)
    }

    func recordImportedKeys(_ keys: [String]) {
        var changed = false
        for key in keys {
            if ignoredKeySet.remove(key) != nil {
                changed = true
            }
            if importedKeySet.insert(key).inserted {
                changed = true
            }
        }
        guard changed else { return }
        tripData.importedKeys = importedKeySet.sorted()
        tripData.ignoredKeys = ignoredKeySet.sorted()
        flushSaveImmediately()
    }

    func recordIgnoredKeys(_ keys: [String]) {
        var changed = false
        for key in keys {
            if !importedKeySet.contains(key), ignoredKeySet.insert(key).inserted {
                changed = true
            }
        }
        guard changed else { return }
        tripData.ignoredKeys = ignoredKeySet.sorted()
        flushSaveImmediately()
    }

    func unignoreKey(_ key: String) {
        guard ignoredKeySet.remove(key) != nil else { return }
        tripData.ignoredKeys = ignoredKeySet.sorted()
        scheduleSave()
    }

    // MARK: - Day Metadata

    func dayMetadata(for dayKey: String) -> DayMetadata {
        tripData.days[dayKey] ?? DayMetadata()
    }

    func updateDayLocation(_ location: String, for dayKey: String) {
        var meta = tripData.days[dayKey] ?? DayMetadata()
        guard meta.location != location else { return }
        meta.location = location
        storeDayMetadata(meta, for: dayKey)
    }

    func updateDayTitle(_ title: String, for dayKey: String) {
        var meta = tripData.days[dayKey] ?? DayMetadata()
        guard meta.title != title else { return }
        meta.title = title
        storeDayMetadata(meta, for: dayKey)
    }

    func updateDayNote(_ note: String, for dayKey: String) {
        var meta = tripData.days[dayKey] ?? DayMetadata()
        guard meta.note != note else { return }
        meta.note = note
        storeDayMetadata(meta, for: dayKey)
    }

    private func storeDayMetadata(_ meta: DayMetadata, for dayKey: String) {
        if meta.isEmpty {
            tripData.days.removeValue(forKey: dayKey)
        } else {
            tripData.days[dayKey] = meta
        }
        scheduleSave()
    }

    // MARK: - Item Metadata (Favorites & Notes)

    func itemMetadata(for relativePath: String) -> MediaItemMetadata {
        tripData.items[relativePath] ?? MediaItemMetadata()
    }

    func isFavorite(relativePath: String) -> Bool {
        tripData.items[relativePath]?.isFavorite ?? false
    }

    func toggleFavorite(for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        meta.isFavorite.toggle()
        storeItemMetadata(meta, for: relativePath)
    }

    func updateItemNote(_ note: String, for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        guard meta.note != note else { return }
        meta.note = note
        storeItemMetadata(meta, for: relativePath)
    }

    private func storeItemMetadata(_ meta: MediaItemMetadata, for relativePath: String) {
        if meta.isEmpty {
            tripData.items.removeValue(forKey: relativePath)
        } else {
            tripData.items[relativePath] = meta
        }
        scheduleSave()
    }

    // MARK: - Library Recursive Scan

    func scanLibrary() {
        scanTask?.cancel()
        guard let rootURL = targetFolderURL else {
            libraryItems = []
            isScanningLibrary = false
            return
        }

        isScanningLibrary = true
        scanTask = Task { [weak self] in
            let scanned = await Self.performLibraryScan(rootURL: rootURL)
            guard !Task.isCancelled else { return }
            self?.libraryItems = scanned
            self?.isScanningLibrary = false
        }
    }

    private nonisolated static func collectLibraryFiles(in rootURL: URL) -> [(url: URL, relativePath: String, kind: MediaKind, fileSize: Int64)] {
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
        var results: [(URL, String, MediaKind, Int64)] = []
        while let element = enumerator.nextObject() {
            guard let fileURL = element as? URL else { continue }
            guard let resourceValues = try? fileURL.resourceValues(forKeys: Set(keys)),
                  resourceValues.isRegularFile == true
            else { continue }

            let filename = fileURL.lastPathComponent
            guard let kind = MediaKind.detect(from: filename) else { continue }

            let fullPath = fileURL.standardizedFileURL.path
            let relativePath: String
            if fullPath.hasPrefix(rootPath + "/") {
                relativePath = String(fullPath.dropFirst(rootPath.count + 1))
            } else {
                relativePath = filename
            }
            let size = Int64(resourceValues.fileSize ?? 0)
            results.append((fileURL, relativePath, kind, size))
        }
        return results
    }

    private static func performLibraryScan(rootURL: URL) async -> [LibraryMediaItem] {
        let candidateFiles: [(url: URL, relativePath: String, kind: MediaKind, fileSize: Int64)] = await Task.detached(priority: .userInitiated) {
            Self.collectLibraryFiles(in: rootURL)
        }.value

        if Task.isCancelled { return [] }

        // Bounded concurrency metadata extraction
        let maxConcurrency = 8
        var items: [LibraryMediaItem] = []
        items.reserveCapacity(candidateFiles.count)

        await withTaskGroup(of: LibraryMediaItem?.self) { group in
            var index = 0
            for _ in 0..<min(maxConcurrency, candidateFiles.count) {
                let candidate = candidateFiles[index]
                index += 1
                group.addTask {
                    await Self.buildLibraryItem(candidate: candidate)
                }
            }

            while let result = await group.next() {
                if let item = result {
                    items.append(item)
                }
                if index < candidateFiles.count, !Task.isCancelled {
                    let candidate = candidateFiles[index]
                    index += 1
                    group.addTask {
                        await Self.buildLibraryItem(candidate: candidate)
                    }
                }
            }
        }

        items.sort { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return lhs.captureDate < rhs.captureDate
            }
            return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
        }
        return items
    }

    private static func buildLibraryItem(
        candidate: (url: URL, relativePath: String, kind: MediaKind, fileSize: Int64)
    ) async -> LibraryMediaItem? {
        if Task.isCancelled { return nil }
        let exif = await MetadataService.extractMetadata(for: candidate.url, kind: candidate.kind)
        let folderDayKey = MetadataService.parseDayKeyFromPath(relativePath: candidate.relativePath)

        let captureDate: Date
        let dayKey: String
        if let exifDate = exif.captureDate {
            captureDate = exifDate
            dayKey = DateFormatters.dayKey(from: exifDate)
        } else if let folderDayKey, let parsed = DateFormatters.date(fromDayKey: folderDayKey) {
            captureDate = parsed
            dayKey = folderDayKey
        } else {
            let fallback = MetadataService.fallbackFileDate(for: candidate.url) ?? Date.distantPast
            captureDate = fallback
            dayKey = DateFormatters.dayKey(from: fallback)
        }

        return LibraryMediaItem(
            id: candidate.relativePath,
            relativePath: candidate.relativePath,
            url: candidate.url,
            filename: candidate.url.lastPathComponent,
            fileSize: candidate.fileSize,
            mediaKind: candidate.kind,
            isRaw: MediaKind.isRawPhoto(filename: candidate.url.lastPathComponent),
            captureDate: captureDate,
            dayKey: dayKey,
            exif: exif
        )
    }

    // MARK: - Filtered & Grouped Timeline Query

    func filteredDayGroups(
        searchText: String,
        mediaFilter: LibraryMediaFilter,
        cameraFilter: String?,
        sortOrder: DaySortOrder
    ) -> [DayGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let grouped = Dictionary(grouping: libraryItems) { $0.dayKey }
        var dayGroups: [DayGroup] = []

        for (dayKey, rawItems) in grouped {
            let dayMeta = dayMetadata(for: dayKey)
            let dayMatchesSearch = query.isEmpty
                || dayMeta.location.lowercased().contains(query)
                || dayMeta.title.lowercased().contains(query)
                || dayMeta.note.lowercased().contains(query)
                || dayKey.contains(query)
                || DateFormatters.swissDayHeader(fromDayKey: dayKey).lowercased().contains(query)

            let filteredItems = rawItems.filter { item in
                switch mediaFilter {
                case .all:
                    break
                case .photos:
                    guard item.mediaKind == .photo else { return false }
                case .videos:
                    guard item.mediaKind == .video else { return false }
                case .favorites:
                    guard isFavorite(relativePath: item.relativePath) else { return false }
                }

                if let cameraFilter, !cameraFilter.isEmpty {
                    guard item.exif.displayCameraName == cameraFilter else { return false }
                }

                if !query.isEmpty && !dayMatchesSearch {
                    let itemNote = itemMetadata(for: item.relativePath).note.lowercased()
                    let filenameMatch = item.filename.lowercased().contains(query)
                    let cameraMatch = (item.exif.displayCameraName ?? "").lowercased().contains(query)
                    guard itemNote.contains(query) || filenameMatch || cameraMatch else {
                        return false
                    }
                }

                return true
            }

            guard !filteredItems.isEmpty else { continue }

            let sortedItems = filteredItems.sorted { lhs, rhs in
                if lhs.captureDate != rhs.captureDate {
                    return lhs.captureDate < rhs.captureDate
                }
                return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
            }

            dayGroups.append(
                DayGroup(
                    dayKey: dayKey,
                    date: DateFormatters.date(fromDayKey: dayKey),
                    formattedDate: DateFormatters.swissDayHeader(fromDayKey: dayKey),
                    items: sortedItems
                )
            )
        }

        dayGroups.sort { lhs, rhs in
            switch sortOrder {
            case .newestFirst:
                return lhs.dayKey > rhs.dayKey
            case .oldestFirst:
                return lhs.dayKey < rhs.dayKey
            }
        }

        return dayGroups
    }
}
