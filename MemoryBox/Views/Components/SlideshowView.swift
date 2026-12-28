import AppKit
import AVFoundation
import SwiftUI

struct SlideshowRequest: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let days: [DayGroup]
    let startingItemID: String?

    init(title: String, days: [DayGroup], startingItemID: String? = nil) {
        self.title = title
        self.days = days
        self.startingItemID = startingItemID
    }
}

private enum SlideshowSlide: Identifiable, Equatable {
    case dayCard(
        id: String,
        dayNumber: Int,
        formattedDate: String,
        location: String,
        title: String,
        note: String,
        coverItem: LibraryMediaItem?
    )
    case media(
        id: String,
        item: LibraryMediaItem,
        dayNumber: Int,
        formattedDate: String,
        location: String,
        note: String
    )

    var id: String {
        switch self {
        case .dayCard(let id, _, _, _, _, _, _): return id
        case .media(let id, _, _, _, _, _): return id
        }
    }
}

struct SlideshowView: View {
    let request: SlideshowRequest
    let tripStore: TripStore
    let onClose: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var currentIndex: Int = 0
    @State private var isPlaying: Bool = true
    @State private var includeVideos: Bool = true
    @State private var showDayCards: Bool = true
    @State private var kenBurnsEnabled: Bool = true
    @State private var secondsPerPhoto: Double = 4.5
    @State private var showControls: Bool = true
    @State private var currentImage: NSImage?
    @State private var dayCardBackdrop: NSImage?
    @State private var kenBurnsActive: Bool = false
    @State private var videoController = VideoPlaybackController()
    @State private var timerTask: Task<Void, Never>?
    @State private var hudHideTask: Task<Void, Never>?
    @State private var prefetchTask: Task<Void, Never>?
    @State private var didEnterFullscreenByUs: Bool = false

    private var slides: [SlideshowSlide] {
        var list: [SlideshowSlide] = []
        let showCards = showDayCards && request.days.count > 1

        for day in request.days {
            let dayNum = tripStore.chronologicalDayNumberByKey[day.dayKey] ?? 1
            let meta = tripStore.dayMetadata(for: day.dayKey)
            let filteredItems = includeVideos ? day.items : day.items.filter { $0.mediaKind == .photo }
            guard !filteredItems.isEmpty else { continue }

            if showCards {
                let cover = filteredItems.first { $0.mediaKind == .photo } ?? filteredItems.first
                list.append(
                    .dayCard(
                        id: "daycard:\(day.dayKey)",
                        dayNumber: dayNum,
                        formattedDate: day.formattedDate,
                        location: meta.location,
                        title: meta.title,
                        note: meta.note,
                        coverItem: cover
                    )
                )
            }

            for item in filteredItems {
                let itemNote = tripStore.itemMetadata(for: item.relativePath).note
                list.append(
                    .media(
                        id: "media:\(item.id)",
                        item: item,
                        dayNumber: dayNum,
                        formattedDate: day.formattedDate,
                        location: meta.location,
                        note: itemNote
                    )
                )
            }
        }
        return list
    }

    private var currentSlide: SlideshowSlide? {
        guard slides.indices.contains(currentIndex) else { return slides.first }
        return slides[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let slide = currentSlide {
                slideStage(slide)
                    .id(slide.id)
                    .transition(.opacity.animation(.easeInOut(duration: 0.55)))
            } else {
                emptySlidesView
            }

            if showControls {
                controlsOverlay
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealControlsTemporarily()
            case .ended:
                break
            }
        }
        .onAppear {
            KeyboardFocusHelper.resignTextFocus()
            jumpToStartingSlideIfNeeded()
            revealControlsTemporarily()
        }
        .onDisappear {
            timerTask?.cancel()
            hudHideTask?.cancel()
            prefetchTask?.cancel()
            if didEnterFullscreenByUs, let win = NSApp.keyWindow, win.styleMask.contains(.fullScreen) {
                win.toggleFullScreen(nil)
            }
        }
        .task(id: currentSlide?.id ?? "none") {
            await loadCurrentSlide()
        }
        .onChange(of: isPlaying) { _, _ in
            restartAutoAdvanceTimer()
        }
        .onChange(of: secondsPerPhoto) { _, _ in
            restartAutoAdvanceTimer()
        }
        .onChange(of: includeVideos) { _, _ in
            clampIndex()
        }
        .onChange(of: showDayCards) { _, _ in
            clampIndex()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { _ in
            if isPlaying, case .media(_, let item, _, _, _, _) = currentSlide, item.mediaKind == .video {
                advance(by: 1)
            }
        }
        .onKeyboardCommand(enabled: true) { command in
            handleShortcut(command)
        }
    }

    // MARK: - Slide Stage

    @ViewBuilder
    private func slideStage(_ slide: SlideshowSlide) -> some View {
        switch slide {
        case .dayCard(_, let dayNumber, let formattedDate, let location, let title, let note, _):
            dayCardStage(
                dayNumber: dayNumber,
                formattedDate: formattedDate,
                location: location,
                title: title,
                note: note
            )

        case .media(_, let item, let dayNumber, let formattedDate, let location, let note):
            mediaSlideStage(
                item: item,
                dayNumber: dayNumber,
                formattedDate: formattedDate,
                location: location,
                note: note
            )
        }
    }

    private func dayCardStage(
        dayNumber: Int,
        formattedDate: String,
        location: String,
        title: String,
        note: String
    ) -> some View {
        ZStack {
            if let backdrop = dayCardBackdrop {
                Image(nsImage: backdrop)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(kenBurnsEnabled && kenBurnsActive ? 1.07 : 1.01)
                    .animation(.linear(duration: 3.6), value: kenBurnsActive)
                    .blur(radius: 18)
                    .opacity(0.32)
                    .ignoresSafeArea()
            } else {
                theme.heroGradient.opacity(0.42).ignoresSafeArea()
            }

            VStack(spacing: 14) {
                Text("TAG \(dayNumber)")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(2.2)
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(theme.accent, in: Capsule())

                Text(formattedDate)
                    .font(theme.heroTitleFont(size: 40))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                if !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "mappin.and.ellipse")
                            .foregroundStyle(theme.accent)
                        Text(location)
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }

                if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.top, 2)
                }

                if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(note)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                        .lineLimit(4)
                        .padding(.top, 4)
                }
            }
            .padding(40)
        }
    }

    private func mediaSlideStage(
        item: LibraryMediaItem,
        dayNumber: Int,
        formattedDate: String,
        location: String,
        note: String
    ) -> some View {
        ZStack {
            if item.mediaKind == .video {
                Group {
                    if let assetID = item.applePhotosAssetID {
                        VideoPlayerView(applePhotosAssetID: assetID, controller: videoController)
                    } else {
                        VideoPlayerView(url: item.url, controller: videoController)
                    }
                }
                .padding(.vertical, 44)
                .padding(.horizontal, 24)
            } else if let currentImage {
                GeometryReader { geo in
                    Image(nsImage: currentImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(kenBurnsEnabled && kenBurnsActive ? 1.055 : 1.0)
                        .animation(.linear(duration: secondsPerPhoto + 0.6), value: kenBurnsActive)
                }
                .clipped()
            } else {
                ProgressView()
                    .controlSize(.large)
                    .colorScheme(.dark)
            }

            // Subtle cinematic lower-left caption (auto-fades cleanly)
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Tag \(dayNumber)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(theme.onAccent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(theme.accent, in: Capsule())

                            Text(location.isEmpty ? formattedDate : "\(location) · \(formattedDate)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                        }

                        if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.86))
                                .lineLimit(2)
                                .shadow(color: .black.opacity(0.75), radius: 3, y: 1)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 26)
                .padding(.bottom, showControls ? 76 : 26)
                .background(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.62)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 150)
                    .allowsHitTesting(false),
                    alignment: .bottom
                )
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Auto-Hiding Cinematic HUD

    private var controlsOverlay: some View {
        VStack {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("\(min(currentIndex + 1, max(1, slides.count))) / \(slides.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                }

                Spacer()

                Button {
                    toggleFullscreenWindow()
                } label: {
                    Label("Vollbild", systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Fenster-Vollbild umschalten (F)")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Diashow beenden (Esc)")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(
                LinearGradient(colors: [.black.opacity(0.68), .clear], startPoint: .top, endPoint: .bottom)
            )

            Spacer()

            HStack(spacing: 12) {
                Button {
                    advance(by: -1)
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(currentIndex <= 0)

                Button {
                    togglePlayPause()
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.headline)
                        .foregroundStyle(theme.onAccent)
                        .frame(width: 42, height: 42)
                        .background(theme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Abspielen / Pausieren (Leertaste)")

                Button {
                    advance(by: 1)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(currentIndex >= slides.count - 1)

                Divider()
                    .frame(height: 20)
                    .overlay(.white.opacity(0.25))

                Picker("Tempo", selection: $secondsPerPhoto) {
                    Text("3s").tag(3.0)
                    Text("4.5s").tag(4.5)
                    Text("7s").tag(7.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 124)

                Button {
                    kenBurnsEnabled.toggle()
                } label: {
                    Text("Ken Burns")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(kenBurnsEnabled ? theme.onAccent : .white.opacity(0.8))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(kenBurnsEnabled ? theme.accent : .white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    includeVideos.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "video.fill")
                        Text("Videos")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(includeVideos ? theme.onAccent : .white.opacity(0.8))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(includeVideos ? theme.accent : .white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)

                if request.days.count > 1 {
                    Button {
                        showDayCards.toggle()
                    } label: {
                        Text("Tageskarten")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(showDayCards ? theme.onAccent : .white.opacity(0.8))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(showDayCards ? theme.accent : .white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
            .environment(\.colorScheme, .dark)
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
            .padding(.bottom, 20)
        }
    }

    private var emptySlidesView: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundStyle(.white.opacity(0.6))
            Text("Keine Medien für die Diashow vorhanden.")
                .foregroundStyle(.white.opacity(0.85))
            Button("Schliessen") { onClose() }
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Playback & Prefetching

    private func jumpToStartingSlideIfNeeded() {
        guard let startID = request.startingItemID else {
            currentIndex = 0
            return
        }
        if let idx = slides.firstIndex(where: { $0.id == "media:\(startID)" }) {
            currentIndex = idx
        } else {
            currentIndex = 0
        }
    }

    private func clampIndex() {
        if slides.isEmpty {
            currentIndex = 0
        } else {
            currentIndex = max(0, min(slides.count - 1, currentIndex))
        }
    }

    private func loadCurrentSlide() async {
        kenBurnsActive = false
        timerTask?.cancel()
        prefetchTask?.cancel()

        guard let slide = currentSlide else { return }

        switch slide {
        case .dayCard(_, _, _, _, _, _, let coverItem):
            currentImage = nil
            dayCardBackdrop = nil
            if let coverItem {
                dayCardBackdrop = await ThumbnailService.shared.loadThumbnail(for: coverItem, maxPixelSize: 480)
            }
            guard !Task.isCancelled else { return }
            kenBurnsActive = true
            prefetchUpcomingPhotos()
            restartAutoAdvanceTimer()

        case .media(_, let item, _, _, _, _):
            dayCardBackdrop = nil
            if item.mediaKind == .video {
                currentImage = nil
                // Start video automatically when playing slideshow
                if isPlaying {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    if isPlaying && !videoController.isPlaying {
                        videoController.togglePlayPause()
                    }
                }
                prefetchUpcomingPhotos()
                return
            }

            if let cachedFull = ThumbnailService.shared.cachedFullPhoto(for: item) {
                currentImage = applyQuickEditIfNeeded(cachedFull, for: item)
            } else {
                if let thumb = ThumbnailService.shared.cachedThumbnail(for: item, maxPixelSize: 360) {
                    currentImage = thumb
                }
                if let full = await ThumbnailService.shared.loadFullPhoto(for: item) {
                    guard !Task.isCancelled else { return }
                    currentImage = applyQuickEditIfNeeded(full, for: item)
                }
            }
            guard !Task.isCancelled else { return }
            kenBurnsActive = true
            prefetchUpcomingPhotos()
            restartAutoAdvanceTimer()
        }
    }

    private func applyQuickEditIfNeeded(_ image: NSImage, for item: LibraryMediaItem) -> NSImage {
        let edit = tripStore.editState(for: item.relativePath)
        guard !edit.isIdentity else { return image }
        return QuickEditService.applyEdits(edit, to: image)
    }

    private func prefetchUpcomingPhotos() {
        prefetchTask?.cancel()
        var upcoming: [LibraryMediaItem] = []
        for offset in 1...2 {
            let nextIdx = currentIndex + offset
            guard slides.indices.contains(nextIdx) else { continue }
            if case .media(_, let item, _, _, _, _) = slides[nextIdx], item.mediaKind == .photo {
                upcoming.append(item)
            }
        }
        guard !upcoming.isEmpty else { return }
        prefetchTask = Task(priority: .utility) {
            for photo in upcoming {
                if Task.isCancelled { break }
                await ThumbnailService.shared.prefetchFullPhoto(for: photo)
            }
        }
    }

    private func restartAutoAdvanceTimer() {
        timerTask?.cancel()
        guard isPlaying, let slide = currentSlide else { return }

        let delaySeconds: Double
        switch slide {
        case .dayCard:
            delaySeconds = 3.2
        case .media(_, let item, _, _, _, _):
            if item.mediaKind == .video {
                // Videos advance on AVPlayerItemDidPlayToEndTime
                return
            }
            delaySeconds = secondsPerPhoto
        }

        timerTask = Task {
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, isPlaying else { return }
            if currentIndex + 1 < slides.count {
                advance(by: 1)
            } else {
                isPlaying = false
                showControls = true
            }
        }
    }

    private func advance(by delta: Int) {
        guard !slides.isEmpty else { return }
        let next = max(0, min(slides.count - 1, currentIndex + delta))
        if next != currentIndex {
            withAnimation(.easeInOut(duration: 0.4)) {
                currentIndex = next
            }
        }
    }

    private func togglePlayPause() {
        isPlaying.toggle()
        if case .media(_, let item, _, _, _, _) = currentSlide, item.mediaKind == .video {
            videoController.togglePlayPause()
        }
        revealControlsTemporarily()
    }

    private func toggleFullscreenWindow() {
        guard let window = NSApp.keyWindow else { return }
        let wasFull = window.styleMask.contains(.fullScreen)
        if !wasFull { didEnterFullscreenByUs = true }
        window.toggleFullScreen(nil)
    }

    private func revealControlsTemporarily() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls = true
        }
        hudHideTask?.cancel()
        hudHideTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled, isPlaying else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                showControls = false
            }
        }
    }

    private func handleShortcut(_ command: KeyCommand) -> Bool {
        revealControlsTemporarily()
        switch command {
        case .escape:
            onClose()
            return true
        case .space, .returnKey:
            togglePlayPause()
            return true
        case .rightArrow, .downArrow:
            advance(by: 1)
            return true
        case .leftArrow, .upArrow:
            advance(by: -1)
            return true
        case .character("f"):
            toggleFullscreenWindow()
            return true
        default:
            return false
        }
    }
}
