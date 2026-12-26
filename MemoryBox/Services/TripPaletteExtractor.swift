import CoreGraphics
import Foundation
import ImageIO

actor TripPaletteExtractor {
    static let shared = TripPaletteExtractor()

    private var cache: [String: ExtractedCoverPalette] = [:]

    func extractPalette(from imageURL: URL) async -> ExtractedCoverPalette? {
        let mtime = (try? imageURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.timeIntervalSince1970) ?? 0
        let cacheKey = "\(imageURL.standardizedFileURL.path)|\(Int(mtime))"
        if let cached = cache[cacheKey] {
            return cached
        }

        let extracted = await Task.detached(priority: .userInitiated) {
            Self.analyzeImage(at: imageURL)
        }.value

        if let extracted {
            cache[cacheKey] = extracted
        }
        return extracted
    }

    func extractPalette(from cgImage: CGImage, cacheKey: String) async -> ExtractedCoverPalette? {
        if let cached = cache[cacheKey] {
            return cached
        }

        let extracted = await Task.detached(priority: .userInitiated) {
            Self.analyzeCGImage(cgImage)
        }.value

        if let extracted {
            cache[cacheKey] = extracted
        }
        return extracted
    }

    private nonisolated static func analyzeImage(at url: URL) -> ExtractedCoverPalette? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }
        return analyzeCGImage(cgImage)
    }

    private nonisolated static func analyzeCGImage(_ cgImage: CGImage) -> ExtractedCoverPalette? {

        let size = 48
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        struct HueBucket {
            var weight: Double = 0
            var rSum: Double = 0
            var gSum: Double = 0
            var bSum: Double = 0
            var count: Int = 0
        }

        let bucketCount = 18
        var buckets = Array(repeating: HueBucket(), count: bucketCount)

        var totalR: Double = 0
        var totalG: Double = 0
        var totalB: Double = 0
        var totalCount: Double = 0

        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[idx + 3]) / 255.0
            guard alpha > 0.5 else { continue }

            let r = Double(pixels[idx]) / 255.0
            let g = Double(pixels[idx + 1]) / 255.0
            let b = Double(pixels[idx + 2]) / 255.0

            totalR += r
            totalG += g
            totalB += b
            totalCount += 1

            let rgb = RGBColor(r: r, g: g, b: b)
            let (h, s, v) = rgb.hsb

            // Ignore near-black shadows, blown-out whites, and washed-out neutral gray for signature accent
            guard s >= 0.16, v >= 0.15, v <= 0.96 else { continue }

            let bucketIndex = min(bucketCount - 1, Int(h * Double(bucketCount)))
            let midBrightnessBonus = 1.0 - abs(v - 0.58) * 0.65
            let weight = pow(s, 1.35) * max(0.25, midBrightnessBonus)

            buckets[bucketIndex].weight += weight
            buckets[bucketIndex].rSum += r * weight
            buckets[bucketIndex].gSum += g * weight
            buckets[bucketIndex].bSum += b * weight
            buckets[bucketIndex].count += 1
        }

        guard totalCount > 0 else { return nil }

        let avgColor = RGBColor(r: totalR / totalCount, g: totalG / totalCount, b: totalB / totalCount)
        let sortedIndices = buckets.indices
            .filter { buckets[$0].weight > 0.1 }
            .sorted { buckets[$0].weight > buckets[$1].weight }

        let primary: RGBColor
        if let topIdx = sortedIndices.first {
            let b = buckets[topIdx]
            primary = RGBColor(r: b.rSum / b.weight, g: b.gSum / b.weight, b: b.bSum / b.weight)
                .clampedHSB(minSat: 0.42, maxSat: 0.85, minBri: 0.45, maxBri: 0.78)
        } else {
            // Fallback for monochrome / black-and-white cover photos
            primary = avgColor.clampedHSB(minSat: 0.24, maxSat: 0.45, minBri: 0.46, maxBri: 0.68)
        }

        // Find a distinct secondary bucket at least ~45° away in hue
        var secondary: RGBColor?
        let primaryHue = primary.hsb.h
        for idx in sortedIndices.dropFirst() {
            let b = buckets[idx]
            let candidate = RGBColor(r: b.rSum / b.weight, g: b.gSum / b.weight, b: b.bSum / b.weight)
            let hueDist = circularHueDistance(primaryHue, candidate.hsb.h)
            if hueDist >= 0.12 {
                secondary = candidate.clampedHSB(minSat: 0.36, maxSat: 0.80, minBri: 0.48, maxBri: 0.82)
                break
            }
        }

        let resolvedSecondary = secondary
            ?? primary.hueShifted(by: 0.09).clampedHSB(minSat: 0.38, maxSat: 0.76, minBri: 0.50, maxBri: 0.82)

        let deep = primary
            .blended(with: avgColor, amount: 0.35)
            .clampedHSB(minSat: 0.26, maxSat: 0.56, minBri: 0.14, maxBri: 0.24)

        let soft = primary
            .blended(with: resolvedSecondary, amount: 0.3)
            .clampedHSB(minSat: 0.09, maxSat: 0.20, minBri: 0.90, maxBri: 0.96)

        return ExtractedCoverPalette(
            primary: primary,
            secondary: resolvedSecondary,
            deep: deep,
            soft: soft
        )
    }

    private nonisolated static func circularHueDistance(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b)
        return min(diff, 1.0 - diff)
    }
}
