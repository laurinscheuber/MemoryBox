import AppKit
import Foundation
import ImageCaptureCore
import Observation

@MainActor
@Observable
final class DeviceMonitorService: NSObject {
    private(set) var devices: [ConnectedDevice] = []
    private(set) var itemsByDeviceID: [String: [DeviceMediaItem]] = [:]
    private(set) var lastErrorMessage: String?

    private let browser = ICDeviceBrowser()
    private var ptpDevicesByID: [String: ICCameraDevice] = [:]
    private var ptpFilesByItemID: [String: ICCameraFile] = [:]
    private var ptpRebuildTasks: [String: Task<Void, Never>] = [:]
    private var volumeScanTasks: [String: Task<Void, Never>] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isStarted = false

    @ObservationIgnored private var ingestViewModelsByDeviceID: [String: IngestViewModel] = [:]
    @ObservationIgnored private var lastKnownDeviceNames: [String: String] = [:]
    @ObservationIgnored private(set) var lastUserEjectedDeviceIDs: Set<String> = []

    override init() {
        super.init()
    }

    func startMonitoring() {
        guard !isStarted else { return }
        isStarted = true

        startVolumeMonitoring()
        startPTPBrowser()
    }

    func stopMonitoring() {
        guard isStarted else { return }
        isStarted = false

        browser.stop()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        for task in volumeScanTasks.values {
            task.cancel()
        }
        volumeScanTasks.removeAll()

        for task in ptpRebuildTasks.values {
            task.cancel()
        }
        ptpRebuildTasks.removeAll()

        for camera in ptpDevicesByID.values {
            if camera.hasOpenSession {
                camera.requestCloseSession()
            }
        }
    }

    func refreshAll() {
        scanMountedVolumes()
        for (deviceID, camera) in ptpDevicesByID {
            rebuildPTPItems(for: camera, deviceID: deviceID)
        }
    }

    // MARK: - Accessors

    func device(for id: String) -> ConnectedDevice? {
        devices.first { $0.id == id }
    }

    /// Stable reference-cached `IngestViewModel` per device ID so SwiftUI view redraws
    /// never mutate `@State` during `body` and brief USB-C/PTP reconnects keep all state intact.
    func ingestViewModel(for deviceID: String) -> IngestViewModel {
        if let existing = ingestViewModelsByDeviceID[deviceID] {
            return existing
        }
        let created = IngestViewModel()
        ingestViewModelsByDeviceID[deviceID] = created
        return created
    }

    func lastKnownDeviceName(for deviceID: String) -> String {
        device(for: deviceID)?.name ?? lastKnownDeviceNames[deviceID] ?? "Kamera"
    }

    func clearUserEjectedFlag(for deviceID: String) {
        lastUserEjectedDeviceIDs.remove(deviceID)
    }

    func items(for deviceID: String) -> [DeviceMediaItem] {
        itemsByDeviceID[deviceID] ?? []
    }

    func cameraDevice(for deviceID: String) -> ICCameraDevice? {
        ptpDevicesByID[deviceID]
    }

    func cameraFile(for itemID: String) -> ICCameraFile? {
        ptpFilesByItemID[itemID]
    }

    func newItemCount(for deviceID: String, tripStore: TripStore) -> Int {
        let items = itemsByDeviceID[deviceID] ?? []
        return items.reduce(0) { count, item in
            count + (tripStore.isKnown(importKey: item.importKey) ? 0 : 1)
        }
    }

    func removeDeletedItems(ids: Set<String>, from deviceID: String) {
        guard !ids.isEmpty else { return }
        if var list = itemsByDeviceID[deviceID] {
            list.removeAll { ids.contains($0.id) }
            itemsByDeviceID[deviceID] = list
        }
        for id in ids {
            ptpFilesByItemID.removeValue(forKey: id)
        }
    }

    func ejectDevice(_ device: ConnectedDevice) {
        lastUserEjectedDeviceIDs.insert(device.id)
        switch device.transport {
        case .volume:
            guard let volumeURL = device.volumeURL else { return }
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
            } catch {
                lastErrorMessage = "Auswerfen von «\(device.name)» fehlgeschlagen: \(error.localizedDescription)"
            }
        case .ptp:
            guard let camera = ptpDevicesByID[device.id] else { return }
            if camera.isEjectable {
                camera.requestEject()
            } else if camera.hasOpenSession {
                camera.requestCloseSession()
            }
        }
    }

    // MARK: - Mounted Volumes (`/Volumes` + `DCIM`)

    private func startVolumeMonitoring() {
        let center = NSWorkspace.shared.notificationCenter

        let mountObs = center.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scanMountedVolumes()
            }
        }

        let unmountObs = center.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let unmountedURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor [weak self] in
                self?.handleVolumeUnmounted(url: unmountedURL)
            }
        }

        let renameObs = center.addObserver(
            forName: NSWorkspace.didRenameVolumeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scanMountedVolumes()
            }
        }

        workspaceObservers = [mountObs, unmountObs, renameObs]
        scanMountedVolumes()
    }

    func scanMountedVolumes() {
        let fm = FileManager.default
        let volumesRoot = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        guard let mountedURLs = try? fm.contentsOfDirectory(
            at: volumesRoot,
            includingPropertiesForKeys: [
                .isVolumeKey,
                .volumeNameKey,
                .volumeIsRemovableKey,
                .volumeIsEjectableKey,
                .volumeIsInternalKey,
                .volumeIsBrowsableKey
            ],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var discoveredVolumeIDs = Set<String>()

        for url in mountedURLs {
            let resolvedURL = url.resolvingSymlinksInPath()
            // Skip root startup disk
            if resolvedURL.path == "/" { continue }

            guard let dcimURL = findDCIMFolder(in: resolvedURL) else { continue }

            let deviceID = Self.volumeDeviceID(for: resolvedURL)
            discoveredVolumeIDs.insert(deviceID)

            let values = try? resolvedURL.resourceValues(forKeys: [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey])
            let volumeName = values?.volumeName ?? resolvedURL.lastPathComponent
            let ejectable = (values?.volumeIsEjectable ?? false) || (values?.volumeIsRemovable ?? false)

            let alreadyTracked = devices.contains { $0.id == deviceID }
            lastKnownDeviceNames[deviceID] = volumeName
            lastUserEjectedDeviceIDs.remove(deviceID)
            if let existingIndex = devices.firstIndex(where: { $0.id == deviceID }) {
                if devices[existingIndex].name != volumeName {
                    devices[existingIndex].name = volumeName
                }
            } else {
                let connected = ConnectedDevice(
                    id: deviceID,
                    name: volumeName,
                    transport: .volume,
                    volumeURL: resolvedURL,
                    dcimURL: dcimURL,
                    isCataloging: true,
                    catalogProgress: 0,
                    isEjectable: ejectable
                )
                devices.append(connected)
                sortDevices()
            }

            if !alreadyTracked || itemsByDeviceID[deviceID] == nil {
                startScanningVolume(deviceID: deviceID, dcimURL: dcimURL, volumeName: volumeName)
            }
        }

        // Remove volumes that are no longer present
        let staleVolumeIDs = devices
            .filter { $0.transport == .volume && !discoveredVolumeIDs.contains($0.id) }
            .map(\.id)

        for staleID in staleVolumeIDs {
            removeDevice(id: staleID)
        }
    }

    private func handleVolumeUnmounted(url: URL?) {
        if let url {
            let deviceID = Self.volumeDeviceID(for: url.resolvingSymlinksInPath())
            removeDevice(id: deviceID)
        }
        scanMountedVolumes()
    }

    private func findDCIMFolder(in volumeURL: URL) -> URL? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: volumeURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for entry in entries {
            if entry.lastPathComponent.caseInsensitiveCompare("DCIM") == .orderedSame {
                let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    return entry
                }
            }
        }
        return nil
    }

    private func startScanningVolume(deviceID: String, dcimURL: URL, volumeName: String) {
        volumeScanTasks[deviceID]?.cancel()
        setDeviceCataloging(deviceID: deviceID, isCataloging: true, progress: 10)

        volumeScanTasks[deviceID] = Task { [weak self] in
            let scannedItems = await Self.scanDCIMDirectory(
                deviceID: deviceID,
                dcimURL: dcimURL,
                volumeName: volumeName
            )
            guard !Task.isCancelled else { return }
            self?.itemsByDeviceID[deviceID] = scannedItems
            self?.setDeviceCataloging(deviceID: deviceID, isCataloging: false, progress: 100)
        }
    }

    private nonisolated static func collectDCIMFiles(in dcimURL: URL) -> [(url: URL, kind: MediaKind, size: Int64)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isHiddenKey]
        guard let enumerator = fm.enumerator(
            at: dcimURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var found: [(URL, MediaKind, Int64)] = []
        while let element = enumerator.nextObject() {
            guard let fileURL = element as? URL else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true
            else { continue }

            let filename = fileURL.lastPathComponent
            guard let kind = MediaKind.detect(from: filename) else { continue }
            let fileSize = Int64(values.fileSize ?? 0)
            found.append((fileURL, kind, fileSize))
        }
        return found
    }

    private static func scanDCIMDirectory(
        deviceID: String,
        dcimURL: URL,
        volumeName: String
    ) async -> [DeviceMediaItem] {
        let fileEntries: [(url: URL, kind: MediaKind, size: Int64)] = await Task.detached(priority: .userInitiated) {
            Self.collectDCIMFiles(in: dcimURL)
        }.value

        if Task.isCancelled { return [] }

        let maxConcurrency = 8
        var items: [DeviceMediaItem] = []
        items.reserveCapacity(fileEntries.count)

        await withTaskGroup(of: DeviceMediaItem?.self) { group in
            var idx = 0
            for _ in 0..<min(maxConcurrency, fileEntries.count) {
                let entry = fileEntries[idx]
                idx += 1
                group.addTask {
                    await Self.buildVolumeMediaItem(deviceID: deviceID, entry: entry, volumeName: volumeName)
                }
            }

            while let result = await group.next() {
                if let item = result {
                    items.append(item)
                }
                if idx < fileEntries.count, !Task.isCancelled {
                    let entry = fileEntries[idx]
                    idx += 1
                    group.addTask {
                        await Self.buildVolumeMediaItem(deviceID: deviceID, entry: entry, volumeName: volumeName)
                    }
                }
            }
        }

        items.sort { lhs, rhs in
            let lDate = lhs.captureDate ?? .distantPast
            let rDate = rhs.captureDate ?? .distantPast
            if lDate != rDate {
                return lDate > rDate
            }
            return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedDescending
        }
        return items
    }

    private static func buildVolumeMediaItem(
        deviceID: String,
        entry: (url: URL, kind: MediaKind, size: Int64),
        volumeName: String
    ) async -> DeviceMediaItem? {
        if Task.isCancelled { return nil }
        let exif = await MetadataService.extractMetadata(for: entry.url, kind: entry.kind)
        let filename = entry.url.lastPathComponent
        let captureDate = exif.captureDate ?? MetadataService.fallbackFileDate(for: entry.url)
        let key = ImportKeyBuilder.makeKey(filename: filename, fileSize: entry.size, captureDate: captureDate)

        return DeviceMediaItem(
            id: "vol:\(entry.url.path)",
            deviceID: deviceID,
            filename: filename,
            fileSize: entry.size,
            captureDate: captureDate,
            mediaKind: entry.kind,
            duration: exif.duration,
            width: exif.width,
            height: exif.height,
            isRaw: MediaKind.isRawPhoto(filename: filename),
            cameraModel: exif.displayCameraName ?? volumeName,
            sourceURL: entry.url,
            ptpObjectHandle: nil,
            importKey: key
        )
    }

    private static func volumeDeviceID(for volumeURL: URL) -> String {
        "vol:\(volumeURL.standardizedFileURL.path)"
    }

    // MARK: - PTP / MTP Cameras (`ICDeviceBrowser`)

    private func startPTPBrowser() {
        browser.delegate = self
        let maskRaw = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        if let mask = ICDeviceTypeMask(rawValue: maskRaw) {
            browser.browsedDeviceTypeMask = mask
        }
        browser.start()
    }

    private func ptpDeviceID(for camera: ICCameraDevice) -> String {
        let persistent = camera.persistentIDString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uuid = camera.uuidString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = camera.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier: String
        if let persistent, !persistent.isEmpty {
            identifier = persistent
        } else if let uuid, !uuid.isEmpty {
            identifier = uuid
        } else if let name, !name.isEmpty {
            identifier = name
        } else {
            identifier = "usb-camera"
        }
        return "ptp:\(identifier)"
    }

    private func shouldSkipMassStorageCamera(_ camera: ICCameraDevice) -> Bool {
        if let mountPoint = camera.mountPoint, !mountPoint.isEmpty {
            let mountURL = URL(fileURLWithPath: mountPoint, isDirectory: true).resolvingSymlinksInPath()
            if findDCIMFolder(in: mountURL) != nil {
                // Already handled directly as a fast filesystem Volume
                return true
            }
        }
        if camera.transportType == ICDeviceTransport.transportTypeMassStorage.rawValue,
           let mountPoint = camera.mountPoint, !mountPoint.isEmpty
        {
            return true
        }
        return false
    }

    private func handleAddedCamera(_ camera: ICCameraDevice) {
        if shouldSkipMassStorageCamera(camera) {
            scanMountedVolumes()
            return
        }

        let deviceID = ptpDeviceID(for: camera)
        let displayName = camera.name ?? "USB-Kamera"
        ptpDevicesByID[deviceID] = camera
        lastKnownDeviceNames[deviceID] = displayName
        lastUserEjectedDeviceIDs.remove(deviceID)
        camera.delegate = self

        let connected = ConnectedDevice(
            id: deviceID,
            name: displayName,
            transport: .ptp,
            volumeURL: nil,
            dcimURL: nil,
            isCataloging: true,
            catalogProgress: Int(camera.contentCatalogPercentCompleted),
            isEjectable: camera.isEjectable
        )

        if let index = devices.firstIndex(where: { $0.id == deviceID }) {
            devices[index] = connected
        } else {
            devices.append(connected)
            sortDevices()
        }

        if !camera.hasOpenSession {
            camera.requestOpenSession()
        } else {
            rebuildPTPItems(for: camera, deviceID: deviceID)
        }
    }

    private func handleRemovedCamera(_ camera: ICCameraDevice) {
        let deviceID = ptpDeviceID(for: camera)
        removeDevice(id: deviceID)
    }

    private func rebuildPTPItems(for camera: ICCameraDevice, deviceID: String) {
        let rawMediaFiles = camera.mediaFiles ?? []
        var collectedFiles: [ICCameraFile] = []
        var seenHandles = Set<String>()

        for item in rawMediaFiles {
            guard let file = item as? ICCameraFile else { continue }
            let uniqueToken = "\(file.ptpObjectHandle):\(file.name ?? ""):\(file.fileSize)"
            if seenHandles.insert(uniqueToken).inserted {
                collectedFiles.append(file)
            }
            if let pairedRaw = file.pairedRawImage {
                let rawToken = "\(pairedRaw.ptpObjectHandle):\(pairedRaw.name ?? ""):\(pairedRaw.fileSize)"
                if seenHandles.insert(rawToken).inserted {
                    collectedFiles.append(pairedRaw)
                }
            }
        }

        // Remove stale file references for this device
        ptpFilesByItemID = ptpFilesByItemID.filter { !$0.key.hasPrefix("ptp:\(deviceID):") }

        let cameraName = MetadataService.normalizeCameraName(make: nil, model: camera.name) ?? camera.name

        var builtItems: [DeviceMediaItem] = []
        builtItems.reserveCapacity(collectedFiles.count)

        for file in collectedFiles {
            let filename = file.name ?? file.originalFilename ?? "Unbekannt"
            guard let kind = MediaKind.detect(from: filename, uti: file.uti) else { continue }

            let size = Int64(file.fileSize)
            let captureDate = file.exifCreationDate ?? file.creationDate ?? file.fileCreationDate ?? file.modificationDate
            let itemID = "ptp:\(deviceID):\(file.ptpObjectHandle):\(filename)"
            let key = ImportKeyBuilder.makeKey(filename: filename, fileSize: size, captureDate: captureDate)

            ptpFilesByItemID[itemID] = file

            let mediaItem = DeviceMediaItem(
                id: itemID,
                deviceID: deviceID,
                filename: filename,
                fileSize: size,
                captureDate: captureDate,
                mediaKind: kind,
                duration: file.duration > 0 ? file.duration : nil,
                width: file.width > 0 ? file.width : nil,
                height: file.height > 0 ? file.height : nil,
                isRaw: file.isRaw || MediaKind.isRawPhoto(filename: filename),
                cameraModel: cameraName,
                sourceURL: nil,
                ptpObjectHandle: file.ptpObjectHandle,
                importKey: key
            )
            builtItems.append(mediaItem)
        }

        builtItems.sort { lhs, rhs in
            let lDate = lhs.captureDate ?? .distantPast
            let rDate = rhs.captureDate ?? .distantPast
            if lDate != rDate {
                return lDate > rDate
            }
            return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedDescending
        }

        if itemsByDeviceID[deviceID] != builtItems {
            itemsByDeviceID[deviceID] = builtItems
        }
        let percent = Int(camera.contentCatalogPercentCompleted)
        setDeviceCataloging(deviceID: deviceID, isCataloging: percent < 100, progress: percent)
    }

    private func scheduleRebuildPTPItems(for camera: ICCameraDevice, deviceID: String) {
        ptpRebuildTasks[deviceID]?.cancel()
        ptpRebuildTasks[deviceID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            guard self.ptpDevicesByID[deviceID] != nil else { return }
            self.rebuildPTPItems(for: camera, deviceID: deviceID)
        }
    }

    // MARK: - Helpers

    private func setDeviceCataloging(deviceID: String, isCataloging: Bool, progress: Int) {
        guard let idx = devices.firstIndex(where: { $0.id == deviceID }) else { return }
        if devices[idx].isCataloging != isCataloging {
            devices[idx].isCataloging = isCataloging
        }
        if devices[idx].catalogProgress != progress {
            devices[idx].catalogProgress = progress
        }
    }

    private func removeDevice(id deviceID: String) {
        volumeScanTasks[deviceID]?.cancel()
        volumeScanTasks.removeValue(forKey: deviceID)
        ptpRebuildTasks[deviceID]?.cancel()
        ptpRebuildTasks.removeValue(forKey: deviceID)
        devices.removeAll { $0.id == deviceID }
        itemsByDeviceID.removeValue(forKey: deviceID)
        ptpDevicesByID.removeValue(forKey: deviceID)
        ptpFilesByItemID = ptpFilesByItemID.filter { !$0.key.hasPrefix("ptp:\(deviceID):") }
        ThumbnailService.shared.clearPreviewCache(forDeviceID: deviceID)
    }

    private func sortDevices() {
        devices.sort { lhs, rhs in
            if lhs.transport != rhs.transport {
                return lhs.transport == .ptp
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}

// MARK: - ICDeviceBrowserDelegate

extension DeviceMonitorService: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let camera = device as? ICCameraDevice else { return }
        Task { @MainActor [weak self] in
            self?.handleAddedCamera(camera)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard let camera = device as? ICCameraDevice else { return }
        Task { @MainActor [weak self] in
            self?.handleRemovedCamera(camera)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, deviceDidChangeName device: ICDevice) {
        guard let camera = device as? ICCameraDevice else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.ptpDeviceID(for: camera)
            if let idx = self.devices.firstIndex(where: { $0.id == id }) {
                self.devices[idx].name = camera.name ?? self.devices[idx].name
            }
        }
    }
}

// MARK: - ICCameraDeviceDelegate

extension DeviceMonitorService: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
                self.lastErrorMessage = "Sitzung mit «\(device.name ?? "Kamera")» konnte nicht geöffnet werden: \(error.localizedDescription)"
            } else if let camera = device as? ICCameraDevice {
                let id = self.ptpDeviceID(for: camera)
                self.rebuildPTPItems(for: camera, deviceID: id)
            }
        }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, let camera = device as? ICCameraDevice else { return }
            let id = self.ptpDeviceID(for: camera)
            self.setDeviceCataloging(deviceID: id, isCataloging: false, progress: 0)
        }
    }

    nonisolated func didRemove(_ device: ICDevice) {
        guard let camera = device as? ICCameraDevice else { return }
        Task { @MainActor [weak self] in
            self?.handleRemovedCamera(camera)
        }
    }

    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog camera: ICCameraDevice) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.ptpDeviceID(for: camera)
            self.ptpRebuildTasks[id]?.cancel()
            self.rebuildPTPItems(for: camera, deviceID: id)
            self.setDeviceCataloging(deviceID: id, isCataloging: false, progress: 100)
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.ptpDeviceID(for: camera)
            self.scheduleRebuildPTPItems(for: camera, deviceID: id)
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.ptpDeviceID(for: camera)
            self.scheduleRebuildPTPItems(for: camera, deviceID: id)
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let id = self.ptpDeviceID(for: camera)
            self.scheduleRebuildPTPItems(for: camera, deviceID: id)
        }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {
        // Thumbnails are requested via ICCameraFile.requestThumbnailData(options:completion:)
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}

    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}

    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}

    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}

    nonisolated func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool {
        true
    }

    nonisolated func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool {
        true
    }
}
