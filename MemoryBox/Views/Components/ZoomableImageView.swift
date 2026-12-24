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
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 6.0

    var body: some View {
        GeometryReader { geometry in
            let loupeTargetScale = computeTrue100Scale(in: geometry.size)

            ZStack(alignment: .bottomTrailing) {
                ZStack {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)

                    if let focusPeakingOverlay {
                        Image(nsImage: focusPeakingOverlay)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .opacity(0.88)
                            .allowsHitTesting(false)
                    }
                }
                .scaleEffect(scale)
                .offset(offset)
                .gesture(magnificationGesture)
                .gesture(dragGesture(in: geometry.size))
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if scale > 1.05 {
                            resetZoom()
                            isLoupe100Active = false
                        } else {
                            scale = loupeTargetScale
                            lastScale = loupeTargetScale
                            isLoupe100Active = true
                        }
                    }
                }

                zoomControlsOverlay(loupeTargetScale: loupeTargetScale)
                    .padding(14)
            }
            .clipped()
            .onChange(of: isLoupe100Active) { _, active in
                withAnimation(.easeInOut(duration: 0.18)) {
                    if active {
                        scale = loupeTargetScale
                        lastScale = loupeTargetScale
                    } else {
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

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let proposed = lastScale * value
                scale = min(maxScale, max(minScale, proposed))
                if scale <= 1.01 {
                    offset = .zero
                    lastOffset = .zero
                }
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.01 {
                    withAnimation(.easeOut(duration: 0.15)) {
                        resetZoom()
                        isLoupe100Active = false
                    }
                }
            }
    }

    private func dragGesture(in containerSize: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard scale > 1.01 else { return }
                let maxX = (containerSize.width * (scale - 1)) / 2
                let maxY = (containerSize.height * (scale - 1)) / 2
                let nextWidth = lastOffset.width + value.translation.width
                let nextHeight = lastOffset.height + value.translation.height
                offset = CGSize(
                    width: min(maxX, max(-maxX, nextWidth)),
                    height: min(maxY, max(-maxY, nextHeight))
                )
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func zoomControlsOverlay(loupeTargetScale: CGFloat) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    scale = max(minScale, scale / 1.4)
                    lastScale = scale
                    if scale <= 1.01 {
                        resetZoom()
                        isLoupe100Active = false
                    }
                }
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .disabled(scale <= minScale + 0.01)
            .help("Verkleinern")

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if scale > 1.05 {
                        resetZoom()
                        isLoupe100Active = false
                    } else {
                        scale = loupeTargetScale
                        lastScale = loupeTargetScale
                        isLoupe100Active = true
                    }
                }
            } label: {
                Text(scale > 1.05 ? "\(Int((scale * 100).rounded()))%" : "1:1 (Z)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 48)
            }
            .buttonStyle(.borderless)
            .help("100 %-Fokus-Loupe umschalten (Z)")

            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    scale = min(maxScale, scale * 1.4)
                    lastScale = scale
                }
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .disabled(scale >= maxScale - 0.01)
            .help("Vergrössern")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.66), in: Capsule())
    }

    private func resetZoom() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }
}
