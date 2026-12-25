import AppKit
import SwiftUI

private enum LightboxInspectorTab: String, CaseIterable, Identifiable {
    case info
    case quickEdit

    var id: String { rawValue }

    var label: String {
        switch self {
        case .info: return "Details & Notiz"
        case .quickEdit: return "Quick-Edit"
        }
    }
}

struct LibraryLightboxView: View {
    let item: LibraryMediaItem
    let index: Int
    let totalCount: Int
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var rawFullImage: NSImage?
    @State private var editedDisplayImage: NSImage?
    @State private var focusPeakingImage: NSImage?
    @State private var histogramData: ImageHistogramData?
    @State private var qualityMetrics: PhotoQualityMetrics?
    @State private var isLoadingPhoto: Bool = false

    // Pro Lightbox HUD toggles
    @State private var isLoupe100Active: Bool = false
    @State private var showHistogramHUD: Bool = false
    @State private var showFocusPeaking: Bool = false
    @State private var applyDLogMLut: Bool = false

    // Inspector & Quick-Edit (collapsed by default so photos get 100% edge-to-edge stage)
    @State private var showInspectorPanel: Bool = false
    @State private var inspectorTab: LightboxInspectorTab = .info
    @State private var editDraft: PhotoEditState = PhotoEditState()
    @State private var isExportingEditedCopy: Bool = false
    @State private var editExportMessage: String?

    // Video playback & trimmer
    @State private var videoController = VideoPlaybackController()
    @State private var showingTrimmer: Bool = false
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 0
    @State private var isExportingTrim: Bool = false
    @State private var trimStatusMessage: String?

    private var isFavorite: Bool {
        tripStore.isFavorite(relativePath: item.relativePath)
    }

    private var currentRating: Int {
        tripStore.rating(for: item.relativePath)
    }

    private var isLikelyDJIVideo: Bool {
        guard item.mediaKind == .video else { return false }
        let cam = (item.exif.displayCameraName ?? "").lowercased()
        return cam.contains("osmo") || cam.contains("dji") || item.filename.uppercased().hasPrefix("DJI_")
    }

    private var itemNoteBinding: Binding<String> {
        Binding(
            get: { tripStore.itemMetadata(for: item.relativePath).note },
            set: { tripStore.updateItemNote($0, for: item.relativePath) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            HStack(spacing: 0) {
                ZStack {
                    mediaStage

                    HStack {
                        navArrowButton(systemImage: "chevron.left", disabled: index <= 0, action: onPrevious)
                        Spacer()
                        navArrowButton(systemImage: "chevron.right", disabled: index >= totalCount - 1, action: onNext)
                    }
                    .padding(.horizontal, 14)

                    if showHistogramHUD, item.mediaKind == .photo, let histogramData {
                        VStack {
                            HStack {
                                HistogramHUDView(data: histogramData, quality: qualityMetrics)
                                    .padding(16)
                                Spacer()
                            }
                            Spacer()
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showInspectorPanel {
                    inspectorPanel
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .background(Color.black.opacity(0.95))
        .task(id: item.id) {
            await loadMedia()
        }
        .onChange(of: editDraft) { _, newEdit in
            tripStore.updateEditState(newEdit, for: item.relativePath)
            rerenderEditedPreview()
        }
        .onChange(of: showFocusPeaking) { _, enabled in
            updateFocusPeakingOverlay(enabled: enabled)
        }
        .onKeyboardCommand(enabled: true) { command in
            handleLocalLightboxShortcuts(command)
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(item.filename)
                        .font(.headline)
                        .foregroundStyle(.white)
                    if let rawBadge = MediaKind.rawFormatBadge(filename: item.filename) {
                        Text(rawBadge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if let quality = qualityMetrics {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(quality.isBlurry ? Color.orange : Color.green)
                                .frame(width: 6, height: 6)
                            Text(quality.isBlurry ? "Weich (\(quality.sharpnessPercent)%)" : "Scharf (\(quality.sharpnessPercent)%)")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(quality.isBlurry ? Color.orange.opacity(0.32) : Color.white.opacity(0.14), in: Capsule())
                    }
                }

                HStack(spacing: 8) {
                    Text("\(index + 1) / \(totalCount)")
                        .monospacedDigit()
                    Text("·")
                    Text(DateFormatters.swissDateTime(from: item.captureDate))
                    let location = tripStore.dayMetadata(for: item.dayKey).location
                    if !location.isEmpty {
                        Text("·")
                        Label(location, systemImage: "mappin.and.ellipse")
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
            }

            Spacer()

            // 1-5 Star Rating selector
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        tripStore.setRating(currentRating == star ? 0 : star, for: item.relativePath)
                    } label: {
                        Image(systemName: star <= currentRating ? "star.fill" : "star")
                            .font(.system(size: 12))
                            .foregroundStyle(star <= currentRating ? .yellow : .white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                    .help("\(star) Sterne vergeben (Tasten 1–5, 0 löscht)")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(.white.opacity(0.12), in: Capsule())

            if item.mediaKind == .photo {
                Button {
                    isLoupe100Active.toggle()
                } label: {
                    Text("100%")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(isLoupe100Active ? theme.onAccent : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(isLoupe100Active ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("100 %-Fokus-Loupe umschalten (Z)")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showHistogramHUD.toggle()
                    }
                } label: {
                    Image(systemName: "chart.bar.fill")
                        .foregroundStyle(showHistogramHUD ? theme.onAccent : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(showHistogramHUD ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Live-Belichtungshistogramm anzeigen (H)")

                Button {
                    showFocusPeaking.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scope")
                        Text("Fokus")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(showFocusPeaking ? theme.onAccent : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(showFocusPeaking ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Fokus-Peaking für Schärfekontrolle umschalten (P)")
            }

            if item.mediaKind == .video {
                Button {
                    videoController.togglePlayPause()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: videoController.isPlaying ? "pause.fill" : "play.fill")
                        Text(videoController.isPlaying ? "Pause" : "Abspielen")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Video starten / pausieren (Leertaste oder Enter · J/L ±5 Sek. · M Ton)")

                Button {
                    applyDLogMLut.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "film.stack")
                        Text("D-Log M")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(applyDLogMLut ? theme.onAccent : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        applyDLogMLut ? theme.accent : (isLikelyDJIVideo ? Color.orange.opacity(0.28) : Color.white.opacity(0.14)),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help("Live Rec.709-Farbvorschau für flaches DJI D-Log-M-Material umschalten (Original bleibt unverändert)")
            }

            Button {
                tripStore.toggleFavorite(for: item.relativePath)
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? .pink : .white)
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Favorit umschalten (F)")

            if item.mediaKind == .photo {
                let isCurrentCover = tripStore.effectiveCoverImageURL?.standardizedFileURL == item.url.standardizedFileURL
                Button {
                    tripStore.setTripCoverItem(item)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCurrentCover ? "checkmark.circle.fill" : "photo.artframe")
                        Text(isCurrentCover ? "Titelbild" : "Titelbild")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isCurrentCover ? theme.onAccent : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isCurrentCover ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Als Reise-Titelbild festlegen & Farbwelt automatisch daraus ableiten")
            }

            if item.mediaKind == .video, let duration = item.exif.duration, duration > 1.0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showingTrimmer.toggle()
                        if showingTrimmer {
                            trimStart = 0
                            trimEnd = duration
                            trimStatusMessage = nil
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scissors")
                        Text("Kürzen")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(showingTrimmer ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Video verlustfrei als gekürzte Kopie speichern")
            }

            let syncedToPhotos = tripStore.isSyncedToApplePhotos(relativePath: item.relativePath)
            Button {
                applePhotos.startLibraryUpload(items: [item], tripStore: tripStore)
            } label: {
                Image(systemName: syncedToPhotos ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                    .foregroundStyle(syncedToPhotos ? .green : .white)
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(syncedToPhotos || applePhotos.isUploading)
            .help(syncedToPhotos ? "Bereits in Apple Fotos importiert" : "In Apple Fotos importieren")

            ShareSheetButton(items: { [item.url] }) {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Teilen (z. B. «Geteilte Alben»)")

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "folder")
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Im Finder anzeigen")

            if item.mediaKind == .photo {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if showInspectorPanel && inspectorTab == .quickEdit {
                            showInspectorPanel = false
                        } else {
                            inspectorTab = .quickEdit
                            showInspectorPanel = true
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text("Edit")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(showInspectorPanel && inspectorTab == .quickEdit ? theme.onAccent : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(showInspectorPanel && inspectorTab == .quickEdit ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Quick-Edit & Film-Looks ein-/ausblenden (E)")
            }

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if showInspectorPanel && inspectorTab == .info {
                        showInspectorPanel = false
                    } else {
                        inspectorTab = .info
                        showInspectorPanel = true
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sidebar.right")
                    Text("Details")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(showInspectorPanel && inspectorTab == .info ? theme.onAccent : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(showInspectorPanel && inspectorTab == .info ? theme.accent : Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Details, Notiz & EXIF-Infos ein-/ausblenden (I)")

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.18), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Schliessen (Esc / Leertaste)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(.black.opacity(0.55))
    }

    // MARK: - Media Stage

    @ViewBuilder
    private var mediaStage: some View {
        if item.mediaKind == .video {
            VStack(spacing: 0) {
                VideoPlayerView(url: item.url, applyDLogMLut: applyDLogMLut, controller: videoController)
                    .padding(.horizontal, 62)
                    .padding(.top, 16)
                    .padding(.bottom, showingTrimmer ? 8 : 16)

                if showingTrimmer, let totalDuration = item.exif.duration, totalDuration > 1.0 {
                    videoTrimBar(totalDuration: totalDuration)
                }
            }
        } else {
            if let displayImage = editedDisplayImage ?? rawFullImage {
                ZoomableImageView(
                    image: displayImage,
                    resetID: item.id,
                    focusPeakingOverlay: showFocusPeaking ? focusPeakingImage : nil,
                    isLoupe100Active: $isLoupe100Active
                )
                .padding(.horizontal, 52)
                .padding(.vertical, 10)
            } else if isLoadingPhoto {
                ProgressView()
                    .controlSize(.large)
                    .colorScheme(.dark)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Vorschau nicht verfügbar")
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
    }

    // MARK: - Right Inspector Panel (Details + Quick-Edit)

    private var inspectorPanel: some View {
        VStack(spacing: 0) {
            if item.mediaKind == .photo {
                Picker("Inspector", selection: $inspectorTab) {
                    ForEach(LightboxInspectorTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(12)

                Divider().overlay(theme.border)
            }

            ScrollView {
                if item.mediaKind == .photo && inspectorTab == .quickEdit {
                    quickEditPanelContent
                } else {
                    infoAndNotePanelContent
                }
            }
        }
        .frame(width: 312)
        .background(theme.cardBackground)
        .overlay(alignment: .leading) {
            Divider().overlay(theme.border)
        }
    }

    private var infoAndNotePanelContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Notiz zu dieser Aufnahme", systemImage: "note.text")
                    .font(theme.sectionTitleFont(size: 14))

                TextField("Persönliche Notiz hinzufügen…", text: itemNoteBinding, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .lineLimit(3...8)
                    .padding(10)
                    .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(theme.border, lineWidth: 1)
                    )
            }

            Divider().overlay(theme.border)

            VStack(alignment: .leading, spacing: 10) {
                Label("EXIF- & Datei-Details", systemImage: "info.circle")
                    .font(theme.sectionTitleFont(size: 14))

                exifRow("Aufnahmedatum", DateFormatters.swissDateTime(from: item.captureDate))
                if let camera = item.exif.displayCameraName {
                    exifRow("Kamera", camera)
                }
                if let lens = item.exif.lensModel {
                    exifRow("Objektiv", lens)
                }
                if let exposure = item.exif.exposureSummary {
                    exifRow("Belichtung", exposure)
                }
                if let resolution = item.exif.resolutionText {
                    exifRow("Auflösung", resolution)
                }
                if let duration = item.exif.duration, item.mediaKind == .video {
                    exifRow("Dauer", MediaKind.formatDuration(duration))
                }
                exifRow("Dateigrösse", MediaKind.formatFileSize(item.fileSize))
                if let gps = item.exif.gpsSummary {
                    exifRow("GPS", gps)
                }
                if let quality = qualityMetrics {
                    exifRow("Schärfe-Analyse", "\(quality.sharpnessPercent)% (\(quality.isBlurry ? "eher weich" : "scharf"))")
                }
                exifRow(
                    "Apple Fotos",
                    tripStore.isSyncedToApplePhotos(relativePath: item.relativePath)
                        ? "Importiert"
                        : "Noch nicht importiert"
                )
                exifRow("Pfad", item.relativePath)
            }

            Divider().overlay(theme.border)

            VStack(alignment: .leading, spacing: 4) {
                Text("Tastenkürzel")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Leertaste/Enter Video Play · J/L ±5s · M Ton · I Details · E Quick-Edit · 1–5 Sterne · F Favorit · Z 100%-Zoom · H Histogramm · P Fokus · R Drehen · Esc Schliessen")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
    }

    private var quickEditPanelContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Verlustfreies Quick-Edit", systemImage: "slider.horizontal.3")
                    .font(theme.sectionTitleFont(size: 14))
                Text("Deine Originaldatei bleibt immer unberührt. Anpassungen gelten für Vorschau, PDF-/Web-Export & bearbeitete Kopien.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    editDraft.rotationSteps = (editDraft.rotationSteps + 1) % 4
                } label: {
                    Label("90° drehen", systemImage: "rotate.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    editDraft.autoEnhanced.toggle()
                } label: {
                    Label("Auto-Fix", systemImage: "wand.and.stars")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(editDraft.autoEnhanced ? theme.onAccent : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            editDraft.autoEnhanced ? theme.accent : theme.inputBackground,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(editDraft.autoEnhanced ? theme.accent : theme.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(theme.border)

            VStack(alignment: .leading, spacing: 10) {
                editSlider(
                    title: "Horizont begradigen",
                    valueText: String(format: "%.1f°", editDraft.straightenDegrees),
                    value: $editDraft.straightenDegrees,
                    range: -15...15
                )

                editSlider(
                    title: "Belichtung (EV)",
                    valueText: String(format: "%+.2f", editDraft.exposureEV),
                    value: $editDraft.exposureEV,
                    range: -1.5...1.5
                )

                editSlider(
                    title: "Farbtemperatur (Wärme)",
                    valueText: String(format: "%+.0f%%", editDraft.warmthShift * 100),
                    value: $editDraft.warmthShift,
                    range: -1.0...1.0
                )
            }

            Divider().overlay(theme.border)

            VStack(alignment: .leading, spacing: 8) {
                Text("Film-Look Preset")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    ForEach(FilmLookPreset.allCases) { preset in
                        let active = editDraft.filmLook == preset
                        Button {
                            editDraft.filmLook = preset
                        } label: {
                            Text(preset.label)
                                .font(.caption.weight(active ? .semibold : .medium))
                                .foregroundStyle(active ? theme.onAccent : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(active ? theme.accent : theme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(active ? theme.accent : theme.border, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().overlay(theme.border)

            VStack(spacing: 8) {
                Button {
                    exportEditedCopyToDisk()
                } label: {
                    if isExportingEditedCopy {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Bearbeitete JPEG-Kopie speichern", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(editDraft.isIdentity || isExportingEditedCopy)

                Button("Alle Anpassungen zurücksetzen") {
                    editDraft = PhotoEditState()
                    editExportMessage = nil
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .disabled(editDraft.isIdentity)

                if let editExportMessage {
                    Text(editExportMessage)
                        .font(.caption2)
                        .foregroundStyle(theme.accent)
                }
            }
        }
        .padding(16)
    }

    private func editSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(valueText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func exifRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private func navArrowButton(systemImage: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white.opacity(disabled ? 0.25 : 0.9))
                .frame(width: 42, height: 42)
                .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func videoTrimBar(totalDuration: Double) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Start: \(MediaKind.formatDuration(trimStart))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 78, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { trimStart },
                            set: { trimStart = min($0, max(0, trimEnd - 0.5)) }
                        ),
                        in: 0...totalDuration
                    )
                }

                HStack(spacing: 6) {
                    Text("Ende: \(MediaKind.formatDuration(trimEnd))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 78, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { trimEnd },
                            set: { trimEnd = max($0, min(totalDuration, trimStart + 0.5)) }
                        ),
                        in: 0...totalDuration
                    )
                }

                Text("Clip: \(MediaKind.formatDuration(max(0, trimEnd - trimStart)))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 74)

                Button {
                    exportTrimmedClip()
                } label: {
                    if isExportingTrim {
                        ProgressView()
                            .controlSize(.small)
                            .colorScheme(.dark)
                    } else {
                        Label("Kopie speichern", systemImage: "checkmark.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isExportingTrim || trimEnd <= trimStart + 0.3)
            }

            if let trimStatusMessage {
                Text(trimStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.black.opacity(0.65))
    }

    // MARK: - Actions & Loaders

    private func handleLocalLightboxShortcuts(_ command: KeyCommand) -> Bool {
        switch command {
        case .space, .returnKey:
            if item.mediaKind == .video {
                videoController.togglePlayPause()
                return true
            }
            return false
        case .character("j"):
            if item.mediaKind == .video {
                videoController.seek(by: -5)
                return true
            }
            return false
        case .character("l"):
            if item.mediaKind == .video {
                videoController.seek(by: 5)
                return true
            }
            return false
        case .character("m"):
            if item.mediaKind == .video {
                videoController.toggleMute()
                return true
            }
            return false
        case .character("i"):
            withAnimation(.easeInOut(duration: 0.18)) {
                if showInspectorPanel && inspectorTab == .info {
                    showInspectorPanel = false
                } else {
                    inspectorTab = .info
                    showInspectorPanel = true
                }
            }
            return true
        case .character("e"):
            if item.mediaKind == .photo {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if showInspectorPanel && inspectorTab == .quickEdit {
                        showInspectorPanel = false
                    } else {
                        inspectorTab = .quickEdit
                        showInspectorPanel = true
                    }
                }
                return true
            }
            return false
        case .character("z"):
            if item.mediaKind == .photo {
                isLoupe100Active.toggle()
                return true
            }
            return false
        case .character("h"):
            if item.mediaKind == .photo {
                withAnimation(.easeInOut(duration: 0.15)) {
                    showHistogramHUD.toggle()
                }
                return true
            }
            return false
        case .character("p"):
            if item.mediaKind == .photo {
                showFocusPeaking.toggle()
                return true
            }
            return false
        case .character("r"):
            if item.mediaKind == .photo {
                editDraft.rotationSteps = (editDraft.rotationSteps + 1) % 4
                return true
            }
            return false
        case .character("0"):
            tripStore.setRating(0, for: item.relativePath)
            return true
        case .character("1"):
            tripStore.setRating(1, for: item.relativePath)
            return true
        case .character("2"):
            tripStore.setRating(2, for: item.relativePath)
            return true
        case .character("3"):
            tripStore.setRating(3, for: item.relativePath)
            return true
        case .character("4"):
            tripStore.setRating(4, for: item.relativePath)
            return true
        case .character("5"):
            tripStore.setRating(5, for: item.relativePath)
            return true
        default:
            return false
        }
    }

    private func exportEditedCopyToDisk() {
        isExportingEditedCopy = true
        editExportMessage = nil
        let sourceURL = item.url
        let state = editDraft
        let dayFolder = item.url.deletingLastPathComponent()

        Task {
            do {
                let outputURL = try await QuickEditService.exportEditedCopy(
                    sourceURL: sourceURL,
                    editState: state,
                    intoDirectory: dayFolder
                )
                isExportingEditedCopy = false
                editExportMessage = "Gespeichert als \(outputURL.lastPathComponent)"
                tripStore.scanLibrary()
            } catch {
                isExportingEditedCopy = false
                editExportMessage = error.localizedDescription
            }
        }
    }

    private func exportTrimmedClip() {
        isExportingTrim = true
        trimStatusMessage = nil
        let start = trimStart
        let end = trimEnd
        let sourceURL = item.url
        let date = item.captureDate

        Task {
            do {
                let outputURL = try await VideoTrimService.exportTrimmedCopy(
                    sourceURL: sourceURL,
                    startSeconds: start,
                    endSeconds: end,
                    captureDate: date
                )
                isExportingTrim = false
                trimStatusMessage = "Gekürzte Kopie gespeichert: \(outputURL.lastPathComponent)"
                tripStore.scanLibrary()
            } catch {
                isExportingTrim = false
                trimStatusMessage = error.localizedDescription
            }
        }
    }

    private func rerenderEditedPreview() {
        guard let base = rawFullImage else { return }
        let draft = editDraft
        if draft.isIdentity {
            editedDisplayImage = base
            histogramData = QualityAnalysisService.computeHistogram(for: base)
            if showFocusPeaking { updateFocusPeakingOverlay(enabled: true) }
            return
        }
        guard let baseCG = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        Task.detached(priority: .userInitiated) {
            let inputNS = NSImage(cgImage: baseCG, size: NSSize(width: baseCG.width, height: baseCG.height))
            let rendered = QuickEditService.applyEdits(draft, to: inputNS)
            let renderedCG = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let hist = QualityAnalysisService.computeHistogram(for: rendered)
            await MainActor.run {
                if let renderedCG {
                    self.editedDisplayImage = NSImage(cgImage: renderedCG, size: NSSize(width: renderedCG.width, height: renderedCG.height))
                }
                self.histogramData = hist
                if self.showFocusPeaking {
                    self.updateFocusPeakingOverlay(enabled: true)
                }
            }
        }
    }

    private func updateFocusPeakingOverlay(enabled: Bool) {
        guard enabled,
              let target = editedDisplayImage ?? rawFullImage,
              let targetCG = target.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            focusPeakingImage = nil
            return
        }
        Task.detached(priority: .userInitiated) {
            let inputNS = NSImage(cgImage: targetCG, size: NSSize(width: targetCG.width, height: targetCG.height))
            let overlayCG = QuickEditService.focusPeakingOverlay(for: inputNS)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            await MainActor.run {
                if self.showFocusPeaking, let overlayCG {
                    self.focusPeakingImage = NSImage(cgImage: overlayCG, size: NSSize(width: overlayCG.width, height: overlayCG.height))
                }
            }
        }
    }

    private func loadMedia() async {
        rawFullImage = nil
        editedDisplayImage = nil
        focusPeakingImage = nil
        histogramData = nil
        qualityMetrics = nil
        isLoadingPhoto = false
        showingTrimmer = false
        trimStatusMessage = nil
        editExportMessage = nil
        isLoupe100Active = false
        applyDLogMLut = false
        editDraft = tripStore.editState(for: item.relativePath)

        guard item.mediaKind == .photo else { return }
        if let thumb = await ThumbnailService.shared.loadThumbnail(for: item.url, kind: .photo) {
            rawFullImage = thumb
            rerenderEditedPreview()
        }

        async let metricsTask = QualityAnalysisService.shared.analyzePhoto(at: item.url)

        isLoadingPhoto = true
        let highRes = await ThumbnailService.shared.loadFullPhoto(for: item.url)
        let metrics = await metricsTask
        guard !Task.isCancelled else { return }
        isLoadingPhoto = false
        qualityMetrics = metrics
        if let highRes {
            rawFullImage = highRes
            rerenderEditedPreview()
        }
    }
}
