import SwiftUI

struct HistogramHUDView: View {
    let data: ImageHistogramData
    let quality: PhotoQualityMetrics?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("HISTOGRAMM")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                if let quality {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(quality.isBlurry ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)
                        Text("Schärfe \(quality.sharpnessPercent)%")
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
            }

            Canvas { context, size in
                drawChannel(data.red, color: .red.opacity(0.55), in: context, size: size)
                drawChannel(data.green, color: .green.opacity(0.55), in: context, size: size)
                drawChannel(data.blue, color: .blue.opacity(0.55), in: context, size: size)
                drawStroke(data.luminance, color: .white.opacity(0.88), in: context, size: size)
            }
            .frame(width: 210, height: 66)

            HStack {
                Text(String(format: "Tiefen %.1f%%", data.clippedShadowsPct))
                    .foregroundStyle(data.clippedShadowsPct > 5 ? .orange : .white.opacity(0.65))
                Spacer()
                Text(String(format: "Lichter %.1f%%", data.clippedHighlightsPct))
                    .foregroundStyle(data.clippedHighlightsPct > 5 ? .orange : .white.opacity(0.65))
            }
            .font(.system(size: 9, design: .monospaced))
        }
        .padding(10)
        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 1)
        )
    }

    private func drawChannel(_ values: [Double], color: Color, in context: GraphicsContext, size: CGSize) {
        guard values.count > 1 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        let stepX = size.width / CGFloat(values.count - 1)
        for (idx, val) in values.enumerated() {
            let x = CGFloat(idx) * stepX
            let y = size.height - CGFloat(val) * size.height
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }

    private func drawStroke(_ values: [Double], color: Color, in context: GraphicsContext, size: CGSize) {
        guard values.count > 1 else { return }
        var path = Path()
        let stepX = size.width / CGFloat(values.count - 1)
        for (idx, val) in values.enumerated() {
            let x = CGFloat(idx) * stepX
            let y = size.height - CGFloat(val) * size.height
            if idx == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.stroke(path, with: .color(color), lineWidth: 1.2)
    }
}
