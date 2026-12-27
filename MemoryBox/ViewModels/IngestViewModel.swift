import Foundation
import Observation

@MainActor
@Observable
final class IngestViewModel {
    private static let applePhotosToggleDefaultsKey = "MemoryBox.alsoImportToApplePhotos"
    private static let groupRawDefaultsKey = "MemoryBox.groupRawWithJpeg"
    private static let autoAdvanceDefaultsKey = "MemoryBox.autoAdvanceOnCull"
    private static let instantDeleteDefaultsKey = "MemoryBox.ingestInstantDeleteMode"
    private static let persistedDecisionsDefaultsKey = "MemoryBox.pendingIngestDecisions.v1"
    private static let maxPersistedDecisions = 4000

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
    var instantDeleteMode: Bool = UserDefaults.standard.bool(forKey: IngestViewModel.instantDeleteDefaultsKey) {
        didSet {
            UserDefaults.standard.set(instantDeleteMode, forKey: Self.instantDeleteDefaultsKey)
        }
    }
    var cameraClockOffsetSeconds: TimeInterval = 0
    var selectedItemID: String?
    var selectedImportKey: String?
    var lightboxItemID: String?
    var lightboxImportKey: String?
    var isCompareMode: Bool = false

    /// Decisions keyed by stable `importKey` (`filename|size|captureDate`) and persisted to UserDefaults
    /// so brief camera reconnects, PTP handle changes, or cataloging updates NEVER wipe culling decisions.
    private(set) var decisionsByImportKey: [String: IngestDecision] = IngestViewModel.loadPersistedDecisions()
    private(set) var isExecuting: Bool = false
    private(set) var isDeletingSingleItem: Bool = false
    private(set) var progress: IngestProgress?
    private(set) var recentlyImportedURLs: [URL] = []
    var pendingDeletionBatch: PendingDeletionBatch?
    var pendingImmediateDeleteGroup: IngestDisplayGroup?
    var lastReport: IngestReport?
    var needsTargetFolderAlert: Bool = false

    private let ingestService = IngestService()
    private var activeApplePhotosService: ApplePhotosService?
    private var executionTask: Task<Void, Never>?

    private static func loadPersistedDecisions() -> [String: IngestDecision] {
        guard let raw = UserDefaults.standard.dictionary(forKey: persistedDecisionsDefaultsKey) as? [String: String] else {
            return [:]
        }
        var result: [String: IngestDecision] = [:]
        result.reserveCapacity(raw.count)
        for (key, rawValue) in raw {
            if let decision = IngestDecision(rawValue: rawValue) {
                result[key] = decision
            }
        }
        return result
    }

    private func persistDecisions() {
        var encoded: [String: String] = [:]
        if decisionsByImportKey.count > Self.maxPersistedDecisions {
            for (key, value) in decisionsByImportKey.prefix(Self.maxPersistedDecisions) {
                encoded[key] = value.rawValue
            }
        } else {
            encoded.reserveCapacity(decisionsByImportKey.count)
            for (key, value) in decisionsByImportKey {
                encoded[key] = value.rawValue
            }
        }
        UserDefaults.standard.set(encoded, forKey: Self.persistedDecisionsDefaultsKey)
    }

    /// Explicit user culling choices stay intact across cataloging updates, reconnects, and restarts;
    /// untouched items automatically derive their default (`.importItem` for new, `.skip` for known).
    func syncDecisions(for items: [DeviceMediaItem], tripStore: TripStore) {
        // Deliberately non-destructive: never wipe user choices when cataloging or reconnecting.
        _ = items
        _ = tripStore
    }

    func decision(for item: DeviceMediaItem, tripStore: TripStore) -> IngestDecision {
        if let existing = decisionsByImportKey[item.importKey] {
            return existing
        }
        return tripStore.isKnown(importKey: item.importKey) ? .skip : .importItem
    }

    func setDecision(_ decision: IngestDecision, for item: DeviceMediaItem) {
        decisionsByImportKey[item.importKey] = decision
        persistDecisions()
    }

    func setDecision(_ decision: IngestDecision, for group: IngestDisplayGroup) {
        for item in group.allItems {
            decisionsByImportKey[item.importKey] = decision
        }
        persistDecisions()
    }

    func setDecisionForAllGroups(_ decision: IngestDecision, groups: [IngestDisplayGroup]) {
        for group in groups {
            for item in group.allItems {
                decisionsByImportKey[item.importKey] = decision
            }
        }
        persistDecisions()
    }

    func setDecisionForAll(_ decision: IngestDecision, items: [DeviceMediaItem]) {
        for item in items {
            decisionsByImportKey[item.importKey] = decision
        }
        persistDecisions()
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

    func resolveLightboxGroup(in visibleGroups: [IngestDisplayGroup]) -> IngestDisplayGroup? {
        guard lightboxItemID != nil || lightboxImportKey != nil else { return nil }
        if let id = lightboxItemID {
            if let exact = visibleGroups.first(where: { $0.id == id }) {
                return exact
            }
            if let memberMatch = visibleGroups.first(where: { group in
                group.allItems.contains { $0.id == id }
            }) {
                return memberMatch
            }
        }
        if let key = lightboxImportKey {
            if let keyMatch = visibleGroups.first(where: { group in
                group.allItems.contains { $0.importKey == key }
            }) {
                return keyMatch
            }
        }
        return nil
    }

    func openLightbox(for group: IngestDisplayGroup) {
        selectedItemID = group.id
        selectedImportKey = group.primaryItem.importKey
        lightboxItemID = group.id
        lightboxImportKey = group.primaryItem.importKey
    }

    func selectGroup(_ group: IngestDisplayGroup) {
        selectedItemID = group.id
        selectedImportKey = group.primaryItem.importKey
    }

    func closeLightbox() {
        lightboxItemID = nil
        lightboxImportKey = nil
        isCompareMode = false
    }

    func ensureValidSelection(in visibleGroups: [IngestDisplayGroup]) {
        // Heal lightbox ID if RAW+JPG pairing or PTP reconnect changed the primary item ID
        if let resolvedLightbox = resolveLightboxGroup(in: visibleGroups) {
            if lightboxItemID != resolvedLightbox.id {
                lightboxItemID = resolvedLightbox.id
            }
            if lightboxImportKey != resolvedLightbox.primaryItem.importKey {
                lightboxImportKey = resolvedLightbox.primaryItem.importKey
            }
        }

        if let current = selectedItemID {
            if visibleGroups.contains(where: { $0.id == current }) {
                return
            }
            if let memberMatch = visibleGroups.first(where: { group in
                group.allItems.contains { $0.id == current }
            }) {
                selectedItemID = memberMatch.id
                selectedImportKey = memberMatch.primaryItem.importKey
                return
            }
        }
        if let key = selectedImportKey,
           let keyMatch = visibleGroups.first(where: { group in
               group.allItems.contains { $0.importKey == key }
           })
        {
            selectedItemID = keyMatch.id
            selectedImportKey = keyMatch.primaryItem.importKey
            return
        }
        if let first = visibleGroups.first {
            selectedItemID = first.id
            selectedImportKey = first.primaryItem.importKey
        } else {
            selectedItemID = nil
        }
    }

    func moveSelection(by delta: Int, in visibleGroups: [IngestDisplayGroup]) {
        guard !visibleGroups.isEmpty else {
            selectedItemID = nil
            selectedImportKey = nil
            closeLightbox()
            return
        }

        let currentGroup = resolveLightboxGroup(in: visibleGroups)
            ?? visibleGroups.first(where: { $0.id == selectedItemID })
        let currentIndex = currentGroup.flatMap { group in
            visibleGroups.firstIndex(where: { $0.id == group.id })
        } ?? -1
        let nextIndex: Int
        if currentIndex < 0 {
            nextIndex = 0
        } else {
            nextIndex = max(0, min(visibleGroups.count - 1, currentIndex + delta))
        }
        let targetGroup = visibleGroups[nextIndex]
        selectedItemID = targetGroup.id
        selectedImportKey = targetGroup.primaryItem.importKey
        if lightboxItemID != nil || lightboxImportKey != nil {
            lightboxItemID = targetGroup.id
            lightboxImportKey = targetGroup.primaryItem.importKey
        }
    }

    func toggleLightbox(in visibleGroups: [IngestDisplayGroup]) {
        if lightboxItemID != nil || lightboxImportKey != nil {
            closeLightbox()
            return
        }
        if let selected = selectedItemID,
           let match = visibleGroups.first(where: { $0.id == selected })
        {
            openLightbox(for: match)
        } else if let first = visibleGroups.first {
            openLightbox(for: first)
        }
    }

    func activeTargetGroup(in visibleGroups: [IngestDisplayGroup]) -> IngestDisplayGroup? {
        if let lightbox = resolveLightboxGroup(in: visibleGroups) {
            return lightbox
        }
        if let selected = selectedItemID,
           let match = visibleGroups.first(where: { $0.id == selected })
        {
            return match
        }
        return visibleGroups.first
    }

    func applyDecisionToSelection(_ decision: IngestDecision, in visibleGroups: [IngestDisplayGroup]) {
        guard let group = activeTargetGroup(in: visibleGroups) else { return }
        selectGroup(group)
        setDecision(decision, for: group)
        if autoAdvanceOnCull {
            moveSelection(by: 1, in: visibleGroups)
        }
    }

    /// Immediately deletes a single media item (or RAW+JPG pair) directly from the camera / SD card
    /// and seamlessly advances the Lightbox/selection to the neighboring item.
    func deleteGroupImmediately(
        _ group: IngestDisplayGroup,
        device: ConnectedDevice,
        visibleGroups: [IngestDisplayGroup],
        deviceMonitor: DeviceMonitorService,
        onCompleted: @escaping @MainActor (Bool, String) -> Void
    ) {
        guard !isExecuting && !isDeletingSingleItem else { return }

        let targetItems = group.allItems
        let targetIDs = Set(targetItems.map(\.id))
        let targetKeys = Set(targetItems.map(\.importKey))
        let wasInLightbox = (resolveLightboxGroup(in: visibleGroups)?.id == group.id)
        let currentIndex = visibleGroups.firstIndex(where: { $0.id == group.id })

        // Pre-compute the surviving neighbor so Lightbox never drops out or jumps randomly
        let remainingAfter = visibleGroups.filter { !targetIDs.contains($0.id) }
        let nextNeighbor: IngestDisplayGroup? = {
            guard !remainingAfter.isEmpty else { return nil }
            if let currentIndex {
                let clamped = min(currentIndex, remainingAfter.count - 1)
                return remainingAfter[clamped]
            }
            return remainingAfter.first
        }()

        isDeletingSingleItem = true
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.ingestService.deleteFromDevice(
                device: device,
                itemsToDelete: targetItems,
                deviceMonitor: deviceMonitor
            ) { _ in }

            if !outcome.deletedItemIDs.isEmpty {
                deviceMonitor.removeDeletedItems(ids: outcome.deletedItemIDs, from: device.id)
                for key in targetKeys {
                    self.decisionsByImportKey.removeValue(forKey: key)
                }
                self.persistDecisions()

                if let nextNeighbor {
                    self.selectedItemID = nextNeighbor.id
                    self.selectedImportKey = nextNeighbor.primaryItem.importKey
                    if wasInLightbox {
                        self.lightboxItemID = nextNeighbor.id
                        self.lightboxImportKey = nextNeighbor.primaryItem.importKey
                    }
                } else {
                    self.selectedItemID = nil
                    self.selectedImportKey = nil
                    if wasInLightbox {
                        self.closeLightbox()
                    }
                }
            }

            self.isDeletingSingleItem = false

            if outcome.deletedItemIDs.count == targetItems.count {
                let label = targetItems.count > 1
                    ? "«\(group.primaryItem.filename)» (+ RAW) direkt von «\(device.name)» gelöscht"
                    : "«\(group.primaryItem.filename)» direkt von «\(device.name)» gelöscht"
                onCompleted(true, label)
            } else if !outcome.deletedItemIDs.isEmpty {
                let detail = outcome.errors.first ?? "Teilweise gelöscht."
                onCompleted(false, detail)
            } else {
                let detail = outcome.errors.first ?? "«\(group.primaryItem.filename)» konnte nicht gelöscht werden."
                onCompleted(false, detail)
            }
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

            // Clear explicit decisions for successfully imported items (now known in tripStore -> default .skip)
            for imported in outcome.verifiedImportedItems {
                self.decisionsByImportKey.removeValue(forKey: imported.importKey)
            }
            if !outcome.verifiedImportedItems.isEmpty {
                self.persistDecisions()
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
            let deletedItems = batch.allItemsToDelete.filter { deleteOutcome.deletedItemIDs.contains($0.id) }
            for deleted in deletedItems {
                self.decisionsByImportKey.removeValue(forKey: deleted.importKey)
                if self.selectedItemID == deleted.id {
                    self.selectedItemID = nil
                    self.selectedImportKey = nil
                }
                if self.lightboxItemID == deleted.id {
                    self.closeLightbox()
                }
            }
            if !deletedItems.isEmpty {
                self.persistDecisions()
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
