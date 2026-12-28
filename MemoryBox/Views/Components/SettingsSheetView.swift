import AppKit
import SwiftUI

enum MemoryBoxSettingsTab: String, CaseIterable, Identifiable {
    case design
    case backupAndStorage
    case updates

    var id: String { rawValue }

    var label: String {
        switch self {
        case .design: return "Design & Titelbild"
        case .backupAndStorage: return "Backup & Speicher"
        case .updates: return "Updates & Info"
        }
    }

    var icon: String {
        switch self {
        case .design: return "paintpalette.fill"
        case .backupAndStorage: return "externaldrive.fill"
        case .updates: return "arrow.triangle.2.circlepath"
        }
    }
}

struct SettingsSheetView: View {
    let tripStore: TripStore
    @Bindable var themeManager: ThemeManager
    let backupService: BackupService
    @Bindable var updateService: UpdateService
    @Binding var selectedTab: MemoryBoxSettingsTab
    var isNativeSettingsWindow: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme

    @State private var cacheBytes: Int64 = 0
    @State private var cacheFileCount: Int = 0
    @State private var isClearingCache: Bool = false
    @State private var cacheClearedNotice: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Top Tab Bar
            HStack(spacing: 12) {
                Picker("Einstellungen", selection: $selectedTab) {
                    ForEach(MemoryBoxSettingsTab.allCases) { tab in
                        Label(tab.label, systemImage: tab.icon).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if !isNativeSettingsWindow {
                    Spacer(minLength: 8)

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(theme.cardBackground)

            Divider().overlay(theme.border)

            switch selectedTab {
            case .design:
                DesignStudioSheetView(tripStore: tripStore, themeManager: themeManager, embeddedInSettings: true)
            case .backupAndStorage:
                backupAndStorageTab
            case .updates:
                updatesAndInfoTab
            }
        }
        .frame(width: 680, height: 640)
        .background(theme.canvasBackground)
    }

    // MARK: - Tab 2: Backup & Speicher

    private var backupAndStorageTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Storage overview
                VStack(alignment: .leading, spacing: 10) {
                    Label("Speicherplatz", systemImage: "internaldrive")
                        .font(theme.sectionTitleFont(size: 15))

                    if let localStorage = StorageInfoService.info(for: tripStore.targetFolderURL) {
                        storageCard(
                            title: "Reiseordner · \(tripStore.targetFolderName)",
                            path: tripStore.targetFolderURL?.path ?? "",
                            info: localStorage,
                            icon: "folder.fill"
                        ) {
                            tripStore.revealTargetFolderInFinder()
                        }
                    } else {
                        Text("Kein aktiver Reiseordner gewählt.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let backupURL = tripStore.backupFolderURL,
                       let ssdStorage = StorageInfoService.info(for: backupURL)
                    {
                        storageCard(
                            title: "Backup-SSD · \(ssdStorage.volumeName)",
                            path: backupURL.path,
                            info: ssdStorage,
                            icon: "externaldrive.fill.badge.checkmark"
                        ) {
                            NSWorkspace.shared.open(backupURL)
                        }
                    }
                }

                // Backup-SSD Mirroring controls
                VStack(alignment: .leading, spacing: 12) {
                    Label("Backup-SSD Spiegelung", systemImage: "externaldrive.fill.badge.checkmark")
                        .font(theme.sectionTitleFont(size: 15))

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Spiegelt alle Fotos, Videos und deine trip-data.json verifiziert auf eine externe Festplatte oder SSD. Bereits vorhandene identische Dateien werden übersprungen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let backupURL = tripStore.backupFolderURL {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Zielordner")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Text(backupURL.path)
                                        .font(.caption)
                                        .lineLimit(2)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button("Ändern…") {
                                    tripStore.chooseBackupFolder()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }

                            if backupService.isBackingUp, let progress = backupService.progress {
                                VStack(alignment: .leading, spacing: 6) {
                                    ProgressView(value: progress.fractionCompleted)
                                    HStack {
                                        Text("\(progress.completedCount)/\(progress.totalCount) · \(progress.currentFilename)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Spacer()
                                        Button("Abbrechen", role: .cancel) {
                                            backupService.cancelBackup()
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                    }
                                }
                            } else {
                                Button {
                                    backupService.startBackup(tripStore: tripStore)
                                } label: {
                                    Label("Jetzt auf Backup-SSD spiegeln", systemImage: "arrow.triangle.2.circlepath")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(tripStore.targetFolderURL == nil)
                            }
                        } else {
                            Button {
                                tripStore.chooseBackupFolder()
                            } label: {
                                Label("Backup-Ordner auf externer SSD wählen…", systemImage: "externaldrive.badge.plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(tripStore.targetFolderURL == nil)
                        }
                    }
                    .padding(16)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }

                // Thumbnail Disk Cache visibility & 1-click clear
                VStack(alignment: .leading, spacing: 10) {
                    Label("Thumbnail-Cache", systemImage: "bolt.horizontal.circle.fill")
                        .font(theme.sectionTitleFont(size: 15))

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(MediaKind.formatFileSize(cacheBytes)) · \(cacheFileCount) zwischengespeicherte Vorschaubilder")
                                .font(.subheadline.weight(.medium).monospacedDigit())
                            Text("Beschleunigt das Scrollen grosser Reisen und 4K-Videos (automatisch auf 250 MB begrenzt).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            isClearingCache = true
                            cacheClearedNotice = false
                            Task {
                                await ThumbnailService.shared.clearDiskCache()
                                let updated = await ThumbnailService.shared.diskCacheStats()
                                cacheBytes = updated.bytes
                                cacheFileCount = updated.fileCount
                                isClearingCache = false
                                cacheClearedNotice = true
                            }
                        } label: {
                            if isClearingCache {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Cache leeren", systemImage: "trash")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isClearingCache || cacheFileCount == 0)
                    }
                    .padding(14)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                    if cacheClearedNotice {
                        Text("Thumbnail-Cache wurde geleert — Vorschaubilder werden beim nächsten Scrollen frisch erstellt.")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }
            }
            .padding(22)
        }
        .task {
            let stats = await ThumbnailService.shared.diskCacheStats()
            cacheBytes = stats.bytes
            cacheFileCount = stats.fileCount
        }
    }

    private func storageCard(
        title: String,
        path: String,
        info: VolumeStorageInfo,
        icon: String,
        onReveal: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .foregroundStyle(info.isLowSpace ? .orange : theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Im Finder") {
                    onReveal()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ProgressView(value: info.usedFraction)
                .tint(info.isLowSpace ? .orange : theme.accent)

            Text(info.summaryText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(info.isLowSpace ? .orange : .secondary)
        }
        .padding(14)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: - Tab 3: Updates & App Info

    private var updatesAndInfoTab: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [theme.accent, theme.secondaryAccent],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 56, height: 56)
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(theme.onAccent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("MemoryBox für macOS")
                        .font(theme.sectionTitleFont(size: 20))
                    Text("Installierte Version: v\(updateService.currentVersion) · Apple Silicon · 100 % lokal")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(16)
            .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

            VStack(alignment: .leading, spacing: 14) {
                Label("Software-Update", systemImage: "arrow.down.circle.fill")
                    .font(theme.sectionTitleFont(size: 15))

                switch updateService.state {
                case .checking:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Suche auf GitHub nach neuen Releases…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                case .updateAvailable(let release):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Neue Version verfügbar: \(release.tagName)")
                                .font(.headline)
                            Spacer()
                            if let size = release.assetSize {
                                Text(MediaKind.formatFileSize(size))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ScrollView {
                                Text(release.notes)
                                    .font(.caption)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 150)
                            .padding(10)
                            .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8))
                        }

                        HStack(spacing: 10) {
                            Button {
                                updateService.installUpdate(release)
                            } label: {
                                Label("Update \(release.tagName) jetzt installieren", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)

                            if let dmgURL = release.dmgDownloadURL {
                                Button("DMG laden") {
                                    NSWorkspace.shared.open(dmgURL)
                                }
                                .buttonStyle(.bordered)
                            }

                            Button("Auf GitHub") {
                                updateService.openReleaseInBrowser(release)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                case .downloading(let release):
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Lade MemoryBox \(release.tagName) herunter…")
                            .font(.subheadline)
                    }

                case .installing(let release):
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Installiere MemoryBox \(release.tagName) — startet gleich neu…")
                            .font(.subheadline)
                    }

                case .upToDate(let current):
                    Label("MemoryBox v\(current) ist auf dem neuesten Stand.", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)

                case .error(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)

                case .idle:
                    Text("Prüfe auf GitHub nach einer neueren Version von MemoryBox.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button {
                        updateService.checkForUpdates(silent: false)
                    } label: {
                        Label("Nach Updates suchen", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .disabled(updateService.state == .checking)

                    Button("Alle Releases auf GitHub") {
                        updateService.openReleaseInBrowser()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

            Spacer()
        }
        .padding(22)
        .onAppear {
            if case .idle = updateService.state {
                updateService.checkForUpdates(silent: false)
            }
        }
    }
}
