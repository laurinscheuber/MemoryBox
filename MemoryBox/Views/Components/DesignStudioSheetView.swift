import AppKit
import SwiftUI

struct DesignStudioSheetView: View {
    let tripStore: TripStore
    @Bindable var themeManager: ThemeManager
    var embeddedInSettings: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme

    @State private var coverPreviewImage: NSImage?
    @State private var showingLibraryCoverPicker: Bool = false

    private var candidateTripPhotos: [LibraryMediaItem] {
        Array(tripStore.libraryItems.filter { $0.mediaKind == .photo }.prefix(48))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !embeddedInSettings {
                headerBar

                Divider()
                    .overlay(theme.border)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    tripCoverSection
                    designStyleSection
                    colorWorldSection
                    appearanceSection
                }
                .padding(22)
            }

            if !embeddedInSettings {
                Divider()
                    .overlay(theme.border)

                HStack {
                    HStack(spacing: 6) {
                        ForEach(Array(theme.swatches.enumerated()), id: \.offset) { _, swatch in
                            Circle()
                                .fill(swatch.swiftUIColor)
                                .frame(width: 12, height: 12)
                                .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 0.75))
                        }
                        Text("\(theme.style.displayName) · \(theme.sourceLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Fertig") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(theme.cardBackground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: embeddedInSettings ? nil : 680, minHeight: embeddedInSettings ? nil : 640)
        .background(theme.canvasBackground)
        .task(id: tripStore.effectiveCoverKey) {
            await loadCoverPreview()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.accent)
                    .frame(width: 38, height: 38)
                Image(systemName: "paintpalette.fill")
                    .font(.title3)
                    .foregroundStyle(theme.onAccent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Design & Reise-Stil")
                    .font(theme.sectionTitleFont(size: 18))
                Text("Gib MemoryBox deinen eigenen Look — oder lass die Farbwelt automatisch aus deinem Reise-Titelbild entstehen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(theme.cardBackground)
    }

    // MARK: - Section 1: Trip Profile / Cover Photo

    private var tripCoverSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Reise-Titelbild (Profilbild)", systemImage: "photo.artframe")
                    .font(theme.sectionTitleFont(size: 14))
                Spacer()
                if tripStore.targetFolderURL != nil {
                    Text(tripStore.targetFolderName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(theme.subtleAccentFill, in: Capsule())
                }
            }

            if tripStore.targetFolderURL == nil {
                Text("Wähle zuerst eine Reise-Ablage aus, um ein Titelbild festzulegen und die Farbwelt automatisch daraus abzuleiten.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 1)
                    )
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(theme.heroGradient)

                            if let coverPreviewImage {
                                Image(nsImage: coverPreviewImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 112, height: 80)
                                    .clipped()
                            } else {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.title2)
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                        }
                        .frame(width: 112, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(theme.accent.opacity(0.65), lineWidth: 1.5)
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(tripStore.hasCustomCoverImage ? "Eigenes Titelbild aktiv" : "Automatisch gewählt (Favorit / erstes Foto)")
                                    .font(.subheadline.weight(.medium))
                                if themeManager.isExtractingPalette {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                            }

                            if let palette = themeManager.extractedCoverPalette {
                                HStack(spacing: 6) {
                                    Text("Extrahierte Farben:")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    ForEach(Array(palette.swatches.enumerated()), id: \.offset) { _, swatch in
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(swatch.swiftUIColor)
                                            .frame(width: 22, height: 14)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .strokeBorder(.black.opacity(0.18), lineWidth: 0.7)
                                            )
                                    }
                                }
                            }

                            HStack(spacing: 8) {
                                if !candidateTripPhotos.isEmpty {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            showingLibraryCoverPicker.toggle()
                                        }
                                    } label: {
                                        Label("Aus Reise wählen", systemImage: "photo.stack")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }

                                Button {
                                    tripStore.chooseTripCoverFromDisk()
                                } label: {
                                    Label("Bilddatei…", systemImage: "folder")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                if tripStore.hasCustomCoverImage {
                                    Button("Auto") {
                                        tripStore.resetTripCoverToAutomatic()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }

                        Spacer(minLength: 0)
                    }

                    if showingLibraryCoverPicker && !candidateTripPhotos.isEmpty {
                        Divider()
                            .overlay(theme.border)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Klicke auf ein Foto dieser Reise, um es als Titelbild & Farbquelle zu setzen:")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            ScrollView(.horizontal, showsIndicators: true) {
                                HStack(spacing: 8) {
                                    ForEach(candidateTripPhotos) { item in
                                        let isCoverMatch: Bool = {
                                            if let assetID = item.applePhotosAssetID {
                                                return tripStore.effectiveCoverApplePhotosAssetID == assetID
                                            }
                                            return tripStore.effectiveCoverImageURL?.standardizedFileURL == item.url.standardizedFileURL
                                        }()
                                        CoverCandidateThumb(
                                            item: item,
                                            isSelected: isCoverMatch,
                                            accent: theme.accent
                                        ) {
                                            tripStore.setTripCoverItem(item)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .padding(14)
                .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Section 2: Design Style Cards

    private var designStyleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Stilrichtung", systemImage: "rectangle.3.group")
                .font(theme.sectionTitleFont(size: 14))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(MemoryBoxDesignStyle.allCases) { styleOption in
                    styleCard(for: styleOption)
                }
            }
        }
    }

    private func styleCard(for styleOption: MemoryBoxDesignStyle) -> some View {
        let isSelected = themeManager.preferences.style == styleOption
        let previewTheme = ResolvedAppTheme.build(
            preferences: DesignPreferences(
                style: styleOption,
                colorMode: themeManager.preferences.colorMode,
                preset: themeManager.preferences.preset,
                customColorHex: themeManager.preferences.customColorHex,
                appearance: themeManager.preferences.appearance
            ),
            extractedPalette: themeManager.extractedCoverPalette,
            systemColorScheme: theme.isDark ? .dark : .light
        )

        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                themeManager.preferences.style = styleOption
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                // Miniature live visual mockup of this style
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: styleOption.cardCornerRadius * 0.65, style: .continuous)
                        .fill(previewTheme.canvasBackground)
                        .frame(height: 68)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("Kapstadt")
                                .font(.system(size: 12, weight: .bold, design: styleOption.headingDesign))
                                .foregroundStyle(previewTheme.isDark ? .white : Color(red: 0.14, green: 0.13, blue: 0.12))
                            Spacer()
                            Capsule()
                                .fill(previewTheme.accent)
                                .frame(width: 24, height: 7)
                        }

                        HStack(spacing: 6) {
                            ForEach(0..<3, id: \.self) { idx in
                                VStack(spacing: 0) {
                                    RoundedRectangle(cornerRadius: styleOption.tileCornerRadius * 0.45, style: .continuous)
                                        .fill(
                                            idx == 0
                                                ? previewTheme.accent.opacity(0.72)
                                                : (idx == 1 ? previewTheme.secondaryAccent.opacity(0.68) : previewTheme.deepTone.opacity(0.78))
                                        )
                                        .frame(height: styleOption.usesPolaroidFrame ? 22 : 28)
                                    if styleOption.usesPolaroidFrame {
                                        Rectangle()
                                            .fill(previewTheme.polaroidPaper)
                                            .frame(height: 7)
                                    }
                                }
                                .padding(styleOption.usesPolaroidFrame ? 2.5 : 0)
                                .background(
                                    styleOption.usesPolaroidFrame ? previewTheme.polaroidPaper : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 3)
                                )
                            }
                        }
                    }
                    .padding(9)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: styleOption.cardCornerRadius * 0.65, style: .continuous)
                        .strokeBorder(previewTheme.border, lineWidth: 1)
                )

                HStack(spacing: 6) {
                    Image(systemName: styleOption.icon)
                        .foregroundStyle(isSelected ? theme.accent : .secondary)
                    Text(styleOption.displayName)
                        .font(.system(size: 13, weight: .semibold, design: styleOption.headingDesign))
                        .foregroundStyle(.primary)
                    Spacer()
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(theme.accent)
                    }
                }

                Text(styleOption.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? theme.accent : theme.border, lineWidth: isSelected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 3: Color World

    private var colorWorldSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Farbwelt", systemImage: "swatchpalette.fill")
                .font(theme.sectionTitleFont(size: 14))

            // Mode 1: Auto from Trip Cover (Recommended Default)
            let isCoverMode = themeManager.preferences.colorMode == .fromTripCover
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    themeManager.preferences.colorMode = .fromTripCover
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "wand.and.stars")
                        .font(.title3)
                        .foregroundStyle(isCoverMode ? theme.onAccent : theme.accent)
                        .frame(width: 34, height: 34)
                        .background(isCoverMode ? theme.accent : theme.subtleAccentFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Automatisch aus Reise-Titelbild")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Standard")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.subtleAccentFill, in: Capsule())
                        }
                        Text("Passt Akzent, Hintergründe, Karten-Route und Header live an das Titelbild jeder Reise an.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if let palette = themeManager.extractedCoverPalette {
                        HStack(spacing: 4) {
                            Circle().fill(palette.primary.swiftUIColor).frame(width: 14, height: 14)
                            Circle().fill(palette.secondary.swiftUIColor).frame(width: 14, height: 14)
                        }
                    }

                    Image(systemName: isCoverMode ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isCoverMode ? theme.accent : .secondary)
                }
                .padding(12)
                .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isCoverMode ? theme.accent : theme.border, lineWidth: isCoverMode ? 2 : 1)
                )
            }
            .buttonStyle(.plain)

            // Mode 2: Curated Designer Palettes
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(MemoryBoxColorPreset.allCases) { preset in
                    let active = themeManager.preferences.colorMode == .preset && themeManager.preferences.preset == preset
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            themeManager.preferences.preset = preset
                            themeManager.preferences.colorMode = .preset
                        }
                    } label: {
                        HStack(spacing: 8) {
                            HStack(spacing: -5) {
                                Circle()
                                    .fill(preset.palette.primary.swiftUIColor)
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                                Circle()
                                    .fill(preset.palette.secondary.swiftUIColor)
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                            }

                            Text(preset.displayName)
                                .font(.caption.weight(active ? .semibold : .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(active ? preset.palette.primary.swiftUIColor : theme.border, lineWidth: active ? 2 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Mode 3: Custom Color Picker
            let isCustom = themeManager.preferences.colorMode == .custom
            HStack(spacing: 12) {
                Button {
                    themeManager.preferences.colorMode = .custom
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isCustom ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isCustom ? theme.accent : .secondary)
                        Text("Eigene Wunschfarbe")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                ColorPicker("Farbe wählen", selection: themeManager.customSwiftUIColorBinding, supportsOpacity: false)
                    .labelsHidden()

                Text(themeManager.preferences.customColorHex)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isCustom ? theme.accent : theme.border, lineWidth: isCustom ? 2 : 1)
            )
        }
    }

    // MARK: - Section 4: Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Erscheinungsbild", systemImage: "circle.lefthalf.filled")
                .font(theme.sectionTitleFont(size: 14))

            HStack(spacing: 12) {
                Picker("Erscheinungsbild", selection: $themeManager.preferences.appearance) {
                    ForEach(MemoryBoxAppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)

                if themeManager.preferences.style == .darkroom && themeManager.preferences.appearance == .system {
                    Text("«Dunkelkammer» nutzt im System-Modus automatisch dunkle Studio-Flächen.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }

    private func loadCoverPreview() async {
        if let assetID = tripStore.effectiveCoverApplePhotosAssetID, !assetID.isEmpty {
            if let sharp = await ThumbnailService.shared.loadPhotoKitFullPhoto(assetID: assetID, maxPixelSize: 640) {
                coverPreviewImage = sharp
            } else {
                coverPreviewImage = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: 480)
            }
            return
        }
        guard let url = tripStore.effectiveCoverImageURL else {
            coverPreviewImage = nil
            return
        }
        if let sharp = await ThumbnailService.shared.loadFullPhoto(for: url, maxPixelSize: 640) {
            coverPreviewImage = sharp
        } else {
            coverPreviewImage = await ThumbnailService.shared.loadThumbnail(for: url, kind: .photo, maxPixelSize: 480)
        }
    }
}

private struct CoverCandidateThumb: View {
    let item: LibraryMediaItem
    let isSelected: Bool
    let accent: Color
    let onTap: () -> Void

    @State private var thumb: NSImage?

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Color.secondary.opacity(0.15)
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 72, height: 54)
                        .clipped()
                }
            }
            .frame(width: 72, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isSelected ? accent : .clear, lineWidth: 2.5)
            )
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white, accent)
                        .padding(3)
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: item.id) {
            thumb = await ThumbnailService.shared.loadThumbnail(for: item, maxPixelSize: 180)
        }
    }
}
