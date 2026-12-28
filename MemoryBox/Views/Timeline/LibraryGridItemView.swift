import AppKit
import SwiftUI

struct LibraryGridItemView: View {
    let item: LibraryMediaItem
    let isFavorite: Bool
    var rating: Int = 0
    let hasNote: Bool
    var hasQuickEdit: Bool = false
    let isTripCover: Bool
    let isSelectionMode: Bool
    let isSelected: Bool
    var isFocused: Bool = false
    var isDenseTile: Bool = false
    var selectedCount: Int = 0
    let onToggleFavorite: () -> Void
    var onSetRating: ((Int) -> Void)? = nil
    let onSingleClick: (Bool, Bool) -> Void
    let onToggleSelection: (Bool) -> Void
    let onCorrectDate: (() -> Void)?
    let onOpen: () -> Void
    let onSetAsTripCover: () -> Void
    var onTrash: (() -> Void)? = nil
    var onRemoveFromTrip: (() -> Void)? = nil

    @Environment(\.memoryBoxTheme) private var theme

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    private var displayedThumbnail: NSImage? {
        thumbnail ?? ThumbnailService.shared.cachedThumbnail(for: item, maxPixelSize: 360)
    }

    var body: some View {
        Group {
            if theme.style.usesPolaroidFrame {
                polaroidTile
            } else {
                galleryTile
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            onSingleClick(flags.contains(.command), flags.contains(.shift))
        }
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                onOpen()
            }
        )
        .contextMenu {
            Button {
                onOpen()
            } label: {
                Label("Grossvorschau öffnen (Leertaste)", systemImage: "eye")
            }
            Divider()
            if let onCorrectDate {
                Button {
                    onCorrectDate()
                } label: {
                    let label = (isSelected && selectedCount > 1)
                        ? "Datum für \(selectedCount) ausgewählte korrigieren…"
                        : "Datum & Uhrzeit korrigieren…"
                    Label(label, systemImage: "clock.arrow.2.circlepath")
                }
            }
            Button {
                onToggleSelection(false)
            } label: {
                Label(isSelected ? "Auswahl aufheben" : "Für Massenaktion auswählen", systemImage: isSelected ? "checkmark.circle.fill" : "checkmark.circle")
            }
            Divider()
            if item.mediaKind == .photo {
                Button {
                    onSetAsTripCover()
                } label: {
                    Label("Als Reise-Titelbild festlegen", systemImage: "photo.artframe")
                }
            }
            Button {
                onToggleFavorite()
            } label: {
                Label(isFavorite ? "Aus Favoriten entfernen" : "Als Favorit markieren", systemImage: isFavorite ? "star.slash" : "star.fill")
            }
            if let onSetRating {
                Menu("Sterne-Bewertung") {
                    Button("Keine Bewertung") { onSetRating(0) }
                    Divider()
                    ForEach(1...5, id: \.self) { stars in
                        Button(String(repeating: "★", count: stars)) {
                            onSetRating(stars)
                        }
                    }
                }
            }
            Divider()
            if item.isCloudStreamed {
                Button {
                    let photosURL = URL(fileURLWithPath: "/System/Applications/Photos.app")
                    NSWorkspace.shared.open(photosURL)
                } label: {
                    Label("In Apple Fotos öffnen", systemImage: "photo.on.rectangle.angled")
                }
                if let onRemoveFromTrip {
                    Divider()
                    Button(role: .destructive) {
                        onRemoveFromTrip()
                    } label: {
                        Label("Aus dieser Reise entfernen", systemImage: "minus.circle")
                    }
                }
            } else {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Label("Im Finder zeigen", systemImage: "folder")
                }
                if let onTrash {
                    Divider()
                    Button(role: .destructive) {
                        onTrash()
                    } label: {
                        let label = (isSelected && selectedCount > 1)
                            ? "\(selectedCount) ausgewählte in Papierkorb legen"
                            : "In den Papierkorb legen"
                        Label(label, systemImage: "trash")
                    }
                }
            }
        }
        .task(id: item.id) {
            if let cached = ThumbnailService.shared.cachedThumbnail(for: item, maxPixelSize: 360) {
                thumbnail = cached
                return
            }
            thumbnail = await ThumbnailService.shared.loadThumbnail(for: item, maxPixelSize: 360)
        }
    }

    // MARK: - Analog & Polaroid Tactile Print Style

    private var polaroidTile: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Color.black.opacity(0.08)

                if let displayedThumbnail {
                    Image(nsImage: displayedThumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                        .clipped()
                } else {
                    Image(systemName: item.mediaKind == .video ? "video" : "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .overlay(alignment: .topLeading) { topLeadingBadges }
            .overlay(alignment: .topTrailing) { favoriteButton }
            .overlay(alignment: .bottomTrailing) { videoDurationBadge }

            HStack(spacing: 6) {
                Text(item.exif.displayCameraName ?? item.filename)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.polaroidInk.opacity(0.82))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(DateFormatters.swissTimeOnly(from: item.captureDate))
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(theme.polaroidInk.opacity(0.55))
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .padding(8)
        .background(theme.polaroidPaper, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(
                    (isSelected || isFocused) ? theme.accent : (isHovered ? theme.accent.opacity(0.75) : Color.black.opacity(0.14)),
                    lineWidth: (isSelected || isFocused) ? 2.8 : (isHovered ? 1.8 : 1)
                )
        )
    }

    // MARK: - Editorial / Darkroom / Atelier Gallery Style

    private var galleryTile: some View {
        let radius = theme.style.tileCornerRadius
        return ZStack {
            theme.inputBackground

            if let displayedThumbnail {
                Image(nsImage: displayedThumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            } else {
                Image(systemName: item.mediaKind == .video ? "video" : "photo")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
            }

            LinearGradient(
                colors: [.clear, .clear, .black.opacity(0.58)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(alignment: .topLeading) { topLeadingBadges }
        .overlay(alignment: .topTrailing) { favoriteButton }
        .overlay(alignment: .bottomLeading) {
            if !isDenseTile, let cameraName = item.exif.displayCameraName {
                Text(cameraName)
                    .font(theme.metaFont(size: 10))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.58), in: Capsule())
                    .padding(7)
            }
        }
        .overlay(alignment: .bottomTrailing) { videoDurationBadge }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    (isSelected || isFocused)
                        ? theme.accent
                        : (isHovered ? theme.accent.opacity(0.85) : theme.border.opacity(0.65)),
                    lineWidth: (isSelected || isFocused) ? 3.0 : (isHovered ? 1.8 : 1)
                )
        )
    }

    // MARK: - Shared Overlays

    private var topLeadingBadges: some View {
        HStack(spacing: 4) {
            if isSelectionMode || isSelected || isHovered {
                Button {
                    let isShift = NSEvent.modifierFlags.contains(.shift)
                    onToggleSelection(isShift)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.92), isSelected ? theme.accent : .black.opacity(0.45))
                        .shadow(color: .black.opacity(0.5), radius: 2)
                }
                .buttonStyle(.plain)
                .help(isSelected ? "Auswahl aufheben" : "Auswählen (Shift-Klick für ganzen Bereich)")
            }
            if isTripCover && !isDenseTile {
                Label("Titelbild", systemImage: "photo.artframe")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.accent.opacity(0.92), in: Capsule())
                    .help("Aktives Profil- & Titelbild dieser Reise")
            }
            if item.isCloudStreamed && !isDenseTile {
                Image(systemName: "icloud")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(4)
                    .background(.black.opacity(0.52), in: Circle())
                    .help("Direkt aus Apple Fotos / iCloud gestreamt (0 MB lokal)")
            }
            if !isDenseTile, let rawBadge = MediaKind.rawFormatBadge(filename: item.filename) {
                Text(rawBadge)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4))
            }
            if hasQuickEdit && !isDenseTile {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(theme.accent.opacity(0.82), in: Circle())
                    .help("Quick-Edit aktiv")
            }
            if rating > 0 && !isDenseTile {
                Text(String(repeating: "★", count: rating))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.62), in: Capsule())
            }
            if hasNote && !isDenseTile {
                Image(systemName: "text.bubble.fill")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(.black.opacity(0.55), in: Circle())
                    .help("Hat eine Notiz")
            }
        }
        .padding(7)
    }

    private var favoriteButton: some View {
        Button {
            onToggleFavorite()
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isFavorite ? .yellow : .white.opacity(isHovered ? 0.95 : 0.72))
                .padding(6)
                .background(.black.opacity(isFavorite ? 0.55 : 0.35), in: Circle())
        }
        .buttonStyle(.plain)
        .padding(7)
        .help(isFavorite ? "Aus Favoriten entfernen" : "Als Favorit markieren")
    }

    @ViewBuilder
    private var videoDurationBadge: some View {
        if item.mediaKind == .video {
            HStack(spacing: 4) {
                Image(systemName: "video.fill")
                    .font(.caption2)
                Text(item.exif.duration.map(MediaKind.formatDuration) ?? "Video")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.black.opacity(0.68), in: Capsule())
            .padding(7)
        }
    }
}
