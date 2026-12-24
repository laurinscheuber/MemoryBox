import SwiftUI

struct DaySectionView: View {
    let dayGroup: DayGroup
    let dayIndexNumber: Int
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let isSelectionMode: Bool
    let selectedIDs: Set<String>
    let onToggleSelection: (LibraryMediaItem, Bool) -> Void
    let onToggleSelectDay: ([LibraryMediaItem]) -> Void
    let onCorrectDayDates: (DayGroup) -> Void
    let onCorrectItemDate: (LibraryMediaItem) -> Void
    let onSelectItem: (LibraryMediaItem) -> Void
    let onSetAsTripCover: (LibraryMediaItem) -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var isLookingUpGPS: Bool = false
    @State private var showingPlaceSearchPopover: Bool = false
    @State private var placeSearchText: String = ""
    @State private var placeSearchResults: [PlaceSearchResult] = []
    @State private var isSearchingPlaces: Bool = false
    @State private var dayExifWriter = ExifLocationWriter()

    private let gridColumns = [
        GridItem(.adaptive(minimum: 192, maximum: 255), spacing: 14)
    ]

    private var firstGPSCoordinate: (lat: Double, lon: Double)? {
        for item in dayGroup.items {
            if let lat = item.exif.latitude, let lon = item.exif.longitude {
                return (lat, lon)
            }
        }
        return nil
    }

    private var hasMapPin: Bool {
        tripStore.dayMetadata(for: dayGroup.dayKey).hasCoordinates || firstGPSCoordinate != nil
    }

    private var locationBinding: Binding<String> {
        Binding(
            get: { tripStore.dayMetadata(for: dayGroup.dayKey).location },
            set: { tripStore.updateDayLocation($0, for: dayGroup.dayKey) }
        )
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { tripStore.dayMetadata(for: dayGroup.dayKey).title },
            set: { tripStore.updateDayTitle($0, for: dayGroup.dayKey) }
        )
    }

    private var noteBinding: Binding<String> {
        Binding(
            get: { tripStore.dayMetadata(for: dayGroup.dayKey).note },
            set: { tripStore.updateDayNote($0, for: dayGroup.dayKey) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            dayHeaderCard

            LazyVGrid(columns: gridColumns, spacing: theme.style.usesPolaroidFrame ? 18 : 14) {
                ForEach(dayGroup.items) { item in
                    let itemMeta = tripStore.itemMetadata(for: item.relativePath)
                    LibraryGridItemView(
                        item: item,
                        isFavorite: itemMeta.isFavorite,
                        rating: itemMeta.rating,
                        hasNote: !itemMeta.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        hasQuickEdit: itemMeta.hasActiveEdit,
                        isTripCover: tripStore.effectiveCoverImageURL?.standardizedFileURL == item.url.standardizedFileURL,
                        isSelectionMode: isSelectionMode,
                        isSelected: selectedIDs.contains(item.id),
                        selectedCount: selectedIDs.count,
                        onToggleFavorite: {
                            tripStore.toggleFavorite(for: item.relativePath)
                        },
                        onSetRating: { newRating in
                            tripStore.setRating(newRating, for: item.relativePath)
                        },
                        onToggleSelection: { extendRange in
                            onToggleSelection(item, extendRange)
                        },
                        onCorrectDate: {
                            onCorrectItemDate(item)
                        },
                        onSelect: {
                            onSelectItem(item)
                        },
                        onSetAsTripCover: {
                            onSetAsTripCover(item)
                        }
                    )
                }
            }
        }
    }

    private var dayHeaderCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                // Distinctive MemoryBox day marker pill
                HStack(spacing: 6) {
                    Text(theme.style == .analog ? String(format: "ROLL #%02d", dayIndexNumber) : "Tag \(dayIndexNumber)")
                        .font(theme.metaFont(size: 11))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(theme.accent, in: Capsule())

                    Text(dayGroup.formattedDate)
                        .font(theme.dayTitleFont(size: theme.style == .editorial ? 22 : 19))
                        .foregroundStyle(.primary)
                }

                Spacer()

                if isSelectionMode {
                    let allDaySelected = !dayGroup.items.isEmpty && dayGroup.items.allSatisfy { selectedIDs.contains($0.id) }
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

                Text(dayGroup.mediaSummary)
                    .font(theme.metaFont(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(theme.inputBackground, in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border.opacity(0.8), lineWidth: 1))

                let unsyncedDayItems = tripStore.unsyncedApplePhotosItems(from: dayGroup.items)
                if unsyncedDayItems.isEmpty {
                    Label("In Fotos", systemImage: "checkmark.icloud.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.13), in: Capsule())
                        .help("Alle Medien dieses Tages wurden bereits in Apple Fotos importiert")
                } else {
                    Button {
                        applePhotos.startLibraryUpload(items: dayGroup.items, tripStore: tripStore)
                    } label: {
                        Label("In Fotos (\(unsyncedDayItems.count))", systemImage: "icloud.and.arrow.up")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(applePhotos.isUploading)
                    .help("Noch nicht synchronisierte Medien dieses Tages in Apple Fotos importieren")
                }

                ShareSheetButton(items: { dayGroup.items.map(\.url) }, disabled: dayGroup.items.isEmpty) {
                    Label("Teilen", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Medien dieses Tages über macOS teilen (z. B. «Geteilte Alben»)")

                Button {
                    onCorrectDayDates(dayGroup)
                } label: {
                    Image(systemName: "clock.arrow.2.circlepath")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Datum & Uhrzeit aller Medien dieses Tages korrigieren")
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: hasMapPin ? "mappin.circle.fill" : "mappin.and.ellipse")
                        .foregroundStyle(hasMapPin ? theme.accent : .secondary)
                        .frame(width: 16)
                    TextField("Ort (z. B. Kapstadt, Kirstenbosch) — Enter verortet auf Karte", text: locationBinding)
                        .textFieldStyle(.plain)
                        .font(.subheadline.weight(.medium))
                        .onSubmit {
                            geocodeTypedLocation()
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
                        placeSearchText = tripStore.dayMetadata(for: dayGroup.dayKey).location
                        placeSearchResults = []
                        showingPlaceSearchPopover.toggle()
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
                    .popover(isPresented: $showingPlaceSearchPopover, arrowEdge: .bottom) {
                        placeSearchPopover
                    }
                    .help(hasMapPin ? "Auf der Karte verortet — Ort suchen oder ändern" : "Ort suchen & auf der Reisekarte pinnen")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(hasMapPin ? theme.accent.opacity(0.35) : theme.border, lineWidth: 1)
                )

                HStack(spacing: 6) {
                    Image(systemName: "text.quote")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    TextField("Tagestitel hinzufügen…", text: titleBinding)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(theme.border, lineWidth: 1)
                )
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "note.text")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .padding(.top, 2)
                TextField("Kurze Tagesnotiz…", text: noteBinding, axis: .vertical)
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
        .padding(16)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(alignment: .leading) {
            if theme.style == .editorial {
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.accent)
                    .frame(width: 3.5)
                    .padding(.vertical, 14)
                    .padding(.leading, 4)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(theme.isDark ? 0.22 : 0.05), radius: 8, y: 2)
    }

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

            let meta = tripStore.dayMetadata(for: dayGroup.dayKey)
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

    private func geocodeTypedLocation() {
        let query = tripStore.dayMetadata(for: dayGroup.dayKey).location.trimmingCharacters(in: .whitespacesAndNewlines)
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
            }
        }
    }
}
