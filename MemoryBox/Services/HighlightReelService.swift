import AppKit
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

enum HighlightReelAspect: String, CaseIterable, Identifiable, Sendable {
    case landscape16x9
    case vertical9x16

    var id: String { rawValue }

    var label: String {
        switch self {
        case .landscape16x9: return "16:9 Kino (1920 × 1080)"
        case .vertical9x16: return "9:16 Story / Reel (1080 × 1920)"
        }
    }

    var size: CGSize {
        switch self {
        case .landscape16x9: return CGSize(width: 1920, height: 1080)
        case .vertical9x16: return CGSize(width: 1080, height: 1920)
        }
    }
}

struct HighlightReelSlide: Sendable {
    let imageURL: URL
    let applePhotosAssetID: String?
    let editState: PhotoEditState
    let dayLabel: String
    let locationLabel: String

    init(
        imageURL: URL,
        applePhotosAssetID: String? = nil,
        editState: PhotoEditState,
        dayLabel: String,
        locationLabel: String
    ) {
        self.imageURL = imageURL
        self.applePhotosAssetID = applePhotosAssetID
        self.editState = editState
        self.dayLabel = dayLabel
        self.locationLabel = locationLabel
    }
}

enum HighlightReelService {
    /// Renders a smooth 30fps 1080p MP4 Highlight-Reel with title card, subtle Ken Burns zoom, crossfades & location lower-thirds.
    nonisolated static func exportReel(
        tripName: String,
        dateRangeText: String,
        theme: ResolvedAppTheme,
        slides: [HighlightReelSlide],
        aspect: HighlightReelAspect,
        secondsPerPhoto: Double = 2.8,
        to outputURL: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        guard !slides.isEmpty else {
            throw NSError(
                domain: "MemoryBox.Reel",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Keine Fotos für das Highlight-Reel ausgewählt."]
            )
        }

        return try await Task.detached(priority: .userInitiated) {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }

            let videoSize = aspect.size
            let width = Int(videoSize.width)
            let height = Int(videoSize.height)
            let fps: Int32 = 30

            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 8_500_000,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ]

            let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            writerInput.expectsMediaDataInRealTime = false

            let pixelBufferAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: writerInput,
                sourcePixelBufferAttributes: pixelBufferAttrs
            )

            guard writer.canAdd(writerInput) else {
                throw NSError(domain: "MemoryBox.Reel", code: 2, userInfo: [NSLocalizedDescriptionKey: "Video-Writer konnte nicht initialisiert werden."])
            }
            writer.add(writerInput)
            writer.startWriting()
            writer.startSession(atSourceTime: .zero)

            let introFrames = Int(Double(fps) * 2.4)
            let slideFrames = max(30, Int(Double(fps) * secondsPerPhoto))
            let fadeFrames = min(14, slideFrames / 4)
            let totalFrames = introFrames + slides.count * slideFrames
            var currentFrameIndex: Int64 = 0

            func appendFrame(_ renderBlock: (CGContext) -> Void) throws {
                if Task.isCancelled { throw CancellationError() }
                while !writerInput.isReadyForMoreMediaData {
                    Thread.sleep(forTimeInterval: 0.005)
                }
                guard let pool = adaptor.pixelBufferPool else { return }
                var pixelBufferOut: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut) == kCVReturnSuccess,
                      let pixelBuffer = pixelBufferOut
                else { return }

                CVPixelBufferLockBaseAddress(pixelBuffer, [])
                defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

                let colorSpace = CGColorSpaceCreateDeviceRGB()
                let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                if let ctx = CGContext(
                    data: CVPixelBufferGetBaseAddress(pixelBuffer),
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) {
                    renderBlock(ctx)
                }

                let pts = CMTime(value: currentFrameIndex, timescale: fps)
                adaptor.append(pixelBuffer, withPresentationTime: pts)
                currentFrameIndex += 1
            }

            let deepColor = NSColor(red: theme.deepRGB.r, green: theme.deepRGB.g, blue: theme.deepRGB.b, alpha: 1)
            let accentColor = NSColor(red: theme.primaryRGB.r, green: theme.primaryRGB.g, blue: theme.primaryRGB.b, alpha: 1)

            // 1. Opening Title Card
            onProgress(0.03, "Rendere Titel-Sequenz…")
            let firstCG: CGImage?
            if let assetID = slides[0].applePhotosAssetID {
                firstCG = await TripExportService.loadPhotoKitCGImageAsync(assetID: assetID, maxPixels: 1920, editState: slides[0].editState)
            } else {
                firstCG = TripExportService.loadCGImage(at: slides[0].imageURL, maxPixels: 1920, editState: slides[0].editState)
            }
            for f in 0..<introFrames {
                let t = Double(f) / Double(max(1, introFrames - 1))
                let alpha = min(1.0, t * 2.5) * min(1.0, (1.0 - t) * 4.5 + 0.2)
                try appendFrame { ctx in
                    Self.drawTitleFrame(
                        ctx: ctx,
                        size: videoSize,
                        backgroundImage: firstCG,
                        deepColor: deepColor,
                        accentColor: accentColor,
                        tripName: tripName,
                        dateRange: dateRangeText,
                        textAlpha: CGFloat(alpha),
                        zoom: CGFloat(1.0 + t * 0.04)
                    )
                }
            }

            // 2. Photo Slides with Ken Burns + Crossfades + Lower-Third Captions
            var prevCG: CGImage? = nil
            for (slideIdx, slide) in slides.enumerated() {
                onProgress(
                    Double(currentFrameIndex) / Double(max(1, totalFrames)),
                    "Rendere Szene \(slideIdx + 1) von \(slides.count)…"
                )
                let resolvedCG: CGImage?
                if let assetID = slide.applePhotosAssetID {
                    resolvedCG = await TripExportService.loadPhotoKitCGImageAsync(assetID: assetID, maxPixels: 1920, editState: slide.editState)
                } else {
                    resolvedCG = TripExportService.loadCGImage(at: slide.imageURL, maxPixels: 1920, editState: slide.editState)
                }
                guard let currentCG = resolvedCG else {
                    continue
                }

                for f in 0..<slideFrames {
                    let progress = Double(f) / Double(max(1, slideFrames - 1))
                    let zoom = CGFloat(1.0 + progress * 0.065)
                    let panX = CGFloat((slideIdx % 2 == 0 ? 1.0 : -1.0) * (progress - 0.5) * 28.0)
                    let fadeInAlpha: CGFloat = (f < fadeFrames && prevCG != nil) ? CGFloat(f) / CGFloat(fadeFrames) : 1.0

                    try appendFrame { ctx in
                        deepColor.setFill()
                        ctx.fill(CGRect(origin: .zero, size: videoSize))

                        if let prev = prevCG, fadeInAlpha < 0.99 {
                            Self.drawAspectFill(prev, in: CGRect(origin: .zero, size: videoSize), zoom: 1.065, offsetX: 0, alpha: 1.0, in: ctx)
                        }

                        Self.drawAspectFill(currentCG, in: CGRect(origin: .zero, size: videoSize), zoom: zoom, offsetX: panX, alpha: fadeInAlpha, in: ctx)

                        // Bottom gradient + Location lower-third
                        Self.drawLowerThird(
                            ctx: ctx,
                            size: videoSize,
                            accentColor: accentColor,
                            dayLabel: slide.dayLabel,
                            locationLabel: slide.locationLabel,
                            alpha: fadeInAlpha
                        )
                    }
                }
                prevCG = currentCG
            }

            writerInput.markAsFinished()
            await withCheckedContinuation { continuation in
                writer.finishWriting {
                    continuation.resume()
                }
            }

            if writer.status != .completed {
                throw writer.error ?? NSError(
                    domain: "MemoryBox.Reel",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Video-Export konnte nicht abgeschlossen werden."]
                )
            }

            onProgress(1.0, "Highlight-Reel fertig!")
            return outputURL
        }.value
    }

    private nonisolated static func drawAspectFill(
        _ cgImage: CGImage,
        in rect: CGRect,
        zoom: CGFloat,
        offsetX: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let baseScale = max(rect.width / max(1, imgW), rect.height / max(1, imgH))
        let scale = baseScale * zoom
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: rect.midX - drawW / 2.0 + offsetX,
            y: rect.midY - drawH / 2.0,
            width: drawW,
            height: drawH
        )
        ctx.draw(cgImage, in: drawRect)
        ctx.restoreGState()
    }

    private nonisolated static func drawTitleFrame(
        ctx: CGContext,
        size: CGSize,
        backgroundImage: CGImage?,
        deepColor: NSColor,
        accentColor: NSColor,
        tripName: String,
        dateRange: String,
        textAlpha: CGFloat,
        zoom: CGFloat
    ) {
        let fullRect = CGRect(origin: .zero, size: size)
        ctx.setFillColor(deepColor.cgColor)
        ctx.fill(fullRect)

        if let backgroundImage {
            drawAspectFill(backgroundImage, in: fullRect, zoom: zoom, offsetX: 0, alpha: 0.34, in: ctx)
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let para = NSMutableParagraphStyle()
        para.alignment = .center

        let titleSize: CGFloat = size.width > size.height ? 76 : 64
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont(name: "Georgia-Bold", size: titleSize) ?? NSFont.boldSystemFont(ofSize: titleSize),
            .foregroundColor: NSColor.white.withAlphaComponent(textAlpha),
            .paragraphStyle: para,
        ]
        (tripName as NSString).draw(
            in: CGRect(x: 80, y: size.height * 0.48, width: size.width - 160, height: 120),
            withAttributes: titleAttrs
        )

        accentColor.withAlphaComponent(textAlpha).setFill()
        NSBezierPath(
            roundedRect: CGRect(x: size.width / 2 - 48, y: size.height * 0.45, width: 96, height: 5),
            xRadius: 2.5,
            yRadius: 2.5
        ).fill()

        if !dateRange.isEmpty {
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 28, weight: .medium),
                .foregroundColor: NSColor(white: 0.90, alpha: textAlpha),
                .paragraphStyle: para,
            ]
            (dateRange as NSString).draw(
                in: CGRect(x: 80, y: size.height * 0.37, width: size.width - 160, height: 50),
                withAttributes: subAttrs
            )
        }

        NSGraphicsContext.restoreGraphicsState()
    }

    private nonisolated static func drawLowerThird(
        ctx: CGContext,
        size: CGSize,
        accentColor: NSColor,
        dayLabel: String,
        locationLabel: String,
        alpha: CGFloat
    ) {
        let gradHeight: CGFloat = 210
        let colors = [
            NSColor.black.withAlphaComponent(0.72 * alpha).cgColor,
            NSColor.black.withAlphaComponent(0.0).cgColor,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: gradHeight),
                options: []
            )
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let leftMargin: CGFloat = 64
        accentColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: CGRect(x: leftMargin, y: 58, width: 6, height: 64), xRadius: 3, yRadius: 3).fill()

        let titleText = locationLabel.isEmpty ? dayLabel : locationLabel
        let subText = locationLabel.isEmpty ? "" : dayLabel

        (titleText as NSString).draw(
            at: CGPoint(x: leftMargin + 22, y: 84),
            withAttributes: [
                .font: NSFont(name: "Georgia-Bold", size: 32) ?? NSFont.boldSystemFont(ofSize: 32),
                .foregroundColor: NSColor.white.withAlphaComponent(alpha),
            ]
        )

        if !subText.isEmpty {
            (subText as NSString).draw(
                at: CGPoint(x: leftMargin + 22, y: 54),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 20, weight: .medium),
                    .foregroundColor: NSColor(white: 0.85, alpha: alpha),
                ]
            )
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}
