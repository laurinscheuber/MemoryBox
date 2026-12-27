import AppKit
import AVFoundation
import Foundation
import ImageCaptureCore
import ImageIO
import os
import Photos
import QuickLookThumbnailing

/// Serializes concurrent decoding/IPC work so fast scrolling never saturates CPU, disk, or USB cameras.
private actor ConcurrencyGate {
    private let maxConcurrent: Int
    private var activeCount: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int) {
        self.maxConcurrent = maxConcurrent
    }

    func acquire(highPriority: Bool = false) async {
        if activeCount < maxConcurrent {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            if highPriority {
                waiters.insert(continuation, at: 0)
            } else {
                waiters.append(continuation)
            }
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }
}

final class ThumbnailService: @unchecked Sendable {
    static let shared = ThumbnailService()

    private let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 1200
        cache.totalCostLimit = 320 * 1024 * 1024
        return cache
    }()

    private let fullImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 220 * 1024 * 1024
        return cache
    }()

    private let localThumbnailGate = ConcurrencyGate(maxConcurrent: 4)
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

    func cachedThumbnail(for key: String) -> NSImage? {
        thumbnailCache.object(forKey: key as NSString)
    }

    /// Synchronous RAM lookup so recycled scroll tiles render on frame 0 without flicker or async hops.
    func cachedThumbnail(for url: URL, maxPixelSize: CGFloat = 460) -> NSImage? {
        let cacheKey = "url:\(url.path):\(Int(maxPixelSize))"
        return thumbnailCache.object(forKey: cacheKey as NSString)
    }

    func cachedPTPThumbnail(itemID: String, maxPixelSize: Int = 460) -> NSImage? {
        let cacheKey = "ptp:\(itemID):\(maxPixelSize)"
        return thumbnailCache.object(forKey: cacheKey as NSString)
    }

    func cachedPhotoKitThumbnail(assetID: String, maxPixelSize: CGFloat = 460) -> NSImage? {
        let cacheKey = "pk:\(assetID):\(Int(maxPixelSize))"
        return thumbnailCache.object(forKey: cacheKey as NSString)
    }

    func cachedThumbnail(for item: LibraryMediaItem, maxPixelSize: CGFloat = 460) -> NSImage? {
        if let assetID = item.applePhotosAssetID {
            return cachedPhotoKitThumbnail(assetID: assetID, maxPixelSize: maxPixelSize)
        }
        return cachedThumbnail(for: item.url, maxPixelSize: maxPixelSize)
    }

    func loadThumbnail(for item: LibraryMediaItem, maxPixelSize: CGFloat = 460) async -> NSImage? {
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

    // MARK: - Apple Photos (PhotoKit) Direct Cloud-Stream Thumbnails & Full Photos

    func loadPhotoKitThumbnail(assetID: String, maxPixelSize: CGFloat = 460) async -> NSImage? {
        let cacheKey = "pk:\(assetID):\(Int(maxPixelSize))"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        if Task.isCancelled { return nil }

        await localThumbnailGate.acquire()
        defer { Task { await localThumbnailGate.release() } }

        if Task.isCancelled { return nil }
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            return nil
        }

        let targetSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let cgImage: CGImage? = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false

            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }

                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }

                let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                continuation.resume(returning: cg)
            }
        }

        guard let cgImage else { return nil }
        let loaded = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let cost = Int(cgImage.width * cgImage.height * 4)
        thumbnailCache.setObject(loaded, forKey: cacheKey as NSString, cost: max(1, cost))
        return loaded
    }

    func loadPhotoKitFullPhoto(assetID: String, maxPixelSize: Int = 3600) async -> NSImage? {
        let cacheKey = "pkfull:\(assetID):\(maxPixelSize)"
        if let cached = fullImageCache.object(forKey: cacheKey as NSString) {
            return cached
        }
        if Task.isCancelled { return nil }

        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            return nil
        }

        let data: Data? = await withCheckedContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            options.isSynchronous = false

            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { rawData, _, _, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }

                let shouldResume = resumed.withLock { already -> Bool in
                    if already { return false }
                    already = true
                    return true
                }
                guard shouldResume else { return }
                continuation.resume(returning: rawData)
            }
        }

        guard let data, !data.isEmpty else {
            return await loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: CGFloat(min(maxPixelSize, 1600)))
        }

        let cgImage: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        }.value

        let loaded: NSImage?
        if let cgImage {
            loaded = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        } else {
            loaded = NSImage(data: data)
        }

        if let loaded {
            fullImageCache.setObject(loaded, forKey: cacheKey as NSString)
        }
        return loaded
    }

    /// Exports a temporary on-demand copy of a cloud-streamed PhotoKit asset into the session preview cache
    /// (auto-cleaned on app exit) for macOS Share Sheet or single-item actions.
    func exportTemporaryFileForPhotoKitAsset(assetID: String, fallbackFilename: String) async throws -> URL {
        let dir = previewCacheRoot.appendingPathComponent("ApplePhotosTemp", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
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

    // MARK: - Local / Volume File Thumbnails (Fast In-Process ImageIO + Bounded Concurrency)

    func loadThumbnail(for url: URL, kind: MediaKind, maxPixelSize: CGFloat = 460) async -> NSImage? {
        let cacheKey = "url:\(url.path):\(Int(maxPixelSize))"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        if Task.isCancelled { return nil }

        await localThumbnailGate.acquire()
        defer {
            Task { await localThumbnailGate.release() }
        }

        if Task.isCancelled { return nil }

        // Re-check cache after waiting on the gate (another tile may have populated it)
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        let loaded: NSImage?
        switch kind {
        case .photo:
            // Fast in-process ImageIO subsampled decode avoids QuickLook XPC stalls during rapid scrolling.
            let targetPixels = Int(maxPixelSize)
            if let fastImage = await Task.detached(priority: .userInitiated, operation: {
                Self.loadImageIOThumbnail(for: url, maxPixelSize: targetPixels)
            }).value {
                loaded = fastImage
            } else {
                loaded = await generateQuickLookThumbnail(for: url, maxPixelSize: maxPixelSize)
            }

        case .video:
            if let videoFrame = await Self.loadVideoFrameThumbnail(for: url, maxPixelSize: maxPixelSize) {
                loaded = videoFrame
            } else {
                loaded = await generateQuickLookThumbnail(for: url, maxPixelSize: maxPixelSize)
            }
        }

        if let loaded {
            let cost = Int(loaded.size.width * loaded.size.height * 4)
            thumbnailCache.setObject(loaded, forKey: cacheKey as NSString, cost: max(1, cost))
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

        await ptpBusGate.acquire(highPriority: false)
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

        let loaded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
            if let cgImage = Self.loadImageIOCGImage(for: url, maxPixelSize: maxPixelSize) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            return NSImage(contentsOf: url)
        }.value

        if let loaded {
            fullImageCache.setObject(loaded, forKey: cacheKey as NSString)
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

        await ptpBusGate.acquire(highPriority: true)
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

    func clearPreviewCache(forDeviceID deviceID: String) {
        let safeDeviceDir = sanitizePathComponent(deviceID)
        let dir = previewCacheRoot.appendingPathComponent(safeDeviceDir, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Private Generators

    private func generateQuickLookThumbnail(for url: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let pointSize = max(120, maxPixelSize / 2.0)
        let size = CGSize(width: pointSize, height: pointSize)
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: 2.0,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
    }

    private static func loadImageIOThumbnail(for url: URL, maxPixelSize: Int) -> NSImage? {
        guard let cgImage = loadImageIOCGImage(for: url, maxPixelSize: maxPixelSize) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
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

    private static func loadVideoFrameThumbnail(for url: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)

        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: time) { cgImage, _, _ in
                if let cgImage {
                    let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    continuation.resume(returning: img)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func sanitizePathComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }
}
