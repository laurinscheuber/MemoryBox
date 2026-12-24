import Foundation
import Observation

@MainActor
@Observable
final class IngestViewModel {
    private static let applePhotosToggleDefaultsKey = "MemoryBox.alsoImportToApplePhotos"
    private static let groupRawDefaultsKey = "MemoryBox.groupRawWithJpeg"
    private static let autoAdvanceDefaultsKey = "MemoryBox.autoAdvanceOnCull"

    var filter: IngestFilter = .onlyNew
    var deleteImportedAfterVerify: Bool = false
    var alsoImportToApplePhotos: Bool = UserDefaults.standard.bool(forKey: IngestViewModel.applePhotosToggleDefaultsKey) {
        didSet {
            UserDefaults.standard.set(alsoImportToApplePhotos, forKey: Self.applePhotosToggleDefaultsKey)
        }
    }
    var groupRawWithJpeg: Bool = (UserDefaults.standard.object(forKey: IngestViewModel.groupRawDefaultsKey) as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(groupRawWithJpeg, forKey: Self.groupRawDefaultsKey)
        }
    }
    var autoAdvanceOnCull: Bool = UserDefaults.standard.bool(forKey: IngestViewModel.autoAdvanceDefaultsKey) {
        didSet {
            UserDefaults.standard.set(autoAdvanceOnCull, forKey: Self.autoAdvanceDefaultsKey)
        }
    }
    var cameraClockOffsetSeconds: TimeInterval = 0
    var selectedItemID: String?
    var lightboxItemID: String?
    var isCompareMode: Bool = false

    private(set) var decisionsByItemID: [String: IngestDecision] = [:]
    private(set) var isExecuting: Bool = false
    private(set) var progress: IngestProgress?
    private(set) var recentlyImportedURLs: [URL] = []
    var pendingDeletionBatch: PendingDeletionBatch?
    var lastReport: IngestReport?
    var needsTargetFolderAlert: Bool = false

    private let ingestService = IngestService()
    private var activeApplePhotosService: ApplePhotosService?
    private var executionTask: Task<Void, Never>?

    /// Synchronizes default decisions whenever device items or history change.
    /// New items default to `.importItem`; already imported/ignored items default to `.skip`.
    func syncDecisions(for items: [DeviceMediaItem], tripStore: TripStore) {
        let validIDs = Set(items.map(\.id))
        decisionsByItemID = decisionsByItemID.filter { validIDs.contains($0.key) }

        for item in items {
            if decisionsByItemID[item.id] == nil {
                let isKnown = tripStore.isKnown(importKey: item.importKey)
                decisionsByItemID[item.id] = isKnown ? .skip : .importItem
            }
        }
    }

    func decision(for item: DeviceMediaItem, tripStore: TripStore) -> IngestDecision {
        if let existing = decisionsByItemID[item.id] {
            return existing
        }
        return tripStore.isKnown(importKey: item.importKey) ? .skip : .importItem
    }

    func setDecision(_ decision: IngestDecision, for itemID: String) {
        decisionsByItemID[itemID] = decision
    }

    func setDecision(_ decision: IngestDecision, for group: IngestDisplayGroup) {
        for item in group.allItems {
            decisionsByItemID[item.id] = decision
        }
    }

    func setDecisionForAllGroups(_ decision: IngestDecision, groups: [IngestDisplayGroup]) {
        for group in groups {
            setDecision(decision, for: group)
        }
    }

    func setDecisionForAll(_ decision: IngestDecision, items: [DeviceMediaItem]) {
        for item in items {
            decisionsByItemID[item.id] = decision
        }
    }

    func historyStatus(for group: IngestDisplayGroup, tripStore: TripStore) -> DeviceHistoryStatus {
        let primaryStatus = tripStore.historyStatus(for: group.primaryItem.importKey)
        if let raw = group.pairedRawItem {
            let rawStatus = tripStore.historyStatus(for: raw.importKey)
            if primaryStatus == .new || rawStatus == .new {
                return .new
            }
        }
        return primaryStatus
    }

    func filteredGroups(from allItems: [DeviceMediaItem], tripStore: TripStore) -> [IngestDisplayGroup] {
        let filtered = filteredItems(from: allItems, tripStore: tripStore)
        guard groupRawWithJpeg else {
            return filtered.map { IngestDisplayGroup(primaryItem: $0, pairedRawItem: nil) }
        }

        var jpegByKey: [String: DeviceMediaItem] = [:]
        var rawByKey: [String: DeviceMediaItem] = [:]
        var orderedKeys: [String] = []
        var seenKeys = Set<String>()
        var nonGrouped: [(order: Int, item: DeviceMediaItem)] = []
        var keyOrder: [String: Int] = [:]

        for (index, item) in filtered.enumerated() {
            guard item.mediaKind == .photo else {
                nonGrouped.append((index, item))
                continue
            }
            let key = Self.pairKey(for: item)
            if seenKeys.insert(key).inserted {
                orderedKeys.append(key)
                keyOrder[key] = index
            }
            if item.isRaw {
                if rawByKey[key] == nil {
                    rawByKey[key] = item
                } else {
                    nonGrouped.append((index, item))
                }
            } else {
                if jpegByKey[key] == nil {
                    jpegByKey[key] = item
                } else {
                    nonGrouped.append((index, item))
                }
            }
        }

        var indexedGroups: [(order: Int, group: IngestDisplayGroup)] = []
        for key in orderedKeys {
            let order = keyOrder[key] ?? 0
            if let jpeg = jpegByKey[key] {
                indexedGroups.append((order, IngestDisplayGroup(primaryItem: jpeg, pairedRawItem: rawByKey[key])))
            } else if let raw = rawByKey[key] {
                indexedGroups.append((order, IngestDisplayGroup(primaryItem: raw, pairedRawItem: nil)))
            }
        }
        for entry in nonGrouped {
            indexedGroups.append((entry.order, IngestDisplayGroup(primaryItem: entry.item, pairedRawItem: nil)))
        }

        indexedGroups.sort { $0.order < $1.order }
        return indexedGroups.map(\.group)
    }

    private static func pairKey(for item: DeviceMediaItem) -> String {
        let ns = item.filename as NSString
        let stem = ns.deletingPathExtension.lowercased()
        let folderPart = item.sourceURL?.deletingLastPathComponent().path.lowercased() ?? item.deviceID
        let dayPart = item.captureDate.map(DateFormatters.dayKey(from:)) ?? "nodate"
        return "\(folderPart)|\(dayPart)|\(stem)"
    }

    func filteredItems(from allItems: [DeviceMediaItem], tripStore: TripStore) -> [DeviceMediaItem] {
        switch filter {
        case .onlyNew:
            return allItems.filter { !tripStore.isKnown(importKey: $0.importKey) }
        case .all:
            return allItems
        case .photosOnly:
            return allItems.filter { $0.mediaKind == .photo }
        case .videosOnly:
            return allItems.filter { $0.mediaKind == .video }
        }
    }

    func counts(for allItems: [DeviceMediaItem], tripStore: TripStore) -> (importCount: Int, deleteCount: Int, skipNewCount: Int, newCount: Int) {
        var importCount = 0
        var deleteCount = 0
        var skipNewCount = 0
        var newCount = 0

        for item in allItems {
            let isKnown = tripStore.isKnown(importKey: item.importKey)
            if !isKnown { newCount += 1 }
            let dec = decision(for: item, tripStore: tripStore)
            switch dec {
            case .importItem:
                importCount += 1
            case .deleteFromDevice:
                deleteCount += 1
            case .skip:
                if !isKnown {
                    skipNewCount += 1
                }
            }
        }
        return (importCount, deleteCount, skipNewCount, newCount)
    }

    // MARK: - Selection & Keyboard Navigation

    func ensureValidSelection(in visibleGroups: [IngestDisplayGroup]) {
        if let current = selectedItemID, visibleGroups.contains(where: { $0.id == current }) {
            return
        }
        selectedItemID = visibleGroups.first?.id
    }

    func moveSelection(by delta: Int, in visibleGroups: [IngestDisplayGroup]) {
        guard !visibleGroups.isEmpty else {
            selectedItemID = nil
            lightboxItemID = nil
            return
        }

        let currentID = lightboxItemID ?? selectedItemID
        let currentIndex = visibleGroups.firstIndex { $0.id == currentID } ?? -1
        let nextIndex: Int
        if currentIndex < 0 {
            nextIndex = 0
        } else {
            nextIndex = max(0, min(visibleGroups.count - 1, currentIndex + delta))
        }
        let targetID = visibleGroups[nextIndex].id
        selectedItemID = targetID
        if lightboxItemID != nil {
            lightboxItemID = targetID
        }
    }

    func toggleLightbox(in visibleGroups: [IngestDisplayGroup]) {
        if lightboxItemID != nil {
            lightboxItemID = nil
            isCompareMode = false
            return
        }
        if let selected = selectedItemID, visibleGroups.contains(where: { $0.id == selected }) {
            lightboxItemID = selected
        } else if let first = visibleGroups.first {
            selectedItemID = first.id
            lightboxItemID = first.id
        }
    }

    func applyDecisionToSelection(_ decision: IngestDecision, in visibleGroups: [IngestDisplayGroup]) {
        guard let targetID = lightboxItemID ?? selectedItemID ?? visibleGroups.first?.id,
              let group = visibleGroups.first(where: { $0.id == targetID })
        else { return }
        selectedItemID = targetID
        setDecision(decision, for: group)
        if autoAdvanceOnCull {
            moveSelection(by: 1, in: visibleGroups)
        }
    }

    // MARK: - Action Execution Pipeline

    func executeActions(
        device: ConnectedDevice,
        allItems: [DeviceMediaItem],
        deviceMonitor: DeviceMonitorService,
        tripStore: TripStore,
        applePhotos: ApplePhotosService
    ) {
        guard !isExecuting else { return }

        let itemsToImport = allItems.filter { decision(for: $0, tripStore: tripStore) == .importItem }
        let itemsMarkedDelete = allItems.filter { decision(for: $0, tripStore: tripStore) == .deleteFromDevice }
        let newlyIgnored = allItems.filter {
            !tripStore.isKnown(importKey: $0.importKey) && decision(for: $0, tripStore: tripStore) == .skip
        }

        if !itemsToImport.isEmpty && tripStore.targetFolderURL == nil {
            needsTargetFolderAlert = true
            return
        }

        guard !itemsToImport.isEmpty || !itemsMarkedDelete.isEmpty || !newlyIgnored.isEmpty else {
            return
        }

        // If nothing to copy, record ignored items and jump straight to deletion confirmation
        if itemsToImport.isEmpty {
            if !newlyIgnored.isEmpty {
                tripStore.recordIgnoredKeys(newlyIgnored.map(\.importKey))
            }
            if !itemsMarkedDelete.isEmpty {
                pendingDeletionBatch = PendingDeletionBatch(
                    device: device,
                    markedForDeletion: itemsMarkedDelete,
                    verifiedImportedForDeletion: [],
                    importedCount: 0,
                    applePhotosImportedCount: 0,
                    ignoredCount: newlyIgnored.count,
                    importedFileURLs: [],
                    copyErrors: []
                )
            } else {
                lastReport = IngestReport(
                    importedCount: 0,
                    verifiedCount: 0,
                    applePhotosImportedCount: 0,
                    ignoredCount: newlyIgnored.count,
                    deletedCount: 0,
                    wasCancelled: false,
                    importedFileURLs: [],
                    errors: []
                )
            }
            return
        }

        guard let targetFolderURL = tripStore.targetFolderURL else {
            needsTargetFolderAlert = true
            return
        }

        isExecuting = true
        let deleteAfterVerify = deleteImportedAfterVerify
        let shouldUploadToApplePhotos = alsoImportToApplePhotos
        let clockOffset = cameraClockOffsetSeconds
        activeApplePhotosService = applePhotos

        executionTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await self.ingestService.copyAndVerify(
                itemsToImport: itemsToImport,
                newlyIgnoredItems: newlyIgnored,
                targetFolderURL: targetFolderURL,
                cameraClockOffsetSeconds: clockOffset,
                deviceMonitor: deviceMonitor,
                tripStore: tripStore
            ) { progress in
                self.progress = progress
            }

            // Reset decisions for successfully imported items so they don't re-import immediately
            for imported in outcome.verifiedImportedItems {
                self.decisionsByItemID[imported.id] = .skip
            }

            let importedURLs = outcome.copiedFiles.map(\.destinationURL)
            if !importedURLs.isEmpty {
                self.recentlyImportedURLs = importedURLs
            }

            // Optional Apple Photos import right after verified local copy
            var applePhotosImportedCount = 0
            var allErrors = outcome.errors
            var wasCancelled = outcome.wasCancelled

            if shouldUploadToApplePhotos && !outcome.wasCancelled && !outcome.copiedFiles.isEmpty {
                let uploadItems = outcome.copiedFiles
                    .filter { !tripStore.isSyncedToApplePhotos(relativePath: $0.relativePath) }
                    .map {
                        ApplePhotosUploadItem(
                            url: $0.destinationURL,
                            relativePath: $0.relativePath,
                            mediaKind: $0.item.mediaKind,
                            isRaw: $0.item.isRaw,
                            captureDate: $0.captureDate
                        )
                    }

                if !uploadItems.isEmpty {
                    let photosOutcome = await applePhotos.importFiles(
                        uploadItems,
                        albumName: tripStore.effectiveApplePhotosAlbumName,
                        rawMode: tripStore.applePhotosRawMode,
                        tripStore: tripStore
                    ) { photoProgress in
                        self.progress = IngestProgress(
                            phase: .applePhotos,
                            currentFilename: photoProgress.currentFilename,
                            completedCount: photoProgress.completedCount,
                            totalCount: photoProgress.totalCount
                        )
                    }
                    applePhotosImportedCount = photosOutcome.importedAssetCount
                    allErrors.append(contentsOf: photosOutcome.errors)
                    if photosOutcome.wasCancelled {
                        wasCancelled = true
                    }
                }
            }

            self.activeApplePhotosService = nil
            self.isExecuting = false
            self.progress = nil

            if !outcome.verifiedImportedItems.isEmpty {
                tripStore.scanLibrary()
            }

            let verifiedToDelete = deleteAfterVerify ? outcome.verifiedImportedItems : []
            let hasDeletions = !wasCancelled && (!itemsMarkedDelete.isEmpty || !verifiedToDelete.isEmpty)

            if hasDeletions {
                self.pendingDeletionBatch = PendingDeletionBatch(
                    device: device,
                    markedForDeletion: itemsMarkedDelete,
                    verifiedImportedForDeletion: verifiedToDelete,
                    importedCount: outcome.verifiedImportedItems.count,
                    applePhotosImportedCount: applePhotosImportedCount,
                    ignoredCount: outcome.ignoredItems.count,
                    importedFileURLs: importedURLs,
                    copyErrors: allErrors
                )
            } else {
                self.lastReport = IngestReport(
                    importedCount: outcome.verifiedImportedItems.count,
                    verifiedCount: outcome.verifiedImportedItems.count,
                    applePhotosImportedCount: applePhotosImportedCount,
                    ignoredCount: outcome.ignoredItems.count,
                    deletedCount: 0,
                    wasCancelled: wasCancelled,
                    importedFileURLs: importedURLs,
                    errors: allErrors
                )
            }
        }
    }

    func confirmPendingDeletion(deviceMonitor: DeviceMonitorService) {
        guard let batch = pendingDeletionBatch else { return }
        pendingDeletionBatch = nil
        isExecuting = true

        executionTask = Task { [weak self] in
            guard let self else { return }
            let deleteOutcome = await self.ingestService.deleteFromDevice(
                device: batch.device,
                itemsToDelete: batch.allItemsToDelete,
                deviceMonitor: deviceMonitor
            ) { progress in
                self.progress = progress
            }

            deviceMonitor.removeDeletedItems(ids: deleteOutcome.deletedItemIDs, from: batch.device.id)
            for deletedID in deleteOutcome.deletedItemIDs {
                self.decisionsByItemID.removeValue(forKey: deletedID)
                if self.selectedItemID == deletedID { self.selectedItemID = nil }
                if self.lightboxItemID == deletedID { self.lightboxItemID = nil }
            }

            self.isExecuting = false
            self.progress = nil
            self.lastReport = IngestReport(
                importedCount: batch.importedCount,
                verifiedCount: batch.importedCount,
                applePhotosImportedCount: batch.applePhotosImportedCount,
                ignoredCount: batch.ignoredCount,
                deletedCount: deleteOutcome.deletedItemIDs.count,
                wasCancelled: deleteOutcome.wasCancelled,
                importedFileURLs: batch.importedFileURLs,
                errors: batch.copyErrors + deleteOutcome.errors
            )
        }
    }

    func declinePendingDeletion() {
        guard let batch = pendingDeletionBatch else { return }
        pendingDeletionBatch = nil
        lastReport = IngestReport(
            importedCount: batch.importedCount,
            verifiedCount: batch.importedCount,
            applePhotosImportedCount: batch.applePhotosImportedCount,
            ignoredCount: batch.ignoredCount,
            deletedCount: 0,
            wasCancelled: false,
            importedFileURLs: batch.importedFileURLs,
            errors: batch.copyErrors
        )
    }

    func cancelExecution() {
        ingestService.cancelCurrentOperation()
        activeApplePhotosService?.cancelCurrentUpload()
        executionTask?.cancel()
    }

    func dismissRecentlyImportedBanner() {
        recentlyImportedURLs = []
    }
}
