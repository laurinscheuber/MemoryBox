import AppKit
import SwiftUI

/// Presents macOS's native `NSSharingServicePicker` (including «Geteilte Alben» / Shared Albums,
/// «Zu Fotos hinzufügen», AirDrop, etc.) anchored cleanly to a SwiftUI button.
struct ShareSheetButton<Label: View>: View {
    let items: () -> [URL]
    let disabled: Bool
    @ViewBuilder let label: () -> Label

    @State private var anchorView: NSView?

    init(
        items: @escaping () -> [URL],
        disabled: Bool = false,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.items = items
        self.disabled = disabled
        self.label = label
    }

    var body: some View {
        Button {
            presentPicker()
        } label: {
            label()
        }
        .disabled(disabled)
        .background(
            ShareAnchorRepresentable(anchorView: $anchorView)
                .allowsHitTesting(false)
        )
    }

    private func presentPicker() {
        let resolvedURLs = ApplePhotosService.shareableURLs(from: items())
        guard !resolvedURLs.isEmpty else { return }

        let targetView = anchorView ?? NSApp.keyWindow?.contentView
        guard let targetView else { return }

        let picker = NSSharingServicePicker(items: resolvedURLs)
        picker.show(relativeTo: targetView.bounds, of: targetView, preferredEdge: .minY)
    }
}

private struct ShareAnchorRepresentable: NSViewRepresentable {
    @Binding var anchorView: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            self.anchorView = view
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if anchorView !== nsView {
            DispatchQueue.main.async {
                self.anchorView = nsView
            }
        }
    }
}

/// Comprehensive popover for two-way Apple Photos configuration:
/// 1) Pulling from Apple Photos (Shared Albums, Regular Albums, or Date Range) into the local trip folder
/// 2) Uploading from MemoryBox into Apple Photos (Target Album + RAW+JPEG mode)
struct ApplePhotosSettingsPopover: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    var showBulkUploadAction: Bool = true

    @State private var customAlbumName: String = ""

    private var unsyncedCount: Int {
        tripStore.unsyncedApplePhotosItems(from: tripStore.libraryItems).count
    }

    private var pullConfig: ApplePhotosPullConfig {
        tripStore.applePhotosPullConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow

                Divider()

                // SECTION 1: Apple Photos -> Local Trip Folder (Pull Sync)
                pullFromPhotosSection

                Divider()

                // SECTION 2: MemoryBox -> Apple Photos (Upload)
                uploadToPhotosSection

                Divider()

                // SECTION 3: Two-Way Favorites Sync (♥)
                favoritesSyncSection
            }
            .padding(14)
        }
        .frame(width: 380)
        .frame(maxHeight: 610)
        .onAppear {
            applePhotos.refreshAuthorizationStatus()
            applePhotos.refreshPendingPullCount(tripStore: tripStore)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Apple Fotos Sync")
                    .font(.headline)
                Text(applePhotos.authorizationStatusLabel)
                    .font(.caption)
                    .foregroundStyle(applePhotos.isAuthorized ? .green : .secondary)
            }
            Spacer()
            if !applePhotos.isAuthorized {
                Button(applePhotos.authorizationStatus == .notDetermined ? "Erlauben" : "Einstellungen") {
                    if applePhotos.authorizationStatus == .notDetermined {
                        Task { _ = await applePhotos.requestAccessIfNeeded() }
                    } else {
                        applePhotos.openPrivacySettings()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button {
                    applePhotos.loadAllAlbums()
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Alben & neue Fotos neu prüfen")
            }
        }
    }

    // MARK: - Section 1: Pull FROM Apple Photos (inkl. Geteilte Alben!)

    private var pullFromPhotosSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Aus Apple Fotos in Ordner synchronisieren", systemImage: "icloud.and.arrow.down")
                .font(.subheadline.weight(.semibold))

            Picker("Quelle", selection: pullModeBinding) {
                ForEach(ApplePhotosPullSourceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .labelsHidden()

            if pullConfig.mode == .album {
                Picker("Quell-Album", selection: pullAlbumBinding) {
                    Text("Album auswählen…").tag("")

                    if !applePhotos.sharedAlbumOptions.isEmpty {
                        Section("Geteilte Alben") {
                            ForEach(applePhotos.sharedAlbumOptions) { album in
                                Label(album.title, systemImage: "person.2.fill").tag(album.id)
                            }
                        }
                    }

                    if !applePhotos.regularAlbumOptions.isEmpty {
                        Section("Eigene Alben") {
                            ForEach(applePhotos.regularAlbumOptions) { album in
                                Text(album.title).tag(album.id)
                            }
                        }
                    }
                }
                .labelsHidden()

                if applePhotos.sharedAlbumOptions.isEmpty && applePhotos.regularAlbumOptions.isEmpty && applePhotos.isAuthorized {
                    Text("Keine Alben gefunden. Prüfe in Apple Fotos, ob iCloud-Alben aktiviert sind.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if pullConfig.mode == .dateRange {
                HStack(spacing: 10) {
                    DatePicker("Von", selection: pullStartDateBinding, displayedComponents: .date)
                        .font(.caption)
                    DatePicker("Bis", selection: pullEndDateBinding, displayedComponents: .date)
                        .font(.caption)
                }
            }

            if pullConfig.mode != .disabled {
                Toggle("Automatisch synchronisieren (live & beim Start)", isOn: autoSyncBinding)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Button {
                    applePhotos.startPullFromApplePhotos(tripStore: tripStore, silent: false)
                } label: {
                    let count = applePhotos.pendingPullCount
                    Label(
                        count > 0
                            ? "\(count) neue aus Apple Fotos in Ordner holen"
                            : "Jetzt aus Apple Fotos synchronisieren",
                        systemImage: "arrow.down.to.line"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!pullConfig.isConfigured || tripStore.targetFolderURL == nil || applePhotos.isBusy)

                let lowResCount = applePhotos.lowResolutionPhotos(in: tripStore).count
                if lowResCount > 0 {
                    Button {
                        applePhotos.repairLowResolutionPhotos(tripStore: tripStore)
                    } label: {
                        Label(
                            "\(lowResCount) Fotos in voller Auflösung neu laden",
                            systemImage: "sparkles"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .disabled(!pullConfig.isConfigured || tripStore.targetFolderURL == nil || applePhotos.isBusy)
                    .help("Ersetzt kleine 480-px-Vorschaubilder aus Geteilten Alben durch die volle iCloud-/Original-Auflösung.")
                }

                Text("Originale werden in voller Auflösung nach YYYY-MM-DD/ geladen (bei Geteilten Alben bevorzugt aus deiner eigenen Mediathek). Bereits hochgeladene Nikon-/DJI-Fotos werden automatisch übersprungen.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Section 2: Upload TO Apple Photos

    private var uploadToPhotosSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Von MemoryBox in Apple Fotos hochladen", systemImage: "icloud.and.arrow.up")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 4) {
                Text("Ziel-Album in Apple Fotos")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Ziel-Album", selection: uploadAlbumBinding) {
                    Text("Nur Mediathek (kein Album)").tag("")
                    if let defaultName = tripStore.activeTrip?.name ?? tripStore.targetFolderURL?.lastPathComponent,
                       !defaultName.isEmpty,
                       !applePhotos.availableAlbums.contains(defaultName)
                    {
                        Text("Neues Album «\(defaultName)»").tag(defaultName)
                    }
                    if !applePhotos.availableAlbums.isEmpty {
                        Divider()
                        ForEach(applePhotos.availableAlbums, id: \.self) { album in
                            Text(album).tag(album)
                        }
                    }
                }
                .labelsHidden()

                HStack(spacing: 6) {
                    TextField("Oder eigenen Album-Namen eingeben…", text: $customAlbumName)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Button("Setzen") {
                        let trimmed = customAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        tripStore.setApplePhotosAlbumName(trimmed)
                        customAlbumName = ""
                    }
                    .controlSize(.small)
                    .disabled(customAlbumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Umgang mit RAW-Dateien (NEF / DNG)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("RAW-Modus", selection: rawModeBinding) {
                    ForEach(ApplePhotosRawMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
            }

            if showBulkUploadAction && tripStore.targetFolderURL != nil {
                HStack(spacing: 8) {
                    Button {
                        applePhotos.startLibraryUpload(items: tripStore.libraryItems, tripStore: tripStore)
                    } label: {
                        Label(
                            unsyncedCount > 0
                                ? "\(unsyncedCount) lokale Medien hochladen"
                                : "Alle lokalen Medien in Fotos",
                            systemImage: unsyncedCount > 0 ? "icloud.and.arrow.up" : "checkmark.circle"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(unsyncedCount == 0 || applePhotos.isBusy)

                    Button {
                        applePhotos.openApplePhotosApp()
                    } label: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                    .buttonStyle(.bordered)
                    .help("Apple Fotos öffnen")
                }
            }
        }
    }

    // MARK: - Section 3: Two-Way Favorites Sync (♥)

    private var favoritesSyncSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Favoriten (♥) abgleichen", systemImage: "heart.fill")
                .font(.subheadline.weight(.semibold))

            Toggle("Favoriten automatisch mit Apple Fotos synchronisieren", isOn: favoritesSyncBinding)
                .toggleStyle(.checkbox)
                .font(.caption)

            Button {
                applePhotos.syncAllFavoritesTwoWay(tripStore: tripStore)
            } label: {
                if applePhotos.isSyncingFavorites {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Gleiche Favoriten ab…")
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Label("Favoriten jetzt bidirektional abgleichen", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(!applePhotos.isAuthorized || tripStore.libraryItems.isEmpty || applePhotos.isSyncingFavorites)

            Text("Synchronisiert das Herz-Symbol in beide Richtungen mit deiner persönlichen Apple-Fotos-Mediathek (iPhone & Mac).")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Bindings

    private var pullModeBinding: Binding<ApplePhotosPullSourceMode> {
        Binding(
            get: { tripStore.applePhotosPullConfig.mode },
            set: { newMode in
                var config = tripStore.applePhotosPullConfig
                config.mode = newMode
                if newMode == .dateRange {
                    if config.startDate == nil {
                        config.startDate = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
                    }
                    if config.endDate == nil {
                        config.endDate = Date()
                    }
                }
                tripStore.updateApplePhotosPullConfig(config)
                applePhotos.refreshPendingPullCount(tripStore: tripStore)
            }
        )
    }

    private var pullAlbumBinding: Binding<String> {
        Binding(
            get: { tripStore.applePhotosPullConfig.sourceAlbumIdentifier ?? "" },
            set: { newID in
                var config = tripStore.applePhotosPullConfig
                if newID.isEmpty {
                    config.sourceAlbumIdentifier = nil
                    config.sourceAlbumTitle = nil
                    config.sourceAlbumIsShared = false
                } else if let shared = applePhotos.sharedAlbumOptions.first(where: { $0.id == newID }) {
                    config.sourceAlbumIdentifier = shared.id
                    config.sourceAlbumTitle = shared.title
                    config.sourceAlbumIsShared = true
                } else if let regular = applePhotos.regularAlbumOptions.first(where: { $0.id == newID }) {
                    config.sourceAlbumIdentifier = regular.id
                    config.sourceAlbumTitle = regular.title
                    config.sourceAlbumIsShared = false
                }
                tripStore.updateApplePhotosPullConfig(config)
                applePhotos.refreshPendingPullCount(tripStore: tripStore)
            }
        )
    }

    private var pullStartDateBinding: Binding<Date> {
        Binding(
            get: { tripStore.applePhotosPullConfig.startDate ?? Date() },
            set: { newDate in
                var config = tripStore.applePhotosPullConfig
                config.startDate = newDate
                tripStore.updateApplePhotosPullConfig(config)
                applePhotos.refreshPendingPullCount(tripStore: tripStore)
            }
        )
    }

    private var pullEndDateBinding: Binding<Date> {
        Binding(
            get: { tripStore.applePhotosPullConfig.endDate ?? Date() },
            set: { newDate in
                var config = tripStore.applePhotosPullConfig
                config.endDate = newDate
                tripStore.updateApplePhotosPullConfig(config)
                applePhotos.refreshPendingPullCount(tripStore: tripStore)
            }
        )
    }

    private var autoSyncBinding: Binding<Bool> {
        Binding(
            get: { tripStore.applePhotosPullConfig.autoSyncEnabled },
            set: { enabled in
                var config = tripStore.applePhotosPullConfig
                config.autoSyncEnabled = enabled
                tripStore.updateApplePhotosPullConfig(config)
                if enabled && config.isConfigured {
                    applePhotos.startPullFromApplePhotos(tripStore: tripStore, silent: true)
                }
            }
        )
    }

    private var uploadAlbumBinding: Binding<String> {
        Binding(
            get: { tripStore.effectiveApplePhotosAlbumName ?? "" },
            set: { tripStore.setApplePhotosAlbumName($0) }
        )
    }

    private var rawModeBinding: Binding<ApplePhotosRawMode> {
        Binding(
            get: { tripStore.applePhotosRawMode },
            set: { tripStore.setApplePhotosRawMode($0) }
        )
    }

    private var favoritesSyncBinding: Binding<Bool> {
        Binding(
            get: { tripStore.syncFavoritesWithApplePhotos },
            set: { tripStore.setSyncFavoritesWithApplePhotos($0) }
        )
    }
}
