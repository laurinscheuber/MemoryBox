import AppKit
import SwiftUI

private enum CleanupCategoryTab: String, CaseIterable, Identifiable {
    case bursts
    case blurry
    case duplicates

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bursts: return "Serien (Bursts)"
        case .blurry: return "Unscharf"
        case .duplicates: return "Duplikate"
        }
    }

    var icon: String {
        switch self {
        case .bursts: return "square.stack.3d.up.fill"
        case .blurry: return "camera.metering.unknown"
        case .duplicates: return "doc.on.doc.fill"
        }
    }
}

private struct CleanupBurstCluster: Identifiable {
    let id: Int
    let items: [LibraryMediaItem]
    let bestItemID: String?
}

private struct CleanupDuplicateCluster: Identifiable {
    let id: String
    let items: [LibraryMediaItem]
    let recommendedKeepID: String
}

struct LibraryCleanupSheetView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let toastManager: ToastManager

    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme
    @Environment(\.undoManager) private var undoManager

    @State private var selectedTab: CleanupCategoryTab = .bursts
    @State private var isAnalyzing: Bool = false
    @State private var analyzedCount: Int = 0
    @State private var totalToAnalyze: Int = 0
    @State private var qualityByID: [String: PhotoQualityMetrics] = [:]
    @State private var burstClusters: [CleanupBurstCluster] = []
    @State private var duplicateClusters: [CleanupDuplicateCluster] = []
    @State private var selectedForRemovalIDs: Set<String> = []
    @State private var showingConfirmCleanupAlert: Bool = false
    @State private var analysisTask: Task<Void, Never>?

    private var allPhotos: [LibraryMediaItem] {
        tripStore.libraryItems.filter { $0.mediaKind == .photo }
    }

    private var blurryPhotos: [LibraryMediaItem] {
        allPhotos
            .filter { qualityByID[$0.id]?.isBlurry == true }
            .sorted { (qualityByID[$0.id]?.sharpnessScore ?? 1) < (qualityByID[$1.id]?.sharpnessScore ?? 1) }
    }

    private var selectedRemovalItems: [LibraryMediaItem] {
        let lookup = Dictionary(uniqueKeysWithValues: allPhotos.map { ($0.id, $0) })
        return selectedForRemovalIDs.compactMap { lookup[$0] }
    }

    private var selectedRemovableLocalItems: [LibraryMediaItem] {
        selectedRemovalItems.filter { !$0.isCloudStreamed }
    }

    private var selectedRemovableManualCloudItems: [LibraryMediaItem] {
        selectedRemovalItems.filter { item in
            guard let assetID = item.applePhotosAssetID else { return false }
            return tripStore.isManuallyAddedCloudAsset(assetID)
        }
    }

    private var totalReclaimableBytes: Int64 {
        selectedRemovableLocalItems.reduce(0) { $0 + max(0, $1.fileSize) }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(theme.border)
            tabBar
            Divider().overlay(theme.border)
            contentArea
            Divider().overlay(theme.border)
            footerBar
        }
        .frame(minWidth: 780, idealWidth: 920, maxWidth: 1100, minHeight: 560, idealHeight: 680, maxHeight: 820)
        .background(theme.canvasBackground)
        .onAppear {
            startAnalysis()
        }
        .onDisappear {
            analysisTask?.cancel()
        }
        .alert(
            cleanupConfirmTitle,
            isPresented: $showingConfirmCleanupAlert
        ) {
            Button("Abbrechen", role: .cancel) {}
            Button("Jetzt aufräumen", role: .destructive) {
                executeCleanup()
            }
        } message: {
            Text(cleanupConfirmMessage)
        }
    }

    // MARK: - Header & Tab Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.subtleAccentFill)
                    .frame(width: 38, height: 38)
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Bibliothek aufräumen — \(tripStore.targetFolderName)")
                    .font(theme.sectionTitleFont(size: 17))
                Text("Erkennt Serienbilder (mit bestem Foto), unscharfe Aufnahmen und mögliche Duplikate lokal auf deinem Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isAnalyzing {
                HStack(spacing: 8) {
                    ProgressView(value: Double(analyzedCount), total: Double(max(1, totalToAnalyze)))
                        .frame(width: 110)
                    Text("\(analyzedCount)/\(totalToAnalyze)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button("Stopp") {
                        analysisTask?.cancel()
                        isAnalyzing = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            } else {
                Button {
                    startAnalysis()
                } label: {
                    Label("Neu prüfen", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(theme.cardBackground)
    }

    private var tabBar: some View {
        HStack(spacing: 12) {
            Picker("Kategorie", selection: $selectedTab) {
                Text("Serien (\(burstClusters.count))").tag(CleanupCategoryTab.bursts)
                Text("Unscharf (\(blurryPhotos.count))").tag(CleanupCategoryTab.blurry)
                Text("Duplikate (\(duplicateClusters.count))").tag(CleanupCategoryTab.duplicates)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 430)

            Spacer()

            switch selectedTab {
            case .bursts:
                if !burstClusters.isEmpty {
                    Button("Alle ausser bestem Bild markieren") {
                        markNonBestInAllBursts()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            case .blurry:
                if !blurryPhotos.isEmpty {
                    Button("Alle unscharfen markieren") {
                        for item in blurryPhotos where canRemoveItem(item) {
                            selectedForRemovalIDs.insert(item.id)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            case .duplicates:
                if !duplicateClusters.isEmpty {
                    Button("Alle überzähligen Duplikate markieren") {
                        markExtraDuplicates()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !selectedForRemovalIDs.isEmpty {
                Button("Auswahl leeren") {
                    selectedForRemovalIDs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.cardBackground.opacity(0.65))
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        if allPhotos.isEmpty {
            ContentUnavailableView(
                "Keine Fotos in dieser Reise",
                systemImage: "photo.on.rectangle.angled",
                description: Text("Importiere oder verknüpfe zuerst Fotos, um Serien und Schärfe zu prüfen.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch selectedTab {
            case .bursts:
                burstsListView
            case .blurry:
                blurryGridView
            case .duplicates:
                duplicatesListView
            }
        }
    }

    @ViewBuilder
    private var burstsListView: some View {
        if burstClusters.isEmpty {
            ContentUnavailableView(
                isAnalyzing ? "Analysiere Serienbilder…" : "Keine Serienbilder gefunden",
                systemImage: "square.stack.3d.up",
                description: Text(isAnalyzing
                    ? "Apple Vision bewertet gerade Schärfe und Bildfolgen."
                    : "Es wurden keine direkt aufeinanderfolgenden Serienaufnahmen (≤ 3 Sek.) erkannt.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(burstClusters) { cluster in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Serie #\(cluster.id) · \(cluster.items.count) Fotos", systemImage: "square.stack.3d.up.fill")
                                    .font(.subheadline.weight(.semibold))
                                if let firstDate = cluster.items.first?.captureDate {
                                    Text("· \(DateFormatters.swissDateTime(from: firstDate))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Rest ausser Bestem markieren") {
                                    for item in cluster.items where item.id != cluster.bestItemID && canRemoveItem(item) {
                                        selectedForRemovalIDs.insert(item.id)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }

                            ScrollView(.horizontal, showsIndicators: true) {
                                HStack(spacing: 10) {
                                    ForEach(cluster.items) { item in
                                        CleanupPhotoCard(
                                            item: item,
                                            quality: qualityByID[item.id],
                                            isRecommendedBest: item.id == cluster.bestItemID,
                                            isMarkedForRemoval: selectedForRemovalIDs.contains(item.id),
                                            isRemovable: canRemoveItem(item),
                                            accent: theme.accent
                                        ) {
                                            toggleRemovalSelection(for: item)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(14)
                        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    }
                }
                .padding(18)
            }
        }
    }

    @ViewBuilder
    private var blurryGridView: some View {
        if blurryPhotos.isEmpty {
            ContentUnavailableView(
                isAnalyzing ? "Prüfe Bildschärfe…" : "Alles knackscharf!",
                systemImage: isAnalyzing ? "sparkles" : "checkmark.seal.fill",
                description: Text(isAnalyzing
                    ? "Bisher \(analyzedCount) von \(totalToAnalyze) Fotos geprüft."
                    : "Es wurden keine deutlich unscharfen oder verwackelten Fotos gefunden.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 12)], spacing: 12) {
                    ForEach(blurryPhotos) { item in
                        CleanupPhotoCard(
                            item: item,
                            quality: qualityByID[item.id],
                            isRecommendedBest: false,
                            isMarkedForRemoval: selectedForRemovalIDs.contains(item.id),
                            isRemovable: canRemoveItem(item),
                            accent: theme.accent
                        ) {
                            toggleRemovalSelection(for: item)
                        }
                    }
                }
                .padding(18)
            }
        }
    }

    @ViewBuilder
    private var duplicatesListView: some View {
        if duplicateClusters.isEmpty {
            ContentUnavailableView(
                "Keine offensichtlichen Duplikate gefunden",
                systemImage: "checkmark.circle",
                description: Text("Es wurden keine zeitgleichen Aufnahmen (≤ 1.5 Sek.) mit gleichem Seitenverhältnis gefunden.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(duplicateClusters) { cluster in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("\(cluster.items.count) ähnliche Aufnahmen", systemImage: "doc.on.doc.fill")
                                    .font(.subheadline.weight(.semibold))
                                if let firstDate = cluster.items.first?.captureDate {
                                    Text("· \(DateFormatters.swissDateTime(from: firstDate))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Duplikate markieren") {
                                    for item in cluster.items where item.id != cluster.recommendedKeepID && canRemoveItem(item) {
                                        selectedForRemovalIDs.insert(item.id)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }

                            ScrollView(.horizontal, showsIndicators: true) {
                                HStack(spacing: 10) {
                                    ForEach(cluster.items) { item in
                                        CleanupPhotoCard(
                                            item: item,
                                            quality: qualityByID[item.id],
                                            isRecommendedBest: item.id == cluster.recommendedKeepID,
                                            isMarkedForRemoval: selectedForRemovalIDs.contains(item.id),
                                            isRemovable: canRemoveItem(item),
                                            accent: theme.accent
                                        ) {
                                            toggleRemovalSelection(for: item)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .padding(14)
                        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                    }
                }
                .padding(18)
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                let localCount = selectedRemovableLocalItems.count
                let cloudCount = selectedRemovableManualCloudItems.count
                if localCount + cloudCount == 0 {
                    Text("Klicke auf Fotos, um sie zum Aufräumen zu markieren.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(localCount + cloudCount) markiert · \(MediaKind.formatFileSize(totalReclaimableBytes)) lokal freigebbar")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    Text("Lokale Fotos landen sicher im macOS-Papierkorb; manuell verknüpfte iCloud-Fotos werden nur aus dieser Reise gelöst.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("Schliessen") {
                dismiss()
            }
            .buttonStyle(.bordered)

            Button(role: .destructive) {
                showingConfirmCleanupAlert = true
            } label: {
                let count = selectedRemovableLocalItems.count + selectedRemovableManualCloudItems.count
                Label(
                    count == 0 ? "Aufräumen" : "\(count) sicher entfernen…",
                    systemImage: "trash"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(selectedRemovableLocalItems.isEmpty && selectedRemovableManualCloudItems.isEmpty)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(theme.cardBackground)
    }

    // MARK: - Analysis & Actions

    private func canRemoveItem(_ item: LibraryMediaItem) -> Bool {
        if !item.isCloudStreamed { return true }
        if let assetID = item.applePhotosAssetID {
            return tripStore.isManuallyAddedCloudAsset(assetID)
        }
        return false
    }

    private func toggleRemovalSelection(for item: LibraryMediaItem) {
        guard canRemoveItem(item) else { return }
        if selectedForRemovalIDs.contains(item.id) {
            selectedForRemovalIDs.remove(item.id)
        } else {
            selectedForRemovalIDs.insert(item.id)
        }
    }

    private func markNonBestInAllBursts() {
        for cluster in burstClusters {
            for item in cluster.items where item.id != cluster.bestItemID && canRemoveItem(item) {
                selectedForRemovalIDs.insert(item.id)
            }
        }
    }

    private func markExtraDuplicates() {
        for cluster in duplicateClusters {
            for item in cluster.items where item.id != cluster.recommendedKeepID && canRemoveItem(item) {
                selectedForRemovalIDs.insert(item.id)
            }
        }
    }

    private func startAnalysis() {
        analysisTask?.cancel()
        let photos = allPhotos
        totalToAnalyze = photos.count
        analyzedCount = 0
        isAnalyzing = true

        // Build instant timestamp/aspect duplicate groups right away
        duplicateClusters = Self.detectNearDuplicates(in: photos, qualityByID: qualityByID)

        analysisTask = Task { @MainActor in
            var computed = qualityByID
            let maxBatch = 4

            var idx = 0
            while idx < photos.count {
                if Task.isCancelled { break }
                let end = min(photos.count, idx + maxBatch)
                let slice = Array(photos[idx..<end])

                await withTaskGroup(of: (String, PhotoQualityMetrics?).self) { group in
                    for item in slice {
                        group.addTask {
                            if Task.isCancelled { return (item.id, nil) }
                            if let existing = computed[item.id] {
                                return (item.id, existing)
                            }
                            if !item.isCloudStreamed {
                                let m = await QualityAnalysisService.shared.analyzePhoto(at: item.url)
                                return (item.id, m)
                            } else if let thumb = await ThumbnailService.shared.loadThumbnail(for: item, maxPixelSize: 360) {
                                let m = await QualityAnalysisService.shared.analyzeImage(thumb, cacheKey: item.id)
                                return (item.id, m)
                            }
                            return (item.id, nil)
                        }
                    }

                    for await (itemID, metrics) in group {
                        if let metrics {
                            computed[itemID] = metrics
                        }
                        analyzedCount += 1
                    }
                }

                qualityByID = computed
                idx = end
            }

            guard !Task.isCancelled else { return }
            rebuildClusters(photos: photos, quality: computed)
            isAnalyzing = false
        }
    }

    private func rebuildClusters(photos: [LibraryMediaItem], quality: [String: PhotoQualityMetrics]) {
        let entries = photos.map { (id: $0.id, date: Optional($0.captureDate)) }
        let burstMap = QualityAnalysisService.detectBursts(entries: entries, qualityByID: quality, maxGapSeconds: 3.0)
        let byID = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })

        var groupedByBurstID: [Int: [LibraryMediaItem]] = [:]
        var bestByBurstID: [Int: String] = [:]
        for (itemID, info) in burstMap {
            if let item = byID[itemID] {
                groupedByBurstID[info.burstID, default: []].append(item)
                if info.isBestInBurst {
                    bestByBurstID[info.burstID] = itemID
                }
            }
        }

        burstClusters = groupedByBurstID.keys.sorted().compactMap { burstID in
            guard let list = groupedByBurstID[burstID], list.count >= 2 else { return nil }
            let sorted = list.sorted { $0.captureDate < $1.captureDate }
            return CleanupBurstCluster(id: burstID, items: sorted, bestItemID: bestByBurstID[burstID] ?? sorted.first?.id)
        }

        duplicateClusters = Self.detectNearDuplicates(in: photos, qualityByID: quality)
    }

    private static func detectNearDuplicates(
        in photos: [LibraryMediaItem],
        qualityByID: [String: PhotoQualityMetrics]
    ) -> [CleanupDuplicateCluster] {
        let sorted = photos.sorted { $0.captureDate < $1.captureDate }
        guard sorted.count >= 2 else { return [] }

        var groups: [[LibraryMediaItem]] = []
        var current: [LibraryMediaItem] = [sorted[0]]

        func aspectRatio(_ item: LibraryMediaItem) -> Double? {
            guard let w = item.exif.width, let h = item.exif.height, w > 0, h > 0 else { return nil }
            return Double(w) / Double(h)
        }

        for idx in 1..<sorted.count {
            let prev = sorted[idx - 1]
            let curr = sorted[idx]
            let gap = abs(curr.captureDate.timeIntervalSince(prev.captureDate))
            let sameAspect: Bool = {
                if let a = aspectRatio(prev), let b = aspectRatio(curr) {
                    return abs(a - b) <= 0.06
                }
                return true
            }()
            if gap <= 1.5 && sameAspect {
                current.append(curr)
            } else {
                if current.count >= 2 { groups.append(current) }
                current = [curr]
            }
        }
        if current.count >= 2 { groups.append(current) }

        return groups.enumerated().map { idx, items in
            // Prefer: Favorite > Higher Sharpness > Higher Pixel Resolution > Larger File
            let best = items.max { lhs, rhs in
                let lScore = (qualityByID[lhs.id]?.combinedScore ?? 0.5)
                let rScore = (qualityByID[rhs.id]?.combinedScore ?? 0.5)
                if abs(lScore - rScore) > 0.06 { return lScore < rScore }
                let lPixels = (lhs.exif.width ?? 0) * (lhs.exif.height ?? 0)
                let rPixels = (rhs.exif.width ?? 0) * (rhs.exif.height ?? 0)
                if lPixels != rPixels { return lPixels < rPixels }
                return lhs.fileSize < rhs.fileSize
            } ?? items[0]

            return CleanupDuplicateCluster(
                id: "dup-\(idx)-\(best.id)",
                items: items,
                recommendedKeepID: best.id
            )
        }
    }

    private var cleanupConfirmTitle: String {
        let total = selectedRemovableLocalItems.count + selectedRemovableManualCloudItems.count
        return "\(total) ausgewählte Fotos entfernen?"
    }

    private var cleanupConfirmMessage: String {
        var parts: [String] = []
        if !selectedRemovableLocalItems.isEmpty {
            parts.append("\(selectedRemovableLocalItems.count) lokale Fotos (\(MediaKind.formatFileSize(totalReclaimableBytes))) werden sicher in den macOS-Papierkorb verschoben.")
        }
        if !selectedRemovableManualCloudItems.isEmpty {
            parts.append("\(selectedRemovableManualCloudItems.count) manuell hinzugefügte iCloud-Fotos werden aus dieser Reise entfernt (bleiben in Apple Fotos erhalten).")
        }
        return parts.joined(separator: "\n\n")
    }

    private func executeCleanup() {
        let localTargets = selectedRemovableLocalItems
        let cloudTargets = selectedRemovableManualCloudItems

        var trashedCount = 0
        var unlinkedCount = 0

        if !localTargets.isEmpty {
            let res = tripStore.trashItems(localTargets)
            trashedCount = res.trashedCount
        }
        if !cloudTargets.isEmpty {
            let ids = cloudTargets.compactMap(\.applePhotosAssetID)
            unlinkedCount = tripStore.removeAdditionalApplePhotosAssetIDs(ids)
        }

        selectedForRemovalIDs.removeAll()
        rebuildClusters(photos: allPhotos, quality: qualityByID)

        if trashedCount > 0 || unlinkedCount > 0 {
            var summary: [String] = []
            if trashedCount > 0 { summary.append("\(trashedCount) in den Papierkorb") }
            if unlinkedCount > 0 { summary.append("\(unlinkedCount) aus Reise entfernt") }
            toastManager.show(
                "Aufgeräumt: \(summary.joined(separator: " · "))",
                icon: "sparkles",
                style: .success
            )
            if unlinkedCount > 0 && trashedCount == 0 {
                _ = undoManager
            }
        }
    }
}

private struct CleanupPhotoCard: View {
    let item: LibraryMediaItem
    let quality: PhotoQualityMetrics?
    let isRecommendedBest: Bool
    let isMarkedForRemoval: Bool
    let isRemovable: Bool
    let accent: Color
    let onTap: () -> Void

    @State private var thumb: NSImage?

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Color.black.opacity(0.1)
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 172, height: 126)
                            .clipped()
                    } else {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }

                    if isMarkedForRemoval {
                        Color.red.opacity(0.28)
                    }
                }
                .frame(width: 172, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if isRecommendedBest {
                        Label("Bestes", systemImage: "sparkles")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.9), in: Capsule())
                            .padding(6)
                    } else if let quality {
                        Text("\(quality.sharpnessPercent)%")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((quality.isBlurry ? Color.orange : Color.black.opacity(0.65)), in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isRemovable {
                        Image(systemName: isMarkedForRemoval ? "trash.circle.fill" : "circle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(isMarkedForRemoval ? .white : .white.opacity(0.85), isMarkedForRemoval ? .red : .black.opacity(0.45))
                            .padding(6)
                    } else {
                        Image(systemName: "icloud")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.6), in: Circle())
                            .padding(6)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.filename)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 4) {
                        if let res = item.exif.resolutionText {
                            Text(res)
                        }
                        if !item.isCloudStreamed && item.fileSize > 0 {
                            Text("· \(MediaKind.formatFileSize(item.fileSize))")
                        } else if item.isCloudStreamed {
                            Text(isRemovable ? "· iCloud" : "· Album")
                        }
                    }
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .frame(width: 172, alignment: .leading)
            }
            .padding(6)
            .background(
                isMarkedForRemoval ? Color.red.opacity(0.1) : (isRecommendedBest ? Color.green.opacity(0.08) : Color.clear),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isMarkedForRemoval ? Color.red : (isRecommendedBest ? Color.green.opacity(0.75) : accent.opacity(0.15)),
                        lineWidth: isMarkedForRemoval ? 2 : 1.2
                    )
            )
        }
        .buttonStyle(.plain)
        .opacity(isRemovable ? 1.0 : 0.72)
        .help(isRemovable ? "Klicken zum Markieren" : "Album-verknüpfte iCloud-Medien werden in Apple Fotos verwaltet")
        .task(id: item.id) {
            if let cached = ThumbnailService.shared.cachedThumbnail(for: item, maxPixelSize: 360) {
                thumb = cached
            } else {
                thumb = await ThumbnailService.shared.loadThumbnail(for: item, maxPixelSize: 360)
            }
        }
    }
}
