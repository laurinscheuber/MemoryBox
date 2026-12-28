import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum ExportFormatTab: String, CaseIterable, Identifiable {
    case pdfBook
    case htmlGallery
    case highlightReel

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pdfBook: return "PDF-Reisebuch"
        case .htmlGallery: return "Offline-Web-Galerie"
        case .highlightReel: return "Highlight-Reel (MP4)"
        }
    }

    var icon: String {
        switch self {
        case .pdfBook: return "book.closed.fill"
        case .htmlGallery: return "globe"
        case .highlightReel: return "film.fill"
        }
    }
}

struct TripExportSheetView: View {
    let tripStore: TripStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme

    @State private var selectedTab: ExportFormatTab = .pdfBook
    @State private var filter: TripExportFilter = .favoritesOnly
    @State private var reelAspect: HighlightReelAspect = .landscape16x9
    @State private var secondsPerPhoto: Double = 2.8

    @State private var isExporting: Bool = false
    @State private var progressValue: Double = 0
    @State private var progressLabel: String = ""
    @State private var exportedURL: URL?
    @State private var errorMessage: String?
    @State private var exportTask: Task<Void, Never>?

    private var matchingDays: [TripExportDayPayload] {
        let allDays = tripStore.chronologicalDayGroups
        var payloads: [TripExportDayPayload] = []

        for (index, day) in allDays.enumerated() {
            let photos: [(LibraryMediaItem, String, PhotoEditState)] = day.items.compactMap { item in
                guard item.mediaKind == .photo else { return nil }
                switch filter {
                case .favoritesOnly:
                    guard tripStore.isFavorite(relativePath: item.relativePath) else { return nil }
                case .fourStarsPlus:
                    guard tripStore.rating(for: item.relativePath) >= 4 else { return nil }
                case .allPhotos:
                    break
                }
                let meta = tripStore.itemMetadata(for: item.relativePath)
                return (item, meta.note, meta.editState ?? PhotoEditState())
            }
            guard !photos.isEmpty else { continue }
            let dayMeta = tripStore.dayMetadata(for: day.dayKey)
            payloads.append(
                TripExportDayPayload(
                    dayNumber: index + 1,
                    dayKey: day.dayKey,
                    formattedDate: day.formattedDate,
                    location: dayMeta.location,
                    title: dayMeta.title,
                    note: dayMeta.note,
                    photos: photos
                )
            )
        }
        return payloads
    }

    private var matchingPhotoCount: Int {
        matchingDays.reduce(0) { $0 + $1.photos.count }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(theme.border)

            VStack(alignment: .leading, spacing: 18) {
                Picker("Export-Format", selection: $selectedTab) {
                    ForEach(ExportFormatTab.allCases) { tab in
                        Label(tab.label, systemImage: tab.icon).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(isExporting)

                formatDescriptionCard

                VStack(alignment: .leading, spacing: 8) {
                    Text("Auswahl der Fotos")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Picker("Foto-Auswahl", selection: $filter) {
                        ForEach(TripExportFilter.allCases) { opt in
                            Text(opt.label).tag(opt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(isExporting)

                    HStack(spacing: 8) {
                        Image(systemName: matchingPhotoCount > 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(matchingPhotoCount > 0 ? theme.accent : .orange)
                        Text(
                            matchingPhotoCount > 0
                                ? "\(matchingPhotoCount) Fotos aus \(matchingDays.count) \(matchingDays.count == 1 ? "Tag" : "Tagen") bereit (inkl. Quick-Edit-Anpassungen & «\(theme.style.displayName)»-Design)."
                                : "Keine Fotos für diesen Filter gefunden — wechsle auf «Alle Fotos» oder markiere Favoriten."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if selectedTab == .highlightReel {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Text("Video-Format:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Picker("Seitenverhältnis", selection: $reelAspect) {
                                ForEach(HighlightReelAspect.allCases) { aspect in
                                    Text(aspect.label).tag(aspect)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                            .disabled(isExporting)
                        }

                        HStack(spacing: 12) {
                            Text("Dauer pro Foto:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Slider(value: $secondsPerPhoto, in: 1.8...4.5, step: 0.2)
                                .frame(maxWidth: 200)
                                .disabled(isExporting)
                            Text(String(format: "%.1f Sek. (~%d Sek. gesamt)", secondsPerPhoto, Int(Double(matchingPhotoCount) * secondsPerPhoto + 2.4)))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }

                if isExporting {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progressValue)
                            .progressViewStyle(.linear)
                        HStack {
                            Text(progressLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Abbrechen", role: .cancel) {
                                exportTask?.cancel()
                                isExporting = false
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                    .padding(12)
                    .background(theme.subtleAccentFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let exportedURL {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.title3)
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Export erfolgreich abgeschlossen!")
                                .font(.subheadline.weight(.semibold))
                            Text(exportedURL.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Öffnen") {
                            NSWorkspace.shared.open(exportedURL)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("Im Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(12)
                    .background(Color.green.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Spacer(minLength: 0)
            }
            .padding(22)

            Divider().overlay(theme.border)

            HStack {
                Button("Schliessen") {
                    exportTask?.cancel()
                    dismiss()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    startExport()
                } label: {
                    Label(exportActionLabel, systemImage: selectedTab.icon)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExporting || matchingPhotoCount == 0 || tripStore.targetFolderURL == nil)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(theme.cardBackground)
        }
        .frame(width: 620, height: 520)
        .background(theme.canvasBackground)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.accent)
                    .frame(width: 38, height: 38)
                Image(systemName: "square.and.arrow.up.on.square.fill")
                    .font(.title3)
                    .foregroundStyle(theme.onAccent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Reise exportieren — \(tripStore.targetFolderName)")
                    .font(theme.sectionTitleFont(size: 17))
                Text("Erstelle ein druckfertiges PDF-Reisebuch, eine Offline-Web-Galerie oder ein 1080p-Highlight-Video.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .background(theme.cardBackground)
    }

    private var formatDescriptionCard: some View {
        HStack(spacing: 12) {
            Image(systemName: selectedTab.icon)
                .font(.title2)
                .foregroundStyle(theme.accent)
                .frame(width: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(selectedTab.label)
                    .font(theme.sectionTitleFont(size: 14))
                Text(descriptionForTab)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    private var descriptionForTab: String {
        switch selectedTab {
        case .pdfBook:
            return "Gestaltet ein A4-Querformat-Fotobuch mit Deckblatt, Tages-Kapiteln, Orten, Notizen und deinen Fotos exakt in deinem gewählten Design-Stil («\(theme.style.displayName)»)."
        case .htmlGallery:
            return "Erstellt einen eigenständigen Ordner (index.html + optimierte Fotos) ohne Cloud oder Internet — perfekt zum Verschicken per AirDrop, USB oder Web-Hosting."
        case .highlightReel:
            return "Rendert ein flüssiges 1080p-MP4-Video (30 fps) mit Titel-Sequenz, sanftem Ken-Burns-Zoom, Überblendungen und Orts-Einblendungen."
        }
    }

    private var exportActionLabel: String {
        switch selectedTab {
        case .pdfBook: return "PDF-Reisebuch speichern…"
        case .htmlGallery: return "Web-Galerie exportieren…"
        case .highlightReel: return "Highlight-Reel rendern…"
        }
    }

    private func startExport() {
        exportedURL = nil
        errorMessage = nil

        let sanitized = tripStore.targetFolderName.replacingOccurrences(of: "/", with: "-")
        let snapshot = TripExportSnapshot(
            tripName: tripStore.targetFolderName,
            dateRangeText: tripStore.tripDateRangeText ?? "",
            coverImageURL: tripStore.effectiveCoverImageURL,
            coverApplePhotosAssetID: tripStore.effectiveCoverApplePhotosAssetID,
            theme: theme,
            days: matchingDays,
            totalMappedStops: tripStore.mapDayStops.count,
            gpxDistanceKm: tripStore.gpxTracks.reduce(0) { $0 + $1.distanceMeters } / 1000.0
        )

        switch selectedTab {
        case .pdfBook:
            let panel = NSSavePanel()
            panel.title = "PDF-Reisebuch speichern"
            panel.nameFieldStringValue = "\(sanitized)-Reisebuch.pdf"
            panel.allowedContentTypes = [.pdf]
            guard panel.runModal() == .OK, let destURL = panel.url else { return }

            runAsyncExport { onProgress in
                try await TripExportService.exportPDFBook(snapshot: snapshot, to: destURL, onProgress: onProgress)
            }

        case .htmlGallery:
            let panel = NSOpenPanel()
            panel.title = "Zielordner für Offline-Web-Galerie wählen"
            panel.prompt = "Hier exportieren"
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let parentDir = panel.url else { return }
            let galleryFolder = parentDir.appendingPathComponent("\(sanitized)-Galerie", isDirectory: true)

            runAsyncExport { onProgress in
                try await TripExportService.exportHTMLGallery(snapshot: snapshot, to: galleryFolder, onProgress: onProgress)
            }

        case .highlightReel:
            let panel = NSSavePanel()
            panel.title = "Highlight-Reel als MP4 speichern"
            panel.nameFieldStringValue = "\(sanitized)-Highlight-Reel.mp4"
            panel.allowedContentTypes = [.mpeg4Movie]
            guard panel.runModal() == .OK, let destURL = panel.url else { return }

            let slides: [HighlightReelSlide] = matchingDays.flatMap { day in
                day.photos.map { photo in
                    HighlightReelSlide(
                        imageURL: photo.item.url,
                        applePhotosAssetID: photo.item.applePhotosAssetID,
                        editState: photo.editState,
                        dayLabel: day.formattedDate,
                        locationLabel: day.location
                    )
                }
            }
            let aspect = reelAspect
            let perPhoto = secondsPerPhoto

            runAsyncExport { onProgress in
                try await HighlightReelService.exportReel(
                    tripName: snapshot.tripName,
                    dateRangeText: snapshot.dateRangeText,
                    theme: snapshot.theme,
                    slides: slides,
                    aspect: aspect,
                    secondsPerPhoto: perPhoto,
                    to: destURL,
                    onProgress: onProgress
                )
            }
        }
    }

    private func runAsyncExport(
        _ operation: @escaping (@escaping @Sendable (Double, String) -> Void) async throws -> URL
    ) {
        isExporting = true
        progressValue = 0.02
        progressLabel = "Starte Export…"

        exportTask = Task { @MainActor in
            do {
                let resultURL = try await operation { progress, label in
                    Task { @MainActor in
                        self.progressValue = progress
                        self.progressLabel = label
                    }
                }
                self.isExporting = false
                self.exportedURL = resultURL
            } catch is CancellationError {
                self.isExporting = false
                self.progressLabel = ""
            } catch {
                self.isExporting = false
                self.errorMessage = error.localizedDescription
            }
        }
    }
}
