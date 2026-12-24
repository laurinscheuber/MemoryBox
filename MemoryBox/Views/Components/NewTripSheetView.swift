import AppKit
import SwiftUI

struct NewTripSheetView: View {
    let tripStore: TripStore
    @Environment(\.dismiss) private var dismiss

    @State private var tripName: String = ""
    @State private var parentFolderURL: URL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "suitcase.rolling.fill")
                    .font(.title)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Neue Ferien-Ablage")
                        .font(.title3.weight(.semibold))
                    Text("Lege einen eigenen Reiseordner an oder füge einen bestehenden hinzu.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Name der Reise")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("z. B. Südafrika 2026, Japan 2027…", text: $tripName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Speicherort (Überordner)")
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
                .disabled(tripName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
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
        do {
            try tripStore.createNewTrip(name: tripName, in: parentFolderURL)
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
