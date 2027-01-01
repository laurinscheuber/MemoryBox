import AppKit
import SwiftUI

struct ZoomableImageView: View {
    let image: NSImage
    let resetID: String
    var focusPeakingOverlay: NSImage? = nil
    @Binding var isLoupe100Active: Bool

    init(
        image: NSImage,
        resetID: String,
        focusPeakingOverlay: NSImage? = nil,
        isLoupe100Active: Binding<Bool> = .constant(false)
    ) {
        self.image = image
        self.resetID = resetID
        self.focusPeakingOverlay = focusPeakingOverlay
        self._isLoupe100Active = isLoupe100Active
    }

    @State private var scale: CGFloat = 1.0
    @State private var offset: CGSize = .zero

    // Gesture session anchors (always measured in untransformed stage coordinates)
    @State private var dragStartOffset: CGSize?
    @State private var pinchStartScale: CGFloat?
    @State private var pinchStartOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var hoverLocation: CGPoint?
    @State private var isHoveringStage: Bool = false

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 8.0

    var body: some View {
        GeometryReader { geometry in
            let stageSize = geometry.size
            let fittedSize = fittedImageSize(in: stageSize)
            let loupeTargetScale = computeTrue100Scale(in: stageSize)
            let panLimits = maxPanOffset(for: scale, fittedSize: fittedSize, in: stageSize)
            let canPan = scale > 1.005 && (panLimits.width > 0.5 || panLimits.height > 0.5)
            let showMinimap = canPan && stageSize.width >= 340 && stageSize.height >= 240

            ZStack {
                // 1. Rendered Photo & optional Focus-Peaking (non-hit-tested so transforms never warp gesture coordinates)
                ZStack {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: fittedSize.width, height: fittedSize.height)

                    if let focusPeakingOverlay {
                        Image(nsImage: focusPeakingOverlay)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .opacity(0.88)
                    }
                }
                .scaleEffect(scale, anchor: .center)
                .offset(offset)
                .allowsHitTesting(false)

                // 2. Untransformed Full-Stage Gesture Capture Surface (jitter-free 1:1 drag, pinch, double-click)
                Color.clear
                    .frame(width: stageSize.width, height: stageSize.height)
                    .contentShape(Rectangle())
                    .background(
                        ZoomScrollCursorOverlay(
                            canPan: canPan,
                            isDragging: isDragging,
                            isHovering: isHoveringStage,
                            onScrollPan: { dx, dy in
                                panBy(dx: dx, dy: dy, fittedSize: fittedSize, in: stageSize)
                            },
                            onScrollZoom: { factor, location in
                                zoom(
                                    to: scale * factor,
                                    around: location,
                                    fittedSize: fittedSize,
                                    in: stageSize,
                                    animated: false
                                )
                            }
                        )
                    )
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location):
                            hoverLocation = location
                            isHoveringStage = true
                        case .ended:
                            hoverLocation = nil
                            isHoveringStage = false
                        }
                    }
                    .gesture(dragGesture(fittedSize: fittedSize, in: stageSize))
                    .simultaneousGesture(magnifyGesture(fittedSize: fittedSize, in: stageSize))
                    .simultaneousGesture(
                        doubleTapGesture(
                            loupeTargetScale: loupeTargetScale,
                            fittedSize: fittedSize,
                            in: stageSize
                        )
                    )

                // 3. Interactive Minimap Navigator (bottom-left when zoomed in)
                if showMinimap {
                    VStack {
                        Spacer()
                        HStack {
                            minimapNavigator(fittedSize: fittedSize, stageSize: stageSize)
                                .padding(14)
                            Spacer()
                        }
                    }
                    .transition(.opacity)
                }

                // 4. Zoom Controls Pill (bottom-right)
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        zoomControlsOverlay(
                            loupeTargetScale: loupeTargetScale,
                            fittedSize: fittedSize,
                            stageSize: stageSize,
                            canPan: canPan
                        )
                        .padding(14)
                    }
                }
            }
            .frame(width: stageSize.width, height: stageSize.height)
            .clipped()
            .onChange(of: stageSize) { _, newSize in
                let newFitted = fittedImageSize(in: newSize)
                offset = clampedOffset(offset, scale: scale, fittedSize: newFitted, in: newSize)
            }
            .onChange(of: isLoupe100Active) { _, active in
                if active {
                    if scale <= 1.05 {
                        let anchor = hoverLocation ?? CGPoint(x: stageSize.width / 2, y: stageSize.height / 2)
                        zoom(
                            to: loupeTargetScale,
                            around: anchor,
                            fittedSize: fittedSize,
                            in: stageSize,
                            animated: true
                        )
                    }
                } else if scale > 1.01 {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        resetZoom()
                    }
                }
            }
        }
        .onChange(of: resetID) { _, _ in
            resetZoom()
            isLoupe100Active = false
        }
    }

    // MARK: - Geometry & Coordinate Math

    private var effectiveImageAspectSize: CGSize {
        if image.size.width > 0 && image.size.height > 0 {
            return image.size
        }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           cg.width > 0, cg.height > 0
        {
            return CGSize(width: cg.width, height: cg.height)
        }
        return CGSize(width: 1, height: 1)
    }

    private func fittedImageSize(in containerSize: CGSize) -> CGSize {
        let raw = effectiveImageAspectSize
        guard raw.width > 0, raw.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return containerSize
        }
        let fit = min(containerSize.width / raw.width, containerSize.height / raw.height)
        return CGSize(width: raw.width * fit, height: raw.height * fit)
    }

    private func maxPanOffset(for targetScale: CGFloat, fittedSize: CGSize, in containerSize: CGSize) -> CGSize {
        guard targetScale > 1.001 else { return .zero }
        let maxX = max(0, (fittedSize.width * targetScale - containerSize.width) / 2)
        let maxY = max(0, (fittedSize.height * targetScale - containerSize.height) / 2)
        return CGSize(width: maxX, height: maxY)
    }

    private func clampedOffset(
        _ proposed: CGSize,
        scale targetScale: CGFloat,
        fittedSize: CGSize,
        in containerSize: CGSize
    ) -> CGSize {
        let limits = maxPanOffset(for: targetScale, fittedSize: fittedSize, in: containerSize)
        return CGSize(
            width: min(limits.width, max(-limits.width, proposed.width)),
            height: min(limits.height, max(-limits.height, proposed.height))
        )
    }

    /// Computes the exact new offset so the image pixel under `anchor` stays pinned under `anchor`
    /// while scaling from `fromScale` to `toScale`.
    private func anchoredOffset(
        fromScale: CGFloat,
        fromOffset: CGSize,
        toScale: CGFloat,
        anchor: CGPoint,
        fittedSize: CGSize,
        in containerSize: CGSize
    ) -> CGSize {
        guard toScale > 1.005, fromScale > 0 else { return .zero }
        let ratio = toScale / fromScale
        let px = anchor.x - containerSize.width / 2
        let py = anchor.y - containerSize.height / 2
        let rawOffset = CGSize(
            width: fromOffset.width * ratio + px * (1 - ratio),
            height: fromOffset.height * ratio + py * (1 - ratio)
        )
        return clampedOffset(rawOffset, scale: toScale, fittedSize: fittedSize, in: containerSize)
    }

    private func computeTrue100Scale(in containerSize: CGSize) -> CGFloat {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              containerSize.width > 10, containerSize.height > 10
        else {
            return 2.6
        }
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelW = CGFloat(cg.width) / backingScale
        let pixelH = CGFloat(cg.height) / backingScale
        let fitScale = min(containerSize.width / max(1, pixelW), containerSize.height / max(1, pixelH))
        let oneToOne = fitScale > 0 ? (1.0 / fitScale) : 2.6
        return min(maxScale, max(2.2, oneToOne))
    }

    // MARK: - Zoom & Pan Actions

    private func zoom(
        to proposedScale: CGFloat,
        around anchor: CGPoint,
        fittedSize: CGSize,
        in containerSize: CGSize,
        animated: Bool
    ) {
        let clampedScale = min(maxScale, max(minScale, proposedScale))
        let apply = {
            if clampedScale <= 1.01 {
                resetZoom()
                isLoupe100Active = false
            } else {
                let nextOffset = anchoredOffset(
                    fromScale: scale,
                    fromOffset: offset,
                    toScale: clampedScale,
                    anchor: anchor,
                    fittedSize: fittedSize,
                    in: containerSize
                )
                scale = clampedScale
                offset = nextOffset
            }
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.18)) {
                apply()
            }
        } else {
            apply()
        }
    }

    private func panBy(dx: CGFloat, dy: CGFloat, fittedSize: CGSize, in containerSize: CGSize) {
        guard scale > 1.005 else { return }
        let proposed = CGSize(width: offset.width + dx, height: offset.height + dy)
        offset = clampedOffset(proposed, scale: scale, fittedSize: fittedSize, in: containerSize)
    }

    private func resetZoom() {
        scale = 1.0
        offset = .zero
        dragStartOffset = nil
        pinchStartScale = nil
        pinchStartOffset = .zero
        isDragging = false
    }

    // MARK: - Gestures (All in Untransformed Stage Space)

    private func dragGesture(fittedSize: CGSize, in containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .onChanged { value in
                guard scale > 1.005 else { return }
                let baseOffset: CGSize
                if let existing = dragStartOffset {
                    baseOffset = existing
                } else {
                    dragStartOffset = offset
                    baseOffset = offset
                    isDragging = true
                }
                let proposed = CGSize(
                    width: baseOffset.width + value.translation.width,
                    height: baseOffset.height + value.translation.height
                )
                offset = clampedOffset(proposed, scale: scale, fittedSize: fittedSize, in: containerSize)
            }
            .onEnded { _ in
                dragStartOffset = nil
                isDragging = false
            }
    }

    private func magnifyGesture(fittedSize: CGSize, in containerSize: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let startScale: CGFloat
                let startOffset: CGSize
                if let existing = pinchStartScale {
                    startScale = existing
                    startOffset = pinchStartOffset
                } else {
                    pinchStartScale = scale
                    pinchStartOffset = offset
                    startScale = scale
                    startOffset = offset
                }

                let proposed = min(maxScale, max(minScale, startScale * value.magnification))
                scale = proposed
                if proposed <= 1.01 {
                    offset = .zero
                } else {
                    offset = anchoredOffset(
                        fromScale: startScale,
                        fromOffset: startOffset,
                        toScale: proposed,
                        anchor: value.startLocation,
                        fittedSize: fittedSize,
                        in: containerSize
                    )
                }
            }
            .onEnded { _ in
                pinchStartScale = nil
                if scale <= 1.01 {
                    withAnimation(.easeOut(duration: 0.15)) {
                        resetZoom()
                        isLoupe100Active = false
                    }
                }
            }
    }

    private func doubleTapGesture(
        loupeTargetScale: CGFloat,
        fittedSize: CGSize,
        in containerSize: CGSize
    ) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                if scale > 1.05 {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        resetZoom()
                        isLoupe100Active = false
                    }
                } else {
                    zoom(
                        to: loupeTargetScale,
                        around: value.location,
                        fittedSize: fittedSize,
                        in: containerSize,
                        animated: true
                    )
                    isLoupe100Active = true
                }
            }
    }

    // MARK: - Interactive Minimap Navigator

    private func minimapNavigator(fittedSize: CGSize, stageSize: CGSize) -> some View {
        let maxW: CGFloat = 122
        let maxH: CGFloat = 84
        let raw = effectiveImageAspectSize
        let aspect = raw.width / max(1, raw.height)
        let miniSize: CGSize = aspect >= (maxW / maxH)
            ? CGSize(width: maxW, height: maxW / aspect)
            : CGSize(width: maxH * aspect, height: maxH)

        let scaledW = max(1, fittedSize.width * scale)
        let scaledH = max(1, fittedSize.height * scale)

        let visWFrac = min(1.0, stageSize.width / scaledW)
        let visHFrac = min(1.0, stageSize.height / scaledH)
        let centerXFrac = min(1.0 - visWFrac / 2, max(visWFrac / 2, 0.5 - offset.width / scaledW))
        let centerYFrac = min(1.0 - visHFrac / 2, max(visHFrac / 2, 0.5 - offset.height / scaledH))

        let boxW = max(10, miniSize.width * visWFrac)
        let boxH = max(10, miniSize.height * visHFrac)
        let boxX = miniSize.width * centerXFrac
        let boxY = miniSize.height * centerYFrac

        return ZStack {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: miniSize.width, height: miniSize.height)
                .opacity(0.82)

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .overlay(
                    Rectangle()
                        .strokeBorder(Color.white, lineWidth: 1.5)
                        .shadow(color: .black.opacity(0.75), radius: 1.5)
                )
                .frame(width: boxW, height: boxH)
                .position(x: boxX, y: boxY)
                .allowsHitTesting(false)
        }
        .frame(width: miniSize.width, height: miniSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(4)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(.white.opacity(0.24), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    let nx = min(1, max(0, (value.location.x - 4) / max(1, miniSize.width)))
                    let ny = min(1, max(0, (value.location.y - 4) / max(1, miniSize.height)))
                    let proposed = CGSize(
                        width: (0.5 - nx) * scaledW,
                        height: (0.5 - ny) * scaledH
                    )
                    offset = clampedOffset(proposed, scale: scale, fittedSize: fittedSize, in: stageSize)
                }
        )
        .help("Klicken oder ziehen, um direkt an eine andere Stelle im Foto zu springen")
    }

    // MARK: - Zoom Controls Pill

    private func zoomControlsOverlay(
        loupeTargetScale: CGFloat,
        fittedSize: CGSize,
        stageSize: CGSize,
        canPan: Bool
    ) -> some View {
        let stageCenter = CGPoint(x: stageSize.width / 2, y: stageSize.height / 2)
        return HStack(spacing: 6) {
            if canPan && stageSize.width >= 480 {
                HStack(spacing: 4) {
                    Image(systemName: "hand.draw")
                        .font(.caption2)
                    Text("Ziehen")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.trailing, 2)
            }

            Button {
                zoom(
                    to: scale / 1.4,
                    around: stageCenter,
                    fittedSize: fittedSize,
                    in: stageSize,
                    animated: true
                )
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .disabled(scale <= minScale + 0.01)
            .help("Verkleinern (oder ⌥ + Scrollen)")

            Button {
                if scale > 1.05 {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        resetZoom()
                        isLoupe100Active = false
                    }
                } else {
                    zoom(
                        to: loupeTargetScale,
                        around: stageCenter,
                        fittedSize: fittedSize,
                        in: stageSize,
                        animated: true
                    )
                    isLoupe100Active = true
                }
            } label: {
                Text(scale > 1.05 ? "\(Int((scale * 100).rounded()))%" : "1:1 (Z)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 48)
            }
            .buttonStyle(.borderless)
            .help(scale > 1.05 ? "Auf Fenstergrösse zurücksetzen (Z oder Doppelklick)" : "100 %-Fokus-Loupe umschalten (Z oder Doppelklick auf Stelle)")

            Button {
                zoom(
                    to: scale * 1.4,
                    around: stageCenter,
                    fittedSize: fittedSize,
                    in: stageSize,
                    animated: true
                )
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .disabled(scale >= maxScale - 0.01)
            .help("Vergrössern (oder ⌥ + Scrollen)")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.68), in: Capsule())
    }
}

// MARK: - AppKit Scroll-to-Pan / Option-Scroll-to-Zoom & Hand Cursor Helper

private struct ZoomScrollCursorOverlay: NSViewRepresentable {
    let canPan: Bool
    let isDragging: Bool
    let isHovering: Bool
    let onScrollPan: (CGFloat, CGFloat) -> Void
    let onScrollZoom: (CGFloat, CGPoint) -> Void

    func makeNSView(context: Context) -> ZoomInteractionNSView {
        let view = ZoomInteractionNSView(frame: .zero)
        view.update(
            canPan: canPan,
            isDragging: isDragging,
            isHovering: isHovering,
            onScrollPan: onScrollPan,
            onScrollZoom: onScrollZoom
        )
        return view
    }

    func updateNSView(_ nsView: ZoomInteractionNSView, context: Context) {
        nsView.update(
            canPan: canPan,
            isDragging: isDragging,
            isHovering: isHovering,
            onScrollPan: onScrollPan,
            onScrollZoom: onScrollZoom
        )
    }

    static func dismantleNSView(_ nsView: ZoomInteractionNSView, coordinator: ()) {
        nsView.uninstallMonitor()
    }
}

private final class ZoomInteractionNSView: NSView {
    private var canPan: Bool = false
    private var isDragging: Bool = false
    private var isHovering: Bool = false
    private var onScrollPan: ((CGFloat, CGFloat) -> Void)?
    private var onScrollZoom: ((CGFloat, CGPoint) -> Void)?
    nonisolated(unsafe) private var scrollMonitor: Any?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Pass all mouse clicks/drags straight through to SwiftUI gestures
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
            window?.invalidateCursorRects(for: self)
        } else {
            uninstallMonitor()
        }
    }

    override func resetCursorRects() {
        discardCursorRects()
        if isDragging {
            addCursorRect(bounds, cursor: .closedHand)
        } else if canPan {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    func update(
        canPan: Bool,
        isDragging: Bool,
        isHovering: Bool,
        onScrollPan: @escaping (CGFloat, CGFloat) -> Void,
        onScrollZoom: @escaping (CGFloat, CGPoint) -> Void
    ) {
        let cursorChanged = (self.canPan != canPan) || (self.isDragging != isDragging)
        let wasDragging = self.isDragging
        let wasPanning = self.canPan

        self.canPan = canPan
        self.isDragging = isDragging
        self.isHovering = isHovering
        self.onScrollPan = onScrollPan
        self.onScrollZoom = onScrollZoom

        if cursorChanged {
            window?.invalidateCursorRects(for: self)
            if isHovering || wasDragging {
                if isDragging {
                    NSCursor.closedHand.set()
                } else if canPan {
                    NSCursor.openHand.set()
                } else if wasPanning || wasDragging {
                    NSCursor.arrow.set()
                }
            }
        }
    }

    private func installMonitorIfNeeded() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollWheel(event)
        }
    }

    func uninstallMonitor() {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
        }
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        guard let window = self.window, window.isKeyWindow, event.window === window else {
            return event
        }
        let localPt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPt) else {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        let isZoomModifier = modifiers.contains(.option) || modifiers.contains(.command)

        if isZoomModifier {
            let rawY = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY * 12.0)
            let normalizedY = event.isDirectionInvertedFromDevice ? -rawY : rawY
            guard abs(normalizedY) > 0.01 else { return nil }
            let factor = exp(min(0.35, max(-0.35, normalizedY * 0.012)))
            onScrollZoom?(factor, localPt)
            return nil
        }

        guard canPan else { return event }
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 14.0
        let dx = event.scrollingDeltaX * multiplier
        let dy = event.scrollingDeltaY * multiplier
        guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return nil }
        onScrollPan?(dx, dy)
        return nil
    }

    deinit {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}
