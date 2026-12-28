import CoreLocation
import SwiftUI

struct TripStatsSheetView: View {
    let tripStore: TripStore
    var onSelectDay: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme

    private struct CameraCount: Identifiable {
        let id: String
        let name: String
        let photoCount: Int
        let videoCount: Int
        var total: Int { photoCount + videoCount }
    }

    private struct LensCount: Identifiable {
        let id: String
        let name: String
        let count: Int
    }

    private var items: [LibraryMediaItem] { tripStore.libraryItems }
    private var days: [DayGroup] { tripStore.chronologicalDayGroups }

    private var fourFiveStarCount: Int {
        items.reduce(0) { acc, item in
            acc + (tripStore.rating(for: item.relativePath) >= 4 ? 1 : 0)
        }
    }

    private var favoritePercent: Int {
        guard !items.isEmpty else { return 0 }
        return Int((Double(tripStore.favoriteCount) / Double(items.count) * 100.0).rounded())
    }

    private var rawCount: Int {
        items.reduce(0) { $0 + ($1.mediaKind == .photo && $1.isRaw ? 1 : 0) }
    }

    private var totalDistanceKm: Double {
        let gpxMeters = tripStore.gpxTracks.reduce(0.0) { $0 + $1.distanceMeters }
        if gpxMeters >= 500 {
            return gpxMeters / 1000.0
        }
        let stops = tripStore.mapDayStops
        guard stops.count >= 2 else { return 0 }
        var meters = 0.0
        for idx in 1..<stops.count {
            let a = CLLocation(latitude: stops[idx - 1].latitude, longitude: stops[idx - 1].longitude)
            let b = CLLocation(latitude: stops[idx].latitude, longitude: stops[idx].longitude)
            meters += a.distance(from: b)
        }
        return meters / 1000.0
    }

    private var totalElevationGainMeters: Double {
        tripStore.gpxTracks.reduce(0.0) { $0 + $1.elevationGainMeters }
    }

    private var cameraBreakdown: [CameraCount] {
        var map: [String: (photos: Int, videos: Int)] = [:]
        for item in items {
            let name = item.exif.displayCameraName ?? "Unbekannte Kamera"
            var cur = map[name] ?? (0, 0)
            if item.mediaKind == .photo { cur.photos += 1 } else { cur.videos += 1 }
            map[name] = cur
        }
        return map.map { CameraCount(id: $0.key, name: $0.key, photoCount: $0.value.photos, videoCount: $0.value.videos) }
            .sorted { $0.total > $1.total }
    }

    private var topLenses: [LensCount] {
        var counts: [String: Int] = [:]
        for item in items {
            if let lens = item.exif.lensModel?.trimmingCharacters(in: .whitespacesAndNewlines), !lens.isEmpty {
                counts[lens, default: 0] += 1
            } else if let focal = item.exif.focalLength?.trimmingCharacters(in: .whitespacesAndNewlines), !focal.isEmpty {
                counts[focal, default: 0] += 1
            }
        }
        return counts.map { LensCount(id: $0.key, name: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
            .prefix(6)
            .map { $0 }
    }

    private var peakDayCount: Int {
        days.map(\.items.count).max() ?? 1
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    overviewCardsGrid
                    storageAndFormatSection
                    if !cameraBreakdown.isEmpty {
                        cameraBreakdownSection
                    }
                    if !days.isEmpty {
                        dailyActivitySection
                    }
                    if !topLenses.isEmpty {
                        lensBreakdownSection
                    }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 640, idealWidth: 740, maxWidth: 880, minHeight: 500, idealHeight: 620, maxHeight: 760)
        .background(theme.canvasBackground)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.accent)
                    .frame(width: 38, height: 38)
                Image(systemName: "chart.bar.xaxis")
                    .font(.title3)
                    .foregroundStyle(theme.onAccent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Reise-Statistik — \(tripStore.targetFolderName)")
                    .font(theme.sectionTitleFont(size: 18))
                if let range = tripStore.tripDateRangeText {
                    Text(range)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(theme.cardBackground)
    }

    // MARK: - Overview Cards

    private var overviewCardsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            statTile(
                icon: "calendar",
                value: "\(days.count)",
                label: days.count == 1 ? "Reisetag" : "Reisetage",
                detail: "\(tripStore.mapDayStops.count) auf Karte"
            )
            statTile(
                icon: "photo.on.rectangle",
                value: "\(items.count)",
                label: "Aufnahmen",
                detail: "\(tripStore.totalPhotoCount) Fotos · \(tripStore.totalVideoCount) Videos"
            )
            statTile(
                icon: "star.fill",
                value: "\(tripStore.favoriteCount)",
                label: "Favoriten (\(favoritePercent)%)",
                detail: fourFiveStarCount > 0 ? "\(fourFiveStarCount) mit 4–5 ★" : "Markierte Highlights"
            )
            statTile(
                icon: "map.fill",
                value: totalDistanceKm >= 1 ? String(format: "%.0f km", totalDistanceKm) : "—",
                label: "Strecke",
                detail: totalElevationGainMeters >= 50
                    ? "+\(Int(totalElevationGainMeters)) hm (GPX)"
                    : (tripStore.mapDayStops.count >= 2 ? "Luftlinie Etappen" : "Orte pinnen")
            )
        }
    }

    private func statTile(icon: String, value: String, label: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(theme.accent)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: theme.style.headingDesign).monospacedDigit())
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: - Storage & Formats

    private var storageAndFormatSection: some View {
        let localCount = tripStore.localLibraryItems.count
        let cloudCount = tripStore.cloudLibraryItems.count
        let localBytes = tripStore.localStorageBytes
        let totalCount = max(1, localCount + cloudCount)
        let localRatio = Double(localCount) / Double(totalCount)

        return VStack(alignment: .leading, spacing: 10) {
            Label("Speicher & Formate", systemImage: "internaldrive")
                .font(theme.sectionTitleFont(size: 14))

            GeometryReader { geo in
                HStack(spacing: 2) {
                    if localCount > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(theme.accent)
                            .frame(width: max(8, geo.size.width * localRatio))
                    }
                    if cloudCount > 0 {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(theme.secondaryAccent)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 10)

            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    Circle().fill(theme.accent).frame(width: 8, height: 8)
                    Text("Lokal: \(localCount) Dateien (\(MediaKind.formatFileSize(localBytes)))")
                        .font(.caption)
                }
                HStack(spacing: 6) {
                    Circle().fill(theme.secondaryAccent).frame(width: 8, height: 8)
                    Text("iCloud-Stream: \(cloudCount) Medien (~0 MB lokal)")
                        .font(.caption)
                }
                Spacer()
                if rawCount > 0 {
                    Text("\(rawCount) RAW · \(tripStore.totalPhotoCount - rawCount) JPG/HEIC · \(tripStore.totalVideoCount) Videos")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: - Camera Breakdown

    private var cameraBreakdownSection: some View {
        let total = max(1, items.count)
        return VStack(alignment: .leading, spacing: 10) {
            Label("Kameras & Geräte", systemImage: "camera.fill")
                .font(theme.sectionTitleFont(size: 14))

            VStack(spacing: 8) {
                ForEach(cameraBreakdown) { cam in
                    let pct = Double(cam.total) / Double(total)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(cam.name)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("\(cam.total) (\(Int((pct * 100).rounded()))%)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                            Text("· \(cam.photoCount)F / \(cam.videoCount)V")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(theme.inputBackground)
                                Capsule()
                                    .fill(theme.accent)
                                    .frame(width: max(6, geo.size.width * pct))
                            }
                        }
                        .frame(height: 7)
                    }
                }
            }
        }
        .padding(14)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: - Daily Activity Chart

    private var dailyActivitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Aktivität pro Tag", systemImage: "chart.bar.fill")
                    .font(theme.sectionTitleFont(size: 14))
                Spacer()
                Text("Klick auf einen Tag springt direkt dorthin")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(Array(days.enumerated()), id: \.element.id) { idx, day in
                        let heightFraction = CGFloat(day.items.count) / CGFloat(max(1, peakDayCount))
                        let meta = tripStore.dayMetadata(for: day.dayKey)
                        Button {
                            dismiss()
                            onSelectDay?(day.dayKey)
                        } label: {
                            VStack(spacing: 5) {
                                Text("\(day.items.count)")
                                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)

                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(theme.accent.opacity(0.85))
                                    .frame(width: 24, height: max(8, 84 * heightFraction))

                                Text("T\(idx + 1)")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Tag \(idx + 1) · \(day.formattedDate)\(meta.location.isEmpty ? "" : " · \(meta.location)") — \(day.mediaSummary)")
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(14)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    // MARK: - Lenses / Focal Lengths

    private var lensBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Top Objektive & Brennweiten", systemImage: "camera.aperture")
                .font(theme.sectionTitleFont(size: 14))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(topLenses) { lens in
                    HStack {
                        Text(lens.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(lens.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(theme.accent)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }
}
