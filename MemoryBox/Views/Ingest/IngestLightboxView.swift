import AppKit
import SwiftUI

struct IngestLightboxView: View {
    let item: DeviceMediaItem
    let index: Int
    let totalCount: Int
    let decision: IngestDecision
    let historyStatus: DeviceHistoryStatus
    let deviceMonitor: DeviceMonitorService
    let onDecisionChange: (IngestDecision) -> Void
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    @State private var displayImage: NSImage?
    @State private var videoURL: URL?
    @State private var isLoadingFullPreview: Bool = false
    @State private var previewError: String?

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ZStack {
                mediaStage

                HStack {
                    navArrowButton(systemImage: "chevron.left", disabled: index <= 0, action: onPrevious)
                    Spacer()
                    navArrowButton(systemImage: "chevron.right", disabled: index >= totalCount - 1, action: onNext)
                }
                .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomDecisionBar
        }
        .background(Color.black.opacity(0.94))
        .task(id: item.id) {
            await loadPreview()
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
                    if let statusText = historyStatus.badgeText {
                        Text(statusText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                historyStatus == .new ? Color.accentColor : Color.white.opacity(0.18),
                                in: Capsule()
                            )
                    }
                }

                HStack(spacing: 8) {
                    Text("\(index + 1) / \(totalCount)")
                        .monospacedDigit()
                    if let date = item.captureDate {
                        Text("·")
                        Text(DateFormatters.swissDateTime(from: date))
                    }
                    Text("·")
                    Text(MediaKind.formatFileSize(item.fileSize))
                    if let camera = item.cameraModel {
                        Text("·")
                        Text(camera)
                    }
                    if let duration = item.duration, item.mediaKind == .video {
                        Text("·")
                        Text(MediaKind.formatDuration(duration))
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.72))
            }

            Spacer()

            if isLoadingFullPreview {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                    Text(item.mediaKind == .video ? "Lade Video-Vorschau…" : "Lade Originalvorschau…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.12), in: Capsule())
            }

            Button {
                onClose()
            } label: {
                Label("Schliessen", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.15), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Schliessen (Leertaste / Esc)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.black.opacity(0.45))
    }

    // MARK: - Media Stage

    @ViewBuilder
    private var mediaStage: some View {
        if item.mediaKind == .video {
            if let videoURL {
                VideoPlayerView(url: videoURL)
                    .padding(.horizontal, 64)
                    .padding(.vertical, 12)
            } else if let previewError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(previewError)
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else {
                ZStack {
                    if let displayImage {
                        Image(nsImage: displayImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .opacity(0.45)
                            .padding(.horizontal, 64)
                    }
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.large)
                            .colorScheme(.dark)
                        Text("Lade Video von der Kamera…")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
            }
        } else {
            if let displayImage {
                ZoomableImageView(image: displayImage, resetID: item.id)
                    .padding(.horizontal, 56)
                    .padding(.vertical, 8)
            } else if let previewError {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text(previewError)
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .colorScheme(.dark)
            }
        }
    }

    // MARK: - Bottom Culling Bar

    private var bottomDecisionBar: some View {
        HStack(spacing: 12) {
            ForEach(IngestDecision.allCases) { option in
                let isActive = decision == option
                Button {
                    onDecisionChange(option)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: option.systemImage)
                        Text(option.label)
                            .fontWeight(.medium)
                        Text(option.shortcutHint)
                            .font(.caption2.weight(.bold).monospaced())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.white.opacity(isActive ? 0.25 : 0.12), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        isActive ? option.tintColor : Color.white.opacity(0.12),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(isActive ? Color.white.opacity(0.45) : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.55))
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

    // MARK: - Preview Loader

    private func loadPreview() async {
        displayImage = nil
        videoURL = nil
        previewError = nil
        isLoadingFullPreview = false

        if let sourceURL = item.sourceURL {
            switch item.mediaKind {
            case .video:
                videoURL = sourceURL
            case .photo:
                // Show thumbnail immediately, then upgrade to high-resolution photo (including NEF/DNG)
                displayImage = await ThumbnailService.shared.loadThumbnail(for: sourceURL, kind: .photo)
                isLoadingFullPreview = true
                let full = await ThumbnailService.shared.loadFullPhoto(for: sourceURL)
                guard !Task.isCancelled else { return }
                isLoadingFullPreview = false
                if let full {
                    displayImage = full
                } else if displayImage == nil {
                    previewError = "Vorschau für «\(item.filename)» konnte nicht geladen werden."
                }
            }
            return
        }

        // PTP camera item: show quick thumbnail first, then download original to temporary cache
        guard let cameraFile = deviceMonitor.cameraFile(for: item.id) else {
            previewError = "Datei ist auf der Kamera nicht mehr erreichbar."
            return
        }

        displayImage = await ThumbnailService.shared.loadPTPThumbnail(
            itemID: item.id,
            cameraFile: cameraFile,
            maxPixelSize: 1200
        )
        if Task.isCancelled { return }

        isLoadingFullPreview = true
        do {
            let localPreviewURL = try await ThumbnailService.shared.downloadPTPPreviewURL(
                item: item,
                cameraFile: cameraFile
            )
            guard !Task.isCancelled else { return }

            switch item.mediaKind {
            case .video:
                videoURL = localPreviewURL
            case .photo:
                if let full = await ThumbnailService.shared.loadFullPhoto(for: localPreviewURL) {
                    guard !Task.isCancelled else { return }
                    displayImage = full
                }
            }
            isLoadingFullPreview = false
        } catch {
            guard !Task.isCancelled else { return }
            isLoadingFullPreview = false
            if item.mediaKind == .video || displayImage == nil {
                previewError = "Vorschau konnte nicht von der Kamera geladen werden: \(error.localizedDescription)"
            }
        }
    }
}
