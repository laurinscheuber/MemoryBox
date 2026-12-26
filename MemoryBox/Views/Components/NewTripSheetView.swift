import AppKit
import SwiftUI

struct NewTripSheetView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    @Environment(\.dismiss) private var dismiss

    private enum InitialTripSource: String, CaseIterable, Identifiable {
        case localFolder
        case applePhotosStream

        var id: String { rawValue }
        var label: String {
            switch self {
            case .localFolder: return "Lokal im Ordner"
            case .applePhotosStream: return "Direkt aus Apple Fotos (spart Speicher)"
            }
        }
    }

    @State private var sourceMode: InitialTripSource = .localFolder
    @State private var tripName: String = ""
    @State private var parentFolderURL: URL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser
    @State private var selectedAlbumID: String = ""
    @State private var useDateRange: Bool = false
    @State private var startDate: Date = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
    @State private var endDate: Date = Date()
    @State private var errorMessage: String?

    private var canCreate: Bool {
        guard !tripName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if sourceMode == .applePhotosStream && !useDateRange {
            return !selectedAlbumID.isEmpty
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: sourceMode == .applePhotosStream ? "icloud.fill" : "suitcase.rolling.fill")
                    .font(.title)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Neue Ferien-Ablage")
                        .font(.title3.weight(.semibold))
                    Text("Wähle zwischen lokalem Kamera-Ordner oder speichersparendem Apple-Fotos-Direktstream.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Medienquelle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Medienquelle", selection: $sourceMode) {
                    ForEach(InitialTripSource.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if sourceMode == .applePhotosStream {
                VStack(alignment: .leading, spacing: 8) {
                    if !applePhotos.isAuthorized {
                        HStack {
                            Text("Apple-Fotos-Zugriff erforderlich")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Erlauben") {
                                Task { _ = await applePhotos.requestAccessIfNeeded() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    } else {
                        Picker("Auswahlart", selection: $useDateRange) {
                            Text("Album / Geteiltes Album").tag(false)
                            Text("Datumsbereich (Mediathek)").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        if !useDateRange {
                            Picker("Apple-Fotos-Album", selection: $selectedAlbumID) {
                                Text("Album wählen…").tag("")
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
                            .onChange(of: selectedAlbumID) { _, newID in
                                guard tripName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                                if let match = (applePhotos.sharedAlbumOptions + applePhotos.regularAlbumOptions).first(where: { $0.id == newID }) {
                                    tripName = match.title
                                }
                            }
                        } else {
                            HStack(spacing: 12) {
                                DatePicker("Von", selection: $startDate, displayedComponents: .date)
                                DatePicker("Bis", selection: $endDate, displayedComponents: .date)
                            }
                            .font(.caption)
                        }
                    }

                    Text("Fotos & Videos bleiben in Apple Fotos / iCloud (~0 MB lokal). Im Reiseordner wird nur die winzige trip-data.json für Orte, Notizen & Sterne gespeichert.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Name der Reise")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("z. B. Ägypten Tauchferien, Südafrika 2026…", text: $tripName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(sourceMode == .applePhotosStream ? "Ordner für Reisetagebuch-Metadaten (trip-data.json)" : "Speicherort (Überordner)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(parentFolderURL.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )

                    Button("Ändern…") {
                        pickParentFolder()
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Divider()

            HStack {
                Button("Bestehenden Ordner öffnen…") {
                    dismiss()
                    tripStore.chooseTargetFolder()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Abbrechen") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button("Ablage erstellen") {
                    createTrip()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canCreate)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear {
            applePhotos.refreshAuthorizationStatus()
            if applePhotos.isAuthorized {
                applePhotos.loadAllAlbums()
            }
        }
    }

    private func pickParentFolder() {
        let panel = NSOpenPanel()
        panel.title = "Speicherort für neue Reise-Ablage wählen"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = parentFolderURL
        if panel.runModal() == .OK, let url = panel.url {
            parentFolderURL = url
        }
    }

    private func createTrip() {
        var initialConfig: ApplePhotosPullConfig?
        if sourceMode == .applePhotosStream {
            if useDateRange {
                initialConfig = ApplePhotosPullConfig(
                    mode: .dateRange,
                    storageMode: .streamDirect,
                    startDate: startDate,
                    endDate: endDate,
                    autoSyncEnabled: true
                )
            } else if let shared = applePhotos.sharedAlbumOptions.first(where: { $0.id == selectedAlbumID }) {
                initialConfig = ApplePhotosPullConfig(
                    mode: .album,
                    storageMode: .streamDirect,
                    sourceAlbumIdentifier: shared.id,
                    sourceAlbumTitle: shared.title,
                    sourceAlbumIsShared: true,
                    autoSyncEnabled: true
                )
            } else if let regular = applePhotos.regularAlbumOptions.first(where: { $0.id == selectedAlbumID }) {
                initialConfig = ApplePhotosPullConfig(
                    mode: .album,
                    storageMode: .streamDirect,
                    sourceAlbumIdentifier: regular.id,
                    sourceAlbumTitle: regular.title,
                    sourceAlbumIsShared: false,
                    autoSyncEnabled: true
                )
            }
        }

        do {
            try tripStore.createNewTrip(name: tripName, in: parentFolderURL, initialPullConfig: initialConfig)
            if initialConfig != nil {
                applePhotos.attachTripStore(tripStore)
            }
            dismiss()
        } catch {
            errorMessage = "Ordner konnte nicht erstellt werden: \(error.localizedDescription)"
        }
    }
}

struct BackupPopoverView: View {
    let tripStore: TripStore
    let backupService: BackupService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "externaldrive.fill.badge.checkmark")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Backup-SSD Spiegelung")
                        .font(.headline)
                    Text("Sichert alle Medien + trip-data.json verifiziert auf eine zweite Festplatte.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            if let backupURL = tripStore.backupFolderURL {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Gewählter Backup-Ordner")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(backupURL.path)
                        .font(.caption)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if let ssdInfo = StorageInfoService.info(for: backupURL) {
                        HStack(spacing: 6) {
                            Image(systemName: "externaldrive.fill")
                                .font(.caption2)
                                .foregroundStyle(ssdInfo.isLowSpace ? .orange : .secondary)
                            Text("SSD: \(ssdInfo.summaryText)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ssdInfo.isLowSpace ? .orange : .secondary)
                        }
                    }
                }

                if backupService.isBackingUp, let progress = backupService.progress {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress.fractionCompleted)
                        HStack {
                            Text("\(progress.completedCount)/\(progress.totalCount) · \(progress.currentFilename)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("Abbrechen") {
                                backupService.cancelBackup()
                            }
                            .controlSize(.mini)
                        }
                    }
                } else {
                    HStack(spacing: 8) {
                        Button {
                            backupService.startBackup(tripStore: tripStore)
                        } label: {
                            Label("Jetzt auf Backup-SSD spiegeln", systemImage: "arrow.triangle.2.circlepath")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(tripStore.targetFolderURL == nil)

                        Button("Ändern") {
                            tripStore.chooseBackupFolder()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } else {
                Text("Noch kein Backup-Ordner für «\(tripStore.targetFolderName)» gewählt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    tripStore.chooseBackupFolder()
                } label: {
                    Label("Backup-Ordner auf SSD wählen…", systemImage: "externaldrive.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}
