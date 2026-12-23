import AppKit
import SwiftUI

struct LibraryLightboxView: View {
    let item: LibraryMediaItem
    let index: Int
    let totalCount: Int
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    @State private var fullImage: NSImage?
    @State private var isLoadingPhoto: Bool = false

    private var isFavorite: Bool {
        tripStore.isFavorite(relativePath: item.relativePath)
    }

    private var itemNoteBinding: Binding<String> {
        Binding(
            get: { tripStore.itemMetadata(for: item.relativePath).note },
            set: { tripStore.updateItemNote($0, for: item.relativePath) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            HStack(spacing: 0) {
                ZStack {
                    mediaStage

                    HStack {
                        navArrowButton(systemImage: "chevron.left", disabled: index <= 0, action: onPrevious)
                        Spacer()
                        navArrowButton(systemImage: "chevron.right", disabled: index >= totalCount - 1, action: onNext)
                    }
                    .padding(.horizontal, 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                inspectorPanel
            }
        }
        .background(Color.black.opacity(0.94))
        .task(id: item.id) {
            await loadMedia()
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(item.filename)
                        .font(.headline)
                        .foregroundStyle(.white)
                    if let rawBadge = MediaKind.rawFormatBadge(filename: item.filename) {
                        Text(rawBadge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                    }
                }

                HStack(spacing: 8) {
                    Text("\(index + 1) / \(totalCount)")
                        .monospacedDigit()
                    Text("·")
                    Text(DateFormatters.swissDateTime(from: item.captureDate))
                    let location = tripStore.dayMetadata(for: item.dayKey).location
                    if !location.isEmpty {
                        Text("·")
                        Label(location, systemImage: "mappin.and.ellipse")
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))
            }

            Spacer()

            Button {
                tripStore.toggleFavorite(for: item.relativePath)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .foregroundStyle(isFavorite ? .yellow : .white)
                    Text(isFavorite ? "Favorit" : "Favorisieren")
                        .foregroundStyle(.white)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Favorit umschalten (F)")

            let syncedToPhotos = tripStore.isSyncedToApplePhotos(relativePath: item.relativePath)
            Button {
                applePhotos.startLibraryUpload(items: [item], tripStore: tripStore)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: syncedToPhotos ? "checkmark.icloud.fill" : "icloud.and.arrow.up")
                        .foregroundStyle(syncedToPhotos ? .green : .white)
                    Text(syncedToPhotos ? "In Fotos" : "In Fotos")
                        .foregroundStyle(.white)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(syncedToPhotos || applePhotos.isUploading)
            .help(syncedToPhotos ? "Bereits in Apple Fotos importiert" : "In Apple Fotos importieren")

            ShareSheetButton(items: { [item.url] }) {
                Image(systemName: "square.and.arrow.up")
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Teilen (z. B. «Geteilte Alben»)")

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "folder")
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Im Finder anzeigen")

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Schliessen (Esc / Leertaste)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.black.opacity(0.5))
    }

    // MARK: - Media Stage

    @ViewBuilder
    private var mediaStage: some View {
        if item.mediaKind == .video {
            VideoPlayerView(url: item.url)
                .padding(.horizontal, 62)
                .padding(.vertical, 16)
        } else {
            if let fullImage {
                ZoomableImageView(image: fullImage, resetID: item.id)
                    .padding(.horizontal, 52)
                    .padding(.vertical, 10)
            } else if isLoadingPhoto {
                ProgressView()
                    .controlSize(.large)
                    .colorScheme(.dark)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Vorschau nicht verfügbar")
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
    }

    // MARK: - Right Inspector Panel (Note + EXIF Details)

    private var inspectorPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Notiz zu dieser Aufnahme", systemImage: "note.text")
                        .font(.subheadline.weight(.semibold))

                    TextField("Persönliche Notiz hinzufügen…", text: itemNoteBinding, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .lineLimit(3...8)
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        )
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    Label("EXIF- & Datei-Details", systemImage: "info.circle")
                        .font(.subheadline.weight(.semibold))

                    exifRow("Aufnahmedatum", DateFormatters.swissDateTime(from: item.captureDate))
                    if let camera = item.exif.displayCameraName {
                        exifRow("Kamera", camera)
                    }
                    if let lens = item.exif.lensModel {
                        exifRow("Objektiv", lens)
                    }
                    if let exposure = item.exif.exposureSummary {
                        exifRow("Belichtung", exposure)
                    }
                    if let resolution = item.exif.resolutionText {
                        exifRow("Auflösung", resolution)
                    }
                    if let duration = item.exif.duration, item.mediaKind == .video {
                        exifRow("Dauer", MediaKind.formatDuration(duration))
                    }
                    exifRow("Dateigrösse", MediaKind.formatFileSize(item.fileSize))
                    if let gps = item.exif.gpsSummary {
                        exifRow("GPS", gps)
                    }
                    exifRow(
                        "Apple Fotos",
                        tripStore.isSyncedToApplePhotos(relativePath: item.relativePath)
                            ? "Importiert"
                            : "Noch nicht importiert"
                    )
                    exifRow("Pfad", item.relativePath)
                }
            }
            .padding(16)
        }
        .frame(width: 300)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) {
            Divider()
        }
    }

    private func exifRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private func navArrowButton(systemImage: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white.opacity(disabled ? 0.25 : 0.9))
                .frame(width: 42, height: 42)
                .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func loadMedia() async {
        fullImage = nil
        isLoadingPhoto = false

        guard item.mediaKind == .photo else { return }
        fullImage = await ThumbnailService.shared.loadThumbnail(for: item.url, kind: .photo)
        isLoadingPhoto = true
        let highRes = await ThumbnailService.shared.loadFullPhoto(for: item.url)
        guard !Task.isCancelled else { return }
        isLoadingPhoto = false
        if let highRes {
            fullImage = highRes
        }
    }
}
