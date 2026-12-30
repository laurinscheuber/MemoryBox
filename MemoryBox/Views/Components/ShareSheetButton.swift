import AppKit
import SwiftUI

/// Presents macOS's native `NSSharingServicePicker` (AirDrop, Nachrichten, Mail, etc.)
/// anchored cleanly to a SwiftUI button.
/// Supports both local file URLs and cloud-streamed Apple Photos items (exporting temporary copies on demand).
struct ShareSheetButton<Label: View>: View {
    private let localURLsProvider: (() -> [URL])?
    private let mediaItemsProvider: (() -> [LibraryMediaItem])?
    let disabled: Bool
    @ViewBuilder let label: () -> Label

    @State private var anchorView: NSView?
    @State private var isPreparingShare: Bool = false

    init(
        items: @escaping () -> [URL],
        disabled: Bool = false,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.localURLsProvider = items
        self.mediaItemsProvider = nil
        self.disabled = disabled
        self.label = label
    }

    init(
        mediaItems: @escaping () -> [LibraryMediaItem],
        disabled: Bool = false,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.localURLsProvider = nil
        self.mediaItemsProvider = mediaItems
        self.disabled = disabled
        self.label = label
    }

    var body: some View {
        Button {
            presentPicker()
        } label: {
            if isPreparingShare {
                ProgressView()
                    .controlSize(.small)
            } else {
                label()
            }
        }
        .disabled(disabled || isPreparingShare)
        .background(
            ShareAnchorRepresentable(anchorView: $anchorView)
                .allowsHitTesting(false)
        )
    }

    private func presentPicker() {
        if let mediaItemsProvider {
            let items = mediaItemsProvider()
            guard !items.isEmpty else { return }
            let hasCloud = items.contains { $0.isCloudStreamed }
            if !hasCloud {
                showPicker(for: ApplePhotosService.shareableURLs(from: items.map(\.url)))
                return
            }
            isPreparingShare = true
            Task {
                var urls: [URL] = []
                for item in items {
                    if let assetID = item.applePhotosAssetID {
                        if let tempURL = try? await ThumbnailService.shared.exportTemporaryFileForPhotoKitAsset(
                            assetID: assetID,
                            fallbackFilename: item.filename
                        ) {
                            urls.append(tempURL)
                        }
                    } else {
                        urls.append(item.url)
                    }
                }
                isPreparingShare = false
                let shareable = ApplePhotosService.shareableURLs(from: urls)
                if !shareable.isEmpty {
                    showPicker(for: shareable)
                }
            }
            return
        }

        if let localURLsProvider {
            let resolvedURLs = ApplePhotosService.shareableURLs(from: localURLsProvider())
            guard !resolvedURLs.isEmpty else { return }
            showPicker(for: resolvedURLs)
        }
    }

    private func showPicker(for urls: [URL]) {
        guard !urls.isEmpty else { return }
        let targetView = anchorView ?? NSApp.keyWindow?.contentView
        guard let targetView else { return }
        let picker = NSSharingServicePicker(items: urls)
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
/// 1) Direct Cloud-Stream (0 MB local SSD) OR Local Offline Download
/// 2) Bidirectional Conversion (Local -> Existing/New Apple Photos Album & Free Space, or Stream -> Local Archive)
/// 3) Upload & Two-Way Favorites (♥) Sync
struct ApplePhotosSettingsPopover: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    var showBulkUploadAction: Bool = true
    var onOpenMediaPicker: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var customAlbumName: String = ""
    @State private var selectedHandoffSharedAlbumID: String = ""
    @State private var showingConvertToPhotosSheet: Bool = false
    @State private var showingConfirmDownloadLocalAlert: Bool = false

    private var unsyncedCount: Int {
        tripStore.unsyncedApplePhotosTotalCount
    }

    private var pullConfig: ApplePhotosPullConfig {
        tripStore.applePhotosPullConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerRow

                Divider()

                // SECTION 1: Apple Photos Source & Storage Mode (Direct Stream vs Local)
                pullFromPhotosSection

                Divider()

                // SECTION 2: Bidirectional Conversion (Local <-> Apple Photos)
                storageConversionSection

                if !applePhotos.sharedAlbumOptions.isEmpty && !tripStore.localLibraryItems.isEmpty {
                    Divider()

                    // SECTION 2B: 1-Click Shared Album Diff & Staging Handoff
                    sharedAlbumHandoffSection
                }

                Divider()

                // SECTION 3: MemoryBox -> Apple Photos (Upload)
                uploadToPhotosSection

                Divider()

                // SECTION 4: Two-Way Favorites Sync (♥)
                favoritesSyncSection
            }
            .padding(14)
        }
        .frame(width: 400)
        .frame(maxHeight: 650)
        .onAppear {
            applePhotos.refreshAuthorizationStatus()
            applePhotos.refreshPendingPullCount(tripStore: tripStore)
            initializeSharedAlbumHandoff()
        }
        .onChange(of: applePhotos.sharedAlbumOptions) { _, _ in
            if selectedHandoffSharedAlbumID.isEmpty {
                initializeSharedAlbumHandoff()
            }
        }
        .onChange(of: selectedHandoffSharedAlbumID) { _, newID in
            refreshSelectedSharedAlbumDiff(albumID: newID)
        }
        .sheet(isPresented: $showingConvertToPhotosSheet) {
            TripConvertToApplePhotosSheet(
                tripStore: tripStore,
                applePhotos: applePhotos
            )
        }
        .alert(
            "Reise vollständig lokal herunterladen?",
            isPresented: $showingConfirmDownloadLocalAlert
        ) {
            Button("Abbrechen", role: .cancel) {}
            Button("Lokal herunterladen") {
                applePhotos.convertApplePhotosStreamToLocal(tripStore: tripStore)
            }
        } message: {
            Text("\(tripStore.cloudLibraryItems.count) Medien werden in voller Auflösung aus Apple Fotos in deinen Ordner «\(tripStore.targetFolderName)» (YYYY-MM-DD/) geladen. Alle Notizen, Favoriten, Sterne und Titelbild bleiben erhalten.")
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
                    applePhotos.loadAllAlbums(force: true)
                    if tripStore.isDirectApplePhotosStreamMode {
                        applePhotos.refreshCloudStreamItems(tripStore: tripStore, force: true)
                    } else {
                        applePhotos.refreshPendingPullCount(tripStore: tripStore)
                    }
                    refreshSelectedSharedAlbumDiff(albumID: selectedHandoffSharedAlbumID)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Alben & Medien neu laden")
            }
        }
    }

    // MARK: - Section 1: Apple Photos Source & Storage Mode

    private var pullFromPhotosSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let onOpenMediaPicker, tripStore.targetFolderURL != nil {
                Button {
                    dismiss()
                    onOpenMediaPicker()
                } label: {
                    Label("Weitere Fotos nach Zeitraum / Album hinzufügen…", systemImage: "photo.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!applePhotos.isAuthorized)
            }

            Label("Apple-Fotos-Quelle für diese Reise", systemImage: "icloud.and.arrow.down")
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
                VStack(alignment: .leading, spacing: 4) {
                    Text("Speicher-Modus")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("Speicher-Modus", selection: storageModeBinding) {
                        ForEach(ApplePhotosStorageMode.allCases) { mode in
                            Text(mode.shortLabel).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                if pullConfig.storageMode == .streamDirect {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud.fill")
                            .foregroundStyle(.tint)
                        Text("Direkt-Stream aktiv: Fotos & Videos werden live aus Apple Fotos / iCloud angezeigt (~0 MB lokal). macOS gibt ungenutzten Cache automatisch wieder frei.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                    Button {
                        applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                    } label: {
                        Label(
                            "Apple-Fotos-Ansicht aktualisieren (\(tripStore.cloudLibraryItems.count))",
                            systemImage: "arrow.clockwise"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!pullConfig.isConfigured || !applePhotos.isAuthorized || applePhotos.isBusy)
                } else {
                    Toggle("Automatisch lokal herunterladen (live & beim Start)", isOn: autoSyncBinding)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Button {
                        applePhotos.startPullFromApplePhotos(tripStore: tripStore, silent: false)
                    } label: {
                        let count = applePhotos.pendingPullCount
                        Label(
                            count > 0
                                ? "\(count) neue aus Apple Fotos in Ordner laden"
                                : "Jetzt aus Apple Fotos herunterladen",
                            systemImage: "arrow.down.to.line"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!pullConfig.isConfigured || tripStore.targetFolderURL == nil || applePhotos.isBusy)

                    let lowResCount = tripStore.lowResolutionLocalPhotoCount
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
                }
            }
        }
    }

    // MARK: - Section 2: Bidirectional Conversion (Local <-> Apple Photos Stream)

    private var storageConversionSection: some View {
        let localCount = tripStore.localLibraryItems.count
        let cloudCount = tripStore.cloudLibraryItems.count
        let localSizeText = MediaKind.formatFileSize(tripStore.localStorageBytes)

        return VStack(alignment: .leading, spacing: 8) {
            Label("Speicherort umwandeln", systemImage: "arrow.left.arrow.right.circle")
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 8) {
                Label("\(localCount) lokal (\(localSizeText))", systemImage: "internaldrive")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Label("\(cloudCount) iCloud-Stream", systemImage: "icloud")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if localCount > 0 {
                Button {
                    showingConvertToPhotosSheet = true
                } label: {
                    Label("Lokal → Apple Fotos auslagern & Speicher freigeben…", systemImage: "icloud.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!applePhotos.isAuthorized || applePhotos.isBusy)
                .help("Sichert fehlende lokale Dateien in ein bestehendes oder neues Apple-Fotos-Album, verifiziert sie und gibt lokalen SSD-Speicher sicher über den Papierkorb frei.")
            }

            if cloudCount > 0 {
                Button {
                    showingConfirmDownloadLocalAlert = true
                } label: {
                    Label("Apple Fotos → Lokal als Offline-Archiv laden (\(cloudCount))", systemImage: "internaldrive.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(tripStore.targetFolderURL == nil || !applePhotos.isAuthorized || applePhotos.isBusy)
                .help("Lädt alle direkt gestreamten Medien in voller Auflösung in deinen lokalen Reiseordner herunter.")
            }

            if localCount == 0 && cloudCount == 0 {
                Text("Sobald Medien in dieser Reise liegen, kannst du sie hier jederzeit zwischen lokalem Ordner und Apple-Fotos-Stream umwandeln.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Section 2B: 1-Click Shared Album Handoff (Diff + Staging Album)

    private var selectedHandoffSharedAlbum: ApplePhotosAlbumOption? {
        if let match = applePhotos.sharedAlbumOptions.first(where: { $0.id == selectedHandoffSharedAlbumID }) {
            return match
        }
        return applePhotos.defaultSharedAlbumOption(for: tripStore)
    }

    private var sharedAlbumHandoffSection: some View {
        let targetAlbum = selectedHandoffSharedAlbum
        let summary = (applePhotos.sharedAlbumMissingSummary?.sharedAlbumID == targetAlbum?.id)
            ? applePhotos.sharedAlbumMissingSummary
            : nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Geteiltes Album abgleichen", systemImage: "person.2.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if applePhotos.isCheckingSharedAlbumDiff {
                    ProgressView()
                        .controlSize(.mini)
                } else if let targetAlbum {
                    Button {
                        applePhotos.refreshSharedAlbumDiff(
                            tripStore: tripStore,
                            sharedAlbumID: targetAlbum.id,
                            sharedAlbumTitle: targetAlbum.title
                        )
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Fehlende Medien erneut mit «\(targetAlbum.title)» vergleichen")
                }
            }

            if applePhotos.sharedAlbumOptions.count > 1 {
                Picker("Geteiltes Album", selection: $selectedHandoffSharedAlbumID) {
                    ForEach(applePhotos.sharedAlbumOptions) { album in
                        Label(album.title, systemImage: "person.2.fill").tag(album.id)
                    }
                }
                .labelsHidden()
            }

            if let targetAlbum {
                if let summary {
                    if summary.missingCount > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                            Text("\(summary.missingCount) von \(summary.totalShareableLocalCount) lokalen Medien fehlen noch in «\(targetAlbum.title)»")
                                .font(.caption.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Button {
                            dismiss()
                            applePhotos.stageMissingForSharedAlbum(
                                tripStore: tripStore,
                                sharedAlbumID: targetAlbum.id,
                                sharedAlbumTitle: targetAlbum.title,
                                openPhotosWhenDone: true
                            )
                        } label: {
                            Label(
                                "\(summary.missingCount) fehlende bereitstellen & Fotos öffnen",
                                systemImage: "tray.and.arrow.up.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(applePhotos.isBusy)

                        Text("Sammelt nur fehlende Medien (ohne Duplikate) im Album «\(summary.stagingAlbumName)». In Apple Fotos dort ⌘A drücken & aufs Geteilte Album ziehen — danach räumt MemoryBox es automatisch auf.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Alle \(summary.totalShareableLocalCount) lokalen Medien sind bereits in «\(targetAlbum.title)».")
                                .font(.caption.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if summary.cleanedFromStagingCount > 0 {
                            Text("\(summary.cleanedFromStagingCount) bereits geteilte Einträge wurden automatisch aus «\(summary.stagingAlbumName)» aufgeräumt.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text(applePhotos.isCheckingSharedAlbumDiff
                        ? "Vergleiche lokale Medien mit «\(targetAlbum.title)»…"
                        : "Prüft, welche lokalen Fotos & Videos noch nicht in «\(targetAlbum.title)» sind.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func initializeSharedAlbumHandoff() {
        if let preferred = applePhotos.defaultSharedAlbumOption(for: tripStore) {
            if selectedHandoffSharedAlbumID != preferred.id {
                selectedHandoffSharedAlbumID = preferred.id
            } else {
                refreshSelectedSharedAlbumDiff(albumID: preferred.id)
            }
        }
    }

    private func refreshSelectedSharedAlbumDiff(albumID: String) {
        guard !albumID.isEmpty,
              !tripStore.localLibraryItems.isEmpty,
              let album = applePhotos.sharedAlbumOptions.first(where: { $0.id == albumID })
        else { return }
        applePhotos.refreshSharedAlbumDiff(
            tripStore: tripStore,
            sharedAlbumID: album.id,
            sharedAlbumTitle: album.title
        )
    }

    // MARK: - Section 3: Upload TO Apple Photos

    private var uploadToPhotosSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Lokale Medien in Apple Fotos hochladen", systemImage: "icloud.and.arrow.up")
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

                Text("Apple erlaubt direkten Upload per API nur in eigene Alben (nicht in Geteilte Alben). Für Geteilte Alben nutze oben «Geteiltes Album abgleichen».")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                        applePhotos.startLibraryUpload(items: tripStore.localLibraryItems, tripStore: tripStore)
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

    // MARK: - Section 4: Two-Way Favorites Sync (♥)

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
                if config.isConfigured && config.storageMode == .streamDirect {
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                } else {
                    tripStore.setCloudStreamItems([])
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
            }
        )
    }

    private var storageModeBinding: Binding<ApplePhotosStorageMode> {
        Binding(
            get: { tripStore.applePhotosPullConfig.storageMode },
            set: { newStorageMode in
                var config = tripStore.applePhotosPullConfig
                config.storageMode = newStorageMode
                tripStore.updateApplePhotosPullConfig(config)
                if newStorageMode == .streamDirect {
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                } else {
                    tripStore.setCloudStreamItems([])
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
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
                if config.storageMode == .streamDirect {
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                } else {
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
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
                if config.storageMode == .streamDirect {
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                } else {
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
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
                if config.storageMode == .streamDirect {
                    applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                } else {
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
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
                if enabled && config.isConfigured && config.storageMode == .downloadLocal {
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

/// Interactive confirmation sheet to safely convert a Local Trip into an Apple Photos Direct-Stream Trip
/// (into either an existing Apple Photos album or a newly created album, optionally freeing local SSD space).
struct TripConvertToApplePhotosSheet: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService

    @Environment(\.dismiss) private var dismiss

    private enum DestinationMode: String, CaseIterable, Identifiable {
        case existingAlbum
        case newAlbum

        var id: String { rawValue }
        var label: String {
            switch self {
            case .existingAlbum: return "Bestehendes Album"
            case .newAlbum: return "Neues Album erstellen"
            }
        }
    }

    @State private var destinationMode: DestinationMode = .existingAlbum
    @State private var selectedAlbumID: String = ""
    @State private var newAlbumTitle: String = ""
    @State private var freeLocalSpaceAfterVerify: Bool = true

    private var localCount: Int {
        tripStore.localLibraryItems.count
    }

    private var localSizeText: String {
        MediaKind.formatFileSize(tripStore.localStorageBytes)
    }

    private var canStart: Bool {
        guard localCount > 0 else { return false }
        switch destinationMode {
        case .existingAlbum:
            return !selectedAlbumID.isEmpty
        case .newAlbum:
            return !newAlbumTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "icloud.and.arrow.up.fill")
                    .font(.title)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nach Apple Fotos auslagern")
                        .font(.title3.weight(.semibold))
                    Text("«\(tripStore.targetFolderName)» · \(localCount) lokale Dateien (\(localSizeText))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Ziel in Apple Fotos")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("Zielmodus", selection: $destinationMode) {
                    ForEach(DestinationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if destinationMode == .existingAlbum {
                    Picker("Apple-Fotos-Album", selection: $selectedAlbumID) {
                        Text("Album wählen…").tag("")
                        if !applePhotos.regularAlbumOptions.isEmpty {
                            Section("Eigene Alben (empfohlen für Upload + Stream)") {
                                ForEach(applePhotos.regularAlbumOptions) { album in
                                    Text(album.title).tag(album.id)
                                }
                            }
                        }
                        if !applePhotos.sharedAlbumOptions.isEmpty {
                            Section("Geteilte Alben (nur bereits enthaltene Medien)") {
                                ForEach(applePhotos.sharedAlbumOptions) { album in
                                    Label(album.title, systemImage: "person.2.fill").tag(album.id)
                                }
                            }
                        }
                    }
                    .labelsHidden()

                    if applePhotos.sharedAlbumOptions.contains(where: { $0.id == selectedAlbumID }) {
                        Text("Hinweis: In Geteilte Alben kann macOS keine neuen Dateien per API hochladen. Bereits im Album vorhandene Dateien werden verifiziert und freigegeben; rein lokale Kamera-Dateien bleiben sicher erhalten.")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    TextField("Name des neuen Apple-Fotos-Albums", text: $newAlbumTitle)
                        .textFieldStyle(.roundedBorder)
                    Text("Erstellt ein neues Album in deiner persönlichen Apple-Fotos-Mediathek und fügt alle Fotos & Videos dieser Reise ohne Duplikate hinzu.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            Toggle(isOn: $freeLocalSpaceAfterVerify) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lokale Kopien nach Verifizierung freigeben (~\(localSizeText) sparen)")
                        .font(.subheadline.weight(.medium))
                    Text("Verschiebt nur sicher in Apple Fotos bestätigte Dateien in den macOS-Papierkorb. Alle Favoriten, Sterne, Notizen, Tage & Titelbild werden automatisch übernommen.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)

            Divider()

            HStack {
                Spacer()
                Button("Abbrechen") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button("Jetzt auslagern & streamen") {
                    startConversion()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            applePhotos.loadAllAlbums()
            newAlbumTitle = tripStore.targetFolderName
            if let existingID = tripStore.applePhotosPullConfig.sourceAlbumIdentifier, !existingID.isEmpty {
                selectedAlbumID = existingID
                destinationMode = .existingAlbum
            } else if let firstRegular = applePhotos.regularAlbumOptions.first(where: {
                $0.title.caseInsensitiveCompare(tripStore.targetFolderName) == .orderedSame
            }) {
                selectedAlbumID = firstRegular.id
                destinationMode = .existingAlbum
            } else {
                destinationMode = .newAlbum
            }
        }
    }

    private func startConversion() {
        let target: LocalToPhotosTarget
        switch destinationMode {
        case .existingAlbum:
            if let shared = applePhotos.sharedAlbumOptions.first(where: { $0.id == selectedAlbumID }) {
                target = .existingAlbum(id: shared.id, title: shared.title, isShared: true)
            } else if let regular = applePhotos.regularAlbumOptions.first(where: { $0.id == selectedAlbumID }) {
                target = .existingAlbum(id: regular.id, title: regular.title, isShared: false)
            } else {
                return
            }
        case .newAlbum:
            target = .newAlbum(title: newAlbumTitle)
        }

        dismiss()
        applePhotos.convertLocalTripToApplePhotosStream(
            tripStore: tripStore,
            target: target,
            freeLocalSpaceAfterVerify: freeLocalSpaceAfterVerify
        )
    }
}
