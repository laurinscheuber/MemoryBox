import AppKit
import SwiftUI

struct LibraryGridItemView: View {
    let item: LibraryMediaItem
    let isFavorite: Bool
    let hasNote: Bool
    let isSelectionMode: Bool
    let isSelected: Bool
    let onToggleFavorite: () -> Void
    let onToggleSelection: () -> Void
    let onSelect: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isHovered: Bool = false

    var body: some View {
        ZStack {
            Color(nsColor: .quaternaryLabelColor).opacity(0.14)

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

            // Subtle bottom gradient so badges remain effortlessly readable
            LinearGradient(
                colors: [.clear, .clear, .black.opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                if isSelectionMode || isSelected {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.85), Color.accentColor)
                        .shadow(color: .black.opacity(0.45), radius: 2)
                }
                if let rawBadge = MediaKind.rawFormatBadge(filename: item.filename) {
                    Text(rawBadge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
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
        .overlay(alignment: .topTrailing) {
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
        .overlay(alignment: .bottomLeading) {
            if let cameraName = item.exif.displayCameraName {
                Text(cameraName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.58), in: Capsule())
                    .padding(7)
            }
        }
        .overlay(alignment: .bottomTrailing) {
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
                .background(.black.opacity(0.65), in: Capsule())
                .padding(7)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? Color.accentColor
                        : (isHovered ? Color.accentColor.opacity(0.8) : Color(nsColor: .separatorColor).opacity(0.45)),
                    lineWidth: isSelected ? 2.6 : (isHovered ? 1.8 : 1)
                )
        )
        .shadow(color: .black.opacity(isHovered ? 0.16 : 0.06), radius: isHovered ? 5 : 2, y: 1)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            if isSelectionMode || NSEvent.modifierFlags.contains(.command) {
                onToggleSelection()
            } else {
                onSelect()
            }
        }
        .task(id: item.id) {
            thumbnail = await ThumbnailService.shared.loadThumbnail(for: item.url, kind: item.mediaKind)
        }
    }
}
