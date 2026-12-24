import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

enum QuickEditService {
    private static let sharedContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Applies non-destructive Quick-Edit adjustments & Film Looks via CoreImage without touching the original file.
    nonisolated static func applyEdits(_ state: PhotoEditState, to image: NSImage) -> NSImage {
        guard !state.isIdentity else { return image }
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        let ciImage = CIImage(cgImage: cgImage)
        let output = applyEdits(state, to: ciImage)
        guard let rendered = sharedContext.createCGImage(output, from: output.extent) else {
            return image
        }
        return NSImage(cgImage: rendered, size: NSSize(width: rendered.width, height: rendered.height))
    }

    nonisolated static func applyEdits(_ state: PhotoEditState, to input: CIImage) -> CIImage {
        guard !state.isIdentity else { return input }
        var image = input

        // 1. 1-Click Auto Enhancement
        if state.autoEnhanced {
            let filters = image.autoAdjustmentFilters(options: [
                .enhance: true,
                .redEye: false,
            ])
            for filter in filters {
                filter.setValue(image, forKey: kCIInputImageKey)
                if let out = filter.outputImage {
                    image = out
                }
            }
        }

        // 2. Exposure EV
        if abs(state.exposureEV) >= 0.02 {
            let exp = CIFilter.exposureAdjust()
            exp.inputImage = image
            exp.ev = Float(state.exposureEV)
            if let out = exp.outputImage { image = out }
        }

        // 3. Warmth / Temperature shift
        if abs(state.warmthShift) >= 0.02 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = image
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 6500 - state.warmthShift * 1800, y: 0)
            if let out = temp.outputImage { image = out }
        }

        // 4. Signature Film Look Presets
        image = applyFilmLook(state.filmLook, to: image)

        // 5. 90° Clockwise Rotation steps
        let steps = ((state.rotationSteps % 4) + 4) % 4
        if steps > 0 {
            let angle = -CGFloat(steps) * (.pi / 2.0)
            image = image.transformed(by: CGAffineTransform(rotationAngle: angle))
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
        }

        // 6. Horizon Straighten with automatic edge-crop so zero black corners appear
        if abs(state.straightenDegrees) >= 0.05 {
            let origExtent = image.extent
            let radians = CGFloat(-state.straightenDegrees) * (.pi / 180.0)
            let centerX = origExtent.midX
            let centerY = origExtent.midY

            var transform = CGAffineTransform.identity
            transform = transform.translatedBy(x: centerX, y: centerY)
            transform = transform.rotated(by: radians)
            transform = transform.translatedBy(x: -centerX, y: -centerY)

            let rotated = image.transformed(by: transform)
            let absRad = abs(radians)
            let w = origExtent.width
            let h = origExtent.height
            let sinA = sin(absRad)
            let cosA = cos(absRad)
            let scaleW = (w * cosA + h * sinA) / max(1, w)
            let scaleH = (h * cosA + w * sinA) / max(1, h)
            let zoomFactor = max(scaleW, scaleH)
            let croppedW = w / zoomFactor
            let croppedH = h / zoomFactor
            let cropRect = CGRect(
                x: centerX - croppedW / 2.0,
                y: centerY - croppedH / 2.0,
                width: croppedW,
                height: croppedH
            )
            image = rotated.cropped(to: cropRect)
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
        }

        return image
    }

    private nonisolated static func applyFilmLook(_ preset: FilmLookPreset, to input: CIImage) -> CIImage {
        switch preset {
        case .none:
            return input

        case .warmFilm:
            // Portra-inspired warm sunlit skin tones & lifted gentle shadows
            var img = input
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = img
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5950, y: 8)
            if let out = temp.outputImage { img = out }

            let curve = CIFilter.toneCurve()
            curve.inputImage = img
            curve.point0 = CGPoint(x: 0.0, y: 0.03)
            curve.point1 = CGPoint(x: 0.25, y: 0.24)
            curve.point2 = CGPoint(x: 0.52, y: 0.54)
            curve.point3 = CGPoint(x: 0.78, y: 0.81)
            curve.point4 = CGPoint(x: 1.0, y: 0.98)
            if let out = curve.outputImage { img = out }

            let vib = CIFilter.vibrance()
            vib.inputImage = img
            vib.amount = 0.22
            return vib.outputImage ?? img

        case .vividTravel:
            // Velvia-inspired punchy landscape colors & micro-contrast
            var img = input
            let controls = CIFilter.colorControls()
            controls.inputImage = img
            controls.saturation = 1.24
            controls.contrast = 1.08
            if let out = controls.outputImage { img = out }

            let vib = CIFilter.vibrance()
            vib.inputImage = img
            vib.amount = 0.35
            return vib.outputImage ?? img

        case .cinemaTeal:
            // Subtle cool shadows + golden warm highlights
            var img = input
            let chrome = CIFilter.photoEffectChrome()
            chrome.inputImage = img
            if let styled = chrome.outputImage {
                let blend = CIFilter.dissolveTransition()
                blend.inputImage = img
                blend.targetImage = styled
                blend.time = 0.42
                if let out = blend.outputImage { img = out }
            }
            let controls = CIFilter.colorControls()
            controls.inputImage = img
            controls.contrast = 1.09
            controls.saturation = 1.05
            return controls.outputImage ?? img

        case .classicBW:
            let noir = CIFilter.photoEffectNoir()
            noir.inputImage = input
            if let styled = noir.outputImage {
                let blend = CIFilter.dissolveTransition()
                let mono = CIFilter.photoEffectMono()
                mono.inputImage = input
                blend.inputImage = mono.outputImage ?? input
                blend.targetImage = styled
                blend.time = 0.45
                return blend.outputImage ?? styled
            }
            return input
        }
    }

    /// Exports a full-resolution JPEG copy with Quick-Edit adjustments applied (never modifies the original file).
    nonisolated static func exportEditedCopy(
        sourceURL: URL,
        editState: PhotoEditState,
        intoDirectory directory: URL? = nil
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            guard let ciInput = CIImage(contentsOf: sourceURL, options: [.applyOrientationProperty: true]) else {
                throw NSError(
                    domain: "MemoryBox.QuickEdit",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Originalfoto konnte für den Export nicht geladen werden."]
                )
            }
            let processed = Self.applyEdits(editState, to: ciInput)
            guard let cgOutput = sharedContext.createCGImage(processed, from: processed.extent) else {
                throw NSError(
                    domain: "MemoryBox.QuickEdit",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Bearbeitetes Bild konnte nicht gerendert werden."]
                )
            }

            let targetDir = directory ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("MemoryBoxEdited-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

            let stem = sourceURL.deletingPathExtension().lastPathComponent
            var destURL = targetDir.appendingPathComponent("\(stem)_bearbeitet.jpg")
            if FileManager.default.fileExists(atPath: destURL.path) {
                destURL = targetDir.appendingPathComponent("\(stem)_bearbeitet_\(Int(Date().timeIntervalSince1970)).jpg")
            }

            let rep = NSBitmapImageRep(cgImage: cgOutput)
            guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else {
                throw NSError(
                    domain: "MemoryBox.QuickEdit",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "JPEG-Export fehlgeschlagen."]
                )
            }
            try jpegData.write(to: destURL, options: [.atomic])
            return destURL
        }.value
    }

    /// Generates a bright emerald Focus-Peaking edge overlay to quickly verify critical focus in Lightbox (`P`).
    nonisolated static func focusPeakingOverlay(for image: NSImage) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let ciInput = CIImage(cgImage: cgImage)
        let edges = CIFilter.edges()
        edges.inputImage = ciInput
        edges.intensity = 6.0
        guard let edgeImg = edges.outputImage else { return nil }

        // Keep only crisp high-contrast edges and tint them bright cyan-green
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = edgeImg
        matrix.rVector = CIVector(x: 0.0, y: 0.0, z: 0.0, w: 0)
        matrix.gVector = CIVector(x: 0.85, y: 0.95, z: 0.4, w: 0)
        matrix.bVector = CIVector(x: 0.3, y: 0.55, z: 0.85, w: 0)
        matrix.aVector = CIVector(x: 0.9, y: 0.9, z: 0.9, w: 0)
        matrix.biasVector = CIVector(x: 0, y: 0, z: 0, w: -0.45)

        guard let tinted = matrix.outputImage,
              let cgOut = sharedContext.createCGImage(tinted, from: ciInput.extent)
        else { return nil }

        return NSImage(cgImage: cgOut, size: image.size)
    }

    /// Creates a real-time CoreImage AVVideoComposition that transforms flat DJI D-Log M footage into rich Rec.709 preview colors.
    @available(macOS, deprecated: 26.0, message: "Uses macOS 14/15 compatible AVVideoComposition CoreImage handler")
    nonisolated static func makeDLogMVideoComposition(for asset: AVAsset) async -> AVVideoComposition? {
        await withCheckedContinuation { continuation in
            AVVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
                var img = request.sourceImage.clampedToExtent()

                // 1. S-Curve to expand flat D-Log M shadows & highlights into Rec.709 dynamic range
                let curve = CIFilter.toneCurve()
                curve.inputImage = img
                curve.point0 = CGPoint(x: 0.05, y: 0.0)
                curve.point1 = CGPoint(x: 0.24, y: 0.17)
                curve.point2 = CGPoint(x: 0.50, y: 0.51)
                curve.point3 = CGPoint(x: 0.76, y: 0.83)
                curve.point4 = CGPoint(x: 0.96, y: 1.0)
                if let out = curve.outputImage { img = out }

                // 2. Restore natural saturation & punch from flat log color gamut
                let controls = CIFilter.colorControls()
                controls.inputImage = img
                controls.saturation = 1.48
                controls.contrast = 1.12
                controls.brightness = -0.01
                if let out = controls.outputImage { img = out }

                let vib = CIFilter.vibrance()
                vib.inputImage = img
                vib.amount = 0.25
                if let out = vib.outputImage { img = out }

                request.finish(with: img.cropped(to: request.sourceImage.extent), context: nil)
            }, completionHandler: { composition, _ in
                continuation.resume(returning: composition)
            })
        }
    }
}
