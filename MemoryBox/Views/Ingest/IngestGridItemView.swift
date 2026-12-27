import AppKit
import SwiftUI

struct IngestGridItemView: View {
    let group: IngestDisplayGroup
    let decision: IngestDecision
    let historyStatus: DeviceHistoryStatus
    var quality: PhotoQualityMetrics? = nil
    var burstInfo: BurstInfo? = nil
    let isSelected: Bool
    var isInstantDeleteMode: Bool = false
    let deviceMonitor: DeviceMonitorService
    let onSelectAndPreview: () -> Void
    let onDecisionChange: (IngestDecision) -> Void
    var onDeleteImmediately: (() -> Void)? = nil

    @Environment(\.memoryBoxTheme) private var theme

    @State private var thumbnail: NSImage?

    private var item: DeviceMediaItem { group.primaryItem }

    private var displayedThumbnail: NSImage? {
        if let thumbnail { return thumbnail }
        if let url = item.sourceURL {
            return ThumbnailService.shared.cachedThumbnail(for: url, maxPixelSize: 460)
        }
        return ThumbnailService.shared.cachedPTPThumbnail(itemID: item.id, maxPixelSize: 460)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Color(nsColor: .quaternaryLabelColor).opacity(0.12)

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

                // Dim deleted/skipped items slightly for immediate visual scannability
                if decision == .deleteFromDevice {
                    Color.red.opacity(0.22)
                } else if decision == .skip {
                    Color.black.opacity(0.18)
                }
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .clipped()
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if let badge = historyStatus.badgeText {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                historyStatus == .new ? Color.accentColor : Color.black.opacity(0.6),
                                in: Capsule()
                            )
                    }
                    if let rawBadge = group.formatBadge {
                        Text(rawBadge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                group.isRawJpegPair ? Color.indigo.opacity(0.85) : Color.black.opacity(0.65),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                    }
                }
                .padding(7)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: decision.systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white, decision.tintColor)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .padding(7)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if let burstInfo {
                        HStack(spacing: 3) {
                            Image(systemName: burstInfo.isBestInBurst ? "sparkles" : "square.stack.3d.up.fill")
                                .font(.system(size: 9))
                            Text(burstInfo.isBestInBurst ? "Bestes (\(burstInfo.positionInBurst)/\(burstInfo.burstCount))" : "Serie \(burstInfo.positionInBurst)/\(burstInfo.burstCount)")
                        }
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(burstInfo.isBestInBurst ? Color.green.opacity(0.88) : Color.black.opacity(0.68), in: Capsule())
                    }
                    if let quality, quality.isBlurry {
                        Label("Unscharf", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.9), in: Capsule())
                    }
                }
                .padding(7)
            }
            .overlay(alignment: .bottomTrailing) {
                if item.mediaKind == .video {
                    HStack(spacing: 4) {
                        Image(systemName: "video.fill")
                            .font(.caption2)
                        Text(item.duration.map(MediaKind.formatDuration) ?? "Video")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.68), in: Capsule())
                    .padding(7)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onSelectAndPreview()
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(item.filename)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(MediaKind.formatFileSize(group.combinedFileSize))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let date = item.captureDate {
                    Text(DateFormatters.swissDateTime(from: date))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    decisionButton(.importItem)
                    decisionButton(.deleteFromDevice)
                    decisionButton(.skip)
                }
            }
            .padding(8)
            .background(theme.cardBackground)
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.style.tileCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.tileCornerRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 2.6 : 1.2)
        )
        .contextMenu {
            Button {
                onDecisionChange(.importItem)
            } label: {
                Label("Importieren (K)", systemImage: "checkmark.circle")
            }
            Button {
                onDecisionChange(.skip)
            } label: {
                Label("Überspringen (S)", systemImage: "minus.circle")
            }
            Button {
                onDecisionChange(.deleteFromDevice)
            } label: {
                Label(
                    isInstantDeleteMode ? "Sofort von Kamera löschen (X)" : "Auf Kamera zum Löschen vormerken (X)",
                    systemImage: "trash"
                )
            }
            if let onDeleteImmediately {
                Divider()
                Button(role: .destructive) {
                    onDeleteImmediately()
                } label: {
                    Label("Sofort von Kamera löschen… (⌘⌫)", systemImage: "trash.fill")
                }
            }
        }
        .task(id: item.id) {
            await loadThumbnail()
        }
    }

    private var borderColor: Color {
        if isSelected {
            return theme.accent
        }
        switch decision {
        case .importItem:
            return .green.opacity(0.65)
        case .deleteFromDevice:
            return .red.opacity(0.8)
        case .skip:
            return theme.border
        }
    }

    private func decisionButton(_ target: IngestDecision) -> some View {
        let active = decision == target
        let isInstantTrash = (target == .deleteFromDevice && isInstantDeleteMode)
        return Button {
            onDecisionChange(target)
        } label: {
            Image(systemName: isInstantTrash ? "trash.fill" : target.systemImage)
                .font(.caption)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .foregroundStyle(active ? .white : target.tintColor)
                .background(
                    active ? target.tintColor : target.tintColor.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .help(isInstantTrash ? "Sofort von Kamera löschen (X)" : "\(target.label) (\(target.shortcutHint))")
    }

    private func loadThumbnail() async {
        if let url = item.sourceURL {
            if let cached = ThumbnailService.shared.cachedThumbnail(for: url, maxPixelSize: 460) {
                thumbnail = cached
                return
            }
            thumbnail = await ThumbnailService.shared.loadThumbnail(for: url, kind: item.mediaKind, maxPixelSize: 460)
        } else if let cameraFile = deviceMonitor.cameraFile(for: item.id) {
            if let cached = ThumbnailService.shared.cachedPTPThumbnail(itemID: item.id, maxPixelSize: 460) {
                thumbnail = cached
                return
            }
            thumbnail = await ThumbnailService.shared.loadPTPThumbnail(itemID: item.id, cameraFile: cameraFile, maxPixelSize: 460)
        }
    }
}
