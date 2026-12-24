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
    @State private var isSelectionMode: Bool = false
    @State private var selectedItemIDs: Set<String> = []
    @State private var dateCorrectionService = DateCorrectionService()
    @State private var bulkDateRequest: BulkDateEditRequest?
    @State private var heroCoverImage: NSImage?

    private var selectedLibraryItems: [LibraryMediaItem] {
        flattenedVisibleItems.filter { selectedItemIDs.contains($0.id) }
    }

    private var effectiveMediaFilter: LibraryMediaFilter {
        favoritesOnlyMode ? .favorites : mediaFilter
    }

    private var dayGroups: [DayGroup] {
        tripStore.filteredDayGroups(
            searchText: searchText,
            mediaFilter: effectiveMediaFilter,
            cameraFilter: selectedCamera.isEmpty ? nil : selectedCamera,
            sortOrder: sortOrder,
            minRating: minRatingFilter
        )
    }

    private var chronologicalDayNumberByKey: [String: Int] {
        var map: [String: Int] = [:]
        for (idx, group) in tripStore.chronologicalDayGroups.enumerated() {
            map[group.dayKey] = idx + 1
        }
        return map
    }

    private var flattenedVisibleItems: [LibraryMediaItem] {
        dayGroups.flatMap(\.items)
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
        .onChange(of: favoritesOnlyMode) { _, _ in
            lightboxItemID = nil
        }
        .onChange(of: tripStore.targetFolderURL) { _, _ in
            selectedCamera = ""
            lightboxItemID = nil
            selectedItemIDs = []
            isSelectionMode = false
        }
        .onKeyboardCommand(enabled: lightboxItemID != nil) { command in
            handleLightboxKeyCommand(command)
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

    // MARK: - Bespoke Trip Cover Hero Banner

    private var tripHeroBanner: some View {
        let totalPhotos = tripStore.libraryItems.filter { $0.mediaKind == .photo }.count
        let totalVideos = tripStore.libraryItems.filter { $0.mediaKind == .video }.count
        let totalDays = tripStore.chronologicalDayGroups.count
        let mappedStops = tripStore.mapDayStops.count

        return ZStack(alignment: .bottomLeading) {
            // Atmospheric blurred cover background
            ZStack {
                theme.heroGradient

                if let heroCoverImage {
                    Image(nsImage: heroCoverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .blur(radius: 26)
                        .scaleEffect(1.18)
                        .opacity(0.55)
                }

                LinearGradient(
                    colors: [
                        theme.deepTone.opacity(0.84),
                        theme.deepTone.opacity(0.62),
                        Color.black.opacity(0.56),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .clipped()

            HStack(alignment: .center, spacing: 20) {
                // Framed Trip Profile Picture (clickable to change)
                Button {
                    themeManager.showingDesignStudio = true
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        ZStack {
                            theme.heroGradient
                            if let heroCoverImage {
                                Image(nsImage: heroCoverImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 118, height: 118)
                                    .clipped()
                            } else {
                                Image(systemName: "photo.artframe")
                                    .font(.system(size: 34))
                                    .foregroundStyle(.white.opacity(0.75))
                            }
                        }
                        .frame(width: 118, height: 118)
                        .clipShape(RoundedRectangle(cornerRadius: theme.style.usesPolaroidFrame ? 5 : 14, style: .continuous))
                        .padding(theme.style.usesPolaroidFrame ? 6 : 0)
                        .padding(.bottom, theme.style.usesPolaroidFrame ? 10 : 0)
                        .background(
                            theme.style.usesPolaroidFrame ? theme.polaroidPaper : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.style.usesPolaroidFrame ? 6 : 14, style: .continuous)
                                .strokeBorder(.white.opacity(0.42), lineWidth: 1.5)
                        )
                        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)

                        Image(systemName: "pencil.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.white, theme.accent)
                            .offset(x: 4, y: 4)
                    }
                }
                .buttonStyle(.plain)
                .help("Reise-Titelbild & Farbpalette im Design-Studio anpassen")

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(favoritesOnlyMode ? "HIGHLIGHTS" : theme.style.displayName.uppercased())
                            .font(.system(size: 10, weight: .bold, design: theme.style.metaDesign))
                            .tracking(1.1)
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(theme.accent, in: Capsule())

                        if let rangeText = tripStore.tripDateRangeText {
                            Text(rangeText)
                                .font(theme.metaFont(size: 11))
                                .foregroundStyle(.white.opacity(0.82))
                        }
                    }

                    Text(favoritesOnlyMode ? "Favoriten · \(tripStore.targetFolderName)" : tripStore.targetFolderName)
                        .font(theme.heroTitleFont(size: 30))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 14) {
                        heroStatPill(icon: "calendar", text: "\(totalDays) \(totalDays == 1 ? "Tag" : "Tage")")
                        heroStatPill(icon: "photo", text: "\(totalPhotos) Fotos")
                        if totalVideos > 0 {
                            heroStatPill(icon: "video", text: "\(totalVideos) Videos")
                        }
                        heroStatPill(
                            icon: "map",
                            text: mappedStops > 0 ? "\(mappedStops) auf Karte" : "Karte verorten"
                        )
                    }
                }

                Spacer(minLength: 12)

                VStack(alignment: .trailing, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            themeManager.showingDesignStudio = true
                        } label: {
                            HStack(spacing: 7) {
                                HStack(spacing: -3) {
                                    Circle().fill(theme.accent).frame(width: 11, height: 11)
                                        .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                                    Circle().fill(theme.secondaryAccent).frame(width: 11, height: 11)
                                        .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                                }
                                Text("Stil & Farben")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.16), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            onOpenExport()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "book.closed.fill")
                                    .font(.caption)
                                Text("Export")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.white.opacity(0.16), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Als PDF-Reisebuch, Web-Galerie oder Highlight-Reel exportieren (⌘E)")
                    }

                    Button {
                        onOpenMap()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "map.fill")
                                .font(.caption)
                            Text("Reisekarte öffnen")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
        }
        .frame(minHeight: 158)
        .clipShape(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius + 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius + 2, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.36 : 0.14), radius: 14, y: 5)
    }

    private func heroStatPill(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))
            Text(text)
                .font(theme.metaFont(size: 11))
                .foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(.white.opacity(0.12), in: Capsule())
    }

    // MARK: - Filter Toolbar

    private var filterToolbar: some View {
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                // Search bar for location, day title, day note, item note, filename
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(theme.accent)
                    TextField("Ort, Titel, Notiz suchen…", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 220)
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
                .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 1)
                )

                if tripStore.isScanningLibrary {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Scanne…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    let scopeItems = selectedLibraryItems.isEmpty ? flattenedVisibleItems : selectedLibraryItems
                    let title = selectedLibraryItems.isEmpty
                        ? (selectedCamera.isEmpty ? "Gefilterte Medien" : "Kamera: \(selectedCamera)")
                        : "Ausgewählte Medien"
                    bulkDateRequest = BulkDateEditRequest(
                        title: title,
                        items: scopeItems,
                        allowCameraScopeFilter: selectedLibraryItems.isEmpty
                    )
                } label: {
                    Label("Datum korrigieren", systemImage: "clock.arrow.2.circlepath")
                }
                .buttonStyle(.bordered)
                .disabled(flattenedVisibleItems.isEmpty || dateCorrectionService.isRunning)
                .help("Datum & Uhrzeit für mehrere Fotos/Videos (z. B. nach Kamera oder Tag) korrigieren")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isSelectionMode.toggle()
                        if !isSelectionMode {
                            selectedItemIDs.removeAll()
                        }
                    }
                } label: {
                    Label(isSelectionMode ? "Fertig" : "Auswählen", systemImage: isSelectionMode ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .help("Mehrfachauswahl zum gezielten Teilen oder Hochladen (oder ⌘-Klick auf Kacheln)")

                Button {
                    showingApplePhotosPopover.toggle()
                } label: {
                    let unsynced = tripStore.unsyncedApplePhotosItems(from: tripStore.libraryItems).count
                    let pendingPull = applePhotos.pendingPullCount
                    let badgeCount = pendingPull > 0 ? pendingPull : unsynced
                    HStack(spacing: 5) {
                        Image(systemName: pendingPull > 0 ? "icloud.and.arrow.down" : (unsynced > 0 ? "icloud.and.arrow.up" : "checkmark.icloud"))
                            .foregroundStyle(badgeCount > 0 ? theme.accent : Color.green)
                        Text("Apple Fotos")
                        if badgeCount > 0 {
                            Text("\(badgeCount)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(theme.onAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(pendingPull > 0 ? Color.orange : theme.accent, in: Capsule())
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
                .help("Apple-Fotos Zwei-Wege-Sync & Ziel-Album verwalten")

                Button {
                    tripStore.scanLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .help("Zielordner neu scannen")
            }

            HStack(spacing: 12) {
                if !favoritesOnlyMode {
                    Picker("Medienfilter", selection: $mediaFilter) {
                        ForEach(LibraryMediaFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 340)
                }

                Picker("Kamera", selection: $selectedCamera) {
                    Text("Alle Kameras").tag("")
                    ForEach(tripStore.availableCameraModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                .frame(maxWidth: 195)

                Picker("Bewertung", selection: $minRatingFilter) {
                    Text("Alle Sterne").tag(0)
                    Text("★ 3+").tag(3)
                    Text("★ 4+").tag(4)
                    Text("★ 5").tag(5)
                }
                .frame(maxWidth: 120)

                Spacer()

                Picker("Sortierung", selection: $sortOrder) {
                    ForEach(DaySortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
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
                            onToggleSelection: { item in
                                toggleItemSelection(item)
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

    private func loadHeroCoverImage() async {
        guard let url = tripStore.effectiveCoverImageURL else {
            heroCoverImage = nil
            return
        }
        heroCoverImage = await ThumbnailService.shared.loadThumbnail(for: url, kind: .photo, maxPixelSize: 480)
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
        return HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.accent)
            Text(chosen.isEmpty ? "Klicke auf Kacheln zum Auswählen" : "\(chosen.count) ausgewählt")
                .font(.subheadline.weight(.medium))

            Spacer()

            ShareSheetButton(items: { chosen.map(\.url) }, disabled: chosen.isEmpty) {
                Label("In Geteiltes Album teilen…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                applePhotos.startLibraryUpload(items: chosen, tripStore: tripStore)
            } label: {
                Label("In Apple Fotos", systemImage: "icloud.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty || applePhotos.isBusy)

            Button {
                bulkDateRequest = BulkDateEditRequest(
                    title: "Auswahl (\(chosen.count))",
                    items: chosen,
                    allowCameraScopeFilter: true
                )
            } label: {
                Label("Datum ändern", systemImage: "clock.arrow.2.circlepath")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(chosen.isEmpty || dateCorrectionService.isRunning)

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

            Button("Auswahl aufheben") {
                selectedItemIDs.removeAll()
                isSelectionMode = false
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(theme.subtleAccentFill)
    }

    private func toggleItemSelection(_ item: LibraryMediaItem) {
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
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
        case .escape, .space:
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
