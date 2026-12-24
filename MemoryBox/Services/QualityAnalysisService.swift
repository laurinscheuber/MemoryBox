import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

struct PhotoQualityMetrics: Sendable, Equatable {
    let sharpnessScore: Double      // 0.0 (sehr weich/verwackelt) ... 1.0 (knackscharf)
    let faceQualityScore: Double?   // Optional Apple Vision Face Capture Quality (0...1)
    let combinedScore: Double
    let isBlurry: Bool

    var sharpnessPercent: Int {
        Int((sharpnessScore * 100).rounded())
    }
}

struct BurstInfo: Sendable, Equatable {
    let burstID: Int
    let positionInBurst: Int
    let burstCount: Int
    let isBestInBurst: Bool
}

struct ImageHistogramData: Sendable, Equatable {
    let red: [Double]
    let green: [Double]
    let blue: [Double]
    let luminance: [Double]
    let clippedShadowsPct: Double
    let clippedHighlightsPct: Double
}

actor QualityAnalysisService {
    static let shared = QualityAnalysisService()

    private var cache: [String: PhotoQualityMetrics] = [:]

    func analyzePhoto(at url: URL) async -> PhotoQualityMetrics? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        let key = "\(url.standardizedFileURL.path)|\(Int(mtime))"
        if let cached = cache[key] {
            return cached
        }

        let metrics = await Task.detached(priority: .utility) {
            Self.computeMetrics(for: url)
        }.value

        if let metrics {
            cache[key] = metrics
        }
        return metrics
    }

    func analyzeImage(_ image: NSImage, cacheKey: String? = nil) async -> PhotoQualityMetrics? {
        if let cacheKey, let cached = cache[cacheKey] {
            return cached
        }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let metrics = await Task.detached(priority: .utility) {
            Self.computeMetrics(for: cgImage)
        }.value
        if let cacheKey {
            cache[cacheKey] = metrics
        }
        return metrics
    }

    /// Groups consecutive photos captured within `maxGapSeconds` into burst stacks and marks the sharpest shot as best.
    nonisolated static func detectBursts(
        entries: [(id: String, date: Date?)],
        qualityByID: [String: PhotoQualityMetrics],
        maxGapSeconds: TimeInterval = 3.0
    ) -> [String: BurstInfo] {
        let timed = entries
            .compactMap { entry -> (id: String, date: Date)? in
                guard let date = entry.date else { return nil }
                return (entry.id, date)
            }
            .sorted { $0.date < $1.date }

        guard timed.count >= 2 else { return [:] }

        var bursts: [[String]] = []
        var currentRun: [String] = [timed[0].id]

        for idx in 1..<timed.count {
            let gap = timed[idx].date.timeIntervalSince(timed[idx - 1].date)
            if gap >= 0 && gap <= maxGapSeconds {
                currentRun.append(timed[idx].id)
            } else {
                if currentRun.count >= 2 {
                    bursts.append(currentRun)
                }
                currentRun = [timed[idx].id]
            }
        }
        if currentRun.count >= 2 {
            bursts.append(currentRun)
        }

        var result: [String: BurstInfo] = [:]
        for (burstIndex, ids) in bursts.enumerated() {
            let bestID = ids.max { lhs, rhs in
                let lScore = qualityByID[lhs]?.combinedScore ?? 0
                let rScore = qualityByID[rhs]?.combinedScore ?? 0
                return lScore < rScore
            }

            for (pos, id) in ids.enumerated() {
                result[id] = BurstInfo(
                    burstID: burstIndex + 1,
                    positionInBurst: pos + 1,
                    burstCount: ids.count,
                    isBestInBurst: (id == bestID && qualityByID[id] != nil)
                )
            }
        }
        return result
    }

    /// Computes a crisp 64-bin RGB + Luminance histogram for the Lightbox HUD.
    nonisolated static func computeHistogram(for image: NSImage) -> ImageHistogramData? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = 160
        let height = 120
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let bins = 64
        var rBins = [Double](repeating: 0, count: bins)
        var gBins = [Double](repeating: 0, count: bins)
        var bBins = [Double](repeating: 0, count: bins)
        var lBins = [Double](repeating: 0, count: bins)
        var shadowClip = 0
        var highlightClip = 0
        let totalPixels = width * height

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i])
            let g = Int(pixels[i + 1])
            let b = Int(pixels[i + 2])
            let lum = Int((0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)).rounded())

            rBins[min(bins - 1, r * bins / 256)] += 1
            gBins[min(bins - 1, g * bins / 256)] += 1
            bBins[min(bins - 1, b * bins / 256)] += 1
            lBins[min(bins - 1, lum * bins / 256)] += 1

            if lum <= 4 { shadowClip += 1 }
            if lum >= 251 { highlightClip += 1 }
        }

        let peak = max(1.0, max(rBins.max() ?? 1, max(gBins.max() ?? 1, max(bBins.max() ?? 1, lBins.max() ?? 1))))
        return ImageHistogramData(
            red: rBins.map { $0 / peak },
            green: gBins.map { $0 / peak },
            blue: bBins.map { $0 / peak },
            luminance: lBins.map { $0 / peak },
            clippedShadowsPct: Double(shadowClip) / Double(totalPixels) * 100.0,
            clippedHighlightsPct: Double(highlightClip) / Double(totalPixels) * 100.0
        )
    }

    // MARK: - Private On-Device Sharpness + Vision Analysis

    private nonisolated static func computeMetrics(for url: URL) -> PhotoQualityMetrics? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        return computeMetrics(for: cgImage)
    }

    private nonisolated static func computeMetrics(for cgImage: CGImage) -> PhotoQualityMetrics {
        let sharpness = computeLaplacianSharpness(for: cgImage)
        let faceQuality = computeVisionFaceQuality(for: cgImage)
        let combined: Double
        if let faceQuality {
            combined = sharpness * 0.65 + faceQuality * 0.35
        } else {
            combined = sharpness
        }
        // Soft/shaky threshold calibrated for 256px thumbnails
        let isBlurry = sharpness < 0.24
        return PhotoQualityMetrics(
            sharpnessScore: sharpness,
            faceQualityScore: faceQuality,
            combinedScore: combined,
            isBlurry: isBlurry
        )
    }

    /// Computes normalized Laplacian variance on a 256×192 grayscale plane (fast, accurate focus & motion-blur metric).
    private nonisolated static func computeLaplacianSharpness(for cgImage: CGImage) -> Double {
        let width = 256
        let height = 192
        var gray = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return 0.5
        }

        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var sum: Double = 0
        var sumSq: Double = 0
        var count: Double = 0

        for y in 1..<(height - 1) {
            let row = y * width
            let rowUp = (y - 1) * width
            let rowDown = (y + 1) * width
            for x in 1..<(width - 1) {
                let center = Int(gray[row + x])
                let lap = Double(
                    Int(gray[rowUp + x]) + Int(gray[rowDown + x])
                        + Int(gray[row + x - 1]) + Int(gray[row + x + 1])
                        - 4 * center
                )
                sum += lap
                sumSq += lap * lap
                count += 1
            }
        }

        guard count > 0 else { return 0.5 }
        let mean = sum / count
        let variance = max(0, (sumSq / count) - (mean * mean))

        // Map Laplacian variance smoothly into 0...1 via log curve (typical crisp photo variance: 150...2400)
        let normalized = log1p(variance) / log1p(1400.0)
        return min(1.0, max(0.0, normalized))
    }

    /// Uses Apple Vision (`VNDetectFaceCaptureQualityRequest`) to score portrait focus/expression quality on-device.
    private nonisolated static func computeVisionFaceQuality(for cgImage: CGImage) -> Double? {
        let request = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let observations = request.results, !observations.isEmpty else {
                return nil
            }
            let qualities = observations.compactMap { $0.faceCaptureQuality.map(Double.init) }
            guard !qualities.isEmpty else { return nil }
            return qualities.reduce(0, +) / Double(qualities.count)
        } catch {
            return nil
        }
    }
}
