import SwiftUI

struct TimelineView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let favoritesOnlyMode: Bool

    @State private var searchText: String = ""
    @State private var mediaFilter: LibraryMediaFilter = .all
    @State private var selectedCamera: String = ""
    @State private var sortOrder: DaySortOrder = .newestFirst
    @State private var lightboxItemID: String?
    @State private var showingApplePhotosPopover: Bool = false
    @State private var isSelectionMode: Bool = false
    @State private var selectedItemIDs: Set<String> = []
    @State private var dateCorrectionService = DateCorrectionService()
    @State private var bulkDateRequest: BulkDateEditRequest?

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
            sortOrder: sortOrder
        )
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
                    if applePhotos.isBusy, let progress = applePhotos.uploadProgress {
                        applePhotosProgressBanner(progress)
                        Divider()
                    }
                    if dateCorrectionService.isRunning, let progress = dateCorrectionService.progress {
                        dateCorrectionProgressBanner(progress)
                        Divider()
                    }
                    if isSelectionMode || !selectedItemIDs.isEmpty {
                        multiSelectActionBar
                        Divider()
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
        VStack(spacing: 18) {
            Image(systemName: "photo.stack")
                .font(.system(size: 54))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("Willkommen bei MemoryBox")
                    .font(.title.weight(.semibold))
                Text("Wähle einen lokalen Projektordner für deine Reise (z. B. «Südafrika 2026»), um Fotos und Videos nach Tagen zu organisieren, Ortsinfos festzuhalten und neue Aufnahmen von deinen Kameras zu importieren.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            Button {
                tripStore.chooseTargetFolder()
            } label: {
                Label("Zielordner wählen", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Filter Toolbar

    private var filterToolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(favoritesOnlyMode ? "Favoriten" : tripStore.targetFolderName)
                        .font(.title3.weight(.semibold))
                    HStack(spacing: 6) {
                        Text("\(dayGroups.count) \(dayGroups.count == 1 ? "Tag" : "Tage")")
                        Text("·")
                        Text("\(flattenedVisibleItems.count) \(flattenedVisibleItems.count == 1 ? "Medium" : "Medien")")
                        if tripStore.isScanningLibrary {
                            Text("·")
                            ProgressView()
                                .controlSize(.mini)
                            Text("Scanne Ordner…")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                // Search bar for location, day title, day note, item note, filename
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Ort, Titel, Notiz suchen…", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 210)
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
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )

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
                            .foregroundStyle(badgeCount > 0 ? Color.accentColor : Color.green)
                        Text("Apple Fotos")
                        if badgeCount > 0 {
                            Text("\(badgeCount)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(pendingPull > 0 ? Color.orange : Color.accentColor, in: Capsule())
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
                .frame(maxWidth: 210)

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
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Day List Content

    @ViewBuilder
    private var timelineContent: some View {
        if tripStore.isScanningLibrary && tripStore.libraryItems.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Scanne «\(tripStore.targetFolderName)»…")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if dayGroups.isEmpty {
            ContentUnavailableView {
                Label(
                    emptyStateTitle,
                    systemImage: favoritesOnlyMode ? "star" : "photo.on.rectangle.angled"
                )
            } description: {
                Text(emptyStateDescription)
            } actions: {
                if !searchText.isEmpty || !selectedCamera.isEmpty || (!favoritesOnlyMode && mediaFilter != .all) {
                    Button("Filter zurücksetzen") {
                        searchText = ""
                        selectedCamera = ""
                        mediaFilter = .all
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(dayGroups) { group in
                        DaySectionView(
                            dayGroup: group,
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
                            }
                        )
                    }
                }
                .padding(20)
            }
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
            return "Schliesse deine Nikon Z fc oder DJI Osmo Action 5 Pro an und importiere deine ersten Aufnahmen über die Sidebar unter «Geräte»."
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
                .foregroundStyle(.tint)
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
        .background(Color.accentColor.opacity(0.08))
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
        .background(Color.accentColor.opacity(0.08))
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
        .background(Color.accentColor.opacity(0.08))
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
