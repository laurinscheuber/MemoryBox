import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class ThemeManager {
    private static let defaultsKey = "MemoryBox.designPreferences.v1"

    var preferences: DesignPreferences {
        didSet {
            persistPreferences()
        }
    }

    private(set) var activeCoverURL: URL?
    private(set) var activeCoverApplePhotosAssetID: String?
    private(set) var extractedCoverPalette: ExtractedCoverPalette?
    private(set) var isExtractingPalette: Bool = false
    var showingDesignStudio: Bool = false

    private var extractionTask: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(DesignPreferences.self, from: data)
        {
            self.preferences = decoded
        } else {
            self.preferences = DesignPreferences()
        }
    }

    func updateActiveTripCover(_ coverURL: URL?, applePhotosAssetID: String? = nil) {
        let standardized = coverURL?.standardizedFileURL
        guard standardized != activeCoverURL || applePhotosAssetID != activeCoverApplePhotosAssetID else { return }
        activeCoverURL = standardized
        activeCoverApplePhotosAssetID = applePhotosAssetID

        extractionTask?.cancel()
        if let assetID = applePhotosAssetID, !assetID.isEmpty {
            isExtractingPalette = true
            extractionTask = Task { [weak self] in
                let thumb = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: 256)
                guard !Task.isCancelled, let self else { return }
                if let cg = thumb?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    let palette = await TripPaletteExtractor.shared.extractPalette(from: cg, cacheKey: "pk:\(assetID)")
                    guard !Task.isCancelled else { return }
                    self.extractedCoverPalette = palette
                } else {
                    self.extractedCoverPalette = nil
                }
                self.isExtractingPalette = false
            }
            return
        }

        guard let standardized else {
            extractedCoverPalette = nil
            isExtractingPalette = false
            return
        }

        isExtractingPalette = true
        extractionTask = Task { [weak self] in
            let palette = await TripPaletteExtractor.shared.extractPalette(from: standardized)
            guard !Task.isCancelled, let self else { return }
            self.extractedCoverPalette = palette
            self.isExtractingPalette = false
        }
    }

    func resolvedTheme(systemColorScheme: ColorScheme) -> ResolvedAppTheme {
        ResolvedAppTheme.build(
            preferences: preferences,
            extractedPalette: extractedCoverPalette,
            systemColorScheme: systemColorScheme
        )
    }

    var customSwiftUIColorBinding: Binding<Color> {
        Binding(
            get: { RGBColor(hex: self.preferences.customColorHex).swiftUIColor },
            set: { newColor in
                if let nsColor = NSColor(newColor).usingColorSpace(.sRGB) {
                    let rgb = RGBColor(
                        r: Double(nsColor.redComponent),
                        g: Double(nsColor.greenComponent),
                        b: Double(nsColor.blueComponent)
                    )
                    self.preferences.customColorHex = rgb.hexString
                    self.preferences.colorMode = .custom
                }
            }
        )
    }

    private func persistPreferences() {
        if let encoded = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(encoded, forKey: Self.defaultsKey)
        }
    }
}
