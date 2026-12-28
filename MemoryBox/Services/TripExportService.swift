import AppKit
import CoreGraphics
import Foundation
import ImageIO

enum TripExportFilter: String, CaseIterable, Identifiable, Sendable {
    case favoritesOnly
    case fourStarsPlus
    case allPhotos

    var id: String { rawValue }

    var label: String {
        switch self {
        case .favoritesOnly: return "Nur Favoriten"
        case .fourStarsPlus: return "Ab 4 Sterne (★★★★+)"
        case .allPhotos: return "Alle Fotos"
        }
    }
}

struct TripExportDayPayload: Sendable {
    let dayNumber: Int
    let dayKey: String
    let formattedDate: String
    let location: String
    let title: String
    let note: String
    let photos: [(item: LibraryMediaItem, note: String, editState: PhotoEditState)]
}

struct TripExportSnapshot: Sendable {
    let tripName: String
    let dateRangeText: String
    let coverImageURL: URL?
    let coverApplePhotosAssetID: String?
    let theme: ResolvedAppTheme
    let days: [TripExportDayPayload]
    let totalMappedStops: Int
    let gpxDistanceKm: Double

    init(
        tripName: String,
        dateRangeText: String,
        coverImageURL: URL?,
        coverApplePhotosAssetID: String? = nil,
        theme: ResolvedAppTheme,
        days: [TripExportDayPayload],
        totalMappedStops: Int,
        gpxDistanceKm: Double
    ) {
        self.tripName = tripName
        self.dateRangeText = dateRangeText
        self.coverImageURL = coverImageURL
        self.coverApplePhotosAssetID = coverApplePhotosAssetID
        self.theme = theme
        self.days = days
        self.totalMappedStops = totalMappedStops
        self.gpxDistanceKm = gpxDistanceKm
    }
}

enum TripExportService {
    // MARK: - 1. Print-Ready PDF Travel Book (A4 Landscape, Theme-Styled)

    nonisolated static func exportPDFBook(
        snapshot: TripExportSnapshot,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            var pageRect = CGRect(x: 0, y: 0, width: 842, height: 595) // A4 Landscape (72pt)
            guard let pdfContext = CGContext(destinationURL as CFURL, mediaBox: &pageRect, nil) else {
                throw NSError(
                    domain: "MemoryBox.Export",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "PDF-Datei konnte nicht erstellt werden."]
                )
            }

            let theme = snapshot.theme
            let isDark = theme.isDark
            let bgColor = NSColor(red: theme.canvasRGB.r, green: theme.canvasRGB.g, blue: theme.canvasRGB.b, alpha: 1)
            let cardColor = NSColor(red: theme.cardRGB.r, green: theme.cardRGB.g, blue: theme.cardRGB.b, alpha: 1)
            let accentColor = NSColor(red: theme.primaryRGB.r, green: theme.primaryRGB.g, blue: theme.primaryRGB.b, alpha: 1)
            let deepColor = NSColor(red: theme.deepRGB.r, green: theme.deepRGB.g, blue: theme.deepRGB.b, alpha: 1)
            let textColor = isDark ? NSColor(white: 0.94, alpha: 1) : NSColor(red: 0.13, green: 0.12, blue: 0.11, alpha: 1)
            let mutedColor = isDark ? NSColor(white: 0.68, alpha: 1) : NSColor(red: 0.40, green: 0.38, blue: 0.36, alpha: 1)

            func drawInNSGraphicsContext(_ block: () -> Void) {
                let nsCtx = NSGraphicsContext(cgContext: pdfContext, flipped: false)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = nsCtx
                block()
                NSGraphicsContext.restoreGraphicsState()
            }

            let headingFontName: String = switch theme.style {
            case .editorial: "Georgia-Bold"
            case .analog: "Menlo-Bold"
            case .darkroom, .atelier: "HelveticaNeue-Bold"
            }

            func headingFont(_ size: CGFloat) -> NSFont {
                NSFont(name: headingFontName, size: size) ?? NSFont.boldSystemFont(ofSize: size)
            }

            onProgress(0.05, "Erstelle Deckblatt…")
            let coverCG = await Self.loadCoverCGImageAsync(
                url: snapshot.coverImageURL,
                assetID: snapshot.coverApplePhotosAssetID,
                maxPixels: 1800
            )

            // --- PAGE 1: COVER PAGE ---
            pdfContext.beginPDFPage(nil)
            drawInNSGraphicsContext {
                deepColor.setFill()
                pageRect.fill()

                if let coverCG {
                    let imgRect = CGRect(x: 42, y: 150, width: pageRect.width - 84, height: pageRect.height - 196)
                    Self.drawAspectFill(coverCG, in: imgRect, cornerRadius: theme.style.usesPolaroidFrame ? 4 : 14, in: pdfContext)
                }

                // Accent strip & Title block at bottom
                let accentBar = CGRect(x: 42, y: 118, width: 64, height: 4)
                accentColor.setFill()
                NSBezierPath(roundedRect: accentBar, xRadius: 2, yRadius: 2).fill()

                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: headingFont(34),
                    .foregroundColor: NSColor.white,
                ]
                (snapshot.tripName as NSString).draw(at: CGPoint(x: 42, y: 74), withAttributes: titleAttrs)

                let totalPhotos = snapshot.days.reduce(0) { $0 + $1.photos.count }
                var metaParts = [snapshot.dateRangeText, "\(snapshot.days.count) Tage", "\(totalPhotos) Aufnahmen"]
                if snapshot.totalMappedStops > 0 {
                    metaParts.append("\(snapshot.totalMappedStops) Orte")
                }
                if snapshot.gpxDistanceKm >= 0.5 {
                    metaParts.append(String(format: "%.1f km Route", snapshot.gpxDistanceKm))
                }
                let subAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: NSColor(white: 0.85, alpha: 1),
                ]
                (metaParts.filter { !$0.isEmpty }.joined(separator: "  ·  ") as NSString).draw(
                    at: CGPoint(x: 42, y: 46),
                    withAttributes: subAttrs
                )

                let brandAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                    .foregroundColor: NSColor(white: 0.65, alpha: 1),
                ]
                ("Erstellt mit MemoryBox · \(theme.style.displayName)" as NSString).draw(
                    at: CGPoint(x: pageRect.width - 235, y: 46),
                    withAttributes: brandAttrs
                )
            }
            pdfContext.endPDFPage()

            // --- DAY PAGES (up to 6 photos per page) ---
            let totalPagesEstimate = max(1, snapshot.days.reduce(0) { $0 + max(1, Int(ceil(Double($1.photos.count) / 6.0))) })
            var renderedPages = 0

            for day in snapshot.days {
                let chunks = stride(from: 0, to: max(1, day.photos.count), by: 6).map { start -> [(item: LibraryMediaItem, note: String, editState: PhotoEditState)] in
                    guard !day.photos.isEmpty else { return [] }
                    let end = min(day.photos.count, start + 6)
                    return Array(day.photos[start..<end])
                }

                for (chunkIdx, chunk) in chunks.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    renderedPages += 1
                    onProgress(
                        0.1 + 0.88 * (Double(renderedPages) / Double(totalPagesEstimate)),
                        "Gestalte \(day.formattedDate)…"
                    )

                    // Pre-load local or iCloud-Streamed images for this page before drawing into CGContext
                    var pageImages: [CGImage?] = []
                    pageImages.reserveCapacity(chunk.count)
                    for photo in chunk {
                        let cg = await Self.loadCGImageAsync(
                            for: photo.item,
                            maxPixels: 1400,
                            editState: photo.editState
                        )
                        pageImages.append(cg)
                    }

                    pdfContext.beginPDFPage(nil)
                    drawInNSGraphicsContext {
                        bgColor.setFill()
                        pageRect.fill()

                        let margin: CGFloat = 38
                        let topY = pageRect.height - margin

                        // Header card
                        let headerHeight: CGFloat = (chunkIdx == 0 && !day.note.isEmpty) ? 92 : 64
                        let headerRect = CGRect(x: margin, y: topY - headerHeight, width: pageRect.width - margin * 2, height: headerHeight)
                        cardColor.setFill()
                        let headerPath = NSBezierPath(roundedRect: headerRect, xRadius: 10, yRadius: 10)
                        headerPath.fill()

                        // Accent left pill
                        accentColor.setFill()
                        NSBezierPath(roundedRect: CGRect(x: headerRect.minX + 8, y: headerRect.minY + 12, width: 3.5, height: headerHeight - 24), xRadius: 2, yRadius: 2).fill()

                        let dayHeading = chunkIdx == 0 ? "Tag \(day.dayNumber) · \(day.formattedDate)" : "Tag \(day.dayNumber) · \(day.formattedDate) (Fortsetzung)"
                        (dayHeading as NSString).draw(
                            at: CGPoint(x: headerRect.minX + 20, y: headerRect.maxY - 28),
                            withAttributes: [.font: headingFont(17), .foregroundColor: textColor]
                        )

                        let subLine = [day.location, day.title].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: " — ")
                        if !subLine.isEmpty {
                            (subLine as NSString).draw(
                                at: CGPoint(x: headerRect.minX + 20, y: headerRect.maxY - 48),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: accentColor]
                            )
                        }

                        if chunkIdx == 0 && !day.note.isEmpty {
                            let noteRect = CGRect(x: headerRect.minX + 20, y: headerRect.minY + 8, width: headerRect.width - 36, height: 30)
                            let para = NSMutableParagraphStyle()
                            para.lineBreakMode = .byTruncatingTail
                            (day.note as NSString).draw(
                                in: noteRect,
                                withAttributes: [
                                    .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                                    .foregroundColor: mutedColor,
                                    .paragraphStyle: para,
                                ]
                            )
                        }

                        // Photo Grid (3 columns x 2 rows)
                        let gridTop = headerRect.minY - 18
                        let gridBottom = margin + 18
                        let cols = chunk.count <= 2 ? max(1, chunk.count) : (chunk.count <= 4 ? 2 : 3)
                        let rows = chunk.count <= 3 ? 1 : 2
                        let hGap: CGFloat = 14
                        let vGap: CGFloat = 14
                        let availW = pageRect.width - margin * 2 - hGap * CGFloat(cols - 1)
                        let availH = max(120, gridTop - gridBottom - vGap * CGFloat(rows - 1))
                        let cellW = availW / CGFloat(cols)
                        let cellH = availH / CGFloat(rows)

                        for (idx, photo) in chunk.enumerated() {
                            let col = idx % cols
                            let row = idx / cols
                            let cellX = margin + CGFloat(col) * (cellW + hGap)
                            let cellY = gridTop - CGFloat(row + 1) * cellH - CGFloat(row) * vGap
                            let cellRect = CGRect(x: cellX, y: cellY, width: cellW, height: cellH)

                            if theme.style.usesPolaroidFrame {
                                NSColor(red: 0.98, green: 0.97, blue: 0.95, alpha: 1).setFill()
                                NSBezierPath(roundedRect: cellRect, xRadius: 4, yRadius: 4).fill()
                                let innerRect = CGRect(x: cellRect.minX + 8, y: cellRect.minY + 26, width: cellRect.width - 16, height: cellRect.height - 34)
                                if let cg = pageImages[idx] {
                                    Self.drawAspectFill(cg, in: innerRect, cornerRadius: 2, in: pdfContext)
                                }
                                let caption = photo.note.isEmpty
                                    ? [photo.item.exif.displayCameraName, DateFormatters.swissTimeOnly(from: photo.item.captureDate)].compactMap { $0 }.joined(separator: " · ")
                                    : photo.note
                                (caption as NSString).draw(
                                    in: CGRect(x: cellRect.minX + 10, y: cellRect.minY + 6, width: cellRect.width - 20, height: 14),
                                    withAttributes: [
                                        .font: NSFont(name: "Menlo-Regular", size: 8.5) ?? NSFont.systemFont(ofSize: 8.5),
                                        .foregroundColor: NSColor(red: 0.22, green: 0.20, blue: 0.18, alpha: 1),
                                    ]
                                )
                            } else {
                                if let cg = pageImages[idx] {
                                    Self.drawAspectFill(cg, in: cellRect, cornerRadius: theme.style.tileCornerRadius, in: pdfContext)
                                }
                                if !photo.note.isEmpty {
                                    let barRect = CGRect(x: cellRect.minX, y: cellRect.minY, width: cellRect.width, height: 22)
                                    NSColor.black.withAlphaComponent(0.55).setFill()
                                    barRect.fill()
                                    (photo.note as NSString).draw(
                                        in: CGRect(x: barRect.minX + 8, y: barRect.minY + 4, width: barRect.width - 16, height: 14),
                                        withAttributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor.white]
                                    )
                                }
                            }
                        }

                        // Footer
                        let footerText = "\(snapshot.tripName)  ·  Seite \(renderedPages + 1)"
                        (footerText as NSString).draw(
                            at: CGPoint(x: margin, y: 16),
                            withAttributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: mutedColor]
                        )
                    }
                    pdfContext.endPDFPage()
                }
            }

            pdfContext.closePDF()
            onProgress(1.0, "PDF-Reisebuch fertig!")
            return destinationURL
        }.value
    }

    // MARK: - 2. Self-Contained Offline HTML Travel Gallery

    nonisolated static func exportHTMLGallery(
        snapshot: TripExportSnapshot,
        to folderURL: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let photosDir = folderURL.appendingPathComponent("photos", isDirectory: true)
            try fm.createDirectory(at: photosDir, withIntermediateDirectories: true)

            let theme = snapshot.theme
            let totalPhotos = max(1, snapshot.days.reduce(0) { $0 + $1.photos.count })
            var processedCount = 0

            // Export cover photo (local or Apple Photos cloud-streamed)
            var coverFilename: String?
            if let cg = await Self.loadCoverCGImageAsync(
                url: snapshot.coverImageURL,
                assetID: snapshot.coverApplePhotosAssetID,
                maxPixels: 1800
            ) {
                let outURL = photosDir.appendingPathComponent("cover.jpg")
                if Self.writeJPEG(cg, to: outURL, quality: 0.86) {
                    coverFilename = "photos/cover.jpg"
                }
            }

            var dayHTMLBlocks: [String] = []
            var galleryEntriesJSON: [String] = []

            for day in snapshot.days {
                var tileCards: [String] = []
                for (photoIdx, photo) in day.photos.enumerated() {
                    if Task.isCancelled { throw CancellationError() }
                    processedCount += 1
                    onProgress(
                        0.05 + 0.85 * (Double(processedCount) / Double(totalPhotos)),
                        "Exportiere \(photo.item.filename)…"
                    )

                    let webName = "d\(day.dayNumber)_\(photoIdx + 1).jpg"
                    let outURL = photosDir.appendingPathComponent(webName)
                    if let cg = await Self.loadCGImageAsync(for: photo.item, maxPixels: 1800, editState: photo.editState) {
                        _ = Self.writeJPEG(cg, to: outURL, quality: 0.84)
                    }

                    let idxInGallery = galleryEntriesJSON.count
                    let caption = photo.note.isEmpty
                        ? [photo.item.exif.displayCameraName, DateFormatters.swissTimeOnly(from: photo.item.captureDate)].compactMap { $0 }.joined(separator: " · ")
                        : photo.note
                    let escapedCaption = Self.escapeHTML(caption)
                    let escapedTitle = Self.escapeHTML("\(day.formattedDate) · \(day.location)")

                    galleryEntriesJSON.append(
                        "{\"src\":\"photos/\(webName)\",\"caption\":\"\(Self.escapeJS(caption))\",\"meta\":\"\(Self.escapeJS("\(day.formattedDate) · \(day.location)"))\"}"
                    )

                    tileCards.append("""
                    <figure class="tile" onclick="openLightbox(\(idxInGallery))">
                      <img src="photos/\(webName)" alt="\(escapedTitle)" loading="lazy">
                      <figcaption>\(escapedCaption)</figcaption>
                    </figure>
                    """)
                }

                let locationPill = day.location.isEmpty ? "" : "<span class=\"loc\">📍 \(Self.escapeHTML(day.location))</span>"
                let titleHTML = day.title.isEmpty ? "" : "<p class=\"day-title\">\(Self.escapeHTML(day.title))</p>"
                let noteHTML = day.note.isEmpty ? "" : "<p class=\"day-note\">\(Self.escapeHTML(day.note))</p>"

                dayHTMLBlocks.append("""
                <section class="day-section">
                  <header class="day-head">
                    <div class="day-meta-row">
                      <span class="day-pill">Tag \(day.dayNumber)</span>
                      <h2>\(Self.escapeHTML(day.formattedDate))</h2>
                      \(locationPill)
                    </div>
                    \(titleHTML)
                    \(noteHTML)
                  </header>
                  <div class="grid">
                    \(tileCards.joined(separator: "\n"))
                  </div>
                </section>
                """)
            }

            let fontHeading: String = switch theme.style {
            case .editorial: "Georgia, 'Times New Roman', serif"
            case .analog: "ui-monospace, SFMono-Regular, Menlo, monospace"
            case .darkroom: "-apple-system, BlinkMacSystemFont, 'SF Pro Display', sans-serif"
            case .atelier: "ui-rounded, -apple-system, BlinkMacSystemFont, sans-serif"
            }

            let isPolaroid = theme.style.usesPolaroidFrame
            let textHex = theme.isDark ? "#F3F1EE" : "#1F1D1B"
            let mutedHex = theme.isDark ? "#A9A59F" : "#625D57"
            let coverStyle = coverFilename.map { "background-image: linear-gradient(120deg, rgba(16,16,18,0.78), rgba(16,16,18,0.52)), url('\($0)');" } ?? ""

            let html = """
            <!DOCTYPE html>
            <html lang="de-CH">
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <title>\(Self.escapeHTML(snapshot.tripName)) — MemoryBox Reisebuch</title>
              <style>
                :root {
                  --bg: \(theme.canvasRGB.hexString);
                  --card: \(theme.cardRGB.hexString);
                  --accent: \(theme.primaryRGB.hexString);
                  --accent2: \(theme.secondaryRGB.hexString);
                  --border: \(theme.borderRGB.hexString);
                  --text: \(textHex);
                  --muted: \(mutedHex);
                  --radius: \(Int(theme.style.cardCornerRadius))px;
                  --tile-radius: \(Int(theme.style.tileCornerRadius))px;
                }
                * { box-sizing: border-box; }
                body {
                  margin: 0;
                  background: var(--bg);
                  color: var(--text);
                  font-family: -apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif;
                  line-height: 1.5;
                }
                .wrap { max-width: 1180px; margin: 0 auto; padding: 28px 22px 64px; }
                .hero {
                  border-radius: calc(var(--radius) + 4px);
                  background-color: \(theme.deepRGB.hexString);
                  background-size: cover;
                  background-position: center;
                  \(coverStyle)
                  color: #fff;
                  padding: 56px 36px;
                  margin-bottom: 34px;
                  box-shadow: 0 18px 42px rgba(0,0,0,0.22);
                }
                .hero .tag {
                  display: inline-block;
                  background: var(--accent);
                  color: #fff;
                  font-size: 11px;
                  font-weight: 700;
                  letter-spacing: 0.08em;
                  text-transform: uppercase;
                  padding: 4px 10px;
                  border-radius: 999px;
                  margin-bottom: 12px;
                }
                .hero h1 {
                  margin: 0 0 8px;
                  font-family: \(fontHeading);
                  font-size: clamp(28px, 4.5vw, 46px);
                  line-height: 1.1;
                }
                .hero .stats { opacity: 0.88; font-size: 14px; }
                .day-section { margin-bottom: 38px; }
                .day-head {
                  background: var(--card);
                  border: 1px solid var(--border);
                  border-left: 4px solid var(--accent);
                  border-radius: var(--radius);
                  padding: 18px 20px;
                  margin-bottom: 16px;
                }
                .day-meta-row { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; }
                .day-pill {
                  background: var(--accent);
                  color: #fff;
                  font-size: 11px;
                  font-weight: 700;
                  padding: 3px 10px;
                  border-radius: 999px;
                }
                .day-head h2 { margin: 0; font-family: \(fontHeading); font-size: 22px; }
                .loc { color: var(--accent); font-size: 13px; font-weight: 600; margin-left: auto; }
                .day-title { margin: 8px 0 0; font-weight: 600; font-size: 15px; }
                .day-note { margin: 6px 0 0; color: var(--muted); font-size: 14px; }
                .grid {
                  display: grid;
                  grid-template-columns: repeat(auto-fill, minmax(240px, 1fr));
                  gap: \(isPolaroid ? "18px" : "14px");
                }
                .tile {
                  margin: 0;
                  cursor: pointer;
                  overflow: hidden;
                  border-radius: var(--tile-radius);
                  background: \(isPolaroid ? "#FAF7F2" : "var(--card)");
                  border: 1px solid var(--border);
                  padding: \(isPolaroid ? "9px 9px 10px" : "0");
                  transition: transform 0.16s ease, box-shadow 0.16s ease;
                }
                .tile:hover { transform: translateY(-2px); box-shadow: 0 10px 24px rgba(0,0,0,0.16); }
                .tile img {
                  width: 100%;
                  aspect-ratio: 4 / 3;
                  object-fit: cover;
                  display: block;
                  border-radius: \(isPolaroid ? "2px" : "0");
                }
                .tile figcaption {
                  padding: \(isPolaroid ? "8px 2px 0" : "8px 10px");
                  font-size: 11px;
                  color: \(isPolaroid ? "#322E29" : "var(--muted)");
                  white-space: nowrap;
                  overflow: hidden;
                  text-overflow: ellipsis;
                }
                .lightbox {
                  position: fixed; inset: 0; background: rgba(0,0,0,0.92);
                  display: none; flex-direction: column; align-items: center; justify-content: center;
                  z-index: 100; padding: 24px;
                }
                .lightbox.open { display: flex; }
                .lightbox img { max-width: 92vw; max-height: 80vh; border-radius: 8px; }
                .lb-caption { color: #fff; margin-top: 14px; font-size: 14px; text-align: center; }
                .lb-controls { position: fixed; top: 18px; right: 22px; display: flex; gap: 10px; }
                .lb-btn {
                  background: rgba(255,255,255,0.16); color: #fff; border: 0;
                  border-radius: 999px; padding: 8px 14px; cursor: pointer; font-size: 14px;
                }
                footer { text-align: center; color: var(--muted); font-size: 12px; margin-top: 48px; }
              </style>
            </head>
            <body>
              <div class="wrap">
                <section class="hero">
                  <span class="tag">MemoryBox · \(Self.escapeHTML(theme.style.displayName))</span>
                  <h1>\(Self.escapeHTML(snapshot.tripName))</h1>
                  <div class="stats">\(Self.escapeHTML(snapshot.dateRangeText)) · \(snapshot.days.count) Tage · \(processedCount) Fotos</div>
                </section>
                \(dayHTMLBlocks.joined(separator: "\n"))
                <footer>Exportiert mit MemoryBox für macOS</footer>
              </div>

              <div class="lightbox" id="lb" onclick="if(event.target===this) closeLightbox()">
                <div class="lb-controls">
                  <button class="lb-btn" onclick="step(-1)">←</button>
                  <button class="lb-btn" onclick="step(1)">→</button>
                  <button class="lb-btn" onclick="closeLightbox()">✕</button>
                </div>
                <img id="lb-img" src="" alt="">
                <div class="lb-caption" id="lb-cap"></div>
              </div>

              <script>
                const items = [\(galleryEntriesJSON.joined(separator: ","))];
                let idx = 0;
                function openLightbox(i) { idx = i; render(); document.getElementById('lb').classList.add('open'); }
                function closeLightbox() { document.getElementById('lb').classList.remove('open'); }
                function step(d) { idx = (idx + d + items.length) % items.length; render(); }
                function render() {
                  const it = items[idx];
                  if (!it) return;
                  document.getElementById('lb-img').src = it.src;
                  document.getElementById('lb-cap').textContent = it.caption ? it.meta + ' — ' + it.caption : it.meta;
                }
                window.addEventListener('keydown', e => {
                  if (!document.getElementById('lb').classList.contains('open')) return;
                  if (e.key === 'Escape') closeLightbox();
                  if (e.key === 'ArrowRight') step(1);
                  if (e.key === 'ArrowLeft') step(-1);
                });
              </script>
            </body>
            </html>
            """

            let indexURL = folderURL.appendingPathComponent("index.html")
            try html.write(to: indexURL, atomically: true, encoding: .utf8)
            onProgress(1.0, "Offline-HTML-Galerie fertig!")
            return indexURL
        }.value
    }

    // MARK: - Shared Image Helpers (Local + iCloud-Stream Parity)

    nonisolated static func loadCoverCGImageAsync(
        url: URL?,
        assetID: String?,
        maxPixels: Int
    ) async -> CGImage? {
        if let assetID, !assetID.isEmpty {
            if let nsImage = await ThumbnailService.shared.loadPhotoKitFullPhoto(assetID: assetID, maxPixelSize: maxPixels) {
                return nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            if let thumb = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: CGFloat(min(maxPixels, 1200))) {
                return thumb.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            return nil
        }
        guard let url else { return nil }
        return loadCGImage(at: url, maxPixels: maxPixels, editState: nil)
    }

    nonisolated static func loadCGImageAsync(
        for item: LibraryMediaItem,
        maxPixels: Int,
        editState: PhotoEditState?
    ) async -> CGImage? {
        if let assetID = item.applePhotosAssetID {
            return await loadPhotoKitCGImageAsync(assetID: assetID, maxPixels: maxPixels, editState: editState)
        }
        return loadCGImage(at: item.url, maxPixels: maxPixels, editState: editState)
    }

    nonisolated static func loadPhotoKitCGImageAsync(
        assetID: String,
        maxPixels: Int,
        editState: PhotoEditState?
    ) async -> CGImage? {
        let baseNS: NSImage?
        if let full = await ThumbnailService.shared.loadPhotoKitFullPhoto(assetID: assetID, maxPixelSize: maxPixels) {
            baseNS = full
        } else {
            baseNS = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: CGFloat(min(maxPixels, 1200)))
        }
        guard let baseNS,
              let rawCG = baseNS.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }

        if let editState, !editState.isIdentity {
            let edited = QuickEditService.applyEdits(editState, to: baseNS)
            return edited.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? rawCG
        }
        return rawCG
    }

    nonisolated static func loadCGImage(at url: URL, maxPixels: Int, editState: PhotoEditState?) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let rawCG = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            return nil
        }

        if let editState, !editState.isIdentity {
            let ns = NSImage(cgImage: rawCG, size: NSSize(width: rawCG.width, height: rawCG.height))
            let edited = QuickEditService.applyEdits(editState, to: ns)
            return edited.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? rawCG
        }
        return rawCG
    }

    private nonisolated static func drawAspectFill(_ cgImage: CGImage, in rect: CGRect, cornerRadius: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        ctx.addPath(path)
        ctx.clip()

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let scale = max(rect.width / max(1, imgW), rect.height / max(1, imgH))
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: rect.midX - drawW / 2.0,
            y: rect.midY - drawH / 2.0,
            width: drawW,
            height: drawH
        )
        ctx.draw(cgImage, in: drawRect)
        ctx.restoreGState()
    }

    private nonisolated static func writeJPEG(_ cgImage: CGImage, to url: URL, quality: Double) -> Bool {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            return false
        }
        do {
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    private nonisolated static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private nonisolated static func escapeJS(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
