import AppKit
import SwiftUI

struct DaySectionView: View {
    let dayGroup: DayGroup
    let dayIndexNumber: Int
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let isCollapsed: Bool
    let isCompactWidth: Bool
    var tileMinWidth: CGFloat = 192
    let isSelectionMode: Bool
    let selectedIDs: Set<String>
    let focusedItemID: String?
    let onToggleCollapse: () -> Void
    let onSingleClickItem: (LibraryMediaItem, Bool, Bool) -> Void
    let onToggleSelection: (LibraryMediaItem, Bool) -> Void
    let onToggleSelectDay: ([LibraryMediaItem]) -> Void
    let onCorrectDayDates: (DayGroup) -> Void
    let onCorrectItemDate: (LibraryMediaItem) -> Void
    let onOpenItem: (LibraryMediaItem) -> Void
    let onSetAsTripCover: (LibraryMediaItem) -> Void
    let onTrashItem: (LibraryMediaItem) -> Void
    let onRemoveCloudItem: (LibraryMediaItem) -> Void
    var onPlayDaySlideshow: ((DayGroup) -> Void)? = nil

    @Environment(\.memoryBoxTheme) private var theme

    @State private var isEditingHeader: Bool = false
    @State private var draftLocation: String = ""
    @State private var draftTitle: String = ""
    @State private var draftNote: String = ""
    @State private var isLookingUpGPS: Bool = false
    @State private var showingPlaceSearchPopover: Bool = false
    @State private var placeSearchText: String = ""
    @State private var placeSearchResults: [PlaceSearchResult] = []
    @State private var isSearchingPlaces: Bool = false
    @State private var dayExifWriter = ExifLocationWriter()

    private var effectiveTileSpacing: CGFloat {
        if theme.style.usesPolaroidFrame { return tileMinWidth < 145 ? 10 : 18 }
        if tileMinWidth < 145 || isCompactWidth { return 8 }
        return 14
    }

    private var gridColumns: [GridItem] {
        let clampedMin = max(96, min(300, isCompactWidth ? min(tileMinWidth, 160) : tileMinWidth))
        let maxW = clampedMin + 72
        return [GridItem(.adaptive(minimum: clampedMin, maximum: maxW), spacing: effectiveTileSpacing)]
    }

    private var currentMeta: DayMetadata {
        tripStore.dayMetadata(for: dayGroup.dayKey)
    }

    private var firstGPSCoordinate: (lat: Double, lon: Double)? {
        for item in dayGroup.items {
            if let lat = item.exif.latitude, let lon = item.exif.longitude {
                return (lat, lon)
            }
        }
        return nil
    }

    private var hasMapPin: Bool {
        currentMeta.hasCoordinates || firstGPSCoordinate != nil
    }

    private var hasVisibleTextMeta: Bool {
        !currentMeta.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentMeta.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentMeta.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let coverPath = tripStore.effectiveCoverStandardizedPath
        let coverAssetID = tripStore.effectiveCoverApplePhotosAssetID
        VStack(alignment: .leading, spacing: isCollapsed ? 0 : 14) {
            dayHeaderCard

            if !isCollapsed {
                let isDense = tileMinWidth < 145
                LazyVGrid(columns: gridColumns, spacing: effectiveTileSpacing) {
                    ForEach(dayGroup.items) { item in
                        let itemMeta = tripStore.itemMetadata(for: item.relativePath)
                        let isCover: Bool = {
                            if let assetID = item.applePhotosAssetID {
                                return coverAssetID != nil && coverAssetID == assetID
                            }
                            return coverPath != nil && coverPath == item.url.path
                        }()
                        let removeHandler: (() -> Void)? = {
                            if let assetID = item.applePhotosAssetID, tripStore.isManuallyAddedCloudAsset(assetID) {
                                return { onRemoveCloudItem(item) }
                            }
                            return nil
                        }()
                        LibraryGridItemView(
                            item: item,
                            isFavorite: itemMeta.isFavorite,
                            rating: itemMeta.rating,
                            hasNote: !itemMeta.note.isEmpty,
                            hasQuickEdit: itemMeta.hasActiveEdit,
                            isTripCover: isCover,
                            isSelectionMode: isSelectionMode,
                            isSelected: selectedIDs.contains(item.id),
                            isFocused: focusedItemID == item.id,
                            isDenseTile: isDense,
                            selectedCount: selectedIDs.count,
                            onToggleFavorite: {
                                tripStore.toggleFavorite(for: item.relativePath)
                            },
                            onSetRating: { newRating in
                                tripStore.setRating(newRating, for: item.relativePath)
                            },
                            onSingleClick: { isCmd, isShift in
                                onSingleClickItem(item, isCmd, isShift)
                            },
                            onToggleSelection: { extendRange in
                                onToggleSelection(item, extendRange)
                            },
                            onCorrectDate: {
                                onCorrectItemDate(item)
                            },
                            onOpen: {
                                onOpenItem(item)
                            },
                            onSetAsTripCover: {
                                onSetAsTripCover(item)
                            },
                            onTrash: {
                                onTrashItem(item)
                            },
                            onRemoveFromTrip: removeHandler
                        )
                        .id(item.id)
                    }
                }
            }
        }
    }

    // MARK: - Progressive Disclosure Day Header Card

    private var dayHeaderCard: some View {
        let meta = currentMeta
        let unsyncedDayCount = tripStore.unsyncedApplePhotosCount(forDayKey: dayGroup.dayKey)
        let allDaySelected = !dayGroup.items.isEmpty && dayGroup.items.allSatisfy { selectedIDs.contains($0.id) }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                // Collapse/Expand chevron + Day pill + Date
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        onToggleCollapse()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)

                        Text(theme.style == .analog ? String(format: "ROLL #%02d", dayIndexNumber) : "Tag \(dayIndexNumber)")
                            .font(theme.metaFont(size: 11))
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, isCompactWidth ? 7 : 9)
                            .padding(.vertical, 3)
                            .background(theme.accent, in: Capsule())
                            .fixedSize()

                        Text(dayGroup.formattedDate)
                            .font(theme.dayTitleFont(size: isCompactWidth ? 16 : (theme.style == .editorial ? 21 : 18)))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? "Tag ausklappen" : "Tag einklappen")

                // When collapsed, show compact location/title hint inline
                if isCollapsed, !meta.location.isEmpty || !meta.title.isEmpty {
                    let hint = [meta.location, meta.title].filter { !$0.isEmpty }.joined(separator: " · ")
                    Text("· \(hint)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if isSelectionMode {
                    if let onPlayDaySlideshow, !dayGroup.items.isEmpty {
                        Button {
                            onPlayDaySlideshow(dayGroup)
                        } label: {
                            Label("Diesen Tag als Diashow starten", systemImage: "play.rectangle.fill")
                        }
                        Divider()
                    }

                    Button {
                        onToggleSelectDay(dayGroup.items)
                    } label: {
                        Label(
                            allDaySelected ? "Tag abwählen" : "Tag auswählen",
                            systemImage: allDaySelected ? "checkmark.circle.fill" : "circle"
                        )
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                // Progressive disclosure trigger: quiet "+ Ort / Notiz" when empty, or "Fertig" while editing
                if !isCollapsed {
                    if isEditingHeader {
                        Button("Fertig") {
                            commitHeaderEdits()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else if !hasVisibleTextMeta {
                        HStack(spacing: 4) {
                            if let coords = firstGPSCoordinate {
                                Button {
                                    lookupLocationFromGPS(lat: coords.lat, lon: coords.lon)
                                } label: {
                                    if isLookingUpGPS {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "location.fill")
                                            .font(.caption2)
                                            .foregroundStyle(theme.accent)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(isLookingUpGPS)
                                .help("Ort automatisch aus Foto-GPS erkennen")
                            }

                            Button {
                                beginHeaderEditing()
                            } label: {
                                if isCompactWidth {
                                    Image(systemName: "plus")
                                        .font(.caption.weight(.semibold))
                                } else {
                                    Label("Ort / Notiz", systemImage: "plus")
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .help("Ort, Tagestitel oder Tagesnotiz hinzufügen")
                        }
                    }
                }

                // Compact media count pill
                Text(dayGroup.mediaSummary)
                    .font(theme.metaFont(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, isCompactWidth ? 7 : 9)
                    .padding(.vertical, 4)
                    .background(theme.inputBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border.opacity(0.8), lineWidth: 1))
                    .fixedSize()

                // Subtle Share button (supports local AND cloud-streamed items on demand)
                ShareSheetButton(mediaItems: { dayGroup.items }, disabled: dayGroup.items.isEmpty) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Medien dieses Tages teilen (AirDrop, Nachrichten, …)")

                // Compact consolidated Day Actions menu (replaces noisy row of buttons on every day)
                Menu {
                    Button {
                        if isEditingHeader {
                            commitHeaderEdits()
                        } else {
                            if isCollapsed { onToggleCollapse() }
                            beginHeaderEditing()
                        }
                    } label: {
                        Label(isEditingHeader ? "Bearbeitung beenden" : "Ort, Titel & Notiz bearbeiten", systemImage: "pencil")
                    }

                    Button {
                        placeSearchText = currentMeta.location
                        placeSearchResults = []
                        showingPlaceSearchPopover = true
                        if !placeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            searchPlacesInPopover()
                        }
                    } label: {
                        Label("Ort auf Reisekarte suchen…", systemImage: "map")
                    }

                    Divider()

                    if let onPlayDaySlideshow, !dayGroup.items.isEmpty {
                        Button {
                            onPlayDaySlideshow(dayGroup)
                        } label: {
                            Label("Diesen Tag als Diashow starten", systemImage: "play.rectangle.fill")
                        }
                        Divider()
                    }

                    Button {
                        onToggleSelectDay(dayGroup.items)
                    } label: {
                        Label(
                            allDaySelected ? "Alle dieses Tages abwählen" : "Alle dieses Tages auswählen (\(dayGroup.items.count))",
                            systemImage: allDaySelected ? "checkmark.circle.fill" : "checkmark.circle"
                        )
                    }

                    Button {
                        onCorrectDayDates(dayGroup)
                    } label: {
                        Label("Datum & Uhrzeit dieses Tages korrigieren…", systemImage: "clock.arrow.2.circlepath")
                    }

                    Divider()

                    if unsyncedDayCount == 0 {
                        Label("Alle in Apple Fotos synchronisiert", systemImage: "checkmark.icloud.fill")
                    } else {
                        Button {
                            applePhotos.startLibraryUpload(items: dayGroup.items, tripStore: tripStore)
                        } label: {
                            Label("In Apple Fotos hochladen (\(unsyncedDayCount))", systemImage: "icloud.and.arrow.up")
                        }
                        .disabled(applePhotos.isUploading)
                    }

                    Divider()

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            onToggleCollapse()
                        }
                    } label: {
                        Label(isCollapsed ? "Tag ausklappen" : "Tag einklappen", systemImage: isCollapsed ? "chevron.down" : "chevron.up")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.semibold))
                }
                .menuStyle(.borderedButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .popover(isPresented: $showingPlaceSearchPopover, arrowEdge: .bottom) {
                    placeSearchPopover
                }
                .help("Weitere Tagesaktionen")
            }

            // Expanded Body: either calm read-only typography (click to edit) OR inline editor
            if !isCollapsed {
                if isEditingHeader {
                    inlineHeaderEditor
                } else if hasVisibleTextMeta {
                    calmMetadataSummary(meta: meta)
                }
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, isCollapsed ? 10 : 13)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(alignment: .leading) {
            if theme.style == .editorial {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.accent)
                    .frame(width: 3.5)
                    .padding(.vertical, isCollapsed ? 8 : 12)
                    .padding(.leading, 4)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
    }

    // MARK: - Calm Read-Only Metadata Summary (Click anywhere to edit inline)

    private func calmMetadataSummary(meta: DayMetadata) -> some View {
        let loc = meta.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = meta.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = meta.note.trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                if !loc.isEmpty || !title.isEmpty {
                    HStack(spacing: 8) {
                        if !loc.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: hasMapPin ? "mappin.circle.fill" : "mappin.and.ellipse")
                                    .font(.caption)
                                    .foregroundStyle(hasMapPin ? theme.accent : .secondary)
                                Text(loc)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                        }

                        if !loc.isEmpty && !title.isEmpty {
                            Text("·")
                                .foregroundStyle(.tertiary)
                        }

                        if !title.isEmpty {
                            Text(title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(loc.isEmpty ? .primary : .secondary)
                        }
                    }
                }

                if !note.isEmpty {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }

            Spacer(minLength: 8)

            Button {
                beginHeaderEditing()
            } label: {
                Image(systemName: "pencil")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(theme.inputBackground, in: Circle())
            }
            .buttonStyle(.plain)
            .help("Ort, Titel & Notiz bearbeiten")
        }
        .padding(.top, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            beginHeaderEditing()
        }
    }

    // MARK: - Inline Header Editor (Expanded on demand)

    private var inlineHeaderEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            if isCompactWidth {
                VStack(spacing: 8) {
                    locationInputRow
                    titleInputRow
                }
            } else {
                HStack(spacing: 10) {
                    locationInputRow
                    titleInputRow
                }
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "note.text")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .padding(.top, 2)
                TextField("Kurze Tagesnotiz…", text: $draftNote, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .lineLimit(1...5)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.inputBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.border.opacity(0.7), lineWidth: 1)
            )
        }
        .padding(.top, 2)
    }

    private var locationInputRow: some View {
        HStack(spacing: 6) {
            Image(systemName: hasMapPin ? "mappin.circle.fill" : "mappin.and.ellipse")
                .foregroundStyle(hasMapPin ? theme.accent : .secondary)
                .frame(width: 16)
            TextField("Ort (z. B. Kapstadt) — Enter verortet", text: $draftLocation)
                .textFieldStyle(.plain)
                .font(.subheadline.weight(.medium))
                .onSubmit {
                    commitHeaderEdits(geocodeLocation: true)
                }

            if let coords = firstGPSCoordinate {
                Button {
                    lookupLocationFromGPS(lat: coords.lat, lon: coords.lon)
                } label: {
                    if isLookingUpGPS {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "location.fill")
                            .font(.caption)
                            .foregroundStyle(theme.accent)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isLookingUpGPS)
                .help("Ort automatisch aus Foto-GPS erkennen")
            }

            Button {
                placeSearchText = draftLocation
                placeSearchResults = []
                showingPlaceSearchPopover = true
                if !placeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    searchPlacesInPopover()
                }
            } label: {
                Image(systemName: "map.fill")
                    .font(.caption)
                    .foregroundStyle(hasMapPin ? theme.accent : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(hasMapPin ? theme.subtleAccentFill : Color.clear, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(hasMapPin ? "Auf der Karte verortet — Ort suchen oder ändern" : "Ort suchen & auf der Reisekarte pinnen")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(hasMapPin ? theme.accent.opacity(0.35) : theme.border, lineWidth: 1)
        )
    }

    private var titleInputRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.quote")
                .foregroundStyle(.secondary)
                .frame(width: 16)
            TextField("Tagestitel hinzufügen…", text: $draftTitle)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .onSubmit {
                    commitHeaderEdits()
                }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
    }

    private func beginHeaderEditing() {
        let meta = currentMeta
        draftLocation = meta.location
        draftTitle = meta.title
        draftNote = meta.note
        withAnimation(.easeInOut(duration: 0.16)) {
            isEditingHeader = true
        }
    }

    private func commitHeaderEdits(geocodeLocation: Bool = false) {
        var updated = currentMeta
        let trimmedLocation = draftLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        let locationChanged = updated.location != draftLocation
        updated.location = draftLocation
        if trimmedLocation.isEmpty {
            updated.latitude = nil
            updated.longitude = nil
        }
        updated.title = draftTitle
        updated.note = draftNote

        tripStore.applyDayMetadataUndoable(updated, for: dayGroup.dayKey, actionName: "Tagesinfo bearbeiten")

        withAnimation(.easeInOut(duration: 0.16)) {
            isEditingHeader = false
        }

        if (geocodeLocation || locationChanged), !trimmedLocation.isEmpty {
            geocodeTypedLocation(trimmedLocation)
        }
    }

    // MARK: - Place Search Popover

    private var placeSearchPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "map.fill")
                    .foregroundStyle(theme.accent)
                Text("Ort auf der Karte zuweisen")
                    .font(.headline)
            }

            HStack(spacing: 6) {
                TextField("Stadt, Park, Sehenswürdigkeit…", text: $placeSearchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        searchPlacesInPopover()
                    }
                Button("Suchen") {
                    searchPlacesInPopover()
                }
                .buttonStyle(.borderedProminent)
                .disabled(placeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearchingPlaces)
            }

            if isSearchingPlaces {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Suche Orte…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if !placeSearchResults.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(placeSearchResults) { result in
                        Button {
                            tripStore.setDayLocationAndCoordinates(
                                location: result.displayName,
                                latitude: result.latitude,
                                longitude: result.longitude,
                                for: dayGroup.dayKey
                            )
                            draftLocation = result.displayName
                            showingPlaceSearchPopover = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "mappin.and.ellipse")
                                    .foregroundStyle(theme.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(result.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("Gib einen Ortsnamen ein und klicke auf «Suchen» — der Tag erscheint dann sofort als Etappe auf deiner Reisekarte.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let meta = currentMeta
            if meta.hasCoordinates, let lat = meta.latitude, let lon = meta.longitude, !dayGroup.items.isEmpty {
                Divider().overlay(theme.border)
                Button {
                    let assignments = dayGroup.items.map { item in
                        (item: item, latitude: lat, longitude: lon, elevation: Optional<Double>.none)
                    }
                    dayExifWriter.writeCoordinates(assignments: assignments, writeToExifFiles: true, tripStore: tripStore)
                } label: {
                    if dayExifWriter.isRunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Tagesort in Foto-EXIF schreiben (\(dayGroup.items.count))", systemImage: "location.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(dayExifWriter.isRunning)

                if let report = dayExifWriter.lastReport {
                    Text("\(report.exifWrittenCount) EXIF-Dateien & \(report.updatedItemsCount) Einträge verortet.")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func searchPlacesInPopover() {
        let query = placeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isSearchingPlaces = true
        Task {
            let results = await LocationLookupService.searchPlaces(query)
            isSearchingPlaces = false
            placeSearchResults = results
        }
    }

    private func geocodeTypedLocation(_ query: String) {
        guard !query.isEmpty else { return }
        Task {
            if let match = await LocationLookupService.geocodePlaceName(query) {
                tripStore.updateDayCoordinates(
                    latitude: match.latitude,
                    longitude: match.longitude,
                    for: dayGroup.dayKey
                )
            }
        }
    }

    private func lookupLocationFromGPS(lat: Double, lon: Double) {
        isLookingUpGPS = true
        Task {
            let place = await LocationLookupService.lookupPlaceName(latitude: lat, longitude: lon)
            isLookingUpGPS = false
            if let place, !place.isEmpty {
                tripStore.setDayLocationAndCoordinates(
                    location: place,
                    latitude: lat,
                    longitude: lon,
                    for: dayGroup.dayKey
                )
                draftLocation = place
            }
        }
    }
}
