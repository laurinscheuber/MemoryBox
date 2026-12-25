import AppKit
import SwiftUI

struct IngestLightboxView: View {
    let group: IngestDisplayGroup
    let compareGroup: IngestDisplayGroup?
    let index: Int
    let totalCount: Int
    let decision: IngestDecision
    let compareDecision: IngestDecision?
    let historyStatus: DeviceHistoryStatus
    @Binding var isCompareMode: Bool
    @Binding var autoAdvanceOnCull: Bool
    let deviceMonitor: DeviceMonitorService
    let onDecisionChange: (IngestDecision) -> Void
    let onCompareDecisionChange: ((IngestDecision) -> Void)?
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onClose: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var displayImage: NSImage?
    @State private var compareImage: NSImage?
    @State private var focusPeakingImage: NSImage?
    @State private var histogramData: ImageHistogramData?
    @State private var qualityMetrics: PhotoQualityMetrics?
    @State private var videoURL: URL?
    @State private var isLoadingFullPreview: Bool = false
    @State private var previewError: String?
    @State private var isLoupe100Active: Bool = false
    @State private var showHistogramHUD: Bool = false
    @State private var showFocusPeaking: Bool = false
    @State private var applyDLogMLut: Bool = false
    @State private var videoController = VideoPlaybackController()

    private var item: DeviceMediaItem { group.primaryItem }

    private var canCompare: Bool {
        item.mediaKind == .photo && compareGroup?.primaryItem.mediaKind == .photo
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ZStack {
                if isCompareMode, canCompare, let compareGroup {
                    compareStage(secondaryGroup: compareGroup)
                } else {
                    mediaStage
                }

                HStack {
                    navArrowButton(systemImage: "chevron.left", disabled: index <= 0, action: onPrevious)
                    Spacer()
                    navArrowButton(systemImage: "chevron.right", disabled: index >= totalCount - 1, action: onNext)
                }
                .padding(.horizontal, 16)

                if showHistogramHUD, item.mediaKind == .photo, let histogramData {
                    VStack {
                        HStack {
                            HistogramHUDView(data: histogramData, quality: qualityMetrics)
                                .padding(16)
                            Spacer()
                        }
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomDecisionBar
        }
        .background(Color.black.opacity(0.94))
        .task(id: group.id) {
            await loadPreview()
        }
        .onChange(of: showFocusPeaking) { _, enabled in
            guard enabled,
                  let img = displayImage,
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else {
                focusPeakingImage = nil
                return
            }
            Task.detached(priority: .userInitiated) {
                let input = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                let overlayCG = QuickEditService.focusPeakingOverlay(for: input)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                await MainActor.run {
                    if self.showFocusPeaking, let overlayCG {
                        self.focusPeakingImage = NSImage(cgImage: overlayCG, size: NSSize(width: overlayCG.width, height: overlayCG.height))
                    }
                }
            }
        }
        .onKeyboardCommand(enabled: true) { command in
            switch command {
            case .space, .returnKey:
                if item.mediaKind == .video {
                    videoController.togglePlayPause()
                    return true
                }
                return false
            case .character("j"):
                if item.mediaKind == .video { videoController.seek(by: -5); return true }
                return false
            case .character("l"):
                if item.mediaKind == .video { videoController.seek(by: 5); return true }
                return false
            case .character("m"):
                if item.mediaKind == .video { videoController.toggleMute(); return true }
                return false
            case .character("z"):
                if item.mediaKind == .photo { isLoupe100Active.toggle(); return true }
                return false
            case .character("h"):
                if item.mediaKind == .photo { showHistogramHUD.toggle(); return true }
                return false
            case .character("p"):
                if item.mediaKind == .photo { showFocusPeaking.toggle(); return true }
                return false
            default:
                return false
            }
        }
        .task(id: "\(compareGroup?.id ?? "none")-\(isCompareMode)") {
            if isCompareMode, let compareGroup, compareGroup.primaryItem.mediaKind == .photo {
                compareImage = await loadImage(for: compareGroup.primaryItem)
            } else {
                compareImage = nil
            }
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
                    if let badge = group.formatBadge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                group.isRawJpegPair ? Color.indigo.opacity(0.85) : Color.white.opacity(0.2),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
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
                    Text(MediaKind.formatFileSize(group.combinedFileSize))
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

            if item.mediaKind == .photo {
                if let quality = qualityMetrics {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(quality.isBlurry ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)
                        Text(quality.isBlurry ? "Weich \(quality.sharpnessPercent)%" : "Scharf \(quality.sharpnessPercent)%")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(quality.isBlurry ? Color.orange.opacity(0.32) : Color.white.opacity(0.14), in: Capsule())
                }

                Button {
                    isLoupe100Active.toggle()
                } label: {
                    Text("100%")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(isLoupe100Active ? theme.onAccent : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(isLoupe100Active ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("100 %-Fokus-Loupe (Z)")

                Button {
                    showHistogramHUD.toggle()
                } label: {
                    Image(systemName: "chart.bar.fill")
                        .foregroundStyle(showHistogramHUD ? theme.onAccent : .white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(showHistogramHUD ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Belichtungshistogramm (H)")

                Button {
                    showFocusPeaking.toggle()
                } label: {
                    Image(systemName: "scope")
                        .foregroundStyle(showFocusPeaking ? theme.onAccent : .white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(showFocusPeaking ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Fokus-Peaking (P)")
            } else {
                Button {
                    videoController.togglePlayPause()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: videoController.isPlaying ? "pause.fill" : "play.fill")
                        Text(videoController.isPlaying ? "Pause" : "Abspielen")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Video starten / pausieren (Leertaste oder Enter)")

                Button {
                    applyDLogMLut.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "film.stack")
                        Text("D-Log M")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(applyDLogMLut ? theme.onAccent : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(applyDLogMLut ? theme.accent : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Live Rec.709-Farbvorschau für DJI D-Log-M-Videos")
            }

            if canCompare {
                Button {
                    isCompareMode.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "rectangle.split.2x1")
                        Text(isCompareMode ? "Einzelansicht" : "Vergleichen")
                        Text("C")
                            .font(.caption2.weight(.bold).monospaced())
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isCompareMode ? Color.accentColor : Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("2-Bild-Direktvergleich umschalten (C)")
            }

            Toggle(isOn: $autoAdvanceOnCull) {
                Text("Auto-Weiter")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)
            .help("Nach K / X / S automatisch zur nächsten Aufnahme springen")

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

    // MARK: - Side-by-Side Compare Stage

    private func compareStage(secondaryGroup: IngestDisplayGroup) -> some View {
        HStack(spacing: 12) {
            comparePane(
                title: item.filename,
                badge: group.formatBadge,
                image: displayImage,
                resetID: group.id,
                decision: decision,
                onSelectDecision: onDecisionChange
            )

            comparePane(
                title: secondaryGroup.primaryItem.filename,
                badge: secondaryGroup.formatBadge,
                image: compareImage,
                resetID: secondaryGroup.id,
                decision: compareDecision ?? .skip,
                onSelectDecision: { dec in onCompareDecisionChange?(dec) }
            )
        }
        .padding(.horizontal, 62)
        .padding(.vertical, 10)
    }

    private func comparePane(
        title: String,
        badge: String?,
        image: NSImage?,
        resetID: String,
        decision: IngestDecision,
        onSelectDecision: @escaping (IngestDecision) -> Void
    ) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
                HStack(spacing: 4) {
                    ForEach(IngestDecision.allCases) { opt in
                        let active = decision == opt
                        Button {
                            onSelectDecision(opt)
                        } label: {
                            Image(systemName: opt.systemImage)
                                .font(.caption)
                                .foregroundStyle(active ? .white : opt.tintColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(active ? opt.tintColor : Color.white.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(opt.label)
                    }
                }
            }
            .padding(.horizontal, 10)

            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(0.04))

                if let image {
                    ZoomableImageView(image: image, resetID: resetID)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    ProgressView()
                        .controlSize(.regular)
                        .colorScheme(.dark)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(decision.tintColor.opacity(0.65), lineWidth: 1.5)
            )
        }
    }

    // MARK: - Single Media Stage

    @ViewBuilder
    private var mediaStage: some View {
        if item.mediaKind == .video {
            if let videoURL {
                VideoPlayerView(url: videoURL, applyDLogMLut: applyDLogMLut, controller: videoController)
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
                ZoomableImageView(
                    image: displayImage,
                    resetID: item.id,
                    focusPeakingOverlay: showFocusPeaking ? focusPeakingImage : nil,
                    isLoupe100Active: $isLoupe100Active
                )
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

    // MARK: - Preview Loaders

    private func loadImage(for targetItem: DeviceMediaItem) async -> NSImage? {
        if let sourceURL = targetItem.sourceURL {
            if let full = await ThumbnailService.shared.loadFullPhoto(for: sourceURL) {
                return full
            }
            return await ThumbnailService.shared.loadThumbnail(for: sourceURL, kind: .photo)
        }
        guard let cameraFile = deviceMonitor.cameraFile(for: targetItem.id) else { return nil }
        if let localURL = try? await ThumbnailService.shared.downloadPTPPreviewURL(item: targetItem, cameraFile: cameraFile),
           let full = await ThumbnailService.shared.loadFullPhoto(for: localURL)
        {
            return full
        }
        return await ThumbnailService.shared.loadPTPThumbnail(itemID: targetItem.id, cameraFile: cameraFile, maxPixelSize: 1200)
    }

    private func loadPreview() async {
        displayImage = nil
        focusPeakingImage = nil
        histogramData = nil
        qualityMetrics = nil
        videoURL = nil
        previewError = nil
        isLoadingFullPreview = false
        isLoupe100Active = false
        applyDLogMLut = false

        if let sourceURL = item.sourceURL {
            switch item.mediaKind {
            case .video:
                videoURL = sourceURL
            case .photo:
                if let thumb = await ThumbnailService.shared.loadThumbnail(for: sourceURL, kind: .photo) {
                    displayImage = thumb
                    histogramData = QualityAnalysisService.computeHistogram(for: thumb)
                }
                async let metricsTask = QualityAnalysisService.shared.analyzePhoto(at: sourceURL)
                isLoadingFullPreview = true
                let full = await ThumbnailService.shared.loadFullPhoto(for: sourceURL)
                let metrics = await metricsTask
                guard !Task.isCancelled else { return }
                isLoadingFullPreview = false
                qualityMetrics = metrics
                if let full {
                    displayImage = full
                    histogramData = QualityAnalysisService.computeHistogram(for: full)
                    if showFocusPeaking {
                        focusPeakingImage = QuickEditService.focusPeakingOverlay(for: full)
                    }
                } else if displayImage == nil {
                    previewError = "Vorschau für «\(item.filename)» konnte nicht geladen werden."
                }
            }
            return
        }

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
