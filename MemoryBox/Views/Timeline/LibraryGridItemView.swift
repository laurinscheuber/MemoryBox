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
    var selectedCount: Int = 0
    let onToggleFavorite: () -> Void
    var onSetRating: ((Int) -> Void)? = nil
    let onToggleSelection: (Bool) -> Void
    let onCorrectDate: (() -> Void)?
    let onSelect: () -> Void
    let onSetAsTripCover: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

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
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            let isShift = flags.contains(.shift)
            let isCmd = flags.contains(.command)
            if isSelectionMode || isCmd || isShift {
                onToggleSelection(isShift)
            } else {
                onSelect()
            }
        }
        .contextMenu {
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
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Label("Im Finder zeigen", systemImage: "folder")
            }
        }
        .task(id: item.id) {
            thumbnail = await ThumbnailService.shared.loadThumbnail(for: item.url, kind: item.mediaKind)
        }
    }

    // MARK: - Analog & Polaroid Tactile Print Style

    private var polaroidTile: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Color.black.opacity(0.08)

                if let thumbnail {
                    Image(nsImage: thumbnail)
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
                    isSelected ? theme.accent : (isHovered ? theme.accent.opacity(0.75) : Color.black.opacity(0.12)),
                    lineWidth: isSelected ? 2.6 : (isHovered ? 1.8 : 1)
                )
        )
        .shadow(
            color: .black.opacity(isHovered ? 0.24 : 0.12),
            radius: isHovered ? 9 : 4,
            y: isHovered ? 4 : 2
        )
        .scaleEffect(isHovered ? 1.012 : 1.0)
    }

    // MARK: - Editorial / Darkroom / Atelier Gallery Style

    private var galleryTile: some View {
        let radius = theme.style.tileCornerRadius
        return ZStack {
            theme.inputBackground

            if let thumbnail {
                Image(nsImage: thumbnail)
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
            if let cameraName = item.exif.displayCameraName {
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
                    isSelected
                        ? theme.accent
                        : (isHovered ? theme.accent.opacity(0.85) : theme.border.opacity(0.65)),
                    lineWidth: isSelected ? 2.8 : (isHovered ? 1.8 : 1)
                )
        )
        .shadow(
            color: .black.opacity(isHovered ? (theme.isDark ? 0.34 : 0.18) : (theme.isDark ? 0.18 : 0.06)),
            radius: isHovered ? 8 : 3,
            y: isHovered ? 3 : 1
        )
        .scaleEffect(isHovered ? 1.01 : 1.0)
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
            if isTripCover {
                Label("Titelbild", systemImage: "photo.artframe")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(theme.accent.opacity(0.92), in: Capsule())
                    .help("Aktives Profil- & Titelbild dieser Reise")
            }
            if let rawBadge = MediaKind.rawFormatBadge(filename: item.filename) {
                Text(rawBadge)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4))
            }
            if hasQuickEdit {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(theme.accent.opacity(0.82), in: Circle())
                    .help("Quick-Edit aktiv")
            }
            if rating > 0 {
                Text(String(repeating: "★", count: rating))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.62), in: Capsule())
            }
            if hasNote {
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
