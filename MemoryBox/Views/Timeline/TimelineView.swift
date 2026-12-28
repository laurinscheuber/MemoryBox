import AppKit
import SwiftUI

struct TimelineView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let themeManager: ThemeManager
    let toastManager: ToastManager
    @Bindable var settingsCoordinator: SettingsCoordinator
    let searchFocusToken: Int
    let favoritesOnlyMode: Bool
    let onOpenMap: () -> Void
    let onOpenExport: () -> Void
    let onOpenApplePhotosPicker: () -> Void

    @Environment(\.memoryBoxTheme) private var theme
    @Environment(\.undoManager) private var undoManager

    @FocusState private var isSearchFieldFocused: Bool
    @State private var searchText: String = ""
    @State private var mediaFilter: LibraryMediaFilter = .all
    @State private var minRatingFilter: Int = 0
    @State private var selectedCamera: String = ""
    @State private var sortOrder: DaySortOrder = .newestFirst
    @State private var lightboxItemID: String?
    @State private var showingApplePhotosPopover: Bool = false
    @State private var showingFilterPopover: Bool = false
    @State private var isSelectionMode: Bool = false
    @State private var selectedItemIDs: Set<String> = []
    @State private var focusedItemID: String?
    @State private var lastSelectedAnchorID: String?
    @State private var collapsedDayKeys: Set<String> = []
    @State private var hoveredScrubberDayKey: String?
    @State private var scrollToTargetID: String?
    @State private var currentGridColumns: Int = 4
    @State private var pendingTrashItems: [LibraryMediaItem] = []
    @State private var dateCorrectionService = DateCorrectionService()
    @State private var bulkDateRequest: BulkDateEditRequest?
    @State private var heroCoverImage: NSImage?
    @State private var cachedDayGroups: [DayGroup] = []
    @State private var cachedFlattenedItems: [LibraryMediaItem] = []

    private var selectedLibraryItems: [LibraryMediaItem] {
        cachedFlattenedItems.filter { selectedItemIDs.contains($0.id) }
    }

    private var effectiveMediaFilter: LibraryMediaFilter {
        favoritesOnlyMode ? .favorites : mediaFilter
    }

    private var dayGroups: [DayGroup] {
        cachedDayGroups
    }

    private var chronologicalDayNumberByKey: [String: Int] {
        tripStore.chronologicalDayNumberByKey
    }

    private var flattenedVisibleItems: [LibraryMediaItem] {
        cachedFlattenedItems
    }

    private var filterRefreshKey: String {
        "\(tripStore.filterInvalidationToken)|\(tripStore.libraryItems.count)|\(searchText)|\(effectiveMediaFilter.rawValue)|\(selectedCamera)|\(minRatingFilter)|\(sortOrder.rawValue)"
    }

    private var lightboxItem: LibraryMediaItem? {
        guard let id = lightboxItemID else { return nil }
        return flattenedVisibleItems.first { $0.id == id }
    }

    var body: some View {
        timelineWithEvents
            .alert(
                applePhotosReportTitle(applePhotos.lastUploadReport),
                isPresented: Binding(
                    get: { !(applePhotos.lastUploadReport?.errors.isEmpty ?? true) },
                    set: { if !$0 { applePhotos.lastUploadReport = nil } }
                ),
                presenting: applePhotos.lastUploadReport
            ) { _ in
                Button("Apple Fotos öffnen") {
                    applePhotos.lastUploadReport = nil
                    applePhotos.openApplePhotosApp()
                }
                Button("OK", role: .cancel) {
                    applePhotos.lastUploadReport = nil
                }
            } message: { report in
                Text(applePhotosReportMessage(report))
            }
            .alert(
                pullReportTitle(applePhotos.lastPullReport),
                isPresented: Binding(
                    get: { !(applePhotos.lastPullReport?.errors.isEmpty ?? true) },
                    set: { if !$0 { applePhotos.lastPullReport = nil } }
                ),
                presenting: applePhotos.lastPullReport
            ) { _ in
                Button("OK", role: .cancel) {
                    applePhotos.lastPullReport = nil
                }
            } message: { report in
                Text(pullReportMessage(report))
            }
            .alert(
                conversionReportTitle(applePhotos.lastConversionReport),
                isPresented: Binding(
                    get: { !(applePhotos.lastConversionReport?.errors.isEmpty ?? true) },
                    set: { if !$0 { applePhotos.lastConversionReport = nil } }
                ),
                presenting: applePhotos.lastConversionReport
            ) { _ in
                Button("OK", role: .cancel) {
                    applePhotos.lastConversionReport = nil
                }
            } message: { report in
                Text(conversionReportMessage(report))
            }
            .sheet(item: $bulkDateRequest) { request in
                BulkDateEditSheetView(
                    request: request,
                    tripStore: tripStore,
                    dateCorrectionService: dateCorrectionService
                )
                .environment(\.memoryBoxTheme, theme)
                .tint(theme.accent)
            }
            .alert(
                dateCorrectionReportTitle(dateCorrectionService.lastReport),
                isPresented: Binding(
                    get: { !(dateCorrectionService.lastReport?.errors.isEmpty ?? true) },
                    set: { if !$0 { dateCorrectionService.lastReport = nil } }
                ),
                presenting: dateCorrectionService.lastReport
            ) { _ in
                Button("OK", role: .cancel) {
                    dateCorrectionService.lastReport = nil
                }
            } message: { report in
                Text(dateCorrectionReportMessage(report))
            }
            .alert(
                pendingTrashItems.count == 1
                    ? "«\(pendingTrashItems[0].filename)» in den Papierkorb legen?"
                    : "\(pendingTrashItems.count) Medien in den Papierkorb legen?",
                isPresented: Binding(
                    get: { !pendingTrashItems.isEmpty },
                    set: { if !$0 { pendingTrashItems = [] } }
                )
            ) {
                Button("Abbrechen", role: .cancel) {
                    pendingTrashItems = []
                }
                Button("In den Papierkorb", role: .destructive) {
                    performConfirmedTrash()
                }
            } message: {
                Text("Die Dateien werden lokal aus dem Reiseordner in den macOS-Papierkorb verschoben und können dort bei Bedarf wiederhergestellt werden.")
            }
    }

    private var timelineWithEvents: some View {
        mainZStack
            .task(id: tripStore.effectiveCoverKey) {
                await loadHeroCoverImage()
            }
            .onAppear {
                refreshFilteredGroups()
                DispatchQueue.main.async {
                    KeyboardFocusHelper.resignTextFocus()
                }
            }
            .onChange(of: lightboxItemID) { _, newValue in
                if newValue != nil {
                    KeyboardFocusHelper.resignTextFocus()
                }
            }
            .onChange(of: searchFocusToken) { _, _ in
                lightboxItemID = nil
                isSearchFieldFocused = true
            }
            .onChange(of: settingsCoordinator.scrollToDayToken) { _, _ in
                if let targetDay = settingsCoordinator.requestedScrollToDayKey {
                    collapsedDayKeys.remove(targetDay)
                    scrollToTargetID = targetDay
                }
            }
            .onChange(of: filterRefreshKey) { _, _ in
                refreshFilteredGroups()
            }
            .onChange(of: favoritesOnlyMode) { _, _ in
                lightboxItemID = nil
            }
            .onChange(of: tripStore.targetFolderURL) { _, _ in
                resetTripViewState()
            }
            .animation(.spring(duration: 0.22, bounce: 0.12), value: isSelectionMode || selectedItemIDs.count >= 2)
            .onKeyboardCommand(enabled: tripStore.targetFolderURL != nil && settingsCoordinator.slideshowRequest == nil) { command in
                if lightboxItemID != nil {
                    return handleLightboxKeyCommand(command)
                }
                return handleGridKeyCommand(command)
            }
            .onChange(of: applePhotos.lastUploadReport?.id) { _, _ in
                handleCompletedUploadToast()
            }
            .onChange(of: applePhotos.lastPullReport?.id) { _, _ in
                handleCompletedPullToast()
            }
            .onChange(of: applePhotos.lastConversionReport?.id) { _, _ in
                handleCompletedConversionToast()
            }
            .onChange(of: dateCorrectionService.lastReport?.id) { _, _ in
                handleCompletedDateCorrectionToast()
            }
    }

    private var mainZStack: some View {
        let showFloatingPill = lightboxItemID == nil && (isSelectionMode || selectedItemIDs.count >= 2)
        let pillBottomPadding: CGFloat = toastManager.currentToast != nil ? 74 : 20

        return GeometryReader { geo in
            let width = geo.size.width
            let isCompactToolbar = width < 760
            let isCompactLayout = width < 640
            let rawTileWidth = CGFloat(settingsCoordinator.gridTileWidth)
            let tileMin: CGFloat = max(96, min(300, isCompactLayout ? min(rawTileWidth, 160) : rawTileWidth))
            let tileSpacing: CGFloat = (tileMin < 145 || isCompactLayout) ? 8 : 14
            let horizontalInset: CGFloat = dayGroups.count >= 3 ? (isCompactLayout ? 36 : 54) : (isCompactLayout ? 24 : 40)
            let usableGridWidth = max(160, width - horizontalInset)
            let computedColumns = max(1, Int((usableGridWidth + tileSpacing) / (tileMin + tileSpacing)))

            ZStack {
                if tripStore.targetFolderURL == nil {
                    onboardingView
                } else {
                    VStack(spacing: 0) {
                        filterToolbar(isCompact: isCompactToolbar)
                        Divider()
                            .overlay(theme.border)
                        if applePhotos.isBusy, let progress = applePhotos.uploadProgress {
                            applePhotosProgressBanner(progress)
                            Divider().overlay(theme.border)
                        }
                        if dateCorrectionService.isRunning, let progress = dateCorrectionService.progress {
                            dateCorrectionProgressBanner(progress)
                            Divider().overlay(theme.border)
                        }
                        timelineContent(isCompact: isCompactLayout)
                    }
                }

                if showFloatingPill {
                    VStack {
                        Spacer()
                        floatingMultiSelectPill(isCompact: width < 680)
                            .padding(.bottom, pillBottomPadding)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(8)
                }

                if let currentItem = lightboxItem {
                    let currentIndex = flattenedVisibleItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
                    let neighbors: [LibraryMediaItem] = {
                        var list: [LibraryMediaItem] = []
                        if currentIndex + 1 < flattenedVisibleItems.count {
                            list.append(flattenedVisibleItems[currentIndex + 1])
                        }
                        if currentIndex - 1 >= 0 {
                            list.append(flattenedVisibleItems[currentIndex - 1])
                        }
                        return list
                    }()
                    LibraryLightboxView(
                        item: currentItem,
                        adjacentItems: neighbors,
                        index: currentIndex,
                        totalCount: flattenedVisibleItems.count,
                        tripStore: tripStore,
                        applePhotos: applePhotos,
                        onPrevious: {
                            navigateLightbox(by: -1)
                        },
                        onNext: {
                            navigateLightbox(by: 1)
                        },
                        onClose: {
                            lightboxItemID = nil
                        }
                    )
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
            .onAppear {
                currentGridColumns = computedColumns
            }
            .onChange(of: computedColumns) { _, newCols in
                currentGridColumns = newCols
            }
        }
    }

    private func resetTripViewState() {
        selectedCamera = ""
        lightboxItemID = nil
        selectedItemIDs = []
        focusedItemID = nil
        lastSelectedAnchorID = nil
        isSelectionMode = false
        collapsedDayKeys = []
    }

    private func handleCompletedUploadToast() {
        guard let report = applePhotos.lastUploadReport, report.errors.isEmpty else { return }
        let msg: String
        if report.wasCancelled {
            msg = "Apple-Fotos-Upload abgebrochen"
        } else if report.importedAssetCount > 0 {
            msg = "\(report.importedAssetCount) Medien in Apple Fotos hochgeladen"
        } else {
            msg = "Alle Medien sind bereits in Apple Fotos vorhanden"
        }
        let openAction: (@MainActor () -> Void)?
        if report.importedAssetCount > 0 {
            openAction = { applePhotos.openApplePhotosApp() }
        } else {
            openAction = nil
        }
        toastManager.show(
            msg,
            icon: report.wasCancelled ? "xmark.circle" : "checkmark.icloud.fill",
            style: report.wasCancelled ? .info : .success,
            actionTitle: report.importedAssetCount > 0 ? "Fotos öffnen" : nil,
            action: openAction
        )
        applePhotos.lastUploadReport = nil
    }

    private func handleCompletedPullToast() {
        guard let report = applePhotos.lastPullReport, report.errors.isEmpty else { return }
        let msg: String
        if report.wasCancelled {
            msg = "Apple-Fotos-Synchronisation pausiert"
        } else if report.downloadedCount > 0 {
            msg = "\(report.downloadedCount) Fotos/Videos in voller Auflösung geladen"
        } else {
            msg = "Alle Fotos & Videos aus Apple Fotos sind bereits aktuell"
        }
        toastManager.show(
            msg,
            icon: report.wasCancelled ? "pause.circle" : "icloud.and.arrow.down.fill",
            style: report.wasCancelled ? .info : .success
        )
        applePhotos.lastPullReport = nil
    }

    private func handleCompletedDateCorrectionToast() {
        guard let report = dateCorrectionService.lastReport, report.errors.isEmpty else { return }
        let msg = report.wasCancelled
            ? "Datumskorrektur abgebrochen"
            : "Datum für \(report.updatedCount) \(report.updatedCount == 1 ? "Datei" : "Dateien") aktualisiert"
        toastManager.show(
            msg,
            icon: "clock.badge.checkmark.fill",
            style: report.wasCancelled ? .info : .success
        )
        dateCorrectionService.lastReport = nil
    }

    private func handleCompletedConversionToast() {
        guard let report = applePhotos.lastConversionReport, report.errors.isEmpty else { return }
        let msg: String
        if report.wasCancelled {
            msg = "Umwandlung abgebrochen"
        } else {
            switch report.direction {
            case .localToCloudStream:
                if report.freedLocalCount > 0 {
                    let freedText = MediaKind.formatFileSize(report.freedBytes)
                    msg = "\(freedText) lokal freigegeben · \(report.processedCount) Medien streamen aus Apple Fotos"
                } else {
                    msg = "\(report.processedCount) Medien mit Apple Fotos verknüpft (iCloud-Stream)"
                }
            case .cloudStreamToLocal:
                msg = "\(report.processedCount) Medien als lokales Offline-Archiv geladen"
            }
        }
        toastManager.show(
            msg,
            icon: report.direction == .localToCloudStream ? "icloud.fill" : "internaldrive.fill",
            style: report.wasCancelled ? .info : .success
        )
        applePhotos.lastConversionReport = nil
    }

    private func conversionReportTitle(_ report: ApplePhotosConversionOutcome?) -> String {
        guard let report else { return "Speicherort umgewandelt" }
        switch report.direction {
        case .localToCloudStream:
            return "Auslagerung nach Apple Fotos mit Hinweisen"
        case .cloudStreamToLocal:
            return "Lokaler Download mit Hinweisen"
        }
    }

    private func conversionReportMessage(_ report: ApplePhotosConversionOutcome) -> String {
        var lines: [String] = []
        switch report.direction {
        case .localToCloudStream:
            lines.append("Verifiziert in Apple Fotos: \(report.processedCount) Medien (davon \(report.uploadedCount) neu hochgeladen).")
            if report.freedLocalCount > 0 {
                lines.append("Lokale Kopien sicher in Papierkorb verschoben: \(report.freedLocalCount) (\(MediaKind.formatFileSize(report.freedBytes)) freigegeben).")
            }
        case .cloudStreamToLocal:
            lines.append("Lokal in voller Auflösung gespeichert: \(report.processedCount) Medien.")
        }
        if !report.errors.isEmpty {
            lines.append("\nHinweise (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Onboarding (No Folder Selected)

    private var onboardingView: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(theme.heroGradient)
                    .frame(width: 84, height: 84)
                    .shadow(color: theme.accent.opacity(0.32), radius: 14, y: 6)

                Image(systemName: "camera.aperture")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 8) {
                Text("Willkommen bei MemoryBox")
                    .font(theme.heroTitleFont(size: 30))
                Text("Erstelle eine Ferien-Ablage für deine Reise (z. B. «Südafrika 2026»), um Fotos und Videos nach Tagen zu ordnen, Orte auf deiner Reisekarte zu pinnen und deine eigene Farbwelt aus dem Titelbild zu gestalten.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }

            HStack(spacing: 12) {
                Button {
                    tripStore.chooseTargetFolder()
                } label: {
                    Label("Reiseordner wählen", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    themeManager.showingDesignStudio = true
                } label: {
                    Label("Design & Stil", systemImage: "paintpalette.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Uncluttered Crisp Retina Trip Cover Hero Banner

    private func tripHeroBanner(isCompact: Bool) -> some View {
        let totalPhotos = tripStore.totalPhotoCount
        let totalVideos = tripStore.totalVideoCount
        let totalDays = tripStore.chronologicalDayGroups.count
        let mappedStops = tripStore.mapDayStops.count
        let cornerRadius = theme.style.cardCornerRadius + 2

        return VStack(alignment: .leading, spacing: 0) {
            // Subtle top row: date range pill left, one discreet corner menu right so the photo breathes
            HStack(alignment: .center, spacing: 8) {
                if let rangeText = tripStore.tripDateRangeText {
                    Text(rangeText)
                        .font(theme.metaFont(size: 11))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.38), in: Capsule())
                }

                Spacer(minLength: 8)

                Menu {
                    Button {
                        startSlideshowForCurrentView()
                    } label: {
                        Label("Diashow starten (⇧⌘P)", systemImage: "play.rectangle.fill")
                    }
                    .disabled(dayGroups.isEmpty)
                    Button {
                        settingsCoordinator.showingStatsSheet = true
                    } label: {
                        Label("Reise-Statistik & Kameras…", systemImage: "chart.bar.xaxis")
                    }
                    Divider()
                    Button {
                        tripStore.chooseTripCoverFromDisk()
                    } label: {
                        Label("Titelbild ändern…", systemImage: "photo.artframe")
                    }
                    Button {
                        themeManager.showingDesignStudio = true
                    } label: {
                        Label("Design & Farbwelt…", systemImage: "paintpalette")
                    }
                    Divider()
                    Button {
                        onOpenExport()
                    } label: {
                        Label("Reise exportieren…", systemImage: "book.closed")
                    }
                    Button {
                        onOpenMap()
                    } label: {
                        Label("Auf Reisekarte zeigen", systemImage: "map")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.38), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 0.8))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Titelbild, Design & Export")
            }

            Spacer(minLength: isCompact ? 14 : 24)

            // Bottom title & live trip stats cleanly anchored over subtle readability scrim
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(favoritesOnlyMode ? "Favoriten · \(tripStore.targetFolderName)" : tripStore.targetFolderName)
                        .font(theme.heroTitleFont(size: isCompact ? 24 : 32))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        heroStatPill(icon: "calendar", text: "\(totalDays) \(totalDays == 1 ? "Tag" : "Tage")")
                        heroStatPill(icon: "photo", text: "\(totalPhotos) Fotos")
                        if totalVideos > 0 {
                            heroStatPill(icon: "video", text: "\(totalVideos) Videos")
                        }
                        if tripStore.isDirectApplePhotosStreamMode {
                            heroStatPill(icon: "icloud", text: "iCloud-Stream")
                        }
                        if !isCompact && mappedStops > 0 {
                            heroStatPill(icon: "map", text: "\(mappedStops) Orte")
                        }
                    }
                }

                Spacer()
            }
        }
        .padding(.horizontal, isCompact ? 14 : 22)
        .padding(.vertical, isCompact ? 14 : 18)
        .frame(maxWidth: .infinity)
        .frame(height: isCompact ? 176 : 232)
        .background {
            ZStack {
                theme.heroGradient

                if let heroCoverImage {
                    Image(nsImage: heroCoverImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Clean, subtle top & bottom scrims ONLY — zero blur, keeps the cover photo razor-sharp!
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.26), location: 0.0),
                        .init(color: .black.opacity(0.04), location: 0.32),
                        .init(color: .black.opacity(0.14), location: 0.58),
                        .init(color: .black.opacity(0.74), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
    }

    private func heroStatPill(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.88))
            Text(text)
                .font(theme.metaFont(size: 11))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.black.opacity(0.42), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.8))
    }

    // MARK: - Responsive Filter Toolbar

    private var hasActiveSecondaryFilters: Bool {
        !selectedCamera.isEmpty || minRatingFilter > 0 || sortOrder != .newestFirst
    }

    private func filterToolbar(isCompact: Bool) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: isCompact ? 7 : 10) {
                // Search field
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Ort, Titel, Notiz suchen…", text: $searchText)
                        .textFieldStyle(.plain)
                        .focused($isSearchFieldFocused)
                        .frame(minWidth: isCompact ? 90 : 150, maxWidth: isCompact ? .infinity : 210)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 1)
                )

                if !isCompact && !favoritesOnlyMode {
                    mediaFilterPicker
                        .frame(maxWidth: 310)
                }

                filterPopoverButton(isCompact: isCompact)

                if tripStore.isScanningLibrary {
                    ProgressView()
                        .controlSize(.mini)
                        .help("Scanne Reiseordner…")
                }

                if !isCompact {
                    Spacer(minLength: 8)
                }

                applePhotosToolbarButton(isCompact: isCompact)
                timelineActionsMenu
            }

            if isCompact && !favoritesOnlyMode {
                mediaFilterPicker
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, isCompact ? 12 : 18)
        .padding(.vertical, isCompact ? 8 : 10)
        .background(theme.cardBackground.opacity(0.9))
    }

    private var mediaFilterPicker: some View {
        Picker("Medienfilter", selection: $mediaFilter) {
            ForEach(LibraryMediaFilter.allCases) { option in
                Text(option.label).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func filterPopoverButton(isCompact: Bool) -> some View {
        Button {
            showingFilterPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: hasActiveSecondaryFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .foregroundStyle(hasActiveSecondaryFilters ? theme.accent : .secondary)
                if !isCompact {
                    Text("Filter")
                }
            }
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .popover(isPresented: $showingFilterPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Filter & Sortierung")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Kamera")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Kamera", selection: $selectedCamera) {
                        Text("Alle Kameras").tag("")
                        ForEach(tripStore.availableCameraModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Mindestbewertung")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Bewertung", selection: $minRatingFilter) {
                        Text("Alle Sterne").tag(0)
                        Text("★ 3+").tag(3)
                        Text("★ 4+").tag(4)
                        Text("★ 5").tag(5)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Sortierung")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Sortierung", selection: $sortOrder) {
                        ForEach(DaySortOrder.allCases) { order in
                            Text(order.label).tag(order)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Kachelgrösse (⌘- / ⌘+)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 4) {
                            Button("S") { settingsCoordinator.gridTileWidth = 116 }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            Button("M") { settingsCoordinator.gridTileWidth = 192 }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            Button("L") { settingsCoordinator.gridTileWidth = 264 }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.4x3.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Slider(value: $settingsCoordinator.gridTileWidth, in: 108...290, step: 4)
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if hasActiveSecondaryFilters {
                    Button("Zurücksetzen") {
                        selectedCamera = ""
                        minRatingFilter = 0
                        sortOrder = .newestFirst
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(14)
            .frame(width: 280)
        }
        .help("Nach Kamera, Sternen filtern oder Reihenfolge ändern")
    }

    private func applePhotosToolbarButton(isCompact: Bool) -> some View {
        Button {
            showingApplePhotosPopover.toggle()
        } label: {
            let isStream = tripStore.isDirectApplePhotosStreamMode
            let unsynced = tripStore.unsyncedApplePhotosTotalCount
            let pendingPull = applePhotos.pendingPullCount
            let lowRes = tripStore.lowResolutionLocalPhotoCount
            let badgeCount = isStream ? 0 : (pendingPull > 0 ? pendingPull : (lowRes > 0 ? lowRes : unsynced))
            HStack(spacing: 5) {
                Image(systemName: isStream ? "icloud.fill" : (pendingPull > 0 ? "icloud.and.arrow.down" : (unsynced > 0 ? "icloud.and.arrow.up" : "checkmark.icloud")))
                    .foregroundStyle(isStream ? theme.accent : (lowRes > 0 ? Color.orange : (badgeCount > 0 ? theme.accent : Color.green)))
                if !isCompact {
                    Text(isStream ? "iCloud-Stream" : "Apple Fotos")
                }
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((pendingPull > 0 || lowRes > 0) ? Color.orange : theme.accent, in: Capsule())
                }
            }
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .popover(isPresented: $showingApplePhotosPopover, arrowEdge: .bottom) {
            ApplePhotosSettingsPopover(
                tripStore: tripStore,
                applePhotos: applePhotos,
                showBulkUploadAction: true,
                onOpenMediaPicker: onOpenApplePhotosPicker
            )
        }
        .help("Apple-Fotos Zwei-Wege-Sync & Qualität verwalten")
    }

    private var timelineActionsMenu: some View {
        Menu {
            Button {
                onOpenApplePhotosPicker()
            } label: {
                Label("Aus Apple Fotos hinzufügen… (⇧⌘I)", systemImage: "photo.badge.plus")
            }

            Button {
                startSlideshowForCurrentView()
            } label: {
                Label("Diashow starten (⇧⌘P)", systemImage: "play.rectangle.fill")
            }
            .disabled(dayGroups.isEmpty)

            Divider()

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isSelectionMode.toggle()
                    if !isSelectionMode {
                        selectedItemIDs.removeAll()
                        lastSelectedAnchorID = nil
                    }
                }
            } label: {
                Label(isSelectionMode ? "Auswahl beenden" : "Mehrfachauswahl", systemImage: "checkmark.circle")
            }

            if !dayGroups.isEmpty {
                let allCollapsed = collapsedDayKeys.count >= dayGroups.count
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if allCollapsed {
                            collapsedDayKeys.removeAll()
                        } else {
                            collapsedDayKeys = Set(dayGroups.map(\.dayKey))
                        }
                    }
                } label: {
                    Label(allCollapsed ? "Alle Tage ausklappen" : "Alle Tage einklappen", systemImage: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
                }
            }

            Button {
                openBulkDateCorrectionForCurrentScope()
            } label: {
                Label("Datum & Uhrzeit korrigieren…", systemImage: "clock.arrow.2.circlepath")
            }
            .disabled(flattenedVisibleItems.isEmpty || dateCorrectionService.isRunning)

            Button {
                runAutoGeocodeAllDays()
            } label: {
                Label("Alle Tage aus Foto-GPS verorten", systemImage: "location.magnifyingglass")
            }
            .disabled(tripStore.isAutoGeocodingAllDays || tripStore.geotaggedItems.isEmpty)

            Button {
                settingsCoordinator.showingCleanupSheet = true
            } label: {
                Label("Aufräumen: Serien & Unscharfe…", systemImage: "sparkles")
            }
            .disabled(tripStore.totalPhotoCount == 0)

            Divider()

            Button {
                settingsCoordinator.showingStatsSheet = true
            } label: {
                Label("Reise-Statistik & Kameras…", systemImage: "chart.bar.xaxis")
            }

            Button {
                onOpenExport()
            } label: {
                Label("Reise exportieren (PDF / Web / Reel)…", systemImage: "book.closed")
            }

            Button {
                tripStore.scanLibrary()
            } label: {
                Label("Ordner neu scannen", systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderedButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Weitere Aktionen: Auswählen, Datum korrigieren, Export & Neu scannen")
    }

    // MARK: - Day List Content

    @ViewBuilder
    private func timelineContent(isCompact: Bool) -> some View {
        if tripStore.isScanningLibrary && tripStore.libraryItems.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Scanne «\(tripStore.targetFolderName)»…")
                    .font(theme.sectionTitleFont(size: 16))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if dayGroups.isEmpty {
            ScrollView {
                VStack(spacing: 24) {
                    tripHeroBanner(isCompact: isCompact)

                    VStack(spacing: 10) {
                        Image(systemName: favoritesOnlyMode ? "star" : "photo.on.rectangle.angled")
                            .font(.system(size: 40))
                            .foregroundStyle(theme.accent)
                        Text(emptyStateTitle)
                            .font(theme.sectionTitleFont(size: 18))
                        Text(emptyStateDescription)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 440)
                        if !searchText.isEmpty || !selectedCamera.isEmpty || minRatingFilter > 0 || (!favoritesOnlyMode && mediaFilter != .all) {
                            Button("Filter zurücksetzen") {
                                searchText = ""
                                selectedCamera = ""
                                minRatingFilter = 0
                                mediaFilter = .all
                            }
                            .buttonStyle(.borderedProminent)
                        } else if tripStore.libraryItems.isEmpty {
                            Button {
                                onOpenApplePhotosPicker()
                            } label: {
                                Label("Fotos aus Apple Fotos hinzufügen…", systemImage: "photo.badge.plus")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(36)
                    .frame(maxWidth: .infinity)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }
                .padding(isCompact ? 12 : 20)
            }
        } else {
            ScrollViewReader { scrollProxy in
                ZStack(alignment: .trailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: isCompact ? 16 : 22) {
                            tripHeroBanner(isCompact: isCompact)

                            ForEach(dayGroups) { group in
                                DaySectionView(
                                    dayGroup: group,
                                    dayIndexNumber: chronologicalDayNumberByKey[group.dayKey] ?? 1,
                                    tripStore: tripStore,
                                    applePhotos: applePhotos,
                                    isCollapsed: collapsedDayKeys.contains(group.dayKey),
                                    isCompactWidth: isCompact,
                                    tileMinWidth: CGFloat(settingsCoordinator.gridTileWidth),
                                    isSelectionMode: isSelectionMode || selectedItemIDs.count >= 2,
                                    selectedIDs: selectedItemIDs,
                                    focusedItemID: focusedItemID,
                                    onToggleCollapse: {
                                        if collapsedDayKeys.contains(group.dayKey) {
                                            collapsedDayKeys.remove(group.dayKey)
                                        } else {
                                            collapsedDayKeys.insert(group.dayKey)
                                        }
                                    },
                                    onSingleClickItem: { item, isCmd, isShift in
                                        handleGridSingleClick(item, isCmd: isCmd, isShift: isShift)
                                    },
                                    onToggleSelection: { item, extendRange in
                                        KeyboardFocusHelper.resignTextFocus()
                                        toggleItemSelection(item, extendRange: extendRange)
                                    },
                                    onToggleSelectDay: { dayItems in
                                        KeyboardFocusHelper.resignTextFocus()
                                        toggleDaySelection(dayItems)
                                    },
                                    onCorrectDayDates: { day in
                                        bulkDateRequest = BulkDateEditRequest(
                                            title: day.formattedDate,
                                            items: day.items,
                                            allowCameraScopeFilter: true
                                        )
                                    },
                                    onCorrectItemDate: { item in
                                        if selectedItemIDs.contains(item.id) && selectedLibraryItems.count > 1 {
                                            openBulkDateCorrectionForCurrentScope()
                                        } else {
                                            bulkDateRequest = BulkDateEditRequest(
                                                title: item.filename,
                                                items: [item],
                                                allowCameraScopeFilter: false
                                            )
                                        }
                                    },
                                    onOpenItem: { item in
                                        KeyboardFocusHelper.resignTextFocus()
                                        focusedItemID = item.id
                                        lightboxItemID = item.id
                                    },
                                    onSetAsTripCover: { item in
                                        tripStore.setTripCoverItem(item)
                                        toastManager.show(
                                            "Neues Reise-Titelbild festgelegt",
                                            icon: "photo.artframe",
                                            style: .success,
                                            actionTitle: "Rückgängig",
                                            action: { undoManager?.undo() }
                                        )
                                    },
                                    onTrashItem: { item in
                                        if selectedItemIDs.contains(item.id) && selectedLibraryItems.count > 1 {
                                            pendingTrashItems = selectedLibraryItems.filter { !$0.isCloudStreamed }
                                        } else {
                                            pendingTrashItems = [item]
                                        }
                                    },
                                    onRemoveCloudItem: { item in
                                        removeManuallyLinkedCloudItems([item])
                                    },
                                    onPlayDaySlideshow: { day in
                                        settingsCoordinator.slideshowRequest = SlideshowRequest(
                                            title: day.formattedDate,
                                            days: [day]
                                        )
                                    }
                                )
                                .id(group.dayKey)
                            }
                        }
                        .padding(.leading, isCompact ? 12 : 20)
                        .padding(.trailing, dayGroups.count >= 3 ? (isCompact ? 24 : 34) : (isCompact ? 12 : 20))
                        .padding(.vertical, isCompact ? 12 : 20)
                        .padding(.bottom, (isSelectionMode || selectedItemIDs.count >= 2) ? 68 : 0)
                    }

                    // Sleek right-edge Date Scrubber when trip spans 3+ days
                    if dayGroups.count >= 3 && lightboxItemID == nil {
                        dateScrubberBar(scrollProxy: scrollProxy)
                            .padding(.trailing, isCompact ? 2 : 6)
                    }
                }
                .onChange(of: scrollToTargetID) { _, targetID in
                    guard let targetID else { return }
                    withAnimation(.easeInOut(duration: 0.16)) {
                        scrollProxy.scrollTo(targetID, anchor: .center)
                    }
                    scrollToTargetID = nil
                }
            }
        }
    }

    private func dateScrubberBar(scrollProxy: ScrollViewProxy) -> some View {
        let groups = dayGroups
        return VStack(spacing: 4) {
            ForEach(groups) { group in
                let dayNum = chronologicalDayNumberByKey[group.dayKey] ?? 1
                let isHovered = hoveredScrubberDayKey == group.dayKey
                let meta = tripStore.dayMetadata(for: group.dayKey)
                let shortDate = shortDayBadge(group.dayKey)

                HStack(spacing: 6) {
                    if isHovered {
                        HStack(spacing: 5) {
                            Text("Tag \(dayNum)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(theme.accent)
                            Text(shortDate)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                            if !meta.location.isEmpty {
                                Text("· \(meta.location)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(.ultraThickMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                        .fixedSize()
                    }

                    Capsule()
                        .fill(isHovered ? theme.accent : Color.secondary.opacity(0.45))
                        .frame(width: isHovered ? 16 : 8, height: isHovered ? 5 : 3.5)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 4)
                        .contentShape(Rectangle())
                }
                .onHover { hovering in
                    if hovering {
                        hoveredScrubberDayKey = group.dayKey
                    } else if hoveredScrubberDayKey == group.dayKey {
                        hoveredScrubberDayKey = nil
                    }
                }
                .onTapGesture {
                    collapsedDayKeys.remove(group.dayKey)
                    withAnimation(.easeInOut(duration: 0.22)) {
                        scrollProxy.scrollTo(group.dayKey, anchor: .top)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
    }

    private func shortDayBadge(_ dayKey: String) -> String {
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3 else { return dayKey }
        return "\(parts[2]).\(parts[1])."
    }

    private func startSlideshowForCurrentView() {
        let chronological = dayGroups.sorted { $0.dayKey < $1.dayKey }
        guard !chronological.isEmpty else { return }
        let title = favoritesOnlyMode ? "Favoriten · \(tripStore.targetFolderName)" : tripStore.targetFolderName
        settingsCoordinator.slideshowRequest = SlideshowRequest(title: title, days: chronological)
    }

    private func runAutoGeocodeAllDays() {
        Task {
            let count = await tripStore.autoFillAllDaysFromPhotoGPS()
            if count > 0 {
                toastManager.show(
                    "\(count) \(count == 1 ? "Tag" : "Tage") automatisch aus Foto-GPS verortet",
                    icon: "mappin.and.ellipse",
                    style: .success
                )
            } else {
                toastManager.show(
                    "Alle Tage mit Foto-GPS sind bereits verortet",
                    icon: "checkmark.circle",
                    style: .info
                )
            }
        }
    }

    private func refreshFilteredGroups() {
        let computed = tripStore.filteredDayGroups(
            searchText: searchText,
            mediaFilter: effectiveMediaFilter,
            cameraFilter: selectedCamera.isEmpty ? nil : selectedCamera,
            sortOrder: sortOrder,
            minRating: minRatingFilter
        )
        cachedDayGroups = computed
        cachedFlattenedItems = computed.flatMap(\.items)
    }

    private func loadHeroCoverImage() async {
        if let assetID = tripStore.effectiveCoverApplePhotosAssetID, !assetID.isEmpty {
            if let sharp = await ThumbnailService.shared.loadPhotoKitFullPhoto(assetID: assetID, maxPixelSize: 2400) {
                heroCoverImage = sharp
            } else {
                heroCoverImage = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: 1200)
            }
            return
        }
        guard let url = tripStore.effectiveCoverImageURL else {
            heroCoverImage = nil
            return
        }
        // Load high-resolution Retina image via ImageIO so the cover banner is always razor-sharp
        if let sharp = await ThumbnailService.shared.loadFullPhoto(for: url, maxPixelSize: 2400) {
            heroCoverImage = sharp
        } else {
            heroCoverImage = await ThumbnailService.shared.loadThumbnail(for: url, kind: .photo, maxPixelSize: 1200)
        }
    }

    private var emptyStateTitle: String {
        if tripStore.libraryItems.isEmpty {
            return "Noch keine Fotos oder Videos im Ordner"
        }
        if favoritesOnlyMode || effectiveMediaFilter == .favorites {
            return "Noch keine Favoriten"
        }
        return "Keine Treffer"
    }

    private var emptyStateDescription: String {
        if tripStore.libraryItems.isEmpty {
            return "Schliesse deine Nikon Z fc oder DJI Osmo Action 5 Pro an und importiere deine ersten Aufnahmen über die Sidebar unter «Kameras & SD-Karten»."
        }
        if favoritesOnlyMode || effectiveMediaFilter == .favorites {
            return "Markiere deine schönsten Fotos und Videos mit dem Stern-Symbol, um sie hier gesammelt anzuzeigen."
        }
        return "Passe die Suche oder die Filterleiste oben an."
    }

    // MARK: - Floating Multi-Select Action Pill

    private func floatingMultiSelectPill(isCompact: Bool) -> some View {
        let chosen = selectedLibraryItems
        return HStack(spacing: isCompact ? 6 : 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.accent)

            Text(chosen.isEmpty ? "Auswählen" : (isCompact ? "\(chosen.count)" : "\(chosen.count) ausgewählt"))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .fixedSize()

            Divider().frame(height: 18)

            Button {
                bulkDateRequest = BulkDateEditRequest(
                    title: "Auswahl (\(chosen.count))",
                    items: chosen,
                    allowCameraScopeFilter: true
                )
            } label: {
                if isCompact {
                    Image(systemName: "clock.arrow.2.circlepath")
                } else {
                    Label("Datum", systemImage: "clock.arrow.2.circlepath")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(chosen.isEmpty || dateCorrectionService.isRunning)
            .help("Datum & Uhrzeit für Auswahl korrigieren")

            ShareSheetButton(mediaItems: { chosen }, disabled: chosen.isEmpty) {
                if isCompact {
                    Image(systemName: "square.and.arrow.up")
                } else {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Auswahl teilen")

            Button {
                applePhotos.startLibraryUpload(items: chosen, tripStore: tripStore)
            } label: {
                if isCompact {
                    Image(systemName: "icloud.and.arrow.up")
                } else {
                    Label("In Fotos", systemImage: "icloud.and.arrow.up")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty || applePhotos.isBusy)
            .help("In Apple Fotos hochladen")

            Button {
                let paths = chosen.map(\.relativePath)
                let allFav = paths.allSatisfy { tripStore.isFavorite(relativePath: $0) }
                tripStore.setFavorites(!allFav, for: paths)
                toastManager.show(
                    allFav ? "\(paths.count) aus Favoriten entfernt" : "\(paths.count) als Favoriten markiert",
                    icon: "star.fill",
                    style: .success,
                    actionTitle: "Rückgängig",
                    action: { undoManager?.undo() }
                )
            } label: {
                if isCompact {
                    Image(systemName: "star.fill")
                } else {
                    Label("Favorit", systemImage: "star.fill")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty)
            .help("Als Favorit markieren")

            Button(role: .destructive) {
                pendingTrashItems = chosen
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty)
            .help("Auswahl in den Papierkorb legen (⌘⌫)")

            Button {
                selectedItemIDs.removeAll()
                focusedItemID = nil
                lastSelectedAnchorID = nil
                isSelectionMode = false
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Auswahl aufheben (Esc)")
        }
        .padding(.horizontal, isCompact ? 10 : 14)
        .padding(.vertical, 8)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.accent.opacity(0.45), lineWidth: 1))
        .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
    }

    private func handleGridSingleClick(_ item: LibraryMediaItem, isCmd: Bool, isShift: Bool) {
        KeyboardFocusHelper.resignTextFocus()
        if isShift {
            toggleItemSelection(item, extendRange: true)
            focusedItemID = item.id
            return
        }
        if isCmd || isSelectionMode {
            toggleItemSelection(item, extendRange: false)
            focusedItemID = item.id
            return
        }
        // Standard native macOS single-click: selects & focuses this tile cleanly (Space or Double-Click opens preview)
        selectedItemIDs = [item.id]
        focusedItemID = item.id
        lastSelectedAnchorID = item.id
    }

    private func openBulkDateCorrectionForCurrentScope() {
        let scopeItems = selectedLibraryItems.isEmpty ? flattenedVisibleItems : selectedLibraryItems
        let title = selectedLibraryItems.isEmpty
            ? (selectedCamera.isEmpty ? "Gefilterte Medien" : "Kamera: \(selectedCamera)")
            : "Ausgewählte Medien (\(selectedLibraryItems.count))"
        bulkDateRequest = BulkDateEditRequest(
            title: title,
            items: scopeItems,
            allowCameraScopeFilter: selectedLibraryItems.isEmpty
        )
    }

    private func toggleItemSelection(_ item: LibraryMediaItem, extendRange: Bool) {
        if extendRange,
           let anchorID = lastSelectedAnchorID,
           let startIdx = flattenedVisibleItems.firstIndex(where: { $0.id == anchorID }),
           let endIdx = flattenedVisibleItems.firstIndex(where: { $0.id == item.id })
        {
            let lower = min(startIdx, endIdx)
            let upper = max(startIdx, endIdx)
            for idx in lower...upper {
                selectedItemIDs.insert(flattenedVisibleItems[idx].id)
            }
            focusedItemID = item.id
            return
        }

        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
            lastSelectedAnchorID = item.id
            focusedItemID = item.id
        }
    }

    private func toggleDaySelection(_ items: [LibraryMediaItem]) {
        let ids = items.map(\.id)
        let allSelected = ids.allSatisfy { selectedItemIDs.contains($0) }
        if allSelected {
            for id in ids { selectedItemIDs.remove(id) }
        } else {
            for id in ids { selectedItemIDs.insert(id) }
            lastSelectedAnchorID = items.last?.id
            isSelectionMode = true
        }
    }

    // MARK: - Apple Photos Progress & Alerts

    private func applePhotosProgressBanner(_ progress: ApplePhotosSyncProgress) -> some View {
        HStack(spacing: 14) {
            ProgressView(value: progress.fractionCompleted)
                .progressViewStyle(.linear)
                .frame(maxWidth: 300)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(progress.direction.title) (\(progress.completedCount)/\(progress.totalCount))…")
                    .font(.subheadline.weight(.medium))
                Text(progress.currentFilename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Abbrechen", role: .cancel) {
                applePhotos.cancelCurrentUpload()
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.subtleAccentFill)
    }

    private func pullReportTitle(_ report: ApplePhotosPullOutcome?) -> String {
        guard let report else { return "Apple Fotos Sync" }
        if report.wasCancelled { return "Synchronisation abgebrochen" }
        if !report.errors.isEmpty { return "Synchronisation mit Hinweisen" }
        return "Aus Apple Fotos synchronisiert"
    }

    private func pullReportMessage(_ report: ApplePhotosPullOutcome) -> String {
        var lines: [String] = []
        if report.downloadedCount > 0 {
            lines.append("\(report.downloadedCount) neue Fotos/Videos wurden aus Apple Fotos in deinen Reiseordner (YYYY-MM-DD/) geladen.")
        } else if report.errors.isEmpty {
            lines.append("Alle Fotos und Videos aus der gewählten Apple-Fotos-Quelle sind bereits in deinem Ordner vorhanden.")
        }
        if !report.errors.isEmpty {
            lines.append("\nHinweise (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }

    private func applePhotosReportTitle(_ report: ApplePhotosUploadOutcome?) -> String {
        guard let report else { return "Apple Fotos" }
        if report.wasCancelled { return "Apple-Fotos-Import abgebrochen" }
        if !report.errors.isEmpty { return "Apple-Fotos-Import mit Hinweisen" }
        return "Apple-Fotos-Import abgeschlossen"
    }

    private func applePhotosReportMessage(_ report: ApplePhotosUploadOutcome) -> String {
        var lines: [String] = []
        if report.importedAssetCount > 0 {
            if let album = report.albumName {
                lines.append("\(report.importedAssetCount) Medien wurden in Apple Fotos (Album «\(album)») importiert.")
            } else {
                lines.append("\(report.importedAssetCount) Medien wurden in deine Apple-Fotos-Mediathek importiert.")
            }
        } else if report.errors.isEmpty {
            lines.append("Alle Medien sind bereits in Apple Fotos vorhanden.")
        }
        if report.skippedRawCount > 0 {
            lines.append("\(report.skippedRawCount) RAW-Dateien gemäss Einstellung übersprungen.")
        }
        if !report.errors.isEmpty {
            lines.append("\nHinweise (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Date Correction Progress & Alerts

    private func dateCorrectionProgressBanner(_ progress: DateCorrectionProgress) -> some View {
        HStack(spacing: 14) {
            ProgressView(value: progress.fractionCompleted)
                .progressViewStyle(.linear)
                .frame(maxWidth: 300)

            VStack(alignment: .leading, spacing: 2) {
                Text("Korrigiere Datum & Uhrzeit (\(progress.completedCount)/\(progress.totalCount))…")
                    .font(.subheadline.weight(.medium))
                Text(progress.currentFilename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Abbrechen", role: .cancel) {
                dateCorrectionService.cancel()
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.subtleAccentFill)
    }

    private func dateCorrectionReportTitle(_ report: DateCorrectionReport?) -> String {
        guard let report else { return "Datum korrigiert" }
        if report.wasCancelled { return "Datumskorrektur abgebrochen" }
        if !report.errors.isEmpty { return "Datumskorrektur mit Hinweisen" }
        return "Datum & Uhrzeit aktualisiert"
    }

    private func dateCorrectionReportMessage(_ report: DateCorrectionReport) -> String {
        var lines: [String] = []
        lines.append("Aktualisierte Dateien: \(report.updatedCount)")
        if report.embeddedMetadataUpdatedCount > 0 {
            lines.append("EXIF- / QuickTime-Datum verlustfrei geschrieben: \(report.embeddedMetadataUpdatedCount)")
        }
        if report.rawOverrideCount > 0 {
            lines.append("RAW / Metadaten-Korrektur über Dateisystem & trip-data.json: \(report.rawOverrideCount)")
        }
        if report.movedFolderCount > 0 {
            lines.append("In neue Tagesordner (YYYY-MM-DD/) verschoben: \(report.movedFolderCount)")
        }
        if !report.errors.isEmpty {
            lines.append("\nFehler (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Grid Keyboard Navigation & QuickLook Spacebar

    private func handleGridKeyCommand(_ command: KeyCommand) -> Bool {
        let items = flattenedVisibleItems
        guard !items.isEmpty else { return false }

        switch command {
        case .space, .returnKey:
            let targetID = focusedItemID ?? selectedItemIDs.first ?? items.first?.id
            guard let targetID, items.contains(where: { $0.id == targetID }) else { return false }
            focusedItemID = targetID
            if !selectedItemIDs.contains(targetID) {
                selectedItemIDs = [targetID]
                lastSelectedAnchorID = targetID
            }
            lightboxItemID = targetID
            return true

        case .leftArrow:
            moveGridFocus(by: -1)
            return true

        case .rightArrow:
            moveGridFocus(by: 1)
            return true

        case .upArrow:
            moveGridFocus(by: -max(1, currentGridColumns))
            return true

        case .downArrow:
            moveGridFocus(by: max(1, currentGridColumns))
            return true

        case .escape:
            guard isSelectionMode || !selectedItemIDs.isEmpty || focusedItemID != nil else { return false }
            selectedItemIDs.removeAll()
            focusedItemID = nil
            lastSelectedAnchorID = nil
            isSelectionMode = false
            return true

        case .selectAll:
            let allIDs = Set(items.map(\.id))
            guard !allIDs.isEmpty else { return false }
            selectedItemIDs = allIDs
            focusedItemID = focusedItemID ?? items.first?.id
            lastSelectedAnchorID = items.last?.id
            isSelectionMode = true
            toastManager.show(
                "\(allIDs.count) Medien ausgewählt",
                icon: "checkmark.circle.fill",
                style: .info
            )
            return true

        case .deleteSelection:
            let targets = activeGridTargetItems
            guard !targets.isEmpty else { return false }
            let localTargets = targets.filter { !$0.isCloudStreamed }
            let manualCloudTargets = targets.filter { item in
                guard let assetID = item.applePhotosAssetID else { return false }
                return tripStore.isManuallyAddedCloudAsset(assetID)
            }
            if !localTargets.isEmpty {
                pendingTrashItems = localTargets
                return true
            }
            if !manualCloudTargets.isEmpty {
                removeManuallyLinkedCloudItems(manualCloudTargets)
                return true
            }
            toastManager.show(
                "Album-verknüpfte Medien werden in Apple Fotos verwaltet",
                icon: "icloud",
                style: .info
            )
            return true

        case .character("f"):
            let targets = activeGridTargetItems
            guard !targets.isEmpty else { return false }
            let paths = targets.map(\.relativePath)
            let allFav = paths.allSatisfy { tripStore.isFavorite(relativePath: $0) }
            tripStore.setFavorites(!allFav, for: paths)
            toastManager.show(
                paths.count == 1
                    ? (allFav ? "Aus Favoriten entfernt" : "Als Favorit markiert")
                    : (allFav ? "\(paths.count) aus Favoriten entfernt" : "\(paths.count) als Favoriten markiert"),
                icon: "star.fill",
                style: .success,
                actionTitle: "Rückgängig",
                action: { undoManager?.undo() }
            )
            return true

        case .character(let ch) where ["0", "1", "2", "3", "4", "5"].contains(ch):
            let targets = activeGridTargetItems
            guard !targets.isEmpty, let stars = Int(String(ch)) else { return false }
            let paths = targets.map(\.relativePath)
            tripStore.setRatings(stars, for: paths)
            toastManager.show(
                stars == 0 ? "Bewertung entfernt" : "\(String(repeating: "★", count: stars)) gesetzt",
                icon: "star.fill",
                style: .info,
                actionTitle: "Rückgängig",
                action: { undoManager?.undo() }
            )
            return true

        default:
            return false
        }
    }

    private var activeGridTargetItems: [LibraryMediaItem] {
        if !selectedLibraryItems.isEmpty {
            return selectedLibraryItems
        }
        if let focusedItemID, let item = flattenedVisibleItems.first(where: { $0.id == focusedItemID }) {
            return [item]
        }
        return []
    }

    private func moveGridFocus(by delta: Int) {
        let items = flattenedVisibleItems
        guard !items.isEmpty else { return }

        let currentIndex: Int
        if let currentID = focusedItemID ?? selectedItemIDs.first,
           let idx = items.firstIndex(where: { $0.id == currentID })
        {
            currentIndex = idx
        } else {
            currentIndex = delta >= 0 ? -1 : items.count
        }

        let nextIndex = max(0, min(items.count - 1, currentIndex + delta))
        let nextItem = items[nextIndex]

        collapsedDayKeys.remove(nextItem.dayKey)
        focusedItemID = nextItem.id
        selectedItemIDs = [nextItem.id]
        lastSelectedAnchorID = nextItem.id
        scrollToTargetID = nextItem.id
    }

    // MARK: - Lightbox Keyboard Navigation

    private func navigateLightbox(by delta: Int) {
        guard let currentID = lightboxItemID,
              let currentIndex = flattenedVisibleItems.firstIndex(where: { $0.id == currentID })
        else { return }
        let nextIndex = max(0, min(flattenedVisibleItems.count - 1, currentIndex + delta))
        let nextID = flattenedVisibleItems[nextIndex].id
        lightboxItemID = nextID
        focusedItemID = nextID
        selectedItemIDs = [nextID]
        scrollToTargetID = nextID
    }

    private func removeManuallyLinkedCloudItems(_ items: [LibraryMediaItem]) {
        let ids = items.compactMap(\.applePhotosAssetID)
        guard !ids.isEmpty else { return }
        let removed = tripStore.removeAdditionalApplePhotosAssetIDs(ids)
        let targetRelPaths = Set(items.map(\.id))
        selectedItemIDs.subtract(targetRelPaths)
        if let currentLightbox = lightboxItemID, targetRelPaths.contains(currentLightbox) {
            lightboxItemID = nil
        }
        if removed > 0 {
            toastManager.show(
                removed == 1 ? "1 Medium aus dieser Reise entfernt" : "\(removed) Medien aus dieser Reise entfernt",
                icon: "minus.circle.fill",
                style: .info,
                actionTitle: "Rückgängig",
                action: {
                    undoManager?.undo()
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                }
            )
        }
    }

    private func performConfirmedTrash() {
        let targets = pendingTrashItems
        pendingTrashItems = []
        guard !targets.isEmpty else { return }

        let targetIDs = Set(targets.map(\.id))
        var nextLightboxID: String? = lightboxItemID
        if let currentLightbox = lightboxItemID, targetIDs.contains(currentLightbox) {
            let remaining = flattenedVisibleItems.filter { !targetIDs.contains($0.id) }
            if let oldIdx = flattenedVisibleItems.firstIndex(where: { $0.id == currentLightbox }), !remaining.isEmpty {
                let nextIdx = min(oldIdx, remaining.count - 1)
                nextLightboxID = remaining[nextIdx].id
            } else {
                nextLightboxID = nil
            }
        }

        let result = tripStore.trashItems(targets)
        selectedItemIDs.subtract(targetIDs)
        if let focused = focusedItemID, targetIDs.contains(focused) {
            focusedItemID = nextLightboxID
        }
        lightboxItemID = nextLightboxID
        if selectedItemIDs.isEmpty {
            isSelectionMode = false
        }

        if result.trashedCount > 0 {
            toastManager.show(
                result.trashedCount == 1
                    ? "1 Datei in den Papierkorb verschoben"
                    : "\(result.trashedCount) Dateien in den Papierkorb verschoben",
                icon: "trash.fill",
                style: .info
            )
        }
        if let firstErr = result.errors.first {
            toastManager.show(firstErr, icon: "exclamationmark.triangle.fill", style: .warning)
        }
    }

    private func handleLightboxKeyCommand(_ command: KeyCommand) -> Bool {
        switch command {
        case .leftArrow, .upArrow:
            navigateLightbox(by: -1)
            return true
        case .rightArrow, .downArrow:
            navigateLightbox(by: 1)
            return true
        case .escape:
            lightboxItemID = nil
            return true
        case .space:
            // For videos, let Space pass through to LibraryLightboxView to play/pause the video
            if lightboxItem?.mediaKind == .video {
                return false
            }
            lightboxItemID = nil
            return true
        case .deleteSelection:
            if let current = lightboxItem {
                if let assetID = current.applePhotosAssetID {
                    if tripStore.isManuallyAddedCloudAsset(assetID) {
                        removeManuallyLinkedCloudItems([current])
                    } else {
                        toastManager.show(
                            "Album-verknüpfte Medien werden in Apple Fotos verwaltet",
                            icon: "icloud",
                            style: .info
                        )
                    }
                    return true
                }
                pendingTrashItems = [current]
                return true
            }
            return false
        case .character("f"):
            if let currentID = lightboxItemID {
                tripStore.toggleFavorite(for: currentID)
                return true
            }
            return false
        default:
            return false
        }
    }
}
