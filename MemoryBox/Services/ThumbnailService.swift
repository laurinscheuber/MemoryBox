import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageCaptureCore
import ImageIO
import os
import Photos
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Cancellation-aware bounded concurrency gate:
/// When SwiftUI cancels off-screen scroll tiles, queued waiters drop out immediately in O(1)
/// instead of waking sequentially and stalling newly visible items.
private actor ConcurrencyGate {
    private let maxConcurrent: Int
    private var activeCount: Int = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = maxConcurrent
    }

    func acquire(highPriority: Bool = false) async -> Bool {
        if Task.isCancelled { return false }
        if activeCount < maxConcurrent {
            activeCount += 1
            return true
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if activeCount < maxConcurrent {
                    activeCount += 1
                    continuation.resume(returning: true)
                    return
                }
                if highPriority {
                    waiters.insert((waiterID, continuation), at: 0)
                } else {
                    waiters.append((waiterID, continuation))
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: idx)
            entry.continuation.resume(returning: false)
        }
    }

    func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeCount = max(0, activeCount - 1)
    }
}

/// Persistent LRU disk cache for compact JPEG grid thumbnails (`~/Library/Caches/ch.memorybox.app/Thumbnails`).
/// Eliminates repeated 4K HEVC video frame decoding, RAW decoding, and iCloud thumbnail round-trips across scrolls and app restarts.
private final class DiskThumbnailCache: @unchecked Sendable {
    private let directoryURL: URL
    private let maxBytes: Int64 = 250 * 1024 * 1024
    private let trimTargetBytes: Int64 = 180 * 1024 * 1024
    private let maxFileCount: Int = 12_000
    private let writeQueue = DispatchQueue(label: "ch.memorybox.diskThumbCache", qos: .background)

    init() {
        let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = cachesRoot
            .appendingPathComponent("ch.memorybox.app", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        self.directoryURL = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Schedule one gentle background prune after app startup settles
        Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            self?.pruneIfNeeded()
        }
    }

    func fileURL(forKey key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directoryURL.appendingPathComponent("\(hex).jpg", isDirectory: false)
    }

    func loadCGImage(forKey key: String) -> CGImage? {
        let url = fileURL(forKey: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateImageAtIndex(source, 0, opts as CFDictionary) else { return nil }
        // Touch access/modification date lazily in background for LRU freshness
        writeQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return cg
    }

    func storeAsync(cgImage: CGImage, forKey key: String) {
        let targetURL = fileURL(forKey: key)
        let dir = directoryURL
        writeQueue.async {
            let fm = FileManager.default
            if fm.fileExists(atPath: targetURL.path) { return }
            let tempURL = dir.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
            guard let dest = CGImageDestinationCreateWithURL(
                tempURL as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.78
            ]
            CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                try? fm.moveItem(at: tempURL, to: targetURL)
            } else {
                try? fm.removeItem(at: tempURL)
            }
        }
    }

    func stats() -> (bytes: Int64, fileCount: Int) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var totalBytes: Int64 = 0
        var count = 0
        for url in urls {
            if let vals = try? url.resourceValues(forKeys: Set(keys)),
               vals.isRegularFile == true
            {
                totalBytes += Int64(vals.fileSize ?? 0)
                count += 1
            }
        }
        return (totalBytes, count)
    }

    func clearAll() {
        writeQueue.sync {
            let fm = FileManager.default
            if let urls = try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil) {
                for url in urls {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }

    func pruneIfNeeded() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, mtime: Date)] = []
        entries.reserveCapacity(urls.count)
        var totalBytes: Int64 = 0

        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                  vals.isRegularFile == true
            else { continue }
            let size = Int64(vals.fileSize ?? 0)
            let mtime = vals.contentModificationDate ?? .distantPast
            totalBytes += size
            entries.append((url, size, mtime))
        }

        guard totalBytes > maxBytes || entries.count > maxFileCount else { return }

        // Remove oldest-used thumbnails first until comfortably below target
        entries.sort { $0.mtime < $1.mtime }
        var remainingBytes = totalBytes
        var remainingCount = entries.count

        for entry in entries {
            if remainingBytes <= trimTargetBytes && remainingCount <= (maxFileCount * 3 / 4) {
                break
            }
            try? fm.removeItem(at: entry.url)
            remainingBytes -= entry.size
            remainingCount -= 1
        }
    }
}

final class ThumbnailService: @unchecked Sendable {
    static let shared = ThumbnailService()

    private let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 3500
        cache.totalCostLimit = 450 * 1024 * 1024
        return cache
    }()

    private let fullImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        cache.totalCostLimit = 240 * 1024 * 1024
        return cache
    }()

    private let diskCache = DiskThumbnailCache()

    // Independent I/O lanes so slow iCloud downloads or 4K HEVC video decoding never stall fast SSD photo tiles
    private let localPhotoGate = ConcurrencyGate(maxConcurrent: 6)
    private let localVideoGate = ConcurrencyGate(maxConcurrent: 2)
    private let photoKitThumbGate = ConcurrencyGate(maxConcurrent: 6)
    private let photoKitFullGate = ConcurrencyGate(maxConcurrent: 2)
    /// Single serialized USB/PTP gate so Lightbox full downloads and grid thumbnail fetches
    /// never collide on Nikon/camera PTP firmware and cause session resets.
    private let ptpBusGate = ConcurrencyGate(maxConcurrent: 1)

    private let previewCacheRoot: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryBoxPreviewCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { [previewCacheRoot] _ in
            try? FileManager.default.removeItem(at: previewCacheRoot)
        }
    }

    // MARK: - Synchronous RAM Lookups (Zero-Flicker Frame 0)

    func cachedThumbnail(for key: String) -> NSImage? {
        thumbnailCache.object(forKey: key as NSString)
    }

    /// Synchronous RAM lookup so recycled scroll tiles render on frame 0 without flicker or async hops.
    func cachedThumbnail(for url: URL, maxPixelSize: CGFloat = 360) -> NSImage? {
        let cacheKey = "url:\(url.path):\(Int(maxPixelSize))"
        return thumbnailCache.object(forKey: cacheKey as NSString)
    }

    func cachedPTPThumbnail(itemID: String, maxPixelSize: Int = 460) -> NSImage? {
        let cacheKey = "ptp:\(itemID):\(maxPixelSize)"
        return thumbnailCache.object(forKey: cacheKey as NSString)
    }

    func cachedPhotoKitThumbnail(assetID: String, maxPixelSize: CGFloat = 360) -> NSImage? {
        let cacheKey = "pk:\(assetID):\(Int(maxPixelSize))"
        return thumbnailCache.object(forKey: cacheKey as NSString)
    }

    func cachedThumbnail(for item: LibraryMediaItem, maxPixelSize: CGFloat = 360) -> NSImage? {
        if let assetID = item.applePhotosAssetID {
            return cachedPhotoKitThumbnail(assetID: assetID, maxPixelSize: maxPixelSize)
        }
        return cachedThumbnail(for: item.url, maxPixelSize: maxPixelSize)
    }

    func cachedFullPhoto(for item: LibraryMediaItem, maxPixelSize: Int = 3600) -> NSImage? {
        if let assetID = item.applePhotosAssetID {
            return fullImageCache.object(forKey: "pkfull:\(assetID):\(maxPixelSize)" as NSString)
        }
        return fullImageCache.object(forKey: "full:\(item.url.path):\(maxPixelSize)" as NSString)
    }

    func loadThumbnail(for item: LibraryMediaItem, maxPixelSize: CGFloat = 360) async -> NSImage? {
        if let assetID = item.applePhotosAssetID {
            return await loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: maxPixelSize)
        }
        return await loadThumbnail(for: item.url, kind: item.mediaKind, maxPixelSize: maxPixelSize)
    }

    func loadFullPhoto(for item: LibraryMediaItem, maxPixelSize: Int = 3600) async -> NSImage? {
        if let assetID = item.applePhotosAssetID {
            return await loadPhotoKitFullPhoto(assetID: assetID, maxPixelSize: maxPixelSize)
        }
        return await loadFullPhoto(for: item.url, maxPixelSize: maxPixelSize)
    }

    /// Low-priority silent neighbor prefetcher for instant ← / → stepping in the Lightbox.
    func prefetchFullPhoto(for item: LibraryMediaItem, maxPixelSize: Int = 3600) async {
        guard item.mediaKind == .photo else { return }
        if cachedFullPhoto(for: item, maxPixelSize: maxPixelSize) != nil { return }
        if Task.isCancelled { return }
        _ = await loadFullPhoto(for: item, maxPixelSize: maxPixelSize)
    }

    // MARK: - Apple Photos (PhotoKit) Direct Cloud-Stream Thumbnails & Full Photos

    func loadPhotoKitThumbnail(assetID: String, maxPixelSize: CGFloat = 360) async -> NSImage? {
        let px = Int(maxPixelSize)
        let cacheKey = "pk:\(assetID):\(px)"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        if Task.isCancelled { return nil }

        // 1. Ultra-fast persistent disk cache hit (< 1.5 ms, zero PhotoKit XPC or iCloud network traffic!)
        let diskKey = "pk|\(assetID)|\(px)"
        let diskCG: CGImage? = await Task.detached(priority: .userInitiated) { [diskCache] in
            if Task.isCancelled { return nil }
            return diskCache.loadCGImage(forKey: diskKey)
        }.value
        if let diskCG {
            let img = NSImage(cgImage: diskCG, size: NSSize(width: diskCG.width, height: diskCG.height))
            let cost = Int(diskCG.width * diskCG.height * 4)
            thumbnailCache.setObject(img, forKey: cacheKey as NSString, cost: max(1, cost))
            return img
        }
        if Task.isCancelled { return nil }

        // 2. Cancellation-aware PhotoKit lane (off-screen scroll tiles cancel immediately!)
        guard await photoKitThumbGate.acquire() else { return nil }
        defer { Task { await photoKitThumbGate.release() } }

        if Task.isCancelled { return nil }
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        let targetSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let cgImage: CGImage? = await Self.fetchPhotoKitThumbnailCGImage(
            assetID: assetID,
            targetSize: targetSize
        )

        guard let cgImage, !Task.isCancelled else { return nil }
        let loaded = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let cost = Int(cgImage.width * cgImage.height * 4)
        thumbnailCache.setObject(loaded, forKey: cacheKey as NSString, cost: max(1, cost))
        diskCache.storeAsync(cgImage: cgImage, forKey: diskKey)
        return loaded
    }

    private static func fetchPhotoKitThumbnailCGImage(assetID: String, targetSize: CGSize) async -> CGImage? {
        // Resolve PHAsset off the main thread so scrolling never touches photolibraryd on @MainActor
        let asset: PHAsset? = await Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return nil }
            return PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
        }.value

        guard let asset, !Task.isCancelled else { return nil }

        let requestIDBox = OSAllocatedUnfairLock<PHImageRequestID>(initialState: PHInvalidImageRequestID)
        let continuationBox = OSAllocatedUnfairLock<CheckedContinuation<CGImage?, Never>?>(initialState: nil)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                continuationBox.withLock { $0 = continuation }

                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = true
                options.isSynchronous = false

                let reqID = PHImageManager.default().requestImage(
                    for: asset,
                    targetSize: targetSize,
                    contentMode: .aspectFill,
                    options: options
                ) { image, info in
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isDegraded && !isCancelled { return }

                    let cont = continuationBox.withLock { box -> CheckedContinuation<CGImage?, Never>? in
                        let c = box
                        box = nil
                        return c
                    }
                    guard let cont else { return }

                    if isCancelled {
                        cont.resume(returning: nil)
                    } else {
                        let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                        cont.resume(returning: cg)
                    }
                }
                requestIDBox.withLock { $0 = reqID }

                // Handle cancellation that raced right as requestImage returned
                if Task.isCancelled {
                    PHImageManager.default().cancelImageRequest(reqID)
                    if let cont = continuationBox.withLock({ box -> CheckedContinuation<CGImage?, Never>? in
                        let c = box
                        box = nil
                        return c
                    }) {
                        cont.resume(returning: nil)
                    }
                }
            }
        } onCancel: {
            let reqID = requestIDBox.withLock { $0 }
            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
            }
            if let cont = continuationBox.withLock({ box -> CheckedContinuation<CGImage?, Never>? in
                let c = box
                box = nil
                return c
            }) {
                cont.resume(returning: nil)
            }
        }
    }

    func loadPhotoKitFullPhoto(assetID: String, maxPixelSize: Int = 3600) async -> NSImage? {
        let cacheKey = "pkfull:\(assetID):\(maxPixelSize)"
        if let cached = fullImageCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        if Task.isCancelled { return nil }

        guard await photoKitFullGate.acquire(highPriority: true) else { return nil }
        defer { Task { await photoKitFullGate.release() } }

        if Task.isCancelled { return nil }
        if let cached = fullImageCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        let asset: PHAsset? = await Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return nil }
            return PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
        }.value

        guard let asset, !Task.isCancelled else { return nil }

        let requestIDBox = OSAllocatedUnfairLock<PHImageRequestID>(initialState: PHInvalidImageRequestID)
        let continuationBox = OSAllocatedUnfairLock<CheckedContinuation<Data?, Never>?>(initialState: nil)

        let data: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                continuationBox.withLock { $0 = continuation }

                let options = PHImageRequestOptions()
                options.version = .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true
                options.isSynchronous = false

                let reqID = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { rawData, _, _, info in
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isDegraded && !isCancelled { return }

                    let cont = continuationBox.withLock { box -> CheckedContinuation<Data?, Never>? in
                        let c = box
                        box = nil
                        return c
                    }
                    guard let cont else { return }
                    cont.resume(returning: isCancelled ? nil : rawData)
                }
                requestIDBox.withLock { $0 = reqID }

                if Task.isCancelled {
                    PHImageManager.default().cancelImageRequest(reqID)
                    if let cont = continuationBox.withLock({ box -> CheckedContinuation<Data?, Never>? in
                        let c = box
                        box = nil
                        return c
                    }) {
                        cont.resume(returning: nil)
                    }
                }
            }
        } onCancel: {
            let reqID = requestIDBox.withLock { $0 }
            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
            }
            if let cont = continuationBox.withLock({ box -> CheckedContinuation<Data?, Never>? in
                let c = box
                box = nil
                return c
            }) {
                cont.resume(returning: nil)
            }
        }

        if Task.isCancelled { return nil }

        guard let data, !data.isEmpty else {
            return await loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: CGFloat(min(maxPixelSize, 1600)))
        }

        let cgImage: CGImage? = await Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return nil }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        }.value

        if Task.isCancelled { return nil }

        let loaded: NSImage?
        if let cgImage {
            loaded = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        } else {
            loaded = NSImage(data: data)
        }

        if let loaded {
            let cost = Int(loaded.size.width * loaded.size.height * 4)
            fullImageCache.setObject(loaded, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        return loaded
    }

    /// Exports a temporary on-demand copy of a cloud-streamed PhotoKit asset into the session preview cache
    /// (auto-cleaned on app exit) for macOS Share Sheet or single-item actions.
    func exportTemporaryFileForPhotoKitAsset(assetID: String, fallbackFilename: String) async throws -> URL {
        let dir = previewCacheRoot.appendingPathComponent("ApplePhotosTemp", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let asset: PHAsset? = await Task.detached(priority: .userInitiated) {
            PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
        }.value

        guard let asset else {
            throw NSError(
                domain: "MemoryBox.ApplePhotos",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "Medium wurde in Apple Fotos nicht gefunden."]
            )
        }

        let safeID = sanitizePathComponent(assetID)
        let safeName = sanitizePathComponent(fallbackFilename.isEmpty ? "media.jpg" : fallbackFilename)
        let targetURL = dir.appendingPathComponent("\(safeID)_\(safeName)")
        if FileManager.default.fileExists(atPath: targetURL.path) {
            return targetURL
        }

        let resources = PHAssetResource.assetResources(for: asset)
        let preferred = resources.first { $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }
            ?? resources.first { $0.type == .photo || $0.type == .video }
            ?? resources.first

        guard let preferred else {
            throw NSError(
                domain: "MemoryBox.ApplePhotos",
                code: 405,
                userInfo: [NSLocalizedDescriptionKey: "Keine Datei-Ressource für dieses Medium verfügbar."]
            )
        }

        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHAssetResourceManager.default().writeData(for: preferred, toFile: targetURL, options: opts) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
        return targetURL
    }

    // MARK: - Local / Volume File Thumbnails (Persistent Disk Cache + Split Photo/Video Concurrency)

    func loadThumbnail(for url: URL, kind: MediaKind, maxPixelSize: CGFloat = 360) async -> NSImage? {
        let px = Int(maxPixelSize)
        let cacheKey = "url:\(url.path):\(px)"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        if Task.isCancelled { return nil }

        // 1. Check persistent disk thumbnail cache off-main-thread (keyed by path + mtime + size -> auto-invalidates on edit/repair!)
        let (diskKey, diskHitCG): (String, CGImage?) = await Task.detached(priority: .userInitiated) { [diskCache] in
            if Task.isCancelled { return ("", nil) }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = Int(vals?.contentModificationDate?.timeIntervalSince1970 ?? 0)
            let size = vals?.fileSize ?? 0
            let key = "file|\(url.standardizedFileURL.path)|\(mtime)|\(size)|\(px)"
            return (key, diskCache.loadCGImage(forKey: key))
        }.value

        if let diskHitCG {
            let img = NSImage(cgImage: diskHitCG, size: NSSize(width: diskHitCG.width, height: diskHitCG.height))
            let cost = Int(diskHitCG.width * diskHitCG.height * 4)
            thumbnailCache.setObject(img, forKey: cacheKey as NSString, cost: max(1, cost))
            return img
        }
        if Task.isCancelled { return nil }

        // 2. Acquire dedicated lane (videos throttled to 2 so 4K HEVC never chokes photo tiles!)
        let gate = (kind == .video) ? localVideoGate : localPhotoGate
        guard await gate.acquire() else { return nil }
        defer {
            Task { await gate.release() }
        }

        if Task.isCancelled { return nil }
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        let loadedCG: CGImage?
        switch kind {
        case .photo:
            if let fastCG = await Task.detached(priority: .userInitiated, operation: {
                Self.loadImageIOCGImage(for: url, maxPixelSize: px)
            }).value {
                loadedCG = fastCG
            } else {
                loadedCG = await generateQuickLookCGImage(for: url, maxPixelSize: maxPixelSize)
            }

        case .video:
            if let videoCG = await Self.loadVideoFrameCGImage(for: url, maxPixelSize: maxPixelSize) {
                loadedCG = videoCG
            } else {
                loadedCG = await generateQuickLookCGImage(for: url, maxPixelSize: maxPixelSize)
            }
        }

        guard let loadedCG, !Task.isCancelled else { return nil }
        let loaded = NSImage(cgImage: loadedCG, size: NSSize(width: loadedCG.width, height: loadedCG.height))
        let cost = Int(loadedCG.width * loadedCG.height * 4)
        thumbnailCache.setObject(loaded, forKey: cacheKey as NSString, cost: max(1, cost))
        if !diskKey.isEmpty {
            diskCache.storeAsync(cgImage: loadedCG, forKey: diskKey)
        }
        return loaded
    }

    // MARK: - PTP Camera Item Thumbnails

    func loadPTPThumbnail(
        itemID: String,
        cameraFile: ICCameraFile,
        maxPixelSize: Int = 460
    ) async -> NSImage? {
        let cacheKey = "ptp:\(itemID):\(maxPixelSize)"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        if Task.isCancelled { return nil }

        guard await ptpBusGate.acquire(highPriority: false) else { return nil }
        defer {
            Task { await ptpBusGate.release() }
        }

        if Task.isCancelled { return nil }

        let fallbackThumbnail = cameraFile.thumbnail
        let image: NSImage? = await withCheckedContinuation { continuation in
            let options: [ICCameraItemThumbnailOption: Any] = [
                .imageSourceThumbnailMaxPixelSize: NSNumber(value: maxPixelSize)
            ]
            cameraFile.requestThumbnailData(options: options) { data, _ in
                if let data, let img = NSImage(data: data) {
                    continuation.resume(returning: img)
                } else if let cgThumb = fallbackThumbnail {
                    let img = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
                    continuation.resume(returning: img)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }

        if let image {
            thumbnailCache.setObject(image, forKey: cacheKey as NSString)
        }
        return image
    }

    // MARK: - Full-Resolution Preview Images (JPEG, NEF, DNG, HEIC)

    func loadFullPhoto(for url: URL, maxPixelSize: Int = 3600) async -> NSImage? {
        let cacheKey = "full:\(url.path):\(maxPixelSize)"
        if let cached = fullImageCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        if Task.isCancelled { return nil }

        let loaded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            if Task.isCancelled { return nil }
            if let cgImage = Self.loadImageIOCGImage(for: url, maxPixelSize: maxPixelSize) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            return NSImage(contentsOf: url)
        }.value

        if let loaded, !Task.isCancelled {
            let cost = Int(loaded.size.width * loaded.size.height * 4)
            fullImageCache.setObject(loaded, forKey: cacheKey as NSString, cost: max(1, cost))
        }
        return loaded
    }

    // MARK: - On-Demand PTP Preview Download (for Lightbox Zoom & Video AVPlayer)

    func downloadPTPPreviewURL(
        item: DeviceMediaItem,
        cameraFile: ICCameraFile
    ) async throws -> URL {
        let safeDeviceDir = sanitizePathComponent(item.deviceID)
        let deviceCacheDir = previewCacheRoot.appendingPathComponent(safeDeviceDir, isDirectory: true)
        try FileManager.default.createDirectory(at: deviceCacheDir, withIntermediateDirectories: true)

        let safeFilename = "\(item.ptpObjectHandle ?? 0)_\(sanitizePathComponent(item.filename))"
        let cachedURL = deviceCacheDir.appendingPathComponent(safeFilename, isDirectory: false)

        if FileManager.default.fileExists(atPath: cachedURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: cachedURL.path),
           let existingSize = attrs[.size] as? Int64,
           item.fileSize <= 0 || existingSize == item.fileSize
        {
            return cachedURL
        }

        guard await ptpBusGate.acquire(highPriority: true) else {
            throw CancellationError()
        }
        defer {
            Task { await ptpBusGate.release() }
        }

        try Task.checkCancellation()

        return try await withCheckedThrowingContinuation { continuation in
            let options: [ICDownloadOption: Any] = [
                .downloadsDirectoryURL: deviceCacheDir,
                .saveAsFilename: safeFilename,
                .overwrite: NSNumber(value: true)
            ]
            cameraFile.requestDownload(options: options) { savedFilename, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let finalName = savedFilename ?? safeFilename
                let finalURL = deviceCacheDir.appendingPathComponent(finalName, isDirectory: false)
                continuation.resume(returning: finalURL)
            }
        }
    }

    func clearMemoryCaches() {
        thumbnailCache.removeAllObjects()
        fullImageCache.removeAllObjects()
    }

    func diskCacheStats() async -> (bytes: Int64, fileCount: Int) {
        await Task.detached(priority: .utility) { [diskCache] in
            diskCache.stats()
        }.value
    }

    func clearDiskCache() async {
        clearMemoryCaches()
        await Task.detached(priority: .userInitiated) { [diskCache] in
            diskCache.clearAll()
        }.value
    }

    func clearPreviewCache(forDeviceID deviceID: String) {
        let safeDeviceDir = sanitizePathComponent(deviceID)
        let dir = previewCacheRoot.appendingPathComponent(safeDeviceDir, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Private Generators

    private func generateQuickLookCGImage(for url: URL, maxPixelSize: CGFloat) async -> CGImage? {
        let pointSize = max(120, maxPixelSize / 2.0)
        let size = CGSize(width: pointSize, height: pointSize)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: 2.0,
            representationTypes: .thumbnail
        )
        let continuationBox = OSAllocatedUnfairLock<CheckedContinuation<CGImage?, Never>?>(initialState: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                continuationBox.withLock { $0 = continuation }
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                    let cont = continuationBox.withLock { box -> CheckedContinuation<CGImage?, Never>? in
                        let c = box
                        box = nil
                        return c
                    }
                    cont?.resume(returning: representation?.cgImage)
                }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
            if let cont = continuationBox.withLock({ box -> CheckedContinuation<CGImage?, Never>? in
                let c = box
                box = nil
                return c
            }) {
                cont.resume(returning: nil)
            }
        }
    }

    private static func loadImageIOCGImage(for url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func loadVideoFrameCGImage(for url: URL, maxPixelSize: CGFloat) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        // Tolerant seeking allows AVFoundation to pick the nearest fast sync keyframe instead of decoding full GOPs!
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1.5, preferredTimescale: 600)

        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        let continuationBox = OSAllocatedUnfairLock<CheckedContinuation<CGImage?, Never>?>(initialState: nil)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                continuationBox.withLock { $0 = continuation }
                generator.generateCGImageAsynchronously(for: time) { cgImage, _, _ in
                    let cont = continuationBox.withLock { box -> CheckedContinuation<CGImage?, Never>? in
                        let c = box
                        box = nil
                        return c
                    }
                    cont?.resume(returning: cgImage)
                }
            }
        } onCancel: {
            generator.cancelAllCGImageGeneration()
            if let cont = continuationBox.withLock({ box -> CheckedContinuation<CGImage?, Never>? in
                let c = box
                box = nil
                return c
            }) {
                cont.resume(returning: nil)
            }
        }
    }

    private func sanitizePathComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }
}
