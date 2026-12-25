import AppKit
import SwiftUI

struct TimelineView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let themeManager: ThemeManager
    let favoritesOnlyMode: Bool
    let onOpenMap: () -> Void
    let onOpenExport: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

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
    @State private var lastSelectedAnchorID: String?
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
        ZStack {
            if tripStore.targetFolderURL == nil {
                onboardingView
            } else {
                VStack(spacing: 0) {
                    filterToolbar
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
                    if isSelectionMode || !selectedItemIDs.isEmpty {
                        multiSelectActionBar
                        Divider().overlay(theme.border)
                    }
                    timelineContent
                }
            }

            if let currentItem = lightboxItem {
                let currentIndex = flattenedVisibleItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
                LibraryLightboxView(
                    item: currentItem,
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
        .task(id: tripStore.effectiveCoverImageURL) {
            await loadHeroCoverImage()
        }
        .onAppear {
            refreshFilteredGroups()
        }
        .onChange(of: filterRefreshKey) { _, _ in
            refreshFilteredGroups()
        }
        .onChange(of: favoritesOnlyMode) { _, _ in
            lightboxItemID = nil
        }
        .onChange(of: tripStore.targetFolderURL) { _, _ in
            selectedCamera = ""
            lightboxItemID = nil
            selectedItemIDs = []
            lastSelectedAnchorID = nil
            isSelectionMode = false
        }
        .onKeyboardCommand(enabled: lightboxItemID != nil || !selectedItemIDs.isEmpty || isSelectionMode) { command in
            if lightboxItemID != nil {
                return handleLightboxKeyCommand(command)
            }
            if command == .escape && (isSelectionMode || !selectedItemIDs.isEmpty) {
                selectedItemIDs.removeAll()
                lastSelectedAnchorID = nil
                isSelectionMode = false
                return true
            }
            return false
        }
        .alert(
            applePhotosReportTitle(applePhotos.lastUploadReport),
            isPresented: Binding(
                get: { applePhotos.lastUploadReport != nil },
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
                get: { applePhotos.lastPullReport != nil },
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
                get: { dateCorrectionService.lastReport != nil },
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

    private var tripHeroBanner: some View {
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
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.38), in: Capsule())
                }

                Spacer(minLength: 12)

                Menu {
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

            Spacer(minLength: 24)

            // Bottom title & live trip stats cleanly anchored over subtle readability scrim
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(favoritesOnlyMode ? "Favoriten · \(tripStore.targetFolderName)" : tripStore.targetFolderName)
                        .font(theme.heroTitleFont(size: 32))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        heroStatPill(icon: "calendar", text: "\(totalDays) \(totalDays == 1 ? "Tag" : "Tage")")
                        heroStatPill(icon: "photo", text: "\(totalPhotos) Fotos")
                        if totalVideos > 0 {
                            heroStatPill(icon: "video", text: "\(totalVideos) Videos")
                        }
                        if mappedStops > 0 {
                            heroStatPill(icon: "map", text: "\(mappedStops) Orte")
                        }
                    }
                }

                Spacer()
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .frame(height: 232)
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

    // MARK: - Calm Single-Row Filter Toolbar

    private var hasActiveSecondaryFilters: Bool {
        !selectedCamera.isEmpty || minRatingFilter > 0 || sortOrder != .newestFirst
    }

    private var filterToolbar: some View {
        HStack(spacing: 10) {
            // Search field
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Ort, Titel, Notiz suchen…", text: $searchText)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 150, maxWidth: 210)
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

            if !favoritesOnlyMode {
                Picker("Medienfilter", selection: $mediaFilter) {
                    ForEach(LibraryMediaFilter.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 310)
            }

            // Consolidated Filter & Sort Popover (Camera, Stars, Sort Order)
            Button {
                showingFilterPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: hasActiveSecondaryFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(hasActiveSecondaryFilters ? theme.accent : .secondary)
                    Text("Filter")
                }
            }
            .buttonStyle(.bordered)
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

            if tripStore.isScanningLibrary {
                ProgressView()
                    .controlSize(.mini)
                    .help("Scanne Reiseordner…")
            }

            Spacer(minLength: 8)

            // Apple Photos Sync (single direct entry point with live badge)
            Button {
                showingApplePhotosPopover.toggle()
            } label: {
                let unsynced = tripStore.unsyncedApplePhotosTotalCount
                let pendingPull = applePhotos.pendingPullCount
                let lowRes = applePhotos.lowResolutionPhotos(in: tripStore).count
                let badgeCount = pendingPull > 0 ? pendingPull : (lowRes > 0 ? lowRes : unsynced)
                HStack(spacing: 5) {
                    Image(systemName: pendingPull > 0 ? "icloud.and.arrow.down" : (unsynced > 0 ? "icloud.and.arrow.up" : "checkmark.icloud"))
                        .foregroundStyle(lowRes > 0 ? Color.orange : (badgeCount > 0 ? theme.accent : Color.green))
                    Text("Apple Fotos")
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
            .popover(isPresented: $showingApplePhotosPopover, arrowEdge: .bottom) {
                ApplePhotosSettingsPopover(
                    tripStore: tripStore,
                    applePhotos: applePhotos,
                    showBulkUploadAction: true
                )
            }
            .help("Apple-Fotos Zwei-Wege-Sync & Qualität verwalten")

            // Consolidated Actions Menu (replaces 4 separate toolbar buttons)
            Menu {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isSelectionMode.toggle()
                        if !isSelectionMode {
                            selectedItemIDs.removeAll()
                            lastSelectedAnchorID = nil
                        }
                    }
                } label: {
                    Label(isSelectionMode ? "Auswahl beenden" : "Bilder auswählen", systemImage: "checkmark.circle")
                }

                Button {
                    openBulkDateCorrectionForCurrentScope()
                } label: {
                    Label("Datum & Uhrzeit korrigieren…", systemImage: "clock.arrow.2.circlepath")
                }
                .disabled(flattenedVisibleItems.isEmpty || dateCorrectionService.isRunning)

                Divider()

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
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.cardBackground.opacity(0.9))
    }

    // MARK: - Day List Content

    @ViewBuilder
    private var timelineContent: some View {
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
                    tripHeroBanner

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
                        }
                    }
                    .padding(36)
                    .frame(maxWidth: .infinity)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }
                .padding(20)
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    tripHeroBanner

                    ForEach(dayGroups) { group in
                        DaySectionView(
                            dayGroup: group,
                            dayIndexNumber: chronologicalDayNumberByKey[group.dayKey] ?? 1,
                            tripStore: tripStore,
                            applePhotos: applePhotos,
                            isSelectionMode: isSelectionMode || !selectedItemIDs.isEmpty,
                            selectedIDs: selectedItemIDs,
                            onToggleSelection: { item, extendRange in
                                toggleItemSelection(item, extendRange: extendRange)
                            },
                            onToggleSelectDay: { dayItems in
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
                            onSelectItem: { item in
                                lightboxItemID = item.id
                            },
                            onSetAsTripCover: { item in
                                tripStore.setTripCoverItem(item)
                            }
                        )
                    }
                }
                .padding(20)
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

    // MARK: - Multi-Select Bar

    private var multiSelectActionBar: some View {
        let chosen = selectedLibraryItems
        return HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(chosen.isEmpty ? "Bilder anklicken zum Auswählen" : "\(chosen.count) \(chosen.count == 1 ? "Bild" : "Bilder") ausgewählt")
                    .font(.subheadline.weight(.semibold))
                Text("Tipp: Shift-Klick markiert ganze Bereiche · Esc beendet Auswahl")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                bulkDateRequest = BulkDateEditRequest(
                    title: "Auswahl (\(chosen.count))",
                    items: chosen,
                    allowCameraScopeFilter: true
                )
            } label: {
                Label("Datum korrigieren (\(chosen.count))", systemImage: "clock.arrow.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(chosen.isEmpty || dateCorrectionService.isRunning)

            ShareSheetButton(items: { chosen.map(\.url) }, disabled: chosen.isEmpty) {
                Label("Teilen…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                applePhotos.startLibraryUpload(items: chosen, tripStore: tripStore)
            } label: {
                Label("In Fotos", systemImage: "icloud.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty || applePhotos.isBusy)

            Button {
                for item in chosen {
                    if !tripStore.isFavorite(relativePath: item.relativePath) {
                        tripStore.toggleFavorite(for: item.relativePath)
                    }
                }
            } label: {
                Label("Favorisieren", systemImage: "star.fill")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty)

            Button("Aufheben") {
                selectedItemIDs.removeAll()
                lastSelectedAnchorID = nil
                isSelectionMode = false
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(theme.subtleAccentFill)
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
            isSelectionMode = true
            return
        }

        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
            lastSelectedAnchorID = item.id
            isSelectionMode = true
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

    // MARK: - Lightbox Keyboard Navigation

    private func navigateLightbox(by delta: Int) {
        guard let currentID = lightboxItemID,
              let currentIndex = flattenedVisibleItems.firstIndex(where: { $0.id == currentID })
        else { return }
        let nextIndex = max(0, min(flattenedVisibleItems.count - 1, currentIndex + delta))
        lightboxItemID = flattenedVisibleItems[nextIndex].id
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
