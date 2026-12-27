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
    let isInstantDeleteMode: Bool
    let isDeletingCurrentItem: Bool
    let deviceMonitor: DeviceMonitorService
    let onDecisionChange: (IngestDecision) -> Void
    let onDeleteImmediately: () -> Void
    let onToggleInstantDeleteMode: () -> Void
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
        GeometryReader { geo in
            let isCompact = geo.size.width < 780
            VStack(spacing: 0) {
                topBar(isCompact: isCompact)

                ZStack {
                    if isCompareMode, canCompare, let compareGroup {
                        compareStage(secondaryGroup: compareGroup, isCompact: isCompact)
                    } else {
                        mediaStage(isCompact: isCompact)
                    }

                    HStack {
                        navArrowButton(systemImage: "chevron.left", disabled: index <= 0, isCompact: isCompact, action: onPrevious)
                        Spacer()
                        navArrowButton(systemImage: "chevron.right", disabled: index >= totalCount - 1, isCompact: isCompact, action: onNext)
                    }
                    .padding(.horizontal, isCompact ? 8 : 16)

                    if showHistogramHUD, item.mediaKind == .photo, let histogramData {
                        VStack {
                            HStack {
                                HistogramHUDView(data: histogramData, quality: qualityMetrics)
                                    .padding(isCompact ? 10 : 16)
                                Spacer()
                            }
                            Spacer()
                        }
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomDecisionBar(isCompact: isCompact)
            }
        }
        .background(Color.black.opacity(0.94))
        .onAppear {
            KeyboardFocusHelper.resignTextFocus()
        }
        .task(id: group.id) {
            await loadPreview()
        }
        .onChange(of: showHistogramHUD) { _, enabled in
            guard enabled,
                  histogramData == nil,
                  let img = displayImage,
                  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return }
            let expectedID = item.id
            Task.detached(priority: .utility) {
                let input = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                let hist = QualityAnalysisService.computeHistogram(for: input)
                await MainActor.run {
                    if self.item.id == expectedID && self.showHistogramHUD {
                        self.histogramData = hist
                    }
                }
            }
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

    // MARK: - Responsive Top Bar

    private func topBar(isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 8 : 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.filename)
                        .font(isCompact ? .subheadline.weight(.semibold) : .headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let badge = group.formatBadge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                group.isRawJpegPair ? Color.indigo.opacity(0.85) : Color.white.opacity(0.2),
                                in: RoundedRectangle(cornerRadius: 4)
                            )
                            .fixedSize()
                    }
                    if !isCompact, let statusText = historyStatus.badgeText {
                        Text(statusText)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                historyStatus == .new ? Color.accentColor : Color.white.opacity(0.18),
                                in: Capsule()
                            )
                            .fixedSize()
                    }
                }

                HStack(spacing: 6) {
                    Text("\(index + 1) / \(totalCount)")
                        .monospacedDigit()
                        .fixedSize()
                    if let date = item.captureDate {
                        Text("·")
                        Text(DateFormatters.swissDateTime(from: date))
                    }
                    if !isCompact {
                        Text("·")
                        Text(MediaKind.formatFileSize(group.combinedFileSize))
                        if let camera = item.cameraModel {
                            Text("·")
                            Text(camera)
                        }
                    }
                    if let duration = item.duration, item.mediaKind == .video {
                        Text("·")
                        Text(MediaKind.formatDuration(duration))
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            HStack(spacing: isCompact ? 6 : 8) {
                if isLoadingFullPreview {
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                }

                if item.mediaKind == .video {
                    Button {
                        videoController.togglePlayPause()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: videoController.isPlaying ? "pause.fill" : "play.fill")
                            if !isCompact {
                                Text(videoController.isPlaying ? "Pause" : "Abspielen")
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Video starten / pausieren (Leertaste oder Enter)")
                }

                if !isCompact {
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
                                Text(isCompareMode ? "Einzel" : "Vergleich")
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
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
                        onToggleInstantDeleteMode()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isInstantDeleteMode ? "trash.fill" : "trash")
                            Text("Direkt löschen")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            isInstantDeleteMode ? Color.red.opacity(0.85) : Color.white.opacity(0.14),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .help(isInstantDeleteMode
                        ? "Aktiv: «Löschen» (X) löscht sofort unwiderruflich von der Kamera"
                        : "Einschalten, um mit «Löschen» (X) direkt von der Kamera zu löschen")
                } else {
                    // Compact overflow menu on narrow screens
                    Menu {
                        if item.mediaKind == .photo {
                            Button { isLoupe100Active.toggle() } label: {
                                Label(isLoupe100Active ? "100 %-Loupe aus (Z)" : "100 %-Loupe an (Z)", systemImage: "magnifyingglass")
                            }
                            Button { showHistogramHUD.toggle() } label: {
                                Label(showHistogramHUD ? "Histogramm aus (H)" : "Histogramm an (H)", systemImage: "chart.bar.fill")
                            }
                            Button { showFocusPeaking.toggle() } label: {
                                Label(showFocusPeaking ? "Fokus-Peaking aus (P)" : "Fokus-Peaking an (P)", systemImage: "scope")
                            }
                            if canCompare {
                                Button { isCompareMode.toggle() } label: {
                                    Label(isCompareMode ? "Einzelansicht (C)" : "2-Bild-Vergleich (C)", systemImage: "rectangle.split.2x1")
                                }
                            }
                        } else {
                            Button { applyDLogMLut.toggle() } label: {
                                Label(applyDLogMLut ? "D-Log M aus" : "D-Log M Rec.709", systemImage: "film.stack")
                            }
                        }
                        Divider()
                        Button { autoAdvanceOnCull.toggle() } label: {
                            Label(autoAdvanceOnCull ? "Auto-Weiter ✓" : "Auto-Weiter", systemImage: "forward.end")
                        }
                        Button { onToggleInstantDeleteMode() } label: {
                            Label(isInstantDeleteMode ? "Direkt löschen ✓" : "Direkt löschen", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                Button {
                    onClose()
                } label: {
                    Label("Schliessen", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Schliessen (Esc)")
            }
            .fixedSize()
        }
        .padding(.horizontal, isCompact ? 12 : 18)
        .padding(.vertical, 10)
        .background(.black.opacity(0.58))
    }

    // MARK: - Side-by-Side Compare Stage

    private func compareStage(secondaryGroup: IngestDisplayGroup, isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 8 : 12) {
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
        .padding(.horizontal, isCompact ? 10 : 62)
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
    private func mediaStage(isCompact: Bool) -> some View {
        let hPad: CGFloat = isCompact ? 10 : 60
        if item.mediaKind == .video {
            if let videoURL {
                VideoPlayerView(url: videoURL, applyDLogMLut: applyDLogMLut, controller: videoController)
                    .padding(.horizontal, hPad)
                    .padding(.vertical, isCompact ? 8 : 12)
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
                            .padding(.horizontal, hPad)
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
                .padding(.horizontal, hPad)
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

    private func bottomDecisionBar(isCompact: Bool) -> some View {
        HStack(spacing: isCompact ? 8 : 12) {
            ForEach(IngestDecision.allCases) { option in
                let isActive = decision == option
                let isInstantDeleteOption = (option == .deleteFromDevice && isInstantDeleteMode)
                let labelText: String = {
                    if isInstantDeleteOption {
                        return isCompact ? "Sofort löschen" : "Sofort löschen"
                    }
                    return isCompact ? option.shortLabel : option.label
                }()
                Button {
                    if isInstantDeleteOption {
                        onDeleteImmediately()
                    } else {
                        onDecisionChange(option)
                    }
                } label: {
                    HStack(spacing: isCompact ? 5 : 7) {
                        if isInstantDeleteOption && isDeletingCurrentItem {
                            ProgressView()
                                .controlSize(.mini)
                                .colorScheme(.dark)
                        } else {
                            Image(systemName: isInstantDeleteOption ? "trash.fill" : option.systemImage)
                        }
                        Text(labelText)
                            .font(isCompact ? .caption.weight(.medium) : .subheadline.weight(.medium))
                            .lineLimit(1)
                        if !isCompact {
                            Text(option.shortcutHint)
                                .font(.caption2.weight(.bold).monospaced())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.white.opacity((isActive || isInstantDeleteOption) ? 0.25 : 0.12), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, isCompact ? 10 : 14)
                    .padding(.vertical, isCompact ? 7 : 8)
                    .background(
                        isInstantDeleteOption
                            ? Color.red.opacity(0.86)
                            : (isActive ? option.tintColor : Color.white.opacity(0.12)),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder((isActive || isInstantDeleteOption) ? Color.white.opacity(0.45) : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isDeletingCurrentItem)
            }

            if !isInstantDeleteMode {
                Divider()
                    .frame(height: 20)
                    .overlay(.white.opacity(0.25))

                Button {
                    onDeleteImmediately()
                } label: {
                    HStack(spacing: isCompact ? 4 : 6) {
                        if isDeletingCurrentItem {
                            ProgressView()
                                .controlSize(.mini)
                                .colorScheme(.dark)
                        } else {
                            Image(systemName: "trash.fill")
                        }
                        if !isCompact {
                            Text("Sofort löschen")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text("⌘⌫")
                                .font(.caption2.weight(.bold).monospaced())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, isCompact ? 10 : 13)
                    .padding(.vertical, isCompact ? 7 : 8)
                    .background(Color.red.opacity(0.55), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.red.opacity(0.75), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isDeletingCurrentItem)
                .help("Dieses Medium sofort unwiderruflich von der Kamera löschen (⌘⌫)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCompact ? 10 : 14)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.58))
    }

    private func navArrowButton(systemImage: String, disabled: Bool, isCompact: Bool, action: @escaping () -> Void) -> some View {
        let size: CGFloat = isCompact ? 34 : 42
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(isCompact ? .body.weight(.semibold) : .title2.weight(.semibold))
                .foregroundStyle(.white.opacity(disabled ? 0.25 : 0.9))
                .frame(width: size, height: size)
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
                }
                isLoadingFullPreview = true
                let full = await ThumbnailService.shared.loadFullPhoto(for: sourceURL)
                guard !Task.isCancelled else { return }
                isLoadingFullPreview = false
                if let full {
                    displayImage = full
                    if showHistogramHUD,
                       let cg = full.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    {
                        let expectedID = item.id
                        Task.detached(priority: .utility) {
                            let input = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                            let hist = QualityAnalysisService.computeHistogram(for: input)
                            await MainActor.run {
                                if self.item.id == expectedID && self.showHistogramHUD {
                                    self.histogramData = hist
                                }
                            }
                        }
                    }
                    if showFocusPeaking,
                       let cg = full.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    {
                        let expectedID = item.id
                        Task.detached(priority: .userInitiated) {
                            let input = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                            let overlayCG = QuickEditService.focusPeakingOverlay(for: input)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                            await MainActor.run {
                                if self.item.id == expectedID && self.showFocusPeaking, let overlayCG {
                                    self.focusPeakingImage = NSImage(cgImage: overlayCG, size: NSSize(width: overlayCG.width, height: overlayCG.height))
                                }
                            }
                        }
                    }
                } else if displayImage == nil {
                    previewError = "Vorschau für «\(item.filename)» konnte nicht geladen werden."
                }
                if showHistogramHUD {
                    qualityMetrics = await QualityAnalysisService.shared.analyzePhoto(at: sourceURL)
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
