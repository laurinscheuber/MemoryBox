import AppKit
import SwiftUI

struct ApplePhotosPickerSheetView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService

    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme

    @State private var useDateFilter: Bool = true
    @State private var startDate: Date = Calendar.current.date(byAdding: .day, value: -14, to: Date()) ?? Date()
    @State private var endDate: Date = Date()
    @State private var albumFilterKey: String = "all"
    @State private var mediaFilter: ApplePhotosPickerMediaFilter = .all
    @State private var hideAlreadyInTrip: Bool = true
    @State private var storageMode: ApplePhotosStorageMode = .streamDirect
    @State private var candidates: [ApplePhotosPickerCandidate] = []
    @State private var selectedIDs: Set<String> = []
    @State private var lastAnchorID: String?
    @State private var isLoading: Bool = false
    @State private var reloadTask: Task<Void, Never>?

    private let gridColumns = [
        GridItem(.adaptive(minimum: 132, maximum: 175), spacing: 10)
    ]

    private var tripDateSpan: (start: Date, end: Date)? {
        guard let first = tripStore.chronologicalDayGroups.first?.date,
              let last = tripStore.chronologicalDayGroups.last?.date
        else { return nil }
        return (min(first, last), max(first, last))
    }

    private var visibleCandidates: [ApplePhotosPickerCandidate] {
        if hideAlreadyInTrip {
            return candidates.filter { !$0.isAlreadyInTrip }
        }
        return candidates
    }

    private var groupedByDay: [(dayKey: String, formattedDate: String, items: [ApplePhotosPickerCandidate])] {
        let dict = Dictionary(grouping: visibleCandidates) { $0.dayKey }
        return dict.keys.sorted().map { key in
            (
                dayKey: key,
                formattedDate: DateFormatters.swissDayHeader(fromDayKey: key),
                items: dict[key] ?? []
            )
        }
    }

    private var resolvedAlbumFilter: ApplePhotosPickerAlbumFilter {
        if albumFilterKey == "all" {
            return .allLibrary
        }
        if albumFilterKey == "favorites" {
            return .favoritesOnly
        }
        if let shared = applePhotos.sharedAlbumOptions.first(where: { $0.id == albumFilterKey }) {
            return .album(id: shared.id, title: shared.title, isShared: true)
        }
        if let regular = applePhotos.regularAlbumOptions.first(where: { $0.id == albumFilterKey }) {
            return .album(id: regular.id, title: regular.title, isShared: false)
        }
        return .allLibrary
    }

    private var queryReloadKey: String {
        "\(useDateFilter)|\(Int(startDate.timeIntervalSince1970))|\(Int(endDate.timeIntervalSince1970))|\(albumFilterKey)|\(mediaFilter.rawValue)|\(applePhotos.isAuthorized)"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(theme.border)
            filterBar
            Divider().overlay(theme.border)
            contentGrid
            Divider().overlay(theme.border)
            footerBar
        }
        .frame(minWidth: 740, idealWidth: 900, maxWidth: 1120, minHeight: 540, idealHeight: 660, maxHeight: 820)
        .background(theme.canvasBackground)
        .onAppear {
            initializeDefaults()
            applePhotos.refreshAuthorizationStatus()
            if applePhotos.isAuthorized {
                applePhotos.loadAllAlbums(force: true)
                reloadCandidates()
            }
        }
        .onDisappear {
            reloadTask?.cancel()
        }
        .onChange(of: queryReloadKey) { _, _ in
            reloadCandidates()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.subtleAccentFill)
                    .frame(width: 36, height: 36)
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Aus Apple Fotos hinzufügen")
                    .font(theme.sectionTitleFont(size: 17))
                Text("Durchsuche deine Apple-Fotos-Mediathek oder Alben nach Zeitraum für «\(tripStore.targetFolderName)»")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
            .help("Schliessen")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .background(theme.cardBackground)
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Row 1: Timeframe + Quick Presets + Album source
            HStack(spacing: 10) {
                Toggle("Zeitraum", isOn: $useDateFilter)
                    .toggleStyle(.checkbox)
                    .font(.caption.weight(.semibold))

                if useDateFilter {
                    DatePicker("Von", selection: $startDate, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .frame(width: 108)

                    Text("–")
                        .foregroundStyle(.secondary)

                    DatePicker("Bis", selection: $endDate, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .frame(width: 108)

                    HStack(spacing: 4) {
                        if let span = tripDateSpan {
                            presetChip("Reisezeitraum") {
                                startDate = span.start
                                endDate = span.end
                            }
                            presetChip("±2 Tage") {
                                let cal = Calendar.current
                                startDate = cal.date(byAdding: .day, value: -2, to: startDate) ?? startDate
                                endDate = cal.date(byAdding: .day, value: 2, to: endDate) ?? endDate
                            }
                        }
                        presetChip("7 Tage") {
                            endDate = Date()
                            startDate = Calendar.current.date(byAdding: .day, value: -7, to: endDate) ?? endDate
                        }
                        presetChip("30 Tage") {
                            endDate = Date()
                            startDate = Calendar.current.date(byAdding: .day, value: -30, to: endDate) ?? endDate
                        }
                    }
                }

                Spacer(minLength: 8)

                Picker("Quelle", selection: $albumFilterKey) {
                    Text("Ganze Mediathek").tag("all")
                    Text("Nur Favoriten (♥)").tag("favorites")
                    if !applePhotos.regularAlbumOptions.isEmpty {
                        Section("Eigene Alben") {
                            ForEach(applePhotos.regularAlbumOptions) { album in
                                Text(album.title).tag(album.id)
                            }
                        }
                    }
                    if !applePhotos.sharedAlbumOptions.isEmpty {
                        Section("Geteilte Alben") {
                            ForEach(applePhotos.sharedAlbumOptions) { album in
                                Label(album.title, systemImage: "person.2.fill").tag(album.id)
                            }
                        }
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }

            // Row 2: Media type + Hide existing + Selection helpers
            HStack(spacing: 10) {
                Picker("Medientyp", selection: $mediaFilter) {
                    ForEach(ApplePhotosPickerMediaFilter.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)

                Toggle("Bereits in Reise ausblenden", isOn: $hideAlreadyInTrip)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Spacer()

                let visibleCount = visibleCandidates.count
                Text("\(visibleCount) \(visibleCount == 1 ? "Medium" : "Medien")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button("Alle wählen") {
                    for item in visibleCandidates where !item.isAlreadyInTrip {
                        selectedIDs.insert(item.id)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(visibleCandidates.allSatisfy(\.isAlreadyInTrip))

                if !selectedIDs.isEmpty {
                    Button("Keine") {
                        selectedIDs.removeAll()
                        lastAnchorID = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.cardBackground.opacity(0.65))
    }

    private func presetChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    // MARK: - Grid Content

    @ViewBuilder
    private var contentGrid: some View {
        if !applePhotos.isAuthorized {
            VStack(spacing: 14) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 40))
                    .foregroundStyle(theme.accent)
                Text("Zugriff auf Apple Fotos erforderlich")
                    .font(theme.sectionTitleFont(size: 17))
                Text("Erlaube MemoryBox den Zugriff auf Apple Fotos, um deine Mediathek nach Zeitraum und Alben zu durchsuchen.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button(applePhotos.authorizationStatus == .notDetermined ? "Zugriff erlauben" : "Systemeinstellungen öffnen") {
                    if applePhotos.authorizationStatus == .notDetermined {
                        Task {
                            let ok = await applePhotos.requestAccessIfNeeded()
                            if ok { reloadCandidates() }
                        }
                    } else {
                        applePhotos.openPrivacySettings()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
        } else if isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text("Durchsuche Apple Fotos…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleCandidates.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: candidates.isEmpty ? "calendar.badge.exclamationmark" : "checkmark.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(candidates.isEmpty ? Color.secondary : Color.green)
                Text(candidates.isEmpty ? "Keine Fotos oder Videos in diesem Zeitraum" : "Alle Medien dieses Zeitraums sind bereits in der Reise")
                    .font(theme.sectionTitleFont(size: 16))
                Text(candidates.isEmpty
                     ? "Erweitere den Datumsbereich (z. B. «±2 Tage» oder «30 Tage») oder deaktiviere den Zeitraum-Filter."
                     : "Deaktiviere «Bereits in Reise ausblenden», falls du alle Fotos anzeigen möchtest.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(groupedByDay, id: \.dayKey) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(group.formattedDate)
                                    .font(.subheadline.weight(.semibold))
                                Text("· \(group.items.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()

                                let selectable = group.items.filter { !$0.isAlreadyInTrip }
                                if !selectable.isEmpty {
                                    let allDayChosen = selectable.allSatisfy { selectedIDs.contains($0.id) }
                                    Button(allDayChosen ? "Tag abwählen" : "Tag wählen") {
                                        if allDayChosen {
                                            for item in selectable { selectedIDs.remove(item.id) }
                                        } else {
                                            for item in selectable { selectedIDs.insert(item.id) }
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }

                            LazyVGrid(columns: gridColumns, spacing: 10) {
                                ForEach(group.items) { candidate in
                                    PickerCandidateTile(
                                        candidate: candidate,
                                        isSelected: selectedIDs.contains(candidate.id),
                                        accent: theme.accent
                                    ) { extendRange in
                                        toggleCandidate(candidate, extendRange: extendRange)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Hinzufügen als:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Speicher-Modus", selection: $storageMode) {
                        Text("iCloud-Stream (~0 MB lokal)").tag(ApplePhotosStorageMode.streamDirect)
                        Text("Lokal herunterladen (Offline)").tag(ApplePhotosStorageMode.downloadLocal)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 340)
                }

                Text(storageMode == .streamDirect
                     ? "Sofort sichtbar in Timeline & Karte ohne zusätzlichen SSD-Speicherplatz."
                     : "Lädt ausgewählte Medien in voller Auflösung nach YYYY-MM-DD/ in deinen Reiseordner.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Abbrechen") {
                dismiss()
            }
            .buttonStyle(.bordered)

            Button {
                commitSelection()
            } label: {
                let count = selectedIDs.count
                Label(
                    count == 0 ? "Medien wählen" : "\(count) zur Reise hinzufügen",
                    systemImage: storageMode == .streamDirect ? "icloud.and.arrow.down" : "arrow.down.to.line"
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedIDs.isEmpty || (storageMode == .downloadLocal && tripStore.targetFolderURL == nil))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(theme.cardBackground)
    }

    // MARK: - Helpers

    private func initializeDefaults() {
        storageMode = tripStore.isDirectApplePhotosStreamMode ? .streamDirect : tripStore.applePhotosPullConfig.storageMode
        if let span = tripDateSpan {
            startDate = span.start
            endDate = span.end
        } else {
            endDate = Date()
            startDate = Calendar.current.date(byAdding: .day, value: -14, to: endDate) ?? endDate
        }
    }

    private func reloadCandidates() {
        reloadTask?.cancel()
        guard applePhotos.isAuthorized else {
            candidates = []
            isLoading = false
            return
        }
        let sDate = startDate
        let eDate = endDate
        let useFilter = useDateFilter
        let album = resolvedAlbumFilter
        let media = mediaFilter
        isLoading = true
        reloadTask = Task {
            let results = await applePhotos.fetchPickerCandidatesAsync(
                startDate: sDate,
                endDate: eDate,
                useDateFilter: useFilter,
                albumFilter: album,
                mediaFilter: media,
                tripStore: tripStore
            )
            guard !Task.isCancelled else { return }
            candidates = results
            let validIDs = Set(results.map(\.id))
            selectedIDs = selectedIDs.intersection(validIDs)
            isLoading = false
        }
    }

    private func toggleCandidate(_ candidate: ApplePhotosPickerCandidate, extendRange: Bool) {
        if extendRange,
           let anchorID = lastAnchorID,
           let startIdx = visibleCandidates.firstIndex(where: { $0.id == anchorID }),
           let endIdx = visibleCandidates.firstIndex(where: { $0.id == candidate.id })
        {
            let lower = min(startIdx, endIdx)
            let upper = max(startIdx, endIdx)
            for idx in lower...upper {
                let item = visibleCandidates[idx]
                if !item.isAlreadyInTrip {
                    selectedIDs.insert(item.id)
                }
            }
            return
        }

        if selectedIDs.contains(candidate.id) {
            selectedIDs.remove(candidate.id)
        } else {
            selectedIDs.insert(candidate.id)
            lastAnchorID = candidate.id
        }
    }

    private func commitSelection() {
        let orderedPicked = visibleCandidates
            .filter { selectedIDs.contains($0.id) }
            .map(\.id)
        guard !orderedPicked.isEmpty else { return }
        let chosenMode = storageMode
        dismiss()
        applePhotos.addPickedAssetsToTrip(
            assetIDs: orderedPicked,
            storageMode: chosenMode,
            tripStore: tripStore
        )
    }
}

private struct PickerCandidateTile: View {
    let candidate: ApplePhotosPickerCandidate
    let isSelected: Bool
    let accent: Color
    let onTap: (Bool) -> Void

    @State private var thumbnail: NSImage?

    private var displayedThumbnail: NSImage? {
        thumbnail ?? ThumbnailService.shared.cachedPhotoKitThumbnail(assetID: candidate.id, maxPixelSize: 320)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.08)

            if let displayedThumbnail {
                Image(nsImage: displayedThumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            } else {
                Image(systemName: candidate.mediaKind == .video ? "video" : "photo")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            if isSelected {
                accent.opacity(0.18)
            }
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.88), isSelected ? accent : .black.opacity(0.42))
                    .shadow(color: .black.opacity(0.45), radius: 2)

                if candidate.isAlreadyInTrip {
                    Text("In Reise")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.82), in: Capsule())
                }
            }
            .padding(6)
        }
        .overlay(alignment: .topTrailing) {
            if candidate.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.pink)
                    .padding(5)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(6)
            }
        }
        .overlay(alignment: .bottomLeading) {
            Text(DateFormatters.swissTimeOnly(from: candidate.captureDate))
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(5)
        }
        .overlay(alignment: .bottomTrailing) {
            if candidate.mediaKind == .video {
                HStack(spacing: 3) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 8))
                    Text(candidate.duration.map(MediaKind.formatDuration) ?? "Video")
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(5)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.white.opacity(0.14), lineWidth: isSelected ? 2.8 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            let isShift = NSEvent.modifierFlags.contains(.shift)
            onTap(isShift)
        }
        .task(id: candidate.id) {
            if let cached = ThumbnailService.shared.cachedPhotoKitThumbnail(assetID: candidate.id, maxPixelSize: 320) {
                thumbnail = cached
                return
            }
            thumbnail = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: candidate.id, maxPixelSize: 320)
        }
    }
}
