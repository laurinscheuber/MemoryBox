import AppKit
import AVFoundation
import Foundation
import ImageCaptureCore
import ImageIO
import QuickLookThumbnailing

/// Serializes PTP thumbnail/download requests gently so USB cameras (e.g. Nikon Z fc) remain responsive.
private actor PTPRequestGate {
    private let maxConcurrent: Int
    private var activeCount: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(maxConcurrent: Int = 2) {
        self.maxConcurrent = maxConcurrent
    }

    func acquire() async {
        if activeCount < maxConcurrent {
            activeCount += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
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
        cache.countLimit = 800
        cache.totalCostLimit = 250 * 1024 * 1024
        return cache
    }()

    private let fullImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 200 * 1024 * 1024
        return cache
    }()

    private let ptpThumbnailGate = PTPRequestGate(maxConcurrent: 2)
    private let ptpPreviewGate = PTPRequestGate(maxConcurrent: 1)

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

    // MARK: - Local / Volume File Thumbnails (QuickLookThumbnailing + Fallbacks)

    func loadThumbnail(for url: URL, kind: MediaKind, maxPixelSize: CGFloat = 440) async -> NSImage? {
        let cacheKey = "url:\(url.path):\(Int(maxPixelSize))"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        if let qlImage = await generateQuickLookThumbnail(for: url, maxPixelSize: maxPixelSize) {
            thumbnailCache.setObject(qlImage, forKey: cacheKey as NSString)
            return qlImage
        }

        let fallback: NSImage?
        switch kind {
        case .photo:
            fallback = await Task.detached(priority: .utility) {
                Self.loadImageIOThumbnail(for: url, maxPixelSize: Int(maxPixelSize))
            }.value
        case .video:
            fallback = await Self.loadVideoFrameThumbnail(for: url, maxPixelSize: maxPixelSize)
        }

        if let fallback {
            thumbnailCache.setObject(fallback, forKey: cacheKey as NSString)
        }
        return fallback
    }

    // MARK: - PTP Camera Item Thumbnails

    func loadPTPThumbnail(
        itemID: String,
        cameraFile: ICCameraFile,
        maxPixelSize: Int = 440
    ) async -> NSImage? {
        let cacheKey = "ptp:\(itemID):\(maxPixelSize)"
        if let cached = thumbnailCache.object(forKey: cacheKey as NSString) {
            return cached
        }

        await ptpThumbnailGate.acquire()
        defer {
            Task { await ptpThumbnailGate.release() }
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

        await ptpPreviewGate.acquire()
        defer {
            Task { await ptpPreviewGate.release() }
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

    func clearPreviewCache(forDeviceID deviceID: String) {
        let safeDeviceDir = sanitizePathComponent(deviceID)
        let dir = previewCacheRoot.appendingPathComponent(safeDeviceDir, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Private Generators

    private func generateQuickLookThumbnail(for url: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let size = CGSize(width: maxPixelSize, height: maxPixelSize)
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
