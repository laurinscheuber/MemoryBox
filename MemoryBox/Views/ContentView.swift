import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let applePhotos: ApplePhotosService
    let backupService: BackupService
    @Bindable var updateService: UpdateService
    @Bindable var themeManager: ThemeManager
    let toastManager: ToastManager
    @Bindable var settingsCoordinator: SettingsCoordinator
    @Binding var showingExportSheet: Bool
    @Binding var showingCommandPalette: Bool

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.openSettings) private var openSettings
    @Environment(\.undoManager) private var undoManager

    @State private var selection: SidebarDestination? = .timeline
    @State private var quickDropService = QuickDropImportService()
    @State private var isDropTargeted: Bool = false

    private var resolvedTheme: ResolvedAppTheme {
        themeManager.resolvedTheme(systemColorScheme: systemColorScheme)
    }

    var body: some View {
        rootWithEvents
            .sheet(isPresented: $showingExportSheet) {
                TripExportSheetView(tripStore: tripStore)
                    .environment(\.memoryBoxTheme, resolvedTheme)
                    .tint(resolvedTheme.accent)
                    .preferredColorScheme(resolvedTheme.preferredColorScheme)
            }
            .sheet(isPresented: $settingsCoordinator.showingApplePhotosPicker) {
                ApplePhotosPickerSheetView(
                    tripStore: tripStore,
                    applePhotos: applePhotos
                )
                .environment(\.memoryBoxTheme, resolvedTheme)
                .tint(resolvedTheme.accent)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
            }
            .sheet(isPresented: $settingsCoordinator.showingCleanupSheet) {
                LibraryCleanupSheetView(
                    tripStore: tripStore,
                    applePhotos: applePhotos,
                    toastManager: toastManager
                )
                .environment(\.memoryBoxTheme, resolvedTheme)
                .tint(resolvedTheme.accent)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
            }
            .sheet(isPresented: $settingsCoordinator.showingStatsSheet) {
                TripStatsSheetView(tripStore: tripStore) { dayKey in
                    selection = .timeline
                    settingsCoordinator.scrollToDay(dayKey)
                }
                .environment(\.memoryBoxTheme, resolvedTheme)
                .tint(resolvedTheme.accent)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
            }
            .onChange(of: quickDropService.lastReport?.id) { _, _ in
                handleQuickDropToast()
            }
            .onChange(of: backupService.lastReport?.id) { _, _ in
                handleBackupToast()
            }
            .onChange(of: applePhotos.lastSharedAlbumStagingReport?.id) { _, _ in
                handleSharedAlbumStagingToast()
            }
            .alert(
                "Übergabe an Geteiltes Album mit Hinweisen",
                isPresented: Binding(
                    get: { !(applePhotos.lastSharedAlbumStagingReport?.errors.isEmpty ?? true) },
                    set: { if !$0 { applePhotos.lastSharedAlbumStagingReport = nil } }
                ),
                presenting: applePhotos.lastSharedAlbumStagingReport
            ) { _ in
                Button("Apple Fotos öffnen") {
                    applePhotos.lastSharedAlbumStagingReport = nil
                    applePhotos.openApplePhotosApp()
                }
                Button("OK", role: .cancel) {
                    applePhotos.lastSharedAlbumStagingReport = nil
                }
            } message: { report in
                Text(sharedAlbumStagingMessage(report))
            }
            .alert(
                "Drag & Drop Import mit Hinweisen",
                isPresented: Binding(
                    get: { quickDropService.lastReport != nil && !(quickDropService.lastReport?.errors.isEmpty ?? true) },
                    set: { if !$0 { quickDropService.lastReport = nil } }
                ),
                presenting: quickDropService.lastReport
            ) { _ in
                Button("OK", role: .cancel) {
                    quickDropService.lastReport = nil
                }
            } message: { report in
                Text(dropReportMessage(report))
            }
            .alert(
                backupReportTitle(backupService.lastReport),
                isPresented: Binding(
                    get: {
                        guard let r = backupService.lastReport else { return false }
                        return !r.errors.isEmpty || r.wasCancelled
                    },
                    set: { if !$0 { backupService.lastReport = nil } }
                ),
                presenting: backupService.lastReport
            ) { _ in
                Button("OK", role: .cancel) {
                    backupService.lastReport = nil
                }
            } message: { report in
                Text(backupReportMessage(report))
            }
    }

    private var rootWithEvents: some View {
        rootZStack
            .animation(.spring(duration: 0.25, bounce: 0.15), value: toastManager.currentToast)
            .environment(\.memoryBoxTheme, resolvedTheme)
            .tint(resolvedTheme.accent)
            .preferredColorScheme(resolvedTheme.preferredColorScheme)
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleFileDrop(providers: providers)
            }
            .toolbar {
                ToolbarItemGroup(placement: .automatic) {
                    Button {
                        showingCommandPalette.toggle()
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .help("Schnellzugriff / Befehlspalette öffnen (⌘K)")

                    toolbarActionsMenu
                }
            }
            .onAppear {
                configureLifecycleCallbacks()
            }
            .onKeyboardCommand(enabled: true) { command in
                handleGlobalKeyCommand(command)
            }
            .onChange(of: undoManager) { _, newUndo in
                tripStore.undoManager = newUndo
            }
            .onChange(of: settingsCoordinator.openRequestToken) { _, _ in
                openSettings()
            }
            .onChange(of: settingsCoordinator.destinationRequestToken) { _, _ in
                if let dest = settingsCoordinator.requestedDestination {
                    selection = dest
                }
            }
            .onChange(of: settingsCoordinator.searchFocusRequestToken) { _, _ in
                if selection != .timeline && selection != .favorites {
                    selection = .timeline
                }
            }
            .onChange(of: tripStore.targetFolderURL) { _, _ in
                applePhotos.attachTripStore(tripStore)
                themeManager.updateActiveTripCover(
                    tripStore.effectiveCoverImageURL,
                    applePhotosAssetID: tripStore.effectiveCoverApplePhotosAssetID
                )
            }
            .onChange(of: tripStore.effectiveCoverKey) { _, _ in
                themeManager.updateActiveTripCover(
                    tripStore.effectiveCoverImageURL,
                    applePhotosAssetID: tripStore.effectiveCoverApplePhotosAssetID
                )
            }
            .onChange(of: themeManager.showingDesignStudio) { _, shouldOpen in
                if shouldOpen {
                    themeManager.showingDesignStudio = false
                    settingsCoordinator.selectedTab = .design
                    openSettings()
                }
            }
            .onChange(of: updateService.showingUpdateSheet) { _, shouldOpen in
                if shouldOpen {
                    updateService.showingUpdateSheet = false
                    settingsCoordinator.selectedTab = .updates
                    openSettings()
                }
            }
            .onChange(of: deviceMonitor.devices) { _, newDevices in
                handleDevicesChanged(newDevices)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomStatusBanner
            }
    }

    private var rootZStack: some View {
        ZStack {
            NavigationSplitView {
                SidebarView(
                    selection: $selection,
                    tripStore: tripStore,
                    deviceMonitor: deviceMonitor,
                    applePhotos: applePhotos,
                    updateService: updateService,
                    onOpenSettings: { tab in
                        settingsCoordinator.selectedTab = tab
                        openSettings()
                    }
                )
            } detail: {
                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(canvasBackdrop)
            }

            if isDropTargeted {
                dropzoneOverlay
            }

            if showingCommandPalette {
                commandPaletteOverlay
            }

            if settingsCoordinator.showingShortcutsOverlay {
                shortcutsOverlay
            }

            if let slideshow = settingsCoordinator.slideshowRequest {
                SlideshowView(
                    request: slideshow,
                    tripStore: tripStore,
                    onClose: {
                        settingsCoordinator.slideshowRequest = nil
                    }
                )
                .transition(.opacity)
                .zIndex(50)
            }

            if let toast = toastManager.currentToast {
                VStack {
                    Spacer()
                    ToastBannerView(
                        toast: toast,
                        onAction: { toastManager.performCurrentAction() },
                        onDismiss: { toastManager.dismiss(id: toast.id) }
                    )
                    .padding(.bottom, 22)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(40)
            }
        }
    }

    private var dropzoneOverlay: some View {
        ZStack {
            Color.black.opacity(0.42)
            VStack(spacing: 14) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(resolvedTheme.accent)
                Text("Dateien in «\(tripStore.targetFolderName)» ablegen")
                    .font(resolvedTheme.heroTitleFont(size: 22))
                Text("Fotos & Videos werden automatisch in YYYY-MM-DD/ sortiert · .gpx-Dateien direkt auf der Karte geladen.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .background(resolvedTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(resolvedTheme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
            )
            .shadow(color: .black.opacity(0.32), radius: 22, y: 8)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var commandPaletteOverlay: some View {
        ZStack {
            Color.black.opacity(0.36)
                .ignoresSafeArea()
                .onTapGesture {
                    showingCommandPalette = false
                }

            CommandPaletteView(
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                applePhotos: applePhotos,
                themeManager: themeManager,
                updateService: updateService,
                settingsCoordinator: settingsCoordinator,
                selection: $selection,
                onOpenExport: { showingExportSheet = true },
                onOpenShortcuts: { settingsCoordinator.showingShortcutsOverlay = true },
                onOpenApplePhotosPicker: { settingsCoordinator.showingApplePhotosPicker = true },
                onRunBatchGPSGeocode: { runBatchGPSGeocode() },
                onDismiss: { showingCommandPalette = false }
            )
            .padding(.top, 56)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .transition(.opacity)
        .zIndex(30)
    }

    private var shortcutsOverlay: some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture {
                    settingsCoordinator.showingShortcutsOverlay = false
                }

            ShortcutsCheatSheetView {
                settingsCoordinator.showingShortcutsOverlay = false
            }
        }
        .transition(.opacity)
        .zIndex(35)
    }

    private var toolbarActionsMenu: some View {
        Menu {
            Button {
                settingsCoordinator.selectedTab = .design
                openSettings()
            } label: {
                Label("Design & Titelbild…", systemImage: "paintpalette")
            }

            Button {
                settingsCoordinator.showingApplePhotosPicker = true
            } label: {
                Label("Aus Apple Fotos hinzufügen… (⇧⌘I)", systemImage: "photo.badge.plus")
            }
            .disabled(tripStore.targetFolderURL == nil)

            Button {
                if !tripStore.chronologicalDayGroups.isEmpty {
                    settingsCoordinator.slideshowRequest = SlideshowRequest(
                        title: tripStore.targetFolderName,
                        days: tripStore.chronologicalDayGroups
                    )
                }
            } label: {
                Label("Diashow starten (⇧⌘P)", systemImage: "play.rectangle.fill")
            }
            .disabled(tripStore.libraryItems.isEmpty)

            Button {
                settingsCoordinator.showingCleanupSheet = true
            } label: {
                Label("Aufräumen: Serien & Unscharfe…", systemImage: "sparkles")
            }
            .disabled(tripStore.totalPhotoCount == 0)

            Button {
                settingsCoordinator.showingStatsSheet = true
            } label: {
                Label("Reise-Statistik & Kameras…", systemImage: "chart.bar.xaxis")
            }
            .disabled(tripStore.targetFolderURL == nil)

            Button {
                showingExportSheet = true
            } label: {
                Label("Reise exportieren (PDF / Web / Reel)…", systemImage: "book.closed")
            }
            .disabled(tripStore.targetFolderURL == nil)

            Button {
                settingsCoordinator.selectedTab = .backupAndStorage
                openSettings()
            } label: {
                Label("Backup-SSD & Speicher…", systemImage: "externaldrive")
            }

            if tripStore.targetFolderURL != nil {
                Button {
                    tripStore.revealTargetFolderInFinder()
                } label: {
                    Label("Reiseordner im Finder öffnen", systemImage: "folder")
                }
            }

            Button {
                tripStore.scanLibrary()
                deviceMonitor.refreshAll()
                if tripStore.isDirectApplePhotosStreamMode {
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                } else {
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
            } label: {
                Label("Bibliothek & Geräte aktualisieren", systemImage: "arrow.clockwise")
            }

            Button {
                settingsCoordinator.showingShortcutsOverlay = true
            } label: {
                Label("Tastenkürzel-Übersicht (?)", systemImage: "keyboard")
            }

            Divider()

            Button {
                settingsCoordinator.selectedTab = .updates
                openSettings()
                updateService.checkForUpdates(silent: false)
            } label: {
                if let update = updateService.availableUpdate {
                    Label("Update \(update.tagName) installieren…", systemImage: "arrow.down.circle.fill")
                } else {
                    Label("Nach Updates suchen… (v\(updateService.currentVersion))", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis.circle")
                if updateService.availableUpdate != nil {
                    Circle()
                        .fill(resolvedTheme.accent)
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: -2)
                }
            }
        }
        .menuIndicator(.hidden)
        .help("Einstellungen, Design, Export & Updates")
    }

    @ViewBuilder
    private var bottomStatusBanner: some View {
        if quickDropService.isImporting {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(quickDropService.statusText)
                    .font(.caption.weight(.medium))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(resolvedTheme.cardBackground)
            .overlay(alignment: .top) {
                Divider().overlay(resolvedTheme.border)
            }
        } else if let errorMessage = tripStore.lastSaveError ?? deviceMonitor.lastErrorMessage {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(errorMessage)
                    .font(.caption)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(resolvedTheme.cardBackground)
            .overlay(alignment: .top) {
                Divider().overlay(resolvedTheme.border)
            }
        }
    }

    private func configureLifecycleCallbacks() {
        tripStore.undoManager = undoManager
        tripStore.onFavoritesChanged = { paths, isFavorite in
            applePhotos.syncFavoriteChangeToApplePhotos(
                relativePaths: paths,
                isFavorite: isFavorite,
                tripStore: tripStore
            )
        }
        applePhotos.attachTripStore(tripStore)
        applePhotos.onSilentPullCompleted = { outcome in
            if outcome.downloadedCount > 0 {
                toastManager.show(
                    "\(outcome.downloadedCount) neue Medien aus Apple Fotos synchronisiert",
                    icon: "icloud.and.arrow.down.fill",
                    style: .success
                )
            }
        }
        applePhotos.onFavoritesSyncCompleted = { outcome in
            handleFavoritesSyncOutcome(outcome)
        }
        applePhotos.onManualAddCompleted = { count, mode in
            guard count > 0 else { return }
            if mode == .streamDirect {
                toastManager.show(
                    "\(count) \(count == 1 ? "Medium" : "Medien") als iCloud-Stream hinzugefügt (~0 MB lokal)",
                    icon: "icloud.fill",
                    style: .success,
                    actionTitle: "Rückgängig",
                    action: {
                        undoManager?.undo()
                        applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                    }
                )
            } else {
                toastManager.show(
                    "\(count) \(count == 1 ? "Medium" : "Medien") in voller Auflösung geladen",
                    icon: "arrow.down.to.line",
                    style: .success
                )
            }
        }
        themeManager.updateActiveTripCover(
            tripStore.effectiveCoverImageURL,
            applePhotosAssetID: tripStore.effectiveCoverApplePhotosAssetID
        )
    }

    private func handleFavoritesSyncOutcome(_ outcome: ApplePhotosFavoritesSyncOutcome) {
        if let err = outcome.errorMessage {
            toastManager.show(
                "Favoriten-Sync: \(err)",
                icon: "exclamationmark.triangle.fill",
                style: .warning
            )
        } else if outcome.importedFromPhotos > 0 || outcome.exportedToPhotos > 0 {
            var parts: [String] = []
            if outcome.importedFromPhotos > 0 {
                parts.append("\(outcome.importedFromPhotos) aus Fotos")
            }
            if outcome.exportedToPhotos > 0 {
                parts.append("\(outcome.exportedToPhotos) nach Fotos")
            }
            toastManager.show(
                "Favoriten abgeglichen: \(parts.joined(separator: " · "))",
                icon: "heart.fill",
                style: .success
            )
        } else if outcome.matchedCount > 0 {
            toastManager.show(
                "Alle Favoriten sind bereits synchron (\(outcome.matchedCount) Medien geprüft)",
                icon: "checkmark.circle.fill",
                style: .info
            )
        } else {
            toastManager.show(
                "Keine passenden Medien in deiner Apple-Fotos-Mediathek gefunden",
                icon: "photo.on.rectangle.angled",
                style: .info
            )
        }
    }

    private func handleGlobalKeyCommand(_ command: KeyCommand) -> Bool {
        if settingsCoordinator.slideshowRequest != nil {
            return false
        }
        if settingsCoordinator.showingShortcutsOverlay {
            if command == .escape || command == .character("?") {
                settingsCoordinator.showingShortcutsOverlay = false
                return true
            }
            return false
        }
        if command == .character("?") {
            settingsCoordinator.showingShortcutsOverlay = true
            return true
        }
        return false
    }

    private func runBatchGPSGeocode() {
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

    private func handleDevicesChanged(_ newDevices: [ConnectedDevice]) {
        let activeIDs = Set(newDevices.map(\.id))

        // Only leave the device view automatically if the user explicitly clicked Eject.
        // For unexpected USB-C/PTP glitches, stay on the device screen and auto-resume when it reconnects.
        if case .device(let currentID) = selection,
           !activeIDs.contains(currentID),
           deviceMonitor.lastUserEjectedDeviceIDs.contains(currentID)
        {
            deviceMonitor.clearUserEjectedFlag(for: currentID)
            selection = .timeline
        }
    }

    private func handleQuickDropToast() {
        guard let report = quickDropService.lastReport, report.errors.isEmpty else { return }
        let total = report.importedMediaCount + report.importedGPXCount
        if total > 0 {
            toastManager.show(
                "\(total) \(total == 1 ? "Datei" : "Dateien") per Drag & Drop importiert",
                icon: "arrow.down.doc.fill",
                style: .success
            )
        } else {
            toastManager.show(
                "Alle abgelegten Dateien waren bereits vorhanden",
                icon: "checkmark.circle",
                style: .info
            )
        }
        quickDropService.lastReport = nil
    }

    private func handleBackupToast() {
        guard let report = backupService.lastReport, report.errors.isEmpty, !report.wasCancelled else { return }
        toastManager.show(
            "Backup auf «\(report.destinationName)»: \(report.copiedCount) neu kopiert",
            icon: "externaldrive.fill.badge.checkmark",
            style: .success
        )
        backupService.lastReport = nil
    }

    private func handleSharedAlbumStagingToast() {
        guard let report = applePhotos.lastSharedAlbumStagingReport, report.errors.isEmpty else { return }
        if report.wasCancelled {
            toastManager.show("Bereitstellung abgebrochen", icon: "xmark.circle", style: .info)
        } else if report.totalInStagingAlbum > 0 {
            toastManager.show(
                "\(report.totalInStagingAlbum) Medien bereit in «\(report.stagingAlbumName)» — in Fotos ⌘A & auf «\(report.sharedAlbumTitle)» ziehen",
                icon: "tray.and.arrow.up.fill",
                style: .success,
                actionTitle: "Fotos öffnen",
                action: { applePhotos.openApplePhotosApp() }
            )
        } else {
            toastManager.show(
                "Alle lokalen Medien sind bereits in «\(report.sharedAlbumTitle)» ✓",
                icon: "checkmark.circle.fill",
                style: .success
            )
        }
        applePhotos.lastSharedAlbumStagingReport = nil
    }

    private func sharedAlbumStagingMessage(_ report: SharedAlbumStagingOutcome) -> String {
        var lines: [String] = []
        if report.totalInStagingAlbum > 0 {
            lines.append("\(report.totalInStagingAlbum) fehlende Medien liegen jetzt im Album «\(report.stagingAlbumName)» bereit.")
            lines.append("Öffne in Apple Fotos links «\(report.stagingAlbumName)» → drücke ⌘A → ziehe sie auf «\(report.sharedAlbumTitle)».")
        }
        if !report.errors.isEmpty {
            lines.append("\nHinweise (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var canvasBackdrop: some View {
        ZStack {
            resolvedTheme.canvasBackground
            if resolvedTheme.style == .atelier {
                RadialGradient(
                    colors: [
                        resolvedTheme.accent.opacity(resolvedTheme.isDark ? 0.14 : 0.10),
                        resolvedTheme.secondaryAccent.opacity(resolvedTheme.isDark ? 0.08 : 0.06),
                        .clear,
                    ],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 640
                )
            } else if resolvedTheme.style == .editorial {
                LinearGradient(
                    colors: [
                        resolvedTheme.accent.opacity(resolvedTheme.isDark ? 0.07 : 0.045),
                        .clear,
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .timeline, .none:
            TimelineView(
                tripStore: tripStore,
                applePhotos: applePhotos,
                themeManager: themeManager,
                toastManager: toastManager,
                settingsCoordinator: settingsCoordinator,
                searchFocusToken: settingsCoordinator.searchFocusRequestToken,
                favoritesOnlyMode: false,
                onOpenMap: { selection = .map },
                onOpenExport: { showingExportSheet = true },
                onOpenApplePhotosPicker: { settingsCoordinator.showingApplePhotosPicker = true }
            )
        case .favorites:
            TimelineView(
                tripStore: tripStore,
                applePhotos: applePhotos,
                themeManager: themeManager,
                toastManager: toastManager,
                settingsCoordinator: settingsCoordinator,
                searchFocusToken: settingsCoordinator.searchFocusRequestToken,
                favoritesOnlyMode: true,
                onOpenMap: { selection = .map },
                onOpenExport: { showingExportSheet = true },
                onOpenApplePhotosPicker: { settingsCoordinator.showingApplePhotosPicker = true }
            )
        case .map:
            TripMapView(
                tripStore: tripStore,
                applePhotos: applePhotos
            )
        case .device(let deviceID):
            if let device = deviceMonitor.device(for: deviceID) {
                IngestView(
                    device: device,
                    viewModel: deviceMonitor.ingestViewModel(for: deviceID),
                    deviceMonitor: deviceMonitor,
                    tripStore: tripStore,
                    applePhotos: applePhotos,
                    toastManager: toastManager
                )
                .id(deviceID)
            } else {
                disconnectedDeviceView(deviceID: deviceID)
            }
        }
    }

    private func disconnectedDeviceView(deviceID: String) -> some View {
        let name = deviceMonitor.lastKnownDeviceName(for: deviceID)
        return VStack(spacing: 16) {
            Image(systemName: "cable.connector.slash")
                .font(.system(size: 42))
                .foregroundStyle(resolvedTheme.accent)

            VStack(spacing: 6) {
                Text("Verbindung zu «\(name)» unterbrochen")
                    .font(resolvedTheme.sectionTitleFont(size: 20))
                Text("Deine bisherigen Markierungen (Importieren, Löschen, Überspringen) bleiben vollständig gespeichert. Sobald die Kamera wieder aktiv ist, geht es automatisch genau hier weiter.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            HStack(spacing: 10) {
                Button {
                    deviceMonitor.refreshAll()
                } label: {
                    Label("Geräte neu suchen", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)

                Button("Zurück zu Tage") {
                    selection = .timeline
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        Task { @MainActor in
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadDroppedFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                quickDropService.importDroppedURLs(urls, into: tripStore)
            }
        }
        return true
    }

    private nonisolated func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str)
                {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func dropReportMessage(_ report: QuickDropReport) -> String {
        var lines: [String] = []
        if report.importedMediaCount > 0 {
            lines.append("Neu importiert & verifiziert (YYYY-MM-DD/): \(report.importedMediaCount)")
        }
        if report.importedGPXCount > 0 {
            lines.append("GPX-Tracks auf Karte geladen: \(report.importedGPXCount)")
        }
        if report.skippedDuplicateCount > 0 {
            lines.append("Bereits vorhanden (übersprungen): \(report.skippedDuplicateCount)")
        }
        if !report.errors.isEmpty {
            lines.append("\nHinweise (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(4))
        }
        return lines.isEmpty ? "Keine unterstützten Foto-, Video- oder GPX-Dateien gefunden." : lines.joined(separator: "\n")
    }

    private func backupReportTitle(_ report: BackupReport?) -> String {
        guard let report else { return "Backup" }
        if report.wasCancelled { return "Backup abgebrochen" }
        if !report.errors.isEmpty { return "Backup mit Hinweisen abgeschlossen" }
        return "Backup auf SSD abgeschlossen"
    }

    private func backupReportMessage(_ report: BackupReport) -> String {
        var lines: [String] = []
        lines.append("Ziel: \(report.destinationName)")
        lines.append("Neu kopiert & verifiziert: \(report.copiedCount)")
        lines.append("Bereits aktuell (übersprungen): \(report.skippedAlreadySyncedCount)")
        if !report.errors.isEmpty {
            lines.append("\nFehler (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }
}
