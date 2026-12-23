import AppKit
import SwiftUI

struct ZoomableImageView: View {
    let image: NSImage
    let resetID: String

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 6.0

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(magnificationGesture)
                    .gesture(dragGesture(in: geometry.size))
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if scale > 1.05 {
                                resetZoom()
                            } else {
                                scale = 2.5
                                lastScale = 2.5
                            }
                        }
                    }

                zoomControlsOverlay
                    .padding(14)
            }
            .clipped()
        }
        .onChange(of: resetID) { _, _ in
            resetZoom()
        }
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

    private var zoomControlsOverlay: some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    scale = max(minScale, scale / 1.4)
                    lastScale = scale
                    if scale <= 1.01 {
                        resetZoom()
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
                    resetZoom()
                }
            } label: {
                Text("\(Int((scale * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 42)
            }
            .buttonStyle(.borderless)
            .help("Zoom zurücksetzen")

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
        .background(.black.opacity(0.6), in: Capsule())
    }

    private func resetZoom() {
        scale = 1.0
        lastScale = 1.0
        offset = .zero
        lastOffset = .zero
    }
}
