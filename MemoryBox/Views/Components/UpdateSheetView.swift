import SwiftUI

struct UpdateSheetView: View {
    let updateService: UpdateService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Software-Update")
                        .font(.title3.weight(.semibold))
                    Text("Installierte Version: v\(updateService.currentVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Divider()

            stateContent

            Divider()

            footerButtons
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder
    private var stateContent: some View {
        switch updateService.state {
        case .idle, .checking:
            HStack(spacing: 12) {
                ProgressView()
                Text("Suche auf GitHub nach einer neueren Version…")
                    .font(.subheadline)
            }
            .padding(.vertical, 12)

        case .upToDate(let current):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MemoryBox ist aktuell")
                        .font(.headline)
                    Text("Du nutzt bereits die neuste Version v\(current).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 8)

        case .updateAvailable(let release):
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Neue Version verfügbar: \(release.title)")
                        .font(.headline)
                    Spacer()
                    if let size = release.assetSize {
                        Text(MediaKind.formatFileSize(size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !release.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ScrollView {
                        Text(release.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 150)
                    .padding(10)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                }

                Text("Beim Update bleiben dein gewählter Reiseordner sowie alle Metadaten in trip-data.json vollständig erhalten.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

        case .downloading(let release):
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lade \(release.title) herunter…")
                        .font(.subheadline.weight(.medium))
                    Text("Bitte MemoryBox geöffnet lassen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 12)

        case .installing(let release):
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Installiere \(release.title)…")
                        .font(.subheadline.weight(.medium))
                    Text("MemoryBox wird gleich automatisch neu gestartet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 12)

        case .error(let message):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        HStack {
            switch updateService.state {
            case .updateAvailable(let release):
                Button("Auf GitHub öffnen") {
                    updateService.openReleaseInBrowser(release)
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Später") {
                    dismiss()
                }
                .buttonStyle(.bordered)

                Button {
                    updateService.installUpdate(release)
                } label: {
                    Label("Jetzt aktualisieren", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)

            case .downloading, .installing:
                Spacer()
                Button("Schliessen") {
                    dismiss()
                }
                .disabled(true)

            case .error:
                Button("Auf GitHub öffnen") {
                    updateService.openReleaseInBrowser()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Erneut prüfen") {
                    updateService.checkForUpdates(silent: false)
                }
                .buttonStyle(.bordered)

                Button("Schliessen") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)

            default:
                Button("Auf GitHub öffnen") {
                    updateService.openReleaseInBrowser()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("Erneut prüfen") {
                    updateService.checkForUpdates(silent: false)
                }
                .buttonStyle(.bordered)
                .disabled(updateService.state == .checking)

                Button("Schliessen") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}
