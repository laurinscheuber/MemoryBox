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

    @Environment(\.memoryBoxTheme) private var theme

    @State private var fullImage: NSImage?
    @State private var isLoadingPhoto: Bool = false
    @State private var showingTrimmer: Bool = false
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 0
    @State private var isExportingTrim: Bool = false
    @State private var trimStatusMessage: String?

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

            if item.mediaKind == .photo {
                let isCurrentCover = tripStore.effectiveCoverImageURL?.standardizedFileURL == item.url.standardizedFileURL
                Button {
                    tripStore.setTripCoverItem(item)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCurrentCover ? "checkmark.circle.fill" : "photo.artframe")
                        Text(isCurrentCover ? "Titelbild" : "Als Titelbild")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isCurrentCover ? theme.onAccent : .white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(isCurrentCover ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Als Reise-Titelbild festlegen & Farbwelt automatisch daraus ableiten")
            }

            if item.mediaKind == .video, let duration = item.exif.duration, duration > 1.0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showingTrimmer.toggle()
                        if showingTrimmer {
                            trimStart = 0
                            trimEnd = duration
                            trimStatusMessage = nil
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "scissors")
                        Text("Kürzen")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(showingTrimmer ? Color.accentColor : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Video verlustfrei als gekürzte Kopie speichern")
            }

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
            VStack(spacing: 0) {
                VideoPlayerView(url: item.url)
                    .padding(.horizontal, 62)
                    .padding(.top, 16)
                    .padding(.bottom, showingTrimmer ? 8 : 16)

                if showingTrimmer, let totalDuration = item.exif.duration, totalDuration > 1.0 {
                    videoTrimBar(totalDuration: totalDuration)
                }
            }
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
                        .font(theme.sectionTitleFont(size: 14))

                    TextField("Persönliche Notiz hinzufügen…", text: itemNoteBinding, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .lineLimit(3...8)
                        .padding(10)
                        .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(theme.border, lineWidth: 1)
                        )
                }

                Divider()
                    .overlay(theme.border)

                VStack(alignment: .leading, spacing: 10) {
                    Label("EXIF- & Datei-Details", systemImage: "info.circle")
                        .font(theme.sectionTitleFont(size: 14))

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
        .background(theme.cardBackground)
        .overlay(alignment: .leading) {
            Divider().overlay(theme.border)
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

    private func videoTrimBar(totalDuration: Double) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Start: \(MediaKind.formatDuration(trimStart))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 78, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { trimStart },
                            set: { trimStart = min($0, max(0, trimEnd - 0.5)) }
                        ),
                        in: 0...totalDuration
                    )
                }

                HStack(spacing: 6) {
                    Text("Ende: \(MediaKind.formatDuration(trimEnd))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 78, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { trimEnd },
                            set: { trimEnd = max($0, min(totalDuration, trimStart + 0.5)) }
                        ),
                        in: 0...totalDuration
                    )
                }

                Text("Clip: \(MediaKind.formatDuration(max(0, trimEnd - trimStart)))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 74)

                Button {
                    exportTrimmedClip()
                } label: {
                    if isExportingTrim {
                        ProgressView()
                            .controlSize(.small)
                            .colorScheme(.dark)
                    } else {
                        Label("Kopie speichern", systemImage: "checkmark.circle.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isExportingTrim || trimEnd <= trimStart + 0.3)
            }

            if let trimStatusMessage {
                Text(trimStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.black.opacity(0.65))
    }

    private func exportTrimmedClip() {
        isExportingTrim = true
        trimStatusMessage = nil
        let start = trimStart
        let end = trimEnd
        let sourceURL = item.url
        let date = item.captureDate

        Task {
            do {
                let outputURL = try await VideoTrimService.exportTrimmedCopy(
                    sourceURL: sourceURL,
                    startSeconds: start,
                    endSeconds: end,
                    captureDate: date
                )
                isExportingTrim = false
                trimStatusMessage = "Gekürzte Kopie gespeichert: \(outputURL.lastPathComponent)"
                tripStore.scanLibrary()
            } catch {
                isExportingTrim = false
                trimStatusMessage = error.localizedDescription
            }
        }
    }

    private func loadMedia() async {
        fullImage = nil
        isLoadingPhoto = false
        showingTrimmer = false
        trimStatusMessage = nil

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
