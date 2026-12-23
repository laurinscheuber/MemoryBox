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

/// Reusable settings popover for configuring Apple Photos target album and RAW+JPEG handling.
struct ApplePhotosSettingsPopover: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    var showBulkUploadAction: Bool = true

    @State private var customAlbumName: String = ""

    private var unsyncedCount: Int {
        tripStore.unsyncedApplePhotosItems(from: tripStore.libraryItems).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Apple Fotos")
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
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Ziel-Album in Apple Fotos")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("Ziel-Album", selection: albumSelectionBinding) {
                    Text("Nur Mediathek (kein Album)").tag("")
                    if let defaultName = tripStore.targetFolderURL?.lastPathComponent,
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

            VStack(alignment: .leading, spacing: 6) {
                Text("Umgang mit RAW-Dateien (NEF / DNG)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Picker("RAW-Modus", selection: rawModeBinding) {
                    ForEach(ApplePhotosRawMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
            }

            Text("Hinweis zu Geteilten Alben: Apple erlaubt Drittanbieter-Apps keinen stillen Direkt-Upload in Geteilte Alben. Nutze nach dem Import einfach den Teilen-Button («Geteilte Alben») pro Tag oder im Import-Bericht.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if showBulkUploadAction && tripStore.targetFolderURL != nil {
                Divider()

                HStack(spacing: 8) {
                    Button {
                        applePhotos.startLibraryUpload(items: tripStore.libraryItems, tripStore: tripStore)
                    } label: {
                        Label(
                            unsyncedCount > 0
                                ? "\(unsyncedCount) neue Medien hochladen"
                                : "Alle Medien bereits in Fotos",
                            systemImage: unsyncedCount > 0 ? "icloud.and.arrow.up" : "checkmark.circle"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(unsyncedCount == 0 || applePhotos.isUploading)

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
        .padding(14)
        .frame(width: 340)
        .onAppear {
            applePhotos.refreshAuthorizationStatus()
        }
    }

    private var albumSelectionBinding: Binding<String> {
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
}
