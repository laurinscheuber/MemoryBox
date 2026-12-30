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
    var adjacentItems: [LibraryMediaItem] = []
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
    @State private var histogramTask: Task<Void, Never>?
    @State private var qualityTask: Task<Void, Never>?
    @State private var prefetchTask: Task<Void, Never>?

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
        GeometryReader { geo in
            let width = geo.size.width
            let isCompact = width < 760
            let isMedium = width < 1080
            let useOverlayInspector = width < 960
            let inspectorWidth = min(312, max(260, width - 36))

            VStack(spacing: 0) {
                topBar(isCompact: isCompact, isMedium: isMedium)

                ZStack(alignment: .trailing) {
                    HStack(spacing: 0) {
                        stageWithOverlays(isCompact: isCompact)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if showInspectorPanel && !useOverlayInspector {
                            inspectorPanel(width: inspectorWidth)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }

                    if showInspectorPanel && useOverlayInspector {
                        Color.black.opacity(0.45)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    showInspectorPanel = false
                                }
                            }
                            .transition(.opacity)

                        inspectorPanel(width: inspectorWidth)
                            .shadow(color: .black.opacity(0.45), radius: 20, x: -6)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black.opacity(0.95))
        .onAppear {
            KeyboardFocusHelper.resignTextFocus()
        }
        .task(id: item.id) {
            await loadMedia()
        }
        .onChange(of: showInspectorPanel) { _, isShown in
            if !isShown {
                KeyboardFocusHelper.resignTextFocus()
            } else {
                loadQualityMetricsIfNeeded()
            }
        }
        .onChange(of: showHistogramHUD) { _, isShown in
            if isShown {
                computeHistogramInBackground()
                loadQualityMetricsIfNeeded()
            }
        }
        .onChange(of: editDraft) { _, newEdit in
            tripStore.updateEditState(newEdit, for: item.relativePath)
            rerenderEditedPreview()
        }
        .onChange(of: showFocusPeaking) { _, enabled in
            updateFocusPeakingOverlay(enabled: enabled)
        }
        .onDisappear {
            histogramTask?.cancel()
            qualityTask?.cancel()
            prefetchTask?.cancel()
        }
        .onKeyboardCommand(enabled: true) { command in
            handleLocalLightboxShortcuts(command)
        }
    }

    private func stageWithOverlays(isCompact: Bool) -> some View {
        ZStack {
            mediaStage(isCompact: isCompact)

            HStack {
                navArrowButton(systemImage: "chevron.left", disabled: index <= 0, isCompact: isCompact, action: onPrevious)
                Spacer()
                navArrowButton(systemImage: "chevron.right", disabled: index >= totalCount - 1, isCompact: isCompact, action: onNext)
            }
            .padding(.horizontal, isCompact ? 8 : 14)

            if showHistogramHUD, item.mediaKind == .photo, let histogramData {
                VStack {
                    HStack {
                        HistogramHUDView(data: histogramData, quality: qualityMetrics)
                            .padding(isCompact ? 10 : 16)
                        Spacer()
                    }
                    Spacer()
                }
                .transition(.opacity)
            }
        }
    }

    // MARK: - Responsive Top Bar

    private func topBar(isCompact: Bool, isMedium: Bool) -> some View {
        HStack(spacing: isCompact ? 8 : 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.filename)
                        .font(isCompact ? .subheadline.weight(.semibold) : .headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let rawBadge = MediaKind.rawFormatBadge(filename: item.filename) {
                        Text(rawBadge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                            .fixedSize()
                    }

                    if !isCompact, let quality = qualityMetrics {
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
                        .fixedSize()
                    }
                }

                HStack(spacing: 6) {
                    Text("\(index + 1) / \(totalCount)")
                        .monospacedDigit()
                        .fixedSize()
                    Text("·")
                    Text(DateFormatters.swissDateTime(from: item.captureDate))
                        .lineLimit(1)
                    if !isCompact {
                        let location = tripStore.dayMetadata(for: item.dayKey).location
                        if !location.isEmpty {
                            Text("·")
                            Label(location, systemImage: "mappin.and.ellipse")
                                .lineLimit(1)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            // Right Controls: adapt gracefully across wide / medium / compact widths
            HStack(spacing: isCompact ? 6 : 8) {
                if !isMedium {
                    // Wide: full 1-5 star rating pill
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
                }

                if item.mediaKind == .photo && !isCompact {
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

                    if !isMedium {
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
                }

                if item.mediaKind == .video {
                    Button {
                        videoController.togglePlayPause()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: videoController.isPlaying ? "pause.fill" : "play.fill")
                            if !isCompact {
                                Text(videoController.isPlaying ? "Pause" : "Abspielen")
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, isCompact ? 9 : 10)
                        .padding(.vertical, 6)
                        .background(theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Video starten / pausieren (Leertaste oder Enter · J/L ±5 Sek. · M Ton)")

                    if !isMedium {
                        Button {
                            applyDLogMLut.toggle()
                        } label: {
                            HStack(spacing: 4) {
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
                        .help("Live Rec.709-Farbvorschau für flaches DJI D-Log-M-Material umschalten")
                    }
                }

                // Favorite button (always visible)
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

                // Share button (always visible — exports cloud-streamed items on demand)
                ShareSheetButton(mediaItems: { [item] }) {
                    Image(systemName: "square.and.arrow.up")
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Teilen (AirDrop, Nachrichten, …)")

                if item.mediaKind == .photo && !isCompact {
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
                            if !isMedium { Text("Edit") }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(showInspectorPanel && inspectorTab == .quickEdit ? theme.onAccent : .white)
                        .padding(.horizontal, isMedium ? 8 : 10)
                        .padding(.vertical, 6)
                        .background(showInspectorPanel && inspectorTab == .quickEdit ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Quick-Edit & Film-Looks ein-/ausblenden (E)")
                }

                // Details toggle (always visible — icon-only on medium/compact)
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
                        if !isMedium { Text("Details") }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(showInspectorPanel && inspectorTab == .info ? theme.onAccent : .white)
                    .padding(.horizontal, isMedium ? 8 : 10)
                    .padding(.vertical, 6)
                    .background(showInspectorPanel && inspectorTab == .info ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Details, Notiz & EXIF-Infos ein-/ausblenden (I)")

                // Consolidated overflow menu (keeps top bar clean at every width!)
                overflowActionsMenu(isCompact: isCompact, isMedium: isMedium)

                // Close button (always visible)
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
                .help("Schliessen (Esc)")
            }
            .fixedSize()
        }
        .padding(.horizontal, isCompact ? 12 : 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.62))
    }

    private func overflowActionsMenu(isCompact: Bool, isMedium: Bool) -> some View {
        let syncedToPhotos = item.isCloudStreamed || tripStore.isSyncedToApplePhotos(relativePath: item.relativePath)
        let isCurrentCover: Bool = {
            if let assetID = item.applePhotosAssetID {
                return tripStore.effectiveCoverApplePhotosAssetID == assetID
            }
            return tripStore.effectiveCoverImageURL?.standardizedFileURL == item.url.standardizedFileURL
        }()

        return Menu {
            if isMedium {
                Menu("Bewertung (\(currentRating > 0 ? String(repeating: "★", count: currentRating) : "Keine"))") {
                    Button("Keine Bewertung") { tripStore.setRating(0, for: item.relativePath) }
                    Divider()
                    ForEach(1...5, id: \.self) { star in
                        Button(String(repeating: "★", count: star)) {
                            tripStore.setRating(star, for: item.relativePath)
                        }
                    }
                }
            }

            if item.mediaKind == .photo {
                if isCompact {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            inspectorTab = .quickEdit
                            showInspectorPanel = true
                        }
                    } label: {
                        Label("Quick-Edit & Film-Looks (E)", systemImage: "slider.horizontal.3")
                    }

                    Button {
                        isLoupe100Active.toggle()
                    } label: {
                        Label(isLoupe100Active ? "100 %-Loupe aus (Z)" : "100 %-Loupe an (Z)", systemImage: "magnifyingglass")
                    }
                }

                if isMedium {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { showHistogramHUD.toggle() }
                    } label: {
                        Label(showHistogramHUD ? "Histogramm ausblenden (H)" : "Histogramm anzeigen (H)", systemImage: "chart.bar.fill")
                    }

                    Button {
                        showFocusPeaking.toggle()
                    } label: {
                        Label(showFocusPeaking ? "Fokus-Peaking aus (P)" : "Fokus-Peaking an (P)", systemImage: "scope")
                    }
                }

                Divider()

                Button {
                    tripStore.setTripCoverItem(item)
                } label: {
                    Label(isCurrentCover ? "Aktives Reise-Titelbild ✓" : "Als Reise-Titelbild festlegen", systemImage: "photo.artframe")
                }
            } else {
                if isMedium {
                    Button {
                        applyDLogMLut.toggle()
                    } label: {
                        Label(applyDLogMLut ? "D-Log M Vorschau aus" : "D-Log M Rec.709 Vorschau", systemImage: "film.stack")
                    }
                }

                if !item.isCloudStreamed, let duration = item.exif.duration, duration > 1.0 {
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
                        Label(showingTrimmer ? "Trimmer ausblenden" : "Video kürzen…", systemImage: "scissors")
                    }
                }

                Divider()
            }

            if item.isCloudStreamed {
                Button {
                    applePhotos.openApplePhotosApp()
                } label: {
                    Label("In Apple Fotos öffnen (iCloud-Stream)", systemImage: "photo.on.rectangle.angled")
                }
            } else {
                Button {
                    applePhotos.startLibraryUpload(items: [item], tripStore: tripStore)
                } label: {
                    Label(
                        syncedToPhotos ? "Bereits in Apple Fotos ✓" : "In Apple Fotos hochladen",
                        systemImage: syncedToPhotos ? "checkmark.icloud.fill" : "icloud.and.arrow.up"
                    )
                }
                .disabled(syncedToPhotos || applePhotos.isUploading)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Label("Im Finder anzeigen", systemImage: "folder")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.14), in: Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Weitere Werkzeuge & Aktionen")
    }

    // MARK: - Media Stage

    @ViewBuilder
    private func mediaStage(isCompact: Bool) -> some View {
        let hPad: CGFloat = isCompact ? 10 : 52
        if item.mediaKind == .video {
            VStack(spacing: 0) {
                ZStack {
                    if let assetID = item.applePhotosAssetID {
                        VideoPlayerView(applePhotosAssetID: assetID, applyDLogMLut: applyDLogMLut, controller: videoController)
                            .padding(.horizontal, isCompact ? 10 : 62)
                            .padding(.top, isCompact ? 8 : 16)
                            .padding(.bottom, isCompact ? 10 : 16)
                    } else {
                        VideoPlayerView(url: item.url, applyDLogMLut: applyDLogMLut, controller: videoController)
                            .padding(.horizontal, isCompact ? 10 : 62)
                            .padding(.top, isCompact ? 8 : 16)
                            .padding(.bottom, showingTrimmer ? 8 : (isCompact ? 10 : 16))
                    }

                    if videoController.isLoadingFromCloud {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.large)
                                .colorScheme(.dark)
                            if let p = videoController.cloudLoadProgress, p > 0 {
                                Text("Streame Video aus iCloud (\(Int(p * 100)) %)…")
                                    .font(.subheadline.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.white)
                            } else {
                                Text("Lade Video-Stream aus Apple Fotos / iCloud…")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(18)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else if let err = videoController.loadErrorMessage {
                        VStack(spacing: 8) {
                            Image(systemName: "icloud.slash")
                                .font(.title)
                                .foregroundStyle(.orange)
                            Text(err)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.9))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 340)
                        }
                        .padding(18)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }

                if !item.isCloudStreamed, showingTrimmer, let totalDuration = item.exif.duration, totalDuration > 1.0 {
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
                .padding(.horizontal, hPad)
                .padding(.vertical, isCompact ? 6 : 10)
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

    private func inspectorPanel(width: CGFloat) -> some View {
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
        .frame(width: width)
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

    private func navArrowButton(systemImage: String, disabled: Bool, isCompact: Bool, action: @escaping () -> Void) -> some View {
        let size: CGFloat = isCompact ? 34 : 42
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(isCompact ? .body.weight(.semibold) : .title2.weight(.semibold))
                .foregroundStyle(.white.opacity(disabled ? 0.25 : 0.9))
                .frame(width: size, height: size)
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
        let targetItem = item
        let state = editDraft
        let dayFolder: URL
        if targetItem.isCloudStreamed, let tripRoot = tripStore.targetFolderURL {
            dayFolder = tripRoot.appendingPathComponent(targetItem.dayKey, isDirectory: true)
        } else {
            dayFolder = targetItem.url.deletingLastPathComponent()
        }

        Task {
            do {
                let resolvedSourceURL: URL
                if let assetID = targetItem.applePhotosAssetID {
                    resolvedSourceURL = try await ThumbnailService.shared.exportTemporaryFileForPhotoKitAsset(
                        assetID: assetID,
                        fallbackFilename: targetItem.filename
                    )
                } else {
                    resolvedSourceURL = targetItem.url
                }
                let outputURL = try await QuickEditService.exportEditedCopy(
                    sourceURL: resolvedSourceURL,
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
            if showHistogramHUD { computeHistogramInBackground() }
            if showFocusPeaking { updateFocusPeakingOverlay(enabled: true) }
            return
        }
        guard let baseCG = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let needsHistogram = showHistogramHUD
        Task.detached(priority: .userInitiated) {
            let inputNS = NSImage(cgImage: baseCG, size: NSSize(width: baseCG.width, height: baseCG.height))
            let rendered = QuickEditService.applyEdits(draft, to: inputNS)
            let renderedCG = rendered.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let hist = needsHistogram ? QualityAnalysisService.computeHistogram(for: rendered) : nil
            await MainActor.run {
                if let renderedCG {
                    self.editedDisplayImage = NSImage(cgImage: renderedCG, size: NSSize(width: renderedCG.width, height: renderedCG.height))
                }
                if let hist {
                    self.histogramData = hist
                }
                if self.showFocusPeaking {
                    self.updateFocusPeakingOverlay(enabled: true)
                }
            }
        }
    }

    private func computeHistogramInBackground() {
        histogramTask?.cancel()
        guard showHistogramHUD,
              let target = editedDisplayImage ?? rawFullImage,
              let cg = target.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return }
        let expectedID = item.id
        histogramTask = Task.detached(priority: .utility) {
            let input = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            let hist = QualityAnalysisService.computeHistogram(for: input)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.item.id == expectedID && self.showHistogramHUD {
                    self.histogramData = hist
                }
            }
        }
    }

    private func loadQualityMetricsIfNeeded() {
        guard qualityMetrics == nil,
              item.mediaKind == .photo,
              !item.isCloudStreamed,
              (showHistogramHUD || showInspectorPanel)
        else { return }
        qualityTask?.cancel()
        let url = item.url
        let expectedID = item.id
        qualityTask = Task {
            let metrics = await QualityAnalysisService.shared.analyzePhoto(at: url)
            guard !Task.isCancelled else { return }
            if item.id == expectedID {
                qualityMetrics = metrics
            }
        }
    }

    private func startNeighborPrefetch() {
        prefetchTask?.cancel()
        let neighbors = adjacentItems.filter { $0.mediaKind == .photo }
        guard !neighbors.isEmpty else { return }
        prefetchTask = Task(priority: .utility) {
            for neighbor in neighbors {
                if Task.isCancelled { break }
                await ThumbnailService.shared.prefetchFullPhoto(for: neighbor)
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
        histogramTask?.cancel()
        qualityTask?.cancel()
        prefetchTask?.cancel()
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

        guard item.mediaKind == .photo else {
            rawFullImage = nil
            editedDisplayImage = nil
            startNeighborPrefetch()
            return
        }

        // Frame-0 instant hit when already prefetched in RAM!
        if let cachedFull = ThumbnailService.shared.cachedFullPhoto(for: item) {
            rawFullImage = cachedFull
            rerenderEditedPreview()
            loadQualityMetricsIfNeeded()
            startNeighborPrefetch()
            return
        }

        // Show cached grid thumbnail immediately while full-res loads in background
        if let cachedThumb = ThumbnailService.shared.cachedThumbnail(for: item, maxPixelSize: 360) {
            rawFullImage = cachedThumb
            editedDisplayImage = cachedThumb
        } else {
            rawFullImage = nil
            editedDisplayImage = nil
            if let thumb = await ThumbnailService.shared.loadThumbnail(for: item, maxPixelSize: 360) {
                guard !Task.isCancelled else { return }
                rawFullImage = thumb
                rerenderEditedPreview()
            }
        }

        isLoadingPhoto = true
        let highRes = await ThumbnailService.shared.loadFullPhoto(for: item)
        guard !Task.isCancelled else { return }
        isLoadingPhoto = false
        if let highRes {
            rawFullImage = highRes
            rerenderEditedPreview()
        }
        loadQualityMetricsIfNeeded()
        startNeighborPrefetch()
    }
}
