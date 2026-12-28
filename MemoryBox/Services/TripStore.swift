import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class TripStore {
    static let targetFolderDefaultsKey = "MemoryBox.targetFolderPath"
    static let savedTripsDefaultsKey = "MemoryBox.savedTrips"
    static let activeTripIDDefaultsKey = "MemoryBox.activeTripID"
    nonisolated static let dataFilename = "trip-data.json"

    private(set) var savedTrips: [SavedTrip] = []
    private(set) var activeTripID: UUID?
    private(set) var targetFolderURL: URL?
    private(set) var tripData: TripData = TripData() {
        didSet { rebuildMetadataCaches() }
    }
    private(set) var libraryItems: [LibraryMediaItem] = [] {
        didSet { rebuildLibraryCaches() }
    }
    private(set) var localScannedItems: [LibraryMediaItem] = []
    private(set) var cloudStreamItems: [LibraryMediaItem] = []
    private(set) var isScanningLibrary: Bool = false
    private(set) var isAutoGeocodingAllDays: Bool = false
    private(set) var lastSaveError: String?
    private(set) var lastSavedAt: Date?

    // Precomputed O(1) caches so scrolling hundreds of photos never runs FileManager or sorting on the main thread
    private(set) var geotaggedItems: [LibraryMediaItem] = []
    private(set) var chronologicalDayGroups: [DayGroup] = []
    private(set) var chronologicalDayNumberByKey: [String: Int] = [:]
    private(set) var mapDayStops: [TripMapDayStop] = []
    private(set) var unmappedDayGroups: [DayGroup] = []
    private(set) var effectiveCoverImageURL: URL?
    private(set) var effectiveCoverStandardizedPath: String?
    private(set) var effectiveCoverApplePhotosAssetID: String?
    private(set) var tripDateRangeText: String?
    private(set) var availableCameraModels: [String] = []
    private(set) var favoriteCount: Int = 0
    private(set) var totalPhotoCount: Int = 0
    private(set) var totalVideoCount: Int = 0
    private(set) var lowResolutionLocalPhotoCount: Int = 0
    private(set) var unsyncedApplePhotosTotalCount: Int = 0
    private(set) var unsyncedApplePhotosCountByDayKey: [String: Int] = [:]
    private(set) var filterInvalidationToken: Int = 0

    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var onFavoritesChanged: (@MainActor ([String], Bool) -> Void)?

    private var cachedCustomCoverCandidate: String?
    private var cachedCustomCoverValidURL: URL?
    private var cachedAutoCoverCandidate: String?
    private var cachedAutoCoverValidURL: URL?
    private var importedKeySet: Set<String> = []
    private var ignoredKeySet: Set<String> = []
    private var applePhotosSyncedPathSet: Set<String> = []
    private var applePhotosUploadedAssetIDSet: Set<String> = []
    private var applePhotosPulledAssetIDSet: Set<String> = []
    private var additionalApplePhotosAssetIDSet: Set<String> = []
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

    var activeTrip: SavedTrip? {
        guard let activeTripID else { return nil }
        return savedTrips.first { $0.id == activeTripID }
    }

    var targetFolderName: String {
        activeTrip?.name ?? targetFolderURL?.lastPathComponent ?? "Keine Reise gewählt"
    }

    var backupFolderURL: URL? {
        guard let path = tripData.backupFolderPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    var mapBadgeCount: Int {
        let stopCount = mapDayStops.count
        if stopCount > 0 { return stopCount }
        if !gpxTracks.isEmpty { return gpxTracks.count }
        return geotaggedItems.count
    }

    var hasCustomCoverImage: Bool {
        (tripData.coverCustomImagePath?.isEmpty == false)
            || (tripData.coverImageRelativePath?.isEmpty == false)
            || (tripData.coverApplePhotosAssetID?.isEmpty == false)
    }

    var effectiveCoverKey: String {
        if let assetID = effectiveCoverApplePhotosAssetID, !assetID.isEmpty {
            return "pk:\(assetID)"
        }
        return effectiveCoverStandardizedPath ?? ""
    }

    var localLibraryItems: [LibraryMediaItem] {
        localScannedItems
    }

    var cloudLibraryItems: [LibraryMediaItem] {
        cloudStreamItems
    }

    var localStorageBytes: Int64 {
        localScannedItems.reduce(0) { $0 + max(0, $1.fileSize) }
    }

    var isDirectApplePhotosStreamMode: Bool {
        applePhotosPullConfig.isConfigured && applePhotosPullConfig.storageMode == .streamDirect
    }

    var additionalApplePhotosAssetIDs: [String] {
        tripData.additionalApplePhotosAssetIDs
    }

    var hasAnyCloudStreamSource: Bool {
        isDirectApplePhotosStreamMode || !tripData.additionalApplePhotosAssetIDs.isEmpty
    }

    func isManuallyAddedCloudAsset(_ assetID: String) -> Bool {
        additionalApplePhotosAssetIDSet.contains(assetID)
    }

    var knownApplePhotosAssetIDSnapshot: Set<String> {
        applePhotosUploadedAssetIDSet
            .union(applePhotosPulledAssetIDSet)
            .union(additionalApplePhotosAssetIDSet)
    }

    func unsyncedApplePhotosCount(forDayKey dayKey: String) -> Int {
        unsyncedApplePhotosCountByDayKey[dayKey] ?? 0
    }

    @discardableResult
    func addAdditionalApplePhotosAssetIDs(_ ids: [String]) -> Int {
        var newlyAdded: [String] = []
        for id in ids where !id.isEmpty {
            if additionalApplePhotosAssetIDSet.insert(id).inserted {
                newlyAdded.append(id)
            }
        }
        guard !newlyAdded.isEmpty else { return 0 }
        tripData.additionalApplePhotosAssetIDs.append(contentsOf: newlyAdded)
        flushSaveImmediately()

        let addedCopy = newlyAdded
        registerUndo(actionName: "Apple-Fotos hinzufügen") { store in
            _ = store.removeAdditionalApplePhotosAssetIDs(addedCopy)
        }
        return newlyAdded.count
    }

    @discardableResult
    func removeAdditionalApplePhotosAssetIDs(_ ids: [String]) -> Int {
        let toRemove = Set(ids)
        let actuallyRemoved = tripData.additionalApplePhotosAssetIDs.filter { toRemove.contains($0) }
        guard !actuallyRemoved.isEmpty else { return 0 }
        additionalApplePhotosAssetIDSet.subtract(toRemove)
        tripData.additionalApplePhotosAssetIDs.removeAll { toRemove.contains($0) }
        cloudStreamItems.removeAll { item in
            if let assetID = item.applePhotosAssetID, toRemove.contains(assetID) {
                return true
            }
            return false
        }
        rebuildMergedLibraryItems()
        flushSaveImmediately()

        let removedCopy = actuallyRemoved
        registerUndo(actionName: "Apple-Fotos entfernen") { store in
            _ = store.addAdditionalApplePhotosAssetIDs(removedCopy)
        }
        return actuallyRemoved.count
    }

    func clearAdditionalApplePhotosAssetIDs() {
        guard !tripData.additionalApplePhotosAssetIDs.isEmpty else { return }
        additionalApplePhotosAssetIDSet.removeAll()
        tripData.additionalApplePhotosAssetIDs = []
        flushSaveImmediately()
    }

    func setCloudStreamItems(_ items: [LibraryMediaItem]) {
        guard cloudStreamItems != items else { return }
        cloudStreamItems = items
        rebuildMergedLibraryItems()
        pinAutoCoverIfNeeded()
        syncActiveTripCoverCache()
    }

    private func rebuildMergedLibraryItems() {
        guard !cloudStreamItems.isEmpty else {
            if libraryItems != localScannedItems {
                libraryItems = localScannedItems
            }
            return
        }

        // Deduplicate cloud items against local files already present on disk
        var localLinkedAssetIDs = Set<String>()
        var localDayStemKeys = Set<String>()
        for local in localScannedItems {
            if let linked = tripData.items[local.relativePath]?.applePhotosAssetID, !linked.isEmpty {
                localLinkedAssetIDs.insert(linked)
            }
            let stem = (local.filename as NSString).deletingPathExtension.lowercased()
            localDayStemKeys.insert("\(local.dayKey)|\(stem)")
        }

        var merged = localScannedItems
        merged.reserveCapacity(localScannedItems.count + cloudStreamItems.count)

        for cloud in cloudStreamItems {
            if let assetID = cloud.applePhotosAssetID, localLinkedAssetIDs.contains(assetID) {
                continue
            }
            let stem = (cloud.filename as NSString).deletingPathExtension.lowercased()
            if localDayStemKeys.contains("\(cloud.dayKey)|\(stem)") {
                continue
            }
            merged.append(cloud)
        }

        // Deterministic chronological ordering prevents cover & grid jitter between local and cloud loads
        merged.sort { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return lhs.captureDate < rhs.captureDate
            }
            let cmp = lhs.filename.localizedStandardCompare(rhs.filename)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        if libraryItems != merged {
            libraryItems = merged
        }
    }

    var dataFileURL: URL? {
        targetFolderURL?.appendingPathComponent(Self.dataFilename, isDirectory: false)
    }

    private func rebuildLibraryCaches() {
        var geo: [LibraryMediaItem] = []
        var cameras = Set<String>()
        var photos = 0
        var videos = 0
        var lowResLocal = 0

        for item in libraryItems {
            if item.mediaKind == .photo {
                photos += 1
                if !item.isCloudStreamed && !item.isRaw {
                    let maxDim = max(item.exif.width ?? 0, item.exif.height ?? 0)
                    if maxDim > 0 && maxDim <= 640 {
                        lowResLocal += 1
                    }
                }
            } else {
                videos += 1
            }
            if let cam = item.exif.displayCameraName {
                cameras.insert(cam)
            }
            if let lat = item.exif.latitude, let lon = item.exif.longitude,
               abs(lat) > 0.0001 || abs(lon) > 0.0001
            {
                geo.append(item)
            }
        }

        let grouped = Dictionary(grouping: libraryItems) { $0.dayKey }
        let sortedDays: [DayGroup] = grouped.keys.sorted().map { dayKey in
            let items = (grouped[dayKey] ?? []).sorted { lhs, rhs in
                if lhs.captureDate != rhs.captureDate { return lhs.captureDate < rhs.captureDate }
                return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
            }
            return DayGroup(
                dayKey: dayKey,
                date: DateFormatters.date(fromDayKey: dayKey),
                formattedDate: DateFormatters.swissDayHeader(fromDayKey: dayKey),
                items: items
            )
        }

        var dayNumberMap: [String: Int] = [:]
        for (idx, day) in sortedDays.enumerated() {
            dayNumberMap[day.dayKey] = idx + 1
        }

        let newRangeText: String?
        if let first = sortedDays.first?.date, let last = sortedDays.last?.date {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "de_CH")
            formatter.dateFormat = "d. MMM yyyy"
            let firstStr = formatter.string(from: first)
            let lastStr = formatter.string(from: last)
            newRangeText = firstStr == lastStr ? firstStr : "\(firstStr) – \(lastStr)"
        } else {
            newRangeText = nil
        }

        let sortedCameras = cameras.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        if geotaggedItems != geo { geotaggedItems = geo }
        if chronologicalDayGroups != sortedDays { chronologicalDayGroups = sortedDays }
        if chronologicalDayNumberByKey != dayNumberMap { chronologicalDayNumberByKey = dayNumberMap }
        if tripDateRangeText != newRangeText { tripDateRangeText = newRangeText }
        if availableCameraModels != sortedCameras { availableCameraModels = sortedCameras }
        if totalPhotoCount != photos { totalPhotoCount = photos }
        if totalVideoCount != videos { totalVideoCount = videos }
        if lowResolutionLocalPhotoCount != lowResLocal { lowResolutionLocalPhotoCount = lowResLocal }

        rebuildMetadataCaches()
    }

    private func rebuildMetadataCaches() {
        // 1. Favorites & unsynced Apple Photos counts (pure RAM scan, microsecond-fast)
        var favs = 0
        var unsynced = 0
        var unsyncedByDay: [String: Int] = [:]
        var firstFavPhoto: LibraryMediaItem?
        var firstPhoto: LibraryMediaItem?
        let skipRaw = tripData.applePhotosRawMode == .skipRaw

        for item in libraryItems {
            let isFav = tripData.items[item.relativePath]?.isFavorite ?? false
            if isFav { favs += 1 }
            if item.mediaKind == .photo {
                if firstPhoto == nil { firstPhoto = item }
                if isFav && firstFavPhoto == nil { firstFavPhoto = item }
            }
            if !item.isCloudStreamed && !applePhotosSyncedPathSet.contains(item.relativePath) {
                if !(skipRaw && item.mediaKind == .photo && item.isRaw) {
                    unsynced += 1
                    unsyncedByDay[item.dayKey, default: 0] += 1
                }
            }
        }

        if favoriteCount != favs { favoriteCount = favs }
        if unsyncedApplePhotosTotalCount != unsynced { unsyncedApplePhotosTotalCount = unsynced }
        if unsyncedApplePhotosCountByDayKey != unsyncedByDay { unsyncedApplePhotosCountByDayKey = unsyncedByDay }

        // 2. Effective Cover Image (explicit user choice -> pinned auto cover -> keep current valid cover -> deterministic initial fallback)
        let candidateKey = "\(targetFolderURL?.path ?? "")|\(tripData.coverCustomImagePath ?? "")|\(tripData.coverImageRelativePath ?? "")"
        if cachedCustomCoverCandidate != candidateKey {
            cachedCustomCoverCandidate = candidateKey
            let fm = FileManager.default
            if let customPath = tripData.coverCustomImagePath, !customPath.isEmpty, fm.fileExists(atPath: customPath) {
                cachedCustomCoverValidURL = URL(fileURLWithPath: customPath)
            } else if let relPath = tripData.coverImageRelativePath, !relPath.isEmpty, let root = targetFolderURL {
                let candidateURL = root.appendingPathComponent(relPath, isDirectory: false)
                cachedCustomCoverValidURL = fm.fileExists(atPath: candidateURL.path) ? candidateURL : nil
            } else {
                cachedCustomCoverValidURL = nil
            }
        }

        let autoCandidateKey = "\(targetFolderURL?.path ?? "")|\(tripData.autoCoverImageRelativePath ?? "")"
        if cachedAutoCoverCandidate != autoCandidateKey {
            cachedAutoCoverCandidate = autoCandidateKey
            let fm = FileManager.default
            if let autoRel = tripData.autoCoverImageRelativePath, !autoRel.isEmpty, let root = targetFolderURL {
                let candidateURL = root.appendingPathComponent(autoRel, isDirectory: false)
                cachedAutoCoverValidURL = fm.fileExists(atPath: candidateURL.path) ? candidateURL : nil
            } else {
                cachedAutoCoverValidURL = nil
            }
        }

        let resolvedCoverURL: URL?
        let resolvedCoverAssetID: String?

        if let explicitAssetID = tripData.coverApplePhotosAssetID, !explicitAssetID.isEmpty {
            resolvedCoverURL = nil
            resolvedCoverAssetID = explicitAssetID
        } else if let customLocal = cachedCustomCoverValidURL {
            resolvedCoverURL = customLocal
            resolvedCoverAssetID = nil
        } else if let pinnedAutoAssetID = tripData.autoCoverApplePhotosAssetID,
                  !pinnedAutoAssetID.isEmpty,
                  (libraryItems.isEmpty || libraryItems.contains { $0.applePhotosAssetID == pinnedAutoAssetID })
        {
            resolvedCoverURL = nil
            resolvedCoverAssetID = pinnedAutoAssetID
        } else if let pinnedAutoLocal = cachedAutoCoverValidURL,
                  (libraryItems.isEmpty || libraryItems.contains { !$0.isCloudStreamed && $0.url.standardizedFileURL.path == pinnedAutoLocal.standardizedFileURL.path })
        {
            resolvedCoverURL = pinnedAutoLocal
            resolvedCoverAssetID = nil
        } else if let existingAssetID = effectiveCoverApplePhotosAssetID,
                  !existingAssetID.isEmpty,
                  libraryItems.contains(where: { $0.applePhotosAssetID == existingAssetID })
        {
            // Keep the already-displayed cover photo stable during imports, favorite toggles, and background refreshes
            resolvedCoverURL = nil
            resolvedCoverAssetID = existingAssetID
        } else if let existingPath = effectiveCoverStandardizedPath,
                  !existingPath.isEmpty,
                  let existingURL = effectiveCoverImageURL,
                  libraryItems.contains(where: { !$0.isCloudStreamed && $0.url.standardizedFileURL.path == existingPath })
        {
            resolvedCoverURL = existingURL
            resolvedCoverAssetID = nil
        } else if let fallback = firstFavPhoto ?? firstPhoto ?? libraryItems.first {
            if let assetID = fallback.applePhotosAssetID {
                resolvedCoverURL = nil
                resolvedCoverAssetID = assetID
            } else {
                resolvedCoverURL = fallback.url
                resolvedCoverAssetID = nil
            }
        } else {
            resolvedCoverURL = nil
            resolvedCoverAssetID = nil
        }

        let resolvedCoverPath = resolvedCoverURL?.standardizedFileURL.path
        if effectiveCoverImageURL != resolvedCoverURL { effectiveCoverImageURL = resolvedCoverURL }
        if effectiveCoverStandardizedPath != resolvedCoverPath { effectiveCoverStandardizedPath = resolvedCoverPath }
        if effectiveCoverApplePhotosAssetID != resolvedCoverAssetID { effectiveCoverApplePhotosAssetID = resolvedCoverAssetID }

        // 3. Map Day Stops & Unmapped Days
        var stops: [TripMapDayStop] = []
        var seenDayKeys = Set<String>()

        for (index, group) in chronologicalDayGroups.enumerated() {
            seenDayKeys.insert(group.dayKey)
            let meta = tripData.days[group.dayKey] ?? DayMetadata()

            if meta.hasCoordinates, let lat = meta.latitude, let lon = meta.longitude {
                stops.append(
                    TripMapDayStop(
                        dayKey: group.dayKey,
                        dayNumber: index + 1,
                        formattedDate: group.formattedDate,
                        locationName: meta.location,
                        title: meta.title,
                        latitude: lat,
                        longitude: lon,
                        isFromDayPin: true,
                        items: group.items
                    )
                )
            } else {
                var latSum = 0.0
                var lonSum = 0.0
                var gpsCount = 0
                for item in group.items {
                    if let lat = item.exif.latitude, let lon = item.exif.longitude,
                       abs(lat) > 0.0001 || abs(lon) > 0.0001
                    {
                        latSum += lat
                        lonSum += lon
                        gpsCount += 1
                    }
                }
                if gpsCount > 0 {
                    stops.append(
                        TripMapDayStop(
                            dayKey: group.dayKey,
                            dayNumber: index + 1,
                            formattedDate: group.formattedDate,
                            locationName: meta.location,
                            title: meta.title,
                            latitude: latSum / Double(gpsCount),
                            longitude: lonSum / Double(gpsCount),
                            isFromDayPin: false,
                            items: group.items
                        )
                    )
                }
            }
        }

        for dayKey in tripData.days.keys.sorted() where !seenDayKeys.contains(dayKey) {
            let meta = tripData.days[dayKey] ?? DayMetadata()
            if meta.hasCoordinates, let lat = meta.latitude, let lon = meta.longitude {
                stops.append(
                    TripMapDayStop(
                        dayKey: dayKey,
                        dayNumber: stops.count + 1,
                        formattedDate: DateFormatters.swissDayHeader(fromDayKey: dayKey),
                        locationName: meta.location,
                        title: meta.title,
                        latitude: lat,
                        longitude: lon,
                        isFromDayPin: true,
                        items: []
                    )
                )
            }
        }

        stops.sort { $0.dayKey < $1.dayKey }
        let mappedKeys = Set(stops.map(\.dayKey))
        let unmapped = chronologicalDayGroups.filter { !mappedKeys.contains($0.dayKey) }

        if mapDayStops != stops { mapDayStops = stops }
        if unmappedDayGroups != unmapped { unmappedDayGroups = unmapped }
        filterInvalidationToken &+= 1
    }

    // MARK: - Multi-Trip & Target Folder Management

    func restoreSavedTargetFolder() {
        if let data = UserDefaults.standard.data(forKey: Self.savedTripsDefaultsKey),
           let decoded = try? JSONDecoder().decode([SavedTrip].self, from: data)
        {
            savedTrips = decoded
        }

        // Migrate single-folder preference from v1.0 / v1.1 if needed
        if let legacyPath = UserDefaults.standard.string(forKey: Self.targetFolderDefaultsKey),
           !legacyPath.isEmpty
        {
            let standardized = URL(fileURLWithPath: legacyPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue {
                if !savedTrips.contains(where: { URL(fileURLWithPath: $0.folderPath).standardizedFileURL.path == standardized }) {
                    let migrated = SavedTrip(
                        name: URL(fileURLWithPath: standardized).lastPathComponent,
                        folderPath: standardized
                    )
                    savedTrips.insert(migrated, at: 0)
                    persistSavedTrips()
                }
            }
        }

        if let activeIDStr = UserDefaults.standard.string(forKey: Self.activeTripIDDefaultsKey),
           let activeUUID = UUID(uuidString: activeIDStr),
           let trip = savedTrips.first(where: { $0.id == activeUUID })
        {
            selectTrip(trip)
            return
        }

        if let firstValid = savedTrips.first(where: { isValidDirectory(path: $0.folderPath) }) {
            selectTrip(firstValid)
        }
    }

    func chooseTargetFolder() {
        let panel = NSOpenPanel()
        panel.title = "Bestehenden Reiseordner hinzufügen"
        panel.message = "Wähle einen lokalen Projektordner (z. B. «Südafrika 2026»), in dem Fotos, Videos und trip-data.json gespeichert werden."
        panel.prompt = "Ordner wählen"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = targetFolderURL {
            panel.directoryURL = current.deletingLastPathComponent()
        }

        if panel.runModal() == .OK, let url = panel.url {
            addOrActivateTripFolder(url)
        }
    }

    func createNewTrip(
        name: String,
        in parentFolderURL: URL,
        initialPullConfig: ApplePhotosPullConfig? = nil
    ) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sanitizedFolderName = trimmed.replacingOccurrences(of: "/", with: "-")
        let tripURL = parentFolderURL.appendingPathComponent(sanitizedFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: tripURL, withIntermediateDirectories: true)
        addOrActivateTripFolder(tripURL, customName: trimmed)
        if let initialPullConfig, initialPullConfig.isConfigured {
            updateApplePhotosPullConfig(initialPullConfig)
        }
    }

    func addOrActivateTripFolder(_ url: URL, customName: String? = nil) {
        let standardizedPath = url.standardizedFileURL.path
        if let idx = savedTrips.firstIndex(where: { URL(fileURLWithPath: $0.folderPath).standardizedFileURL.path == standardizedPath }) {
            if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                savedTrips[idx].name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            savedTrips[idx].lastOpenedAt = Date()
            let trip = savedTrips[idx]
            persistSavedTrips()
            selectTrip(trip)
            return
        }

        let displayName = customName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? customName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : url.lastPathComponent

        let newTrip = SavedTrip(name: displayName, folderPath: standardizedPath, lastOpenedAt: Date())
        savedTrips.insert(newTrip, at: 0)
        persistSavedTrips()
        selectTrip(newTrip)
    }

    func selectTrip(_ trip: SavedTrip) {
        guard isValidDirectory(path: trip.folderPath) else {
            lastSaveError = "Der Ordner «\(trip.folderPath)» ist derzeit nicht erreichbar."
            return
        }
        if let idx = savedTrips.firstIndex(where: { $0.id == trip.id }) {
            savedTrips[idx].lastOpenedAt = Date()
        }
        activeTripID = trip.id
        UserDefaults.standard.set(trip.id.uuidString, forKey: Self.activeTripIDDefaultsKey)
        persistSavedTrips()
        setTargetFolder(trip.folderURL, persist: true)
    }

    func renameTrip(_ trip: SavedTrip, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = savedTrips.firstIndex(where: { $0.id == trip.id })
        else { return }
        savedTrips[idx].name = trimmed
        persistSavedTrips()
    }

    func removeTripFromList(_ trip: SavedTrip) {
        savedTrips.removeAll { $0.id == trip.id }
        persistSavedTrips()

        if activeTripID == trip.id {
            if let next = savedTrips.first(where: { isValidDirectory(path: $0.folderPath) }) {
                selectTrip(next)
            } else {
                flushSaveImmediately()
                activeTripID = nil
                targetFolderURL = nil
                tripData = TripData()
                libraryItems = []
                rebuildKeySets()
                UserDefaults.standard.removeObject(forKey: Self.activeTripIDDefaultsKey)
                UserDefaults.standard.removeObject(forKey: Self.targetFolderDefaultsKey)
            }
        }
    }

    func setTargetFolder(_ url: URL, persist: Bool = true) {
        flushSaveImmediately()
        targetFolderURL = url
        cachedCustomCoverCandidate = nil
        cachedCustomCoverValidURL = nil
        cachedAutoCoverCandidate = nil
        cachedAutoCoverValidURL = nil
        effectiveCoverImageURL = nil
        effectiveCoverStandardizedPath = nil
        effectiveCoverApplePhotosAssetID = nil
        localScannedItems = []
        cloudStreamItems = []
        libraryItems = []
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

    func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.title = "Backup-Ordner auf externer SSD wählen"
        panel.message = "Wähle einen Zielordner auf einer externen Festplatte oder SSD, auf den diese Reise gespiegelt werden soll."
        panel.prompt = "Backup-Ordner wählen"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = backupFolderURL {
            panel.directoryURL = current
        }

        if panel.runModal() == .OK, let url = panel.url {
            tripData.backupFolderPath = url.standardizedFileURL.path
            flushSaveImmediately()
        }
    }

    func clearBackupFolder() {
        tripData.backupFolderPath = nil
        flushSaveImmediately()
    }

    // MARK: - Trip Profile / Cover Picture

    func setTripCoverItem(_ item: LibraryMediaItem) {
        if let assetID = item.applePhotosAssetID {
            guard tripData.coverApplePhotosAssetID != assetID || tripData.coverImageRelativePath != nil || tripData.coverCustomImagePath != nil else { return }
            applyTripCover(relativePath: nil, customPath: nil, applePhotosAssetID: assetID, undoActionName: "Titelbild ändern")
            return
        }
        let oldRelative = tripData.coverImageRelativePath
        let oldCustom = tripData.coverCustomImagePath
        guard oldRelative != item.relativePath || oldCustom != nil || tripData.coverApplePhotosAssetID != nil else { return }
        applyTripCover(relativePath: item.relativePath, customPath: nil, applePhotosAssetID: nil, undoActionName: "Titelbild ändern")
    }

    private func applyTripCover(
        relativePath: String?,
        customPath: String?,
        applePhotosAssetID: String?,
        undoActionName: String
    ) {
        let prevRelative = tripData.coverImageRelativePath
        let prevCustom = tripData.coverCustomImagePath
        let prevAssetID = tripData.coverApplePhotosAssetID
        tripData.coverImageRelativePath = relativePath
        tripData.coverCustomImagePath = customPath
        tripData.coverApplePhotosAssetID = applePhotosAssetID
        flushSaveImmediately()
        syncActiveTripCoverCache()

        registerUndo(actionName: undoActionName) { store in
            store.applyTripCover(
                relativePath: prevRelative,
                customPath: prevCustom,
                applePhotosAssetID: prevAssetID,
                undoActionName: undoActionName
            )
        }
    }

    func chooseTripCoverFromDisk() {
        let panel = NSOpenPanel()
        panel.title = "Titelbild für «\(targetFolderName)» wählen"
        panel.message = "Wähle ein Foto als Profil- & Titelbild für diese Reise. Die App-Farben passen sich automatisch daran an."
        panel.prompt = "Als Titelbild verwenden"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        if let root = targetFolderURL {
            panel.directoryURL = root
        }

        if panel.runModal() == .OK, let url = panel.url {
            if let root = targetFolderURL {
                let rootPath = root.standardizedFileURL.path + "/"
                let chosenPath = url.standardizedFileURL.path
                if chosenPath.hasPrefix(rootPath) {
                    tripData.coverCustomImagePath = nil
                    tripData.coverImageRelativePath = String(chosenPath.dropFirst(rootPath.count))
                } else {
                    tripData.coverImageRelativePath = nil
                    tripData.coverCustomImagePath = chosenPath
                }
            } else {
                tripData.coverImageRelativePath = nil
                tripData.coverCustomImagePath = url.standardizedFileURL.path
            }
            flushSaveImmediately()
            syncActiveTripCoverCache()
        }
    }

    func resetTripCoverToAutomatic() {
        let hadAny = tripData.coverImageRelativePath != nil
            || tripData.coverCustomImagePath != nil
            || tripData.coverApplePhotosAssetID != nil
            || tripData.autoCoverImageRelativePath != nil
            || tripData.autoCoverApplePhotosAssetID != nil
        guard hadAny else { return }
        cachedAutoCoverCandidate = nil
        cachedAutoCoverValidURL = nil
        effectiveCoverImageURL = nil
        effectiveCoverStandardizedPath = nil
        effectiveCoverApplePhotosAssetID = nil
        tripData.autoCoverImageRelativePath = nil
        tripData.autoCoverApplePhotosAssetID = nil
        applyTripCover(relativePath: nil, customPath: nil, applePhotosAssetID: nil, undoActionName: "Titelbild zurücksetzen")
        pinAutoCoverIfNeeded()
    }

    /// Locks the first automatically chosen cover photo into `trip-data.json` so subsequent imports,
    /// favorite toggles, or background Apple Photos syncs never randomly change the trip profile photo.
    func pinAutoCoverIfNeeded() {
        guard !isScanningLibrary, !hasCustomCoverImage, !libraryItems.isEmpty else { return }

        // Already pinned to a still-valid photo? Keep it untouched.
        if let autoAssetID = tripData.autoCoverApplePhotosAssetID,
           !autoAssetID.isEmpty,
           libraryItems.contains(where: { $0.applePhotosAssetID == autoAssetID })
        {
            return
        }
        if let autoRel = tripData.autoCoverImageRelativePath,
           !autoRel.isEmpty,
           let root = targetFolderURL,
           FileManager.default.fileExists(atPath: root.appendingPathComponent(autoRel, isDirectory: false).path)
        {
            return
        }

        if let assetID = effectiveCoverApplePhotosAssetID, !assetID.isEmpty {
            tripData.autoCoverApplePhotosAssetID = assetID
            tripData.autoCoverImageRelativePath = nil
            scheduleSave()
        } else if let coverPath = effectiveCoverStandardizedPath,
                  let matchedLocal = libraryItems.first(where: { !$0.isCloudStreamed && $0.url.standardizedFileURL.path == coverPath })
        {
            tripData.autoCoverImageRelativePath = matchedLocal.relativePath
            tripData.autoCoverApplePhotosAssetID = nil
            scheduleSave()
        }
    }

    func syncActiveTripCoverCache() {
        guard let activeTripID,
              let idx = savedTrips.firstIndex(where: { $0.id == activeTripID })
        else { return }
        let resolvedPath = effectiveCoverImageURL?.path
        let resolvedAssetID = effectiveCoverApplePhotosAssetID
        if savedTrips[idx].coverImagePath != resolvedPath || savedTrips[idx].coverApplePhotosAssetID != resolvedAssetID {
            savedTrips[idx].coverImagePath = resolvedPath
            savedTrips[idx].coverApplePhotosAssetID = resolvedAssetID
            persistSavedTrips()
        }
    }

    private func persistSavedTrips() {
        if let data = try? JSONEncoder().encode(savedTrips) {
            UserDefaults.standard.set(data, forKey: Self.savedTripsDefaultsKey)
        }
    }

    private func isValidDirectory(path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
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
        applePhotosUploadedAssetIDSet = Set(tripData.applePhotosUploadedAssetIDs)
        applePhotosPulledAssetIDSet = Set(tripData.applePhotosPulledAssetIDs)
        additionalApplePhotosAssetIDSet = Set(tripData.additionalApplePhotosAssetIDs)
        rebuildMetadataCaches()
    }

    // MARK: - Apple Photos Two-Way Sync Tracking & Preferences

    /// Returns the configured Apple Photos album name, defaulting to the trip name when unset (`nil`).
    /// Returns `nil` when explicitly set to empty string (Mediathek ohne Album).
    var effectiveApplePhotosAlbumName: String? {
        if let configured = tripData.applePhotosAlbumName {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return activeTrip?.name ?? targetFolderURL?.lastPathComponent
    }

    var applePhotosRawMode: ApplePhotosRawMode {
        tripData.applePhotosRawMode
    }

    var applePhotosPullConfig: ApplePhotosPullConfig {
        tripData.applePhotosPullConfig
    }

    var syncFavoritesWithApplePhotos: Bool {
        tripData.syncFavoritesWithApplePhotos
    }

    func setSyncFavoritesWithApplePhotos(_ enabled: Bool) {
        guard tripData.syncFavoritesWithApplePhotos != enabled else { return }
        tripData.syncFavoritesWithApplePhotos = enabled
        scheduleSave()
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

    func updateApplePhotosPullConfig(_ config: ApplePhotosPullConfig) {
        guard tripData.applePhotosPullConfig != config else { return }
        tripData.applePhotosPullConfig = config
        flushSaveImmediately()
    }

    func isSyncedToApplePhotos(relativePath: String) -> Bool {
        applePhotosSyncedPathSet.contains(relativePath)
    }

    func isKnownApplePhotosAsset(localIdentifier: String) -> Bool {
        applePhotosUploadedAssetIDSet.contains(localIdentifier)
            || applePhotosPulledAssetIDSet.contains(localIdentifier)
            || additionalApplePhotosAssetIDSet.contains(localIdentifier)
    }

    func recordApplePhotosSynced(relativePaths: [String], uploadedAssetIDs: [String] = []) {
        var changed = false
        let primaryLinkedID = uploadedAssetIDs.first
        for path in relativePaths {
            if applePhotosSyncedPathSet.insert(path).inserted {
                changed = true
            }
            if let primaryLinkedID, !primaryLinkedID.isEmpty {
                var meta = tripData.items[path] ?? MediaItemMetadata()
                if meta.applePhotosAssetID != primaryLinkedID {
                    meta.applePhotosAssetID = primaryLinkedID
                    tripData.items[path] = meta
                    changed = true
                }
            }
        }
        for assetID in uploadedAssetIDs {
            if applePhotosUploadedAssetIDSet.insert(assetID).inserted {
                changed = true
            }
        }
        guard changed else { return }
        tripData.applePhotosSyncedPaths = applePhotosSyncedPathSet.sorted()
        tripData.applePhotosUploadedAssetIDs = applePhotosUploadedAssetIDSet.sorted()
        flushSaveImmediately()
    }

    func recordApplePhotosPulled(
        assetID: String,
        relativePath: String,
        importKey: String,
        latitude: Double? = nil,
        longitude: Double? = nil,
        linkedLibraryAssetID: String? = nil,
        isFavoriteFromPhotos: Bool = false
    ) {
        var changed = false
        if applePhotosPulledAssetIDSet.insert(assetID).inserted { changed = true }
        if applePhotosSyncedPathSet.insert(relativePath).inserted { changed = true }
        if importedKeySet.insert(importKey).inserted { changed = true }

        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        var metaChanged = false
        if let latitude, let longitude, abs(latitude) > 0.0001 || abs(longitude) > 0.0001 {
            if meta.customLatitude != latitude || meta.customLongitude != longitude {
                meta.customLatitude = latitude
                meta.customLongitude = longitude
                metaChanged = true
            }
        }
        let targetAssetID = linkedLibraryAssetID ?? assetID
        if !targetAssetID.isEmpty && meta.applePhotosAssetID != targetAssetID {
            meta.applePhotosAssetID = targetAssetID
            metaChanged = true
        }
        if isFavoriteFromPhotos && syncFavoritesWithApplePhotos && !meta.isFavorite {
            meta.isFavorite = true
            metaChanged = true
        }
        if metaChanged {
            tripData.items[relativePath] = meta
            changed = true
        }

        guard changed else { return }
        tripData.applePhotosPulledAssetIDs = applePhotosPulledAssetIDSet.sorted()
        tripData.applePhotosSyncedPaths = applePhotosSyncedPathSet.sorted()
        tripData.importedKeys = importedKeySet.sorted()
        flushSaveImmediately()
    }

    func setApplePhotosAssetID(_ assetID: String, for relativePath: String) {
        guard !assetID.isEmpty else { return }
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        guard meta.applePhotosAssetID != assetID else { return }
        meta.applePhotosAssetID = assetID
        storeItemMetadata(meta, for: relativePath)
    }

    /// Marks an item as favorite imported from Apple Photos without echoing back to Apple Photos.
    func applyImportedFavoriteFromApplePhotos(for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        guard !meta.isFavorite else { return }
        meta.isFavorite = true
        storeItemMetadata(meta, for: relativePath)
    }

    /// Batch variant: imports many Apple Photos favorites in a single `tripData` mutation so
    /// `rebuildMetadataCaches()` runs once instead of hundreds of times.
    func applyImportedFavoritesFromApplePhotos(for relativePaths: [String]) {
        guard !relativePaths.isEmpty else { return }
        var updatedItems = tripData.items
        var changed = false
        for path in relativePaths {
            var meta = updatedItems[path] ?? MediaItemMetadata()
            if !meta.isFavorite {
                meta.isFavorite = true
                updatedItems[path] = meta
                changed = true
            }
        }
        guard changed else { return }
        tripData.items = updatedItems
        scheduleSave()
    }

    func unsyncedApplePhotosItems(from items: [LibraryMediaItem]) -> [LibraryMediaItem] {
        items.filter { item in
            if item.isCloudStreamed {
                return false
            }
            if applePhotosSyncedPathSet.contains(item.relativePath) {
                return false
            }
            if tripData.applePhotosRawMode == .skipRaw && item.mediaKind == .photo && item.isRaw {
                return false
            }
            return true
        }
    }

    /// Migrates all MemoryBox item metadata (favorites, ratings, notes, edits, custom date/GPS & cover)
    /// when converting a media item between Local storage and Direct Apple Photos Cloud Stream.
    func migrateItemMetadata(
        from oldRelativePath: String,
        to newRelativePath: String,
        linkedAssetID: String?
    ) {
        guard oldRelativePath != newRelativePath else { return }
        if var existing = tripData.items[oldRelativePath] {
            if let linkedAssetID, !linkedAssetID.isEmpty {
                existing.applePhotosAssetID = linkedAssetID
            }
            var target = tripData.items[newRelativePath] ?? MediaItemMetadata()
            target.isFavorite = target.isFavorite || existing.isFavorite
            target.rating = max(target.rating, existing.rating)
            if target.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                target.note = existing.note
            }
            if target.customCaptureDate == nil { target.customCaptureDate = existing.customCaptureDate }
            if !target.hasCustomCoordinates && existing.hasCustomCoordinates {
                target.customLatitude = existing.customLatitude
                target.customLongitude = existing.customLongitude
            }
            if !target.hasActiveEdit && existing.hasActiveEdit {
                target.editState = existing.editState
            }
            if target.applePhotosAssetID == nil {
                target.applePhotosAssetID = existing.applePhotosAssetID ?? linkedAssetID
            }
            tripData.items[newRelativePath] = target
            tripData.items.removeValue(forKey: oldRelativePath)
        } else if let linkedAssetID, !linkedAssetID.isEmpty {
            var target = tripData.items[newRelativePath] ?? MediaItemMetadata()
            if target.applePhotosAssetID == nil {
                target.applePhotosAssetID = linkedAssetID
                tripData.items[newRelativePath] = target
            }
        }

        // Preserve custom & pinned auto cover photo across Local <-> Cloud conversion
        if tripData.coverImageRelativePath == oldRelativePath, let linkedAssetID, newRelativePath.hasPrefix("photos://") {
            tripData.coverImageRelativePath = nil
            tripData.coverApplePhotosAssetID = linkedAssetID
        } else if let coverID = tripData.coverApplePhotosAssetID, oldRelativePath == "photos://\(coverID)", !newRelativePath.hasPrefix("photos://") {
            tripData.coverApplePhotosAssetID = nil
            tripData.coverImageRelativePath = newRelativePath
        }
        if tripData.autoCoverImageRelativePath == oldRelativePath, let linkedAssetID, newRelativePath.hasPrefix("photos://") {
            tripData.autoCoverImageRelativePath = nil
            tripData.autoCoverApplePhotosAssetID = linkedAssetID
        } else if let autoCoverID = tripData.autoCoverApplePhotosAssetID, oldRelativePath == "photos://\(autoCoverID)", !newRelativePath.hasPrefix("photos://") {
            tripData.autoCoverApplePhotosAssetID = nil
            tripData.autoCoverImageRelativePath = newRelativePath
        }
    }

    /// Removes local files from `localScannedItems` after verified offload to Apple Photos (moved to macOS Trash).
    func finalizeLocalFilesOffloadedToCloud(trashedLocalPaths: Set<String>) {
        guard !trashedLocalPaths.isEmpty else { return }
        for path in trashedLocalPaths {
            applePhotosSyncedPathSet.remove(path)
        }
        tripData.applePhotosSyncedPaths = applePhotosSyncedPathSet.sorted()
        cachedCustomCoverCandidate = nil
        cachedAutoCoverCandidate = nil
        localScannedItems.removeAll { trashedLocalPaths.contains($0.relativePath) }
        rebuildMergedLibraryItems()
        pinAutoCoverIfNeeded()
        flushSaveImmediately()
        syncActiveTripCoverCache()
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
        if location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta.latitude = nil
            meta.longitude = nil
        }
        storeDayMetadata(meta, for: dayKey)
    }

    func updateDayCoordinates(latitude: Double?, longitude: Double?, for dayKey: String) {
        var meta = tripData.days[dayKey] ?? DayMetadata()
        guard meta.latitude != latitude || meta.longitude != longitude else { return }
        meta.latitude = latitude
        meta.longitude = longitude
        storeDayMetadata(meta, for: dayKey)
    }

    func setDayLocationAndCoordinates(
        location: String,
        latitude: Double?,
        longitude: Double?,
        for dayKey: String
    ) {
        var meta = tripData.days[dayKey] ?? DayMetadata()
        meta.location = location
        meta.latitude = latitude
        meta.longitude = longitude
        applyDayMetadataUndoable(meta, for: dayKey, actionName: "Tagesort ändern")
    }

    func applyDayMetadataUndoable(_ newMeta: DayMetadata, for dayKey: String, actionName: String = "Tagesinfo ändern") {
        let previous = tripData.days[dayKey] ?? DayMetadata()
        guard previous != newMeta else { return }
        storeDayMetadata(newMeta, for: dayKey)
        registerUndo(actionName: actionName) { store in
            store.applyDayMetadataUndoable(previous, for: dayKey, actionName: actionName)
        }
    }

    /// Automatically geocodes any trip days that have a written location name but no saved map coordinates yet.
    func autoGeocodeUnmappedDays() async -> Int {
        let candidates: [(dayKey: String, location: String)] = unmappedDayGroups.compactMap { group in
            let meta = dayMetadata(for: group.dayKey)
            let trimmed = meta.location.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !meta.hasCoordinates else { return nil }
            return (group.dayKey, trimmed)
        }
        guard !candidates.isEmpty else { return 0 }

        var resolvedCount = 0
        for candidate in candidates {
            if Task.isCancelled { break }
            if let match = await LocationLookupService.geocodePlaceName(candidate.location) {
                updateDayCoordinates(latitude: match.latitude, longitude: match.longitude, for: candidate.dayKey)
                resolvedCount += 1
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return resolvedCount
    }

    /// 1-click batch geocoding: fills in missing day locations & coordinates from photo/video GPS
    /// (and geocodes any typed day locations that don't have map coordinates yet).
    func autoFillAllDaysFromPhotoGPS() async -> Int {
        guard !isAutoGeocodingAllDays else { return 0 }
        isAutoGeocodingAllDays = true
        defer { isAutoGeocodingAllDays = false }

        var updatedDays = await autoGeocodeUnmappedDays()

        for group in chronologicalDayGroups {
            if Task.isCancelled { break }
            let meta = dayMetadata(for: group.dayKey)
            let trimmedLoc = meta.location.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedLoc.isEmpty && meta.hasCoordinates {
                continue
            }

            // Collect valid GPS points for this day and take the median (robust against outlier coordinates)
            var lats: [Double] = []
            var lons: [Double] = []
            for item in group.items {
                if let lat = item.exif.latitude, let lon = item.exif.longitude,
                   abs(lat) > 0.0001 || abs(lon) > 0.0001
                {
                    lats.append(lat)
                    lons.append(lon)
                }
            }
            guard !lats.isEmpty else { continue }
            lats.sort()
            lons.sort()
            let medianLat = lats[lats.count / 2]
            let medianLon = lons[lons.count / 2]

            if trimmedLoc.isEmpty {
                if let place = await LocationLookupService.lookupPlaceName(latitude: medianLat, longitude: medianLon),
                   !place.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    setDayLocationAndCoordinates(
                        location: place,
                        latitude: medianLat,
                        longitude: medianLon,
                        for: group.dayKey
                    )
                    updatedDays += 1
                } else if !meta.hasCoordinates {
                    updateDayCoordinates(latitude: medianLat, longitude: medianLon, for: group.dayKey)
                    updatedDays += 1
                }
                // Respect CLGeocoder rate limits on multi-week trips
                try? await Task.sleep(for: .milliseconds(220))
            } else if !meta.hasCoordinates {
                updateDayCoordinates(latitude: medianLat, longitude: medianLon, for: group.dayKey)
                updatedDays += 1
            }
        }

        return updatedDays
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

    var gpxTracks: [GPXTrackRecord] {
        tripData.gpxTracks
    }

    func addGPXTrack(_ track: GPXTrackRecord) {
        tripData.gpxTracks.removeAll { $0.sourceFilename == track.sourceFilename && $0.name == track.name }
        tripData.gpxTracks.append(track)
        flushSaveImmediately()
    }

    func removeGPXTrack(id: UUID) {
        tripData.gpxTracks.removeAll { $0.id == id }
        flushSaveImmediately()
    }

    func rating(for relativePath: String) -> Int {
        tripData.items[relativePath]?.rating ?? 0
    }

    func setRating(_ rating: Int, for relativePath: String) {
        let clamped = min(5, max(0, rating))
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        let previous = meta.rating
        guard previous != clamped else { return }
        meta.rating = clamped
        storeItemMetadata(meta, for: relativePath)
        registerUndo(actionName: "Bewertung ändern") { store in
            store.setRating(previous, for: relativePath)
        }
    }

    func setRatings(_ rating: Int, for relativePaths: [String]) {
        let clamped = min(5, max(0, rating))
        var previousRatings: [(String, Int)] = []
        for path in relativePaths {
            var meta = tripData.items[path] ?? MediaItemMetadata()
            if meta.rating != clamped {
                previousRatings.append((path, meta.rating))
                meta.rating = clamped
                storeItemMetadata(meta, for: path)
            }
        }
        guard !previousRatings.isEmpty else { return }
        registerUndo(actionName: "Bewertung ändern") { store in
            store.restoreRatings(previousRatings)
        }
    }

    private func restoreRatings(_ entries: [(String, Int)]) {
        var inverse: [(String, Int)] = []
        for (path, rating) in entries {
            var meta = tripData.items[path] ?? MediaItemMetadata()
            inverse.append((path, meta.rating))
            meta.rating = rating
            storeItemMetadata(meta, for: path)
        }
        guard !inverse.isEmpty else { return }
        registerUndo(actionName: "Bewertung ändern") { store in
            store.restoreRatings(inverse)
        }
    }

    func editState(for relativePath: String) -> PhotoEditState {
        tripData.items[relativePath]?.editState ?? PhotoEditState()
    }

    func updateEditState(_ state: PhotoEditState, for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        let previous = meta.editState ?? PhotoEditState()
        guard previous != state else { return }
        meta.editState = state.isIdentity ? nil : state
        storeItemMetadata(meta, for: relativePath)
        registerUndo(actionName: "Bearbeitung ändern") { store in
            store.updateEditState(previous, for: relativePath)
        }
    }

    func isFavorite(relativePath: String) -> Bool {
        tripData.items[relativePath]?.isFavorite ?? false
    }

    func toggleFavorite(for relativePath: String) {
        let current = isFavorite(relativePath: relativePath)
        setFavorite(!current, for: relativePath)
    }

    func setFavorite(_ isFavorite: Bool, for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        let previous = meta.isFavorite
        guard previous != isFavorite else { return }
        meta.isFavorite = isFavorite
        storeItemMetadata(meta, for: relativePath)
        onFavoritesChanged?([relativePath], isFavorite)
        registerUndo(actionName: isFavorite ? "Als Favorit markieren" : "Aus Favoriten entfernen") { store in
            store.setFavorite(previous, for: relativePath)
        }
    }

    func setFavorites(_ isFavorite: Bool, for relativePaths: [String]) {
        var previousStates: [(String, Bool)] = []
        var changedPaths: [String] = []
        for path in relativePaths {
            var meta = tripData.items[path] ?? MediaItemMetadata()
            if meta.isFavorite != isFavorite {
                previousStates.append((path, meta.isFavorite))
                changedPaths.append(path)
                meta.isFavorite = isFavorite
                storeItemMetadata(meta, for: path)
            }
        }
        guard !previousStates.isEmpty else { return }
        onFavoritesChanged?(changedPaths, isFavorite)
        registerUndo(actionName: isFavorite ? "Favoriten hinzufügen" : "Favoriten entfernen") { store in
            store.restoreFavorites(previousStates)
        }
    }

    private func restoreFavorites(_ entries: [(String, Bool)]) {
        var inverse: [(String, Bool)] = []
        var turnedOn: [String] = []
        var turnedOff: [String] = []
        for (path, fav) in entries {
            var meta = tripData.items[path] ?? MediaItemMetadata()
            inverse.append((path, meta.isFavorite))
            meta.isFavorite = fav
            storeItemMetadata(meta, for: path)
            if fav { turnedOn.append(path) } else { turnedOff.append(path) }
        }
        guard !inverse.isEmpty else { return }
        if !turnedOn.isEmpty { onFavoritesChanged?(turnedOn, true) }
        if !turnedOff.isEmpty { onFavoritesChanged?(turnedOff, false) }
        registerUndo(actionName: "Favoriten ändern") { store in
            store.restoreFavorites(inverse)
        }
    }

    /// Safely moves the given local trip items to macOS Trash and cleans up their metadata entries.
    func trashItems(_ items: [LibraryMediaItem]) -> (trashedCount: Int, errors: [String]) {
        let localOnly = items.filter { !$0.isCloudStreamed }
        let fm = FileManager.default
        var trashedPaths = Set<String>()
        var errors: [String] = []

        for item in localOnly {
            do {
                var resultingURL: NSURL?
                try fm.trashItem(at: item.url, resultingItemURL: &resultingURL)
                trashedPaths.insert(item.relativePath)
            } catch {
                errors.append("\(item.filename): \(error.localizedDescription)")
            }
        }

        if !trashedPaths.isEmpty {
            for path in trashedPaths {
                tripData.items.removeValue(forKey: path)
                applePhotosSyncedPathSet.remove(path)
            }
            tripData.applePhotosSyncedPaths = applePhotosSyncedPathSet.sorted()
            cachedCustomCoverCandidate = nil
            cachedAutoCoverCandidate = nil
            localScannedItems.removeAll { trashedPaths.contains($0.relativePath) }
            rebuildMergedLibraryItems()
            pinAutoCoverIfNeeded()
            flushSaveImmediately()
            syncActiveTripCoverCache()
        }

        return (trashedPaths.count, errors)
    }

    private func registerUndo(actionName: String, perform: @escaping @MainActor (TripStore) -> Void) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                perform(target)
            }
        }
        undoManager.setActionName(actionName)
    }

    func updateItemNote(_ note: String, for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        guard meta.note != note else { return }
        meta.note = note
        storeItemMetadata(meta, for: relativePath)
    }

    func setCustomCaptureDate(_ date: Date?, for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        meta.customCaptureDate = date
        storeItemMetadata(meta, for: relativePath)
    }

    func updateItemCoordinates(latitude: Double?, longitude: Double?, for relativePath: String) {
        var meta = tripData.items[relativePath] ?? MediaItemMetadata()
        meta.customLatitude = latitude
        meta.customLongitude = longitude
        storeItemMetadata(meta, for: relativePath)

        if let idx = libraryItems.firstIndex(where: { $0.relativePath == relativePath }) {
            let current = libraryItems[idx]
            var updatedExif = current.exif
            updatedExif.latitude = latitude
            updatedExif.longitude = longitude
            libraryItems[idx] = LibraryMediaItem(
                id: current.id,
                relativePath: current.relativePath,
                url: current.url,
                filename: current.filename,
                fileSize: current.fileSize,
                mediaKind: current.mediaKind,
                isRaw: current.isRaw,
                captureDate: current.captureDate,
                dayKey: current.dayKey,
                exif: updatedExif
            )
        }
    }

    /// Migrates item metadata and Apple Photos sync tracking when a file is moved to a corrected `YYYY-MM-DD/` day folder.
    func migrateItemAfterDateCorrection(
        oldRelativePath: String,
        newRelativePath: String,
        customCaptureDate: Date?
    ) {
        var meta = tripData.items[oldRelativePath] ?? tripData.items[newRelativePath] ?? MediaItemMetadata()
        if let customCaptureDate {
            meta.customCaptureDate = customCaptureDate
        }

        if oldRelativePath != newRelativePath {
            tripData.items.removeValue(forKey: oldRelativePath)
            if applePhotosSyncedPathSet.remove(oldRelativePath) != nil {
                applePhotosSyncedPathSet.insert(newRelativePath)
                tripData.applePhotosSyncedPaths = applePhotosSyncedPathSet.sorted()
            }
            if tripData.coverImageRelativePath == oldRelativePath {
                tripData.coverImageRelativePath = newRelativePath
            }
            if tripData.autoCoverImageRelativePath == oldRelativePath {
                tripData.autoCoverImageRelativePath = newRelativePath
            }
        }

        if meta.isEmpty {
            tripData.items.removeValue(forKey: newRelativePath)
        } else {
            tripData.items[newRelativePath] = meta
        }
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
        let customDatesSnapshot: [String: Date] = tripData.items.compactMapValues(\.customCaptureDate)
        var customCoordsSnapshot: [String: (lat: Double, lon: Double)] = [:]
        for (path, meta) in tripData.items {
            if let lat = meta.customLatitude, let lon = meta.customLongitude,
               abs(lat) > 0.0001 || abs(lon) > 0.0001
            {
                customCoordsSnapshot[path] = (lat, lon)
            }
        }
        let coordsSnapshot = customCoordsSnapshot

        scanTask = Task { [weak self] in
            let scanned = await Self.performLibraryScan(
                rootURL: rootURL,
                customDates: customDatesSnapshot,
                customCoordinates: coordsSnapshot
            )
            guard !Task.isCancelled, let self else { return }
            self.localScannedItems = scanned
            self.isScanningLibrary = false
            self.rebuildMergedLibraryItems()
            self.pinAutoCoverIfNeeded()
            self.syncActiveTripCoverCache()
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

    private static func performLibraryScan(
        rootURL: URL,
        customDates: [String: Date],
        customCoordinates: [String: (lat: Double, lon: Double)]
    ) async -> [LibraryMediaItem] {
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
                let customDate = customDates[candidate.relativePath]
                let customCoord = customCoordinates[candidate.relativePath]
                index += 1
                group.addTask {
                    await Self.buildLibraryItem(
                        candidate: candidate,
                        customCaptureDate: customDate,
                        customCoordinate: customCoord
                    )
                }
            }

            while let result = await group.next() {
                if let item = result {
                    items.append(item)
                }
                if index < candidateFiles.count, !Task.isCancelled {
                    let candidate = candidateFiles[index]
                    let customDate = customDates[candidate.relativePath]
                    let customCoord = customCoordinates[candidate.relativePath]
                    index += 1
                    group.addTask {
                        await Self.buildLibraryItem(
                            candidate: candidate,
                            customCaptureDate: customDate,
                            customCoordinate: customCoord
                        )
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
        candidate: (url: URL, relativePath: String, kind: MediaKind, fileSize: Int64),
        customCaptureDate: Date?,
        customCoordinate: (lat: Double, lon: Double)?
    ) async -> LibraryMediaItem? {
        if Task.isCancelled { return nil }
        var exif = await MetadataService.extractMetadata(for: candidate.url, kind: candidate.kind)
        if exif.latitude == nil || exif.longitude == nil, let customCoordinate {
            exif.latitude = customCoordinate.lat
            exif.longitude = customCoordinate.lon
        }
        let folderDayKey = MetadataService.parseDayKeyFromPath(relativePath: candidate.relativePath)

        let captureDate: Date
        let dayKey: String
        if let customCaptureDate {
            captureDate = customCaptureDate
            dayKey = DateFormatters.dayKey(from: customCaptureDate)
        } else if let exifDate = exif.captureDate {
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
        sortOrder: DaySortOrder,
        minRating: Int = 0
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

                if minRating > 0 {
                    guard rating(for: item.relativePath) >= minRating else { return false }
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
