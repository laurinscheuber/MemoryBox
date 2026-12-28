import AppKit
import MapKit
import SwiftUI
import UniformTypeIdentifiers

private enum TripMapStyleChoice: String, CaseIterable, Identifiable {
    case standard
    case hybrid
    case imagery

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "Karte"
        case .hybrid: return "Hybrid"
        case .imagery: return "Satellit"
        }
    }

    var mapStyle: MapStyle {
        switch self {
        case .standard: return .standard(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic)
        case .imagery: return .imagery(elevation: .realistic)
        }
    }
}

struct TripMapView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService

    @Environment(\.memoryBoxTheme) private var theme

    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var mapStyleChoice: TripMapStyleChoice = .standard
    @State private var showPhotoPins: Bool = false
    @State private var showStopsDrawer: Bool = true
    @State private var selectedStopDayKey: String?
    @State private var selectedPhotoItem: LibraryMediaItem?
    @State private var selectedPhotoThumbnail: NSImage?
    @State private var lightboxItems: [LibraryMediaItem] = []
    @State private var lightboxItemID: String?

    // Place search & interactive click-to-pin state
    @State private var assigningDayKey: String?
    @State private var dropPinDayKey: String?
    @State private var placeQuery: String = ""
    @State private var placeResults: [PlaceSearchResult] = []
    @State private var isSearchingPlaces: Bool = false
    @State private var isAutoGeocoding: Bool = false
    @State private var statusBannerText: String?
    @State private var exifWriter = ExifLocationWriter()

    private var dayStops: [TripMapDayStop] {
        tripStore.mapDayStops
    }

    private var allDays: [DayGroup] {
        tripStore.chronologicalDayGroups
    }

    private var geotaggedItems: [LibraryMediaItem] {
        tripStore.geotaggedItems
    }

    private var selectedStop: TripMapDayStop? {
        guard let key = selectedStopDayKey else { return nil }
        return dayStops.first { $0.dayKey == key }
    }

    private var routeCoordinates: [CLLocationCoordinate2D] {
        dayStops.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    private var lightboxItem: LibraryMediaItem? {
        guard let id = lightboxItemID else { return nil }
        return lightboxItems.first { $0.id == id }
    }

    var body: some View {
        ZStack {
            if tripStore.targetFolderURL == nil {
                emptyNoTripView
            } else {
                interactiveMapStage
            }

            if let currentItem = lightboxItem {
                let currentIndex = lightboxItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
                LibraryLightboxView(
                    item: currentItem,
                    index: currentIndex,
                    totalCount: lightboxItems.count,
                    tripStore: tripStore,
                    applePhotos: applePhotos,
                    onPrevious: {
                        if currentIndex > 0 {
                            lightboxItemID = lightboxItems[currentIndex - 1].id
                        }
                    },
                    onNext: {
                        if currentIndex + 1 < lightboxItems.count {
                            lightboxItemID = lightboxItems[currentIndex + 1].id
                        }
                    },
                    onClose: {
                        lightboxItemID = nil
                    }
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .background(theme.canvasBackground)
        .alert(
            "EXIF-GPS aktualisiert",
            isPresented: Binding(
                get: { exifWriter.lastReport != nil },
                set: { if !$0 { exifWriter.lastReport = nil } }
            ),
            presenting: exifWriter.lastReport
        ) { _ in
            Button("OK", role: .cancel) {
                exifWriter.lastReport = nil
            }
        } message: { report in
            Text(
                "Verortete Medien: \(report.updatedItemsCount)\n"
                    + "Verlustfrei in Foto-EXIF geschrieben: \(report.exifWrittenCount)\n"
                    + "Zusätzlich in trip-data.json (RAW/Video): \(report.metadataOnlyCount)"
                    + (report.errors.isEmpty ? "" : "\n\nHinweise:\n\(report.errors.prefix(3).joined(separator: "\n"))")
            )
        }
        .task(id: tripStore.targetFolderURL) {
            selectedStopDayKey = nil
            selectedPhotoItem = nil
            assigningDayKey = nil
            dropPinDayKey = nil
            lightboxItemID = nil
            await runAutoGeocodeAndFit()
        }
        .onChange(of: dayStops.count) { _, _ in
            fitAllStops(animated: true)
        }
        .onChange(of: selectedPhotoItem?.id) { _, _ in
            Task {
                if let item = selectedPhotoItem {
                    selectedPhotoThumbnail = await ThumbnailService.shared.loadThumbnail(
                        for: item,
                        maxPixelSize: 320
                    )
                } else {
                    selectedPhotoThumbnail = nil
                }
            }
        }
    }

    // MARK: - Empty State (No Trip Folder Open)

    private var emptyNoTripView: some View {
        VStack(spacing: 16) {
            Image(systemName: "map.fill")
                .font(.system(size: 46))
                .foregroundStyle(theme.accent)
            Text("Keine Reise gewählt")
                .font(theme.dayTitleFont(size: 22))
            Text("Wähle oder erstelle links eine Reise-Ablage, um deine Reiseroute, Tagesorte und GPS-Aufnahmen auf der Karte zu erleben.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                tripStore.chooseTargetFolder()
            } label: {
                Label("Reiseordner wählen", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Interactive Map Stage (Always Visible!)

    private var interactiveMapStage: some View {
        ZStack {
            MapReader { proxy in
                Map(position: $cameraPosition) {
                    // Chronological travel route polyline connecting mapped trip days
                    if routeCoordinates.count >= 2 {
                        MapPolyline(coordinates: routeCoordinates)
                            .stroke(
                                theme.accent,
                                style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round, dash: [7, 5])
                            )
                    }

                    // Imported high-precision GPX hiking / driving tracks
                    ForEach(tripStore.gpxTracks) { track in
                        let trackCoords = track.points.map {
                            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                        }
                        if trackCoords.count >= 2 {
                            MapPolyline(coordinates: trackCoords)
                                .stroke(
                                    theme.secondaryAccent,
                                    style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round)
                                )
                        }
                    }

                    // Individual EXIF / Apple Photos GPS pins (when enabled or when no day stops exist)
                    if showPhotoPins || dayStops.isEmpty {
                        ForEach(geotaggedItems) { item in
                            if let lat = item.exif.latitude, let lon = item.exif.longitude {
                                Annotation(
                                    item.filename,
                                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                    anchor: .bottom
                                ) {
                                    photoPin(for: item)
                                }
                                .annotationTitles(.hidden)
                            }
                        }
                    }

                    // Chronological Day Stop Thumbnail Pins
                    ForEach(dayStops) { stop in
                        Annotation(
                            stop.locationName.isEmpty ? "Tag \(stop.dayNumber)" : stop.locationName,
                            coordinate: CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude),
                            anchor: .bottom
                        ) {
                            DayStopMapPin(
                                stop: stop,
                                isSelected: selectedStopDayKey == stop.dayKey,
                                accent: theme.accent,
                                onAccent: theme.onAccent,
                                cornerRadius: theme.style.usesPolaroidFrame ? 4 : 10,
                                usesPolaroid: theme.style.usesPolaroidFrame
                            ) {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    selectedPhotoItem = nil
                                    selectedStopDayKey = stop.dayKey
                                }
                                focusOnCoordinate(lat: stop.latitude, lon: stop.longitude, spanDelta: 0.16)
                            }
                        }
                        .annotationTitles(.hidden)
                    }
                }
                .mapStyle(mapStyleChoice.mapStyle)
                .mapControls {
                    MapCompass()
                    MapZoomStepper()
                    MapScaleView()
                }
                .onTapGesture { screenPoint in
                    guard let targetDayKey = dropPinDayKey,
                          let coord = proxy.convert(screenPoint, from: .local)
                    else { return }
                    placePinByMapTap(dayKey: targetDayKey, coordinate: coord)
                }
            }

            // Floating HUD overlay
            VStack(spacing: 0) {
                topHUDBar
                    .padding(.horizontal, 16)
                    .padding(.top, 14)

                if let dropKey = dropPinDayKey {
                    pinDropModeBanner(for: dropKey)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                } else if exifWriter.isRunning, let prog = exifWriter.progress {
                    HStack(spacing: 10) {
                        ProgressView(value: prog.fractionCompleted)
                            .frame(width: 150)
                        Text("Schreibe EXIF-GPS (\(prog.completedCount)/\(prog.totalCount)): \(prog.currentFilename)")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(theme.cardBackground.opacity(0.95), in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                    .padding(.top, 10)
                } else if let statusBannerText {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(theme.accent)
                        Text(statusBannerText)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button {
                            self.statusBannerText = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(theme.cardBackground.opacity(0.95), in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
                    .padding(.top, 10)
                    .frame(maxWidth: 460)
                }

                HStack(alignment: .top, spacing: 14) {
                    if showStopsDrawer {
                        stopsDrawer
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }

                    Spacer()
                }
                .padding(16)
                .frame(maxHeight: .infinity, alignment: .topLeading)

                // Bottom selected day or photo detail card
                HStack {
                    if let selectedStop {
                        selectedStopCard(for: selectedStop)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if let selectedPhotoItem {
                        selectedPhotoCard(for: selectedPhotoItem)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - Floating Top HUD

    private var topHUDBar: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showStopsDrawer.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showStopsDrawer ? "sidebar.left" : "list.bullet.rectangle")
                    Text("Etappen")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(theme.cardBackground.opacity(0.94), in: Capsule())
                .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 8, height: 8)
                Text(tripStore.targetFolderName)
                    .font(theme.sectionTitleFont(size: 13))
                Text("·")
                    .foregroundStyle(.secondary)
                Text("\(dayStops.count) von \(allDays.count) \(allDays.count == 1 ? "Tag" : "Tagen") verortet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !geotaggedItems.isEmpty {
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text("\(geotaggedItems.count) GPS-Medien")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isAutoGeocoding {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(theme.cardBackground.opacity(0.94), in: Capsule())
            .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)

            Spacer()

            if !geotaggedItems.isEmpty || !tripStore.unmappedDayGroups.isEmpty {
                Button {
                    Task {
                        isAutoGeocoding = true
                        let count = await tripStore.autoFillAllDaysFromPhotoGPS()
                        isAutoGeocoding = false
                        if count > 0 {
                            statusBannerText = "\(count) \(count == 1 ? "Tag" : "Tage") automatisch aus Foto-GPS verortet"
                            fitAllStops(animated: true)
                        } else {
                            statusBannerText = "Alle Tage mit GPS-Daten sind bereits verortet"
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isAutoGeocoding || tripStore.isAutoGeocodingAllDays {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "location.magnifyingglass")
                                .foregroundStyle(theme.accent)
                        }
                        Text("Alle Tage verorten")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(theme.cardBackground.opacity(0.94), in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .disabled(isAutoGeocoding || tripStore.isAutoGeocodingAllDays)
                .help("Erkennt automatisch alle noch leeren Tagesorte anhand der Foto-GPS-Daten")
            }

            Button {
                importGPXTrackFromDisk()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                        .foregroundStyle(theme.secondaryAccent)
                    Text("GPX laden")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(theme.cardBackground.opacity(0.94), in: Capsule())
                .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            }
            .buttonStyle(.plain)
            .help("GPX-Track (Komoot, Strava, Apple Watch) importieren & Fotos anhand des Zeitstempels verorten")

            if !geotaggedItems.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showPhotoPins.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showPhotoPins ? "camera.fill" : "camera")
                        Text(showPhotoPins ? "Foto-Pins an" : "Foto-Pins")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(showPhotoPins ? theme.onAccent : .primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(showPhotoPins ? theme.accent : theme.cardBackground.opacity(0.94), in: Capsule())
                    .overlay(Capsule().strokeBorder(showPhotoPins ? theme.accent : theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
                .help("Einzelne GPS-Aufnahmen zusätzlich zu den Tages-Etappen anzeigen")
            }

            if !dayStops.isEmpty || !geotaggedItems.isEmpty {
                Button {
                    fitAllStops(animated: true)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "scope")
                        Text("Alle zeigen")
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(theme.cardBackground.opacity(0.94), in: Capsule())
                    .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                }
                .buttonStyle(.plain)
            }

            Picker("Kartenstil", selection: $mapStyleChoice) {
                ForEach(TripMapStyleChoice.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 196)
            .padding(3)
            .background(theme.cardBackground.opacity(0.94), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
        }
    }

    // MARK: - Pin Drop Banner

    private func pinDropModeBanner(for dayKey: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.tap.fill")
                .foregroundStyle(theme.onAccent)
            Text("Klicke irgendwo auf die Karte, um «\(DateFormatters.swissDayHeader(fromDayKey: dayKey))» dort zu verorten.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(theme.onAccent)
            Spacer()
            Button("Abbrechen") {
                dropPinDayKey = nil
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
    }

    // MARK: - Floating Left Stops Drawer (Day List + Place Search)

    private var stopsDrawer: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Reise-Etappen")
                    .font(theme.sectionTitleFont(size: 14))
                Spacer()
                let pendingTextCount = tripStore.unmappedDayGroups.filter {
                    !tripStore.dayMetadata(for: $0.dayKey).location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }.count
                if pendingTextCount > 0 {
                    Button {
                        Task { await runAutoGeocodeAndFit() }
                    } label: {
                        Label("Auto (\(pendingTextCount))", systemImage: "wand.and.stars")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(isAutoGeocoding)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            Divider()
                .overlay(theme.border)

            if allDays.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Noch keine Tage in dieser Reise")
                        .font(.subheadline.weight(.medium))
                    Text("Importiere zuerst Fotos oder Videos über deine Kamera oder Apple Fotos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
            } else {
                if dayStops.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(theme.accent)
                            Text("Kamera ohne GPS? Kein Problem!")
                                .font(.caption.weight(.semibold))
                        }
                        Text("Wähle unten einen Tag, suche einen Ort (z. B. «Kapstadt») oder klicke «Pin setzen», um deine Route auf die Karte zu bringen.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(11)
                    .background(theme.subtleAccentFill)
                    Divider()
                        .overlay(theme.border)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if !tripStore.gpxTracks.isEmpty {
                            gpxTracksSection
                        }

                        ForEach(Array(allDays.enumerated()), id: \.element.id) { index, day in
                            drawerDayRow(day: day, dayNumber: index + 1)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(width: 315)
        .frame(maxHeight: 460)
        .background(theme.cardBackground.opacity(0.95), in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    private func drawerDayRow(day: DayGroup, dayNumber: Int) -> some View {
        let stop = dayStops.first { $0.dayKey == day.dayKey }
        let meta = tripStore.dayMetadata(for: day.dayKey)
        let isSelected = selectedStopDayKey == day.dayKey
        let isAssigning = assigningDayKey == day.dayKey

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(stop != nil ? theme.accent : theme.border.opacity(0.65))
                        .frame(width: 24, height: 24)
                    Text("\(dayNumber)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(stop != nil ? theme.onAccent : .secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(day.formattedDate)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

                    if !meta.location.isEmpty {
                        Label(meta.location, systemImage: stop != nil ? "mappin.circle.fill" : "mappin.slash")
                            .font(.caption2)
                            .foregroundStyle(stop != nil ? theme.accent : .orange)
                            .lineLimit(1)
                    } else if stop != nil {
                        Label("Aus Foto-GPS verortet", systemImage: "location.fill")
                            .font(.caption2)
                            .foregroundStyle(theme.accent)
                    } else {
                        Text("\(day.mediaSummary) · noch kein Ort")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if assigningDayKey == day.dayKey {
                            assigningDayKey = nil
                            placeResults = []
                        } else {
                            assigningDayKey = day.dayKey
                            placeQuery = meta.location
                            placeResults = []
                            if !meta.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                performPlaceSearch()
                            }
                        }
                    }
                } label: {
                    Text(stop != nil ? "Ändern" : "Ort wählen")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            stop != nil ? theme.inputBackground : theme.subtleAccentFill,
                            in: Capsule()
                        )
                        .foregroundStyle(stop != nil ? .primary : theme.accent)
                }
                .buttonStyle(.plain)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if let stop {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedPhotoItem = nil
                        selectedStopDayKey = stop.dayKey
                    }
                    focusOnCoordinate(lat: stop.latitude, lon: stop.longitude, spanDelta: 0.18)
                } else {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        assigningDayKey = day.dayKey
                        placeQuery = meta.location
                        placeResults = []
                    }
                }
            }

            if isAssigning {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Ort suchen (z. B. Kapstadt)…", text: $placeQuery)
                            .textFieldStyle(.plain)
                            .font(.caption)
                            .onSubmit {
                                performPlaceSearch()
                            }
                        if isSearchingPlaces {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Button("Suchen") {
                                performPlaceSearch()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            .disabled(placeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                    HStack(spacing: 6) {
                        Button {
                            dropPinDayKey = day.dayKey
                            assigningDayKey = nil
                        } label: {
                            Label("Pin auf Karte setzen", systemImage: "hand.tap")
                                .font(.caption2.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if meta.hasCoordinates {
                            Button(role: .destructive) {
                                tripStore.updateDayCoordinates(latitude: nil, longitude: nil, for: day.dayKey)
                                assigningDayKey = nil
                                if selectedStopDayKey == day.dayKey {
                                    selectedStopDayKey = nil
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption2)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Gespeicherten Pin entfernen")
                        }
                    }

                    if !placeResults.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(placeResults) { result in
                                Button {
                                    applyPlaceResult(result, to: day.dayKey)
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "mappin.and.ellipse")
                                            .font(.caption2)
                                            .foregroundStyle(theme.accent)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(result.title)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if !result.subtitle.isEmpty {
                                                Text(result.subtitle)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(9)
        .background(
            isSelected ? theme.subtleAccentFill : theme.inputBackground.opacity(0.65),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? theme.accent : theme.border.opacity(0.75), lineWidth: isSelected ? 1.5 : 1)
        )
    }

    // MARK: - Bottom Selected Day Stop Card (with Mini Filmstrip!)

    private func selectedStopCard(for stop: TripMapDayStop) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.accent)
                        .frame(width: 34, height: 34)
                    Text("\(stop.dayNumber)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(theme.onAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.formattedDate)
                        .font(theme.sectionTitleFont(size: 15))
                    HStack(spacing: 6) {
                        if !stop.locationName.isEmpty {
                            Label(stop.locationName, systemImage: "mappin.and.ellipse")
                                .foregroundStyle(theme.accent)
                        }
                        if !stop.title.isEmpty {
                            Text("·")
                                .foregroundStyle(.secondary)
                            Text(stop.title)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption.weight(.medium))
                }

                Spacer(minLength: 12)

                Button {
                    writeDayPinToExif(for: stop)
                } label: {
                    Label("In Foto-EXIF", systemImage: "location.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(stop.items.isEmpty || exifWriter.isRunning)
                .help("Schreibt diese Ortskoordinaten verlustfrei in die EXIF-Daten aller Fotos dieses Tages (damit sie auch in Apple Fotos erscheinen)")

                Button {
                    assigningDayKey = stop.dayKey
                    placeQuery = stop.locationName
                    showStopsDrawer = true
                } label: {
                    Label("Ort ändern", systemImage: "mappin.and.ellipse")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedStopDayKey = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .buttonStyle(.plain)
            }

            if !stop.items.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(stop.items.prefix(24)) { item in
                            MapStripThumb(item: item, cornerRadius: theme.style.tileCornerRadius) {
                                lightboxItems = stop.items
                                lightboxItemID = item.id
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 640)
        .background(theme.cardBackground.opacity(0.96), in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
    }

    // MARK: - Individual Photo Pin & Card

    private func photoPin(for item: LibraryMediaItem) -> some View {
        let isSelected = selectedPhotoItem?.id == item.id
        let isFav = tripStore.isFavorite(relativePath: item.relativePath)

        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedStopDayKey = nil
                selectedPhotoItem = item
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isSelected ? theme.accent : (isFav ? theme.secondaryAccent : theme.deepTone))
                    .frame(width: isSelected ? 32 : 24, height: isSelected ? 32 : 24)
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1)

                Image(systemName: item.mediaKind == .video ? "video.fill" : (isFav ? "star.fill" : "camera.fill"))
                    .font(.system(size: isSelected ? 13 : 10, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay(
                Circle()
                    .strokeBorder(.white, lineWidth: isSelected ? 2.5 : 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func selectedPhotoCard(for item: LibraryMediaItem) -> some View {
        let dayMeta = tripStore.dayMetadata(for: item.dayKey)
        return HStack(spacing: 14) {
            ZStack {
                theme.inputBackground
                if let selectedPhotoThumbnail {
                    Image(nsImage: selectedPhotoThumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: item.mediaKind == .video ? "video" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(DateFormatters.swissDayHeader(fromDayKey: item.dayKey))
                    .font(theme.sectionTitleFont(size: 14))
                if !dayMeta.location.isEmpty {
                    Label(dayMeta.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(theme.accent)
                }
                HStack(spacing: 6) {
                    Text(item.filename)
                    if let camera = item.exif.displayCameraName {
                        Text("·")
                        Text(camera)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Button {
                lightboxItems = geotaggedItems
                lightboxItemID = item.id
            } label: {
                Label("Ansehen", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                withAnimation {
                    selectedPhotoItem = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: 480)
        .background(theme.cardBackground.opacity(0.96), in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.20), radius: 12, y: 4)
    }

    // MARK: - GPX Tracks Drawer Section & Actions

    private var gpxTracksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("GPX-Tracks (\(tripStore.gpxTracks.count))", systemImage: "point.topleft.down.to.point.bottomright.curvepath.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.secondaryAccent)
                Spacer()
                Button("Fotos matchen") {
                    matchAllPhotosToGPXTracks(writeExif: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .disabled(exifWriter.isRunning || tripStore.libraryItems.isEmpty)
                .help("Ordnet Nikon-/DJI-Fotos per Zeitstempel den GPX-Tracks zu & schreibt GPS verlustfrei in EXIF")
            }

            ForEach(tripStore.gpxTracks) { track in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(theme.secondaryAccent)
                        .frame(width: 4, height: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(track.distanceKilometersText)
                            if let ele = track.elevationGainText {
                                Text("·")
                                Text(ele)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        if let first = track.points.first {
                            focusOnCoordinate(lat: first.latitude, lon: first.longitude, spanDelta: 0.14)
                        }
                    } label: {
                        Image(systemName: "scope")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .help("Zum GPX-Track springen")

                    Button(role: .destructive) {
                        tripStore.removeGPXTrack(id: track.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("GPX-Track entfernen")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Divider().overlay(theme.border)
        }
    }

    private func importGPXTrackFromDisk() {
        let panel = NSOpenPanel()
        panel.title = "GPX-Track importieren"
        panel.message = "Wähle eine oder mehrere .gpx-Dateien (Komoot, Strava, Apple Watch, Garmin), um die Route anzuzeigen und deine Fotos zu verorten."
        panel.prompt = "GPX importieren"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if let gpxType = UTType(filenameExtension: "gpx") {
            panel.allowedContentTypes = [gpxType, .xml]
        }

        guard panel.runModal() == .OK else { return }
        var importedTracks = 0
        for url in panel.urls {
            if let track = try? GPXService.parseGPX(at: url) {
                tripStore.addGPXTrack(track)
                importedTracks += 1
            }
        }
        if importedTracks > 0 {
            matchAllPhotosToGPXTracks(writeExif: true)
            fitAllStops(animated: true)
        }
    }

    private func matchAllPhotosToGPXTracks(writeExif: Bool) {
        let tracks = tripStore.gpxTracks
        guard !tracks.isEmpty else { return }

        var assignments: [(item: LibraryMediaItem, latitude: Double, longitude: Double, elevation: Double?)] = []
        for item in tripStore.libraryItems {
            if let match = GPXService.matchCoordinate(for: item.captureDate, in: tracks) {
                assignments.append((item, match.latitude, match.longitude, match.elevation))
            }
        }

        if assignments.isEmpty {
            statusBannerText = "GPX-Track geladen — keine Fotos mit passendem Zeitstempel (±15 Min.) gefunden."
            return
        }

        statusBannerText = "\(assignments.count) Fotos wurden zeitlich dem GPX-Track zugeordnet!"
        exifWriter.writeCoordinates(assignments: assignments, writeToExifFiles: writeExif, tripStore: tripStore)
    }

    private func writeDayPinToExif(for stop: TripMapDayStop) {
        let assignments = stop.items.map { item in
            (item: item, latitude: stop.latitude, longitude: stop.longitude, elevation: Optional<Double>.none)
        }
        exifWriter.writeCoordinates(assignments: assignments, writeToExifFiles: true, tripStore: tripStore)
    }

    // MARK: - Actions & Camera Helpers

    private func runAutoGeocodeAndFit() async {
        fitAllStops(animated: false)
        let pending = tripStore.unmappedDayGroups.filter {
            !tripStore.dayMetadata(for: $0.dayKey).location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !pending.isEmpty else { return }

        isAutoGeocoding = true
        let resolved = await tripStore.autoGeocodeUnmappedDays()
        isAutoGeocoding = false

        if resolved > 0 {
            statusBannerText = "\(resolved) \(resolved == 1 ? "Tagesort wurde" : "Tagesorte wurden") automatisch auf der Karte verortet."
            fitAllStops(animated: true)
        }
    }

    private func performPlaceSearch() {
        let query = placeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isSearchingPlaces = true
        Task {
            let results = await LocationLookupService.searchPlaces(query)
            isSearchingPlaces = false
            placeResults = results
        }
    }

    private func applyPlaceResult(_ result: PlaceSearchResult, to dayKey: String) {
        tripStore.setDayLocationAndCoordinates(
            location: result.displayName,
            latitude: result.latitude,
            longitude: result.longitude,
            for: dayKey
        )
        assigningDayKey = nil
        placeResults = []
        selectedStopDayKey = dayKey
        focusOnCoordinate(lat: result.latitude, lon: result.longitude, spanDelta: 0.22)
    }

    private func placePinByMapTap(dayKey: String, coordinate: CLLocationCoordinate2D) {
        dropPinDayKey = nil
        tripStore.updateDayCoordinates(latitude: coordinate.latitude, longitude: coordinate.longitude, for: dayKey)
        selectedStopDayKey = dayKey
        focusOnCoordinate(lat: coordinate.latitude, lon: coordinate.longitude, spanDelta: 0.22)

        let existingLocation = tripStore.dayMetadata(for: dayKey).location.trimmingCharacters(in: .whitespacesAndNewlines)
        if existingLocation.isEmpty {
            Task {
                if let place = await LocationLookupService.lookupPlaceName(
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude
                ) {
                    tripStore.updateDayLocation(place, for: dayKey)
                }
            }
        }
    }

    private func focusOnCoordinate(lat: Double, lon: Double, spanDelta: Double) {
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
            span: MKCoordinateSpan(latitudeDelta: spanDelta, longitudeDelta: spanDelta)
        )
        withAnimation(.easeInOut(duration: 0.35)) {
            cameraPosition = .region(region)
        }
    }

    private func fitAllStops(animated: Bool) {
        var coords = routeCoordinates
        for track in tripStore.gpxTracks {
            coords.append(contentsOf: track.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
        }
        if coords.isEmpty {
            coords = geotaggedItems.compactMap { item in
                guard let lat = item.exif.latitude, let lon = item.exif.longitude else { return nil }
                return CLLocationCoordinate2D(latitude: lat, longitude: lon)
            }
        }
        guard !coords.isEmpty else { return }

        let targetPosition: MapCameraPosition
        if coords.count == 1, let only = coords.first {
            targetPosition = .region(
                MKCoordinateRegion(
                    center: only,
                    span: MKCoordinateSpan(latitudeDelta: 0.24, longitudeDelta: 0.24)
                )
            )
        } else {
            let lats = coords.map(\.latitude)
            let lons = coords.map(\.longitude)
            let minLat = lats.min() ?? 0
            let maxLat = lats.max() ?? 0
            let minLon = lons.min() ?? 0
            let maxLon = lons.max() ?? 0

            let center = CLLocationCoordinate2D(
                latitude: (minLat + maxLat) / 2.0,
                longitude: (minLon + maxLon) / 2.0
            )
            let latDelta = max(0.18, (maxLat - minLat) * 1.48)
            let lonDelta = max(0.18, (maxLon - minLon) * 1.48)
            targetPosition = .region(
                MKCoordinateRegion(
                    center: center,
                    span: MKCoordinateSpan(latitudeDelta: min(140, latDelta), longitudeDelta: min(320, lonDelta))
                )
            )
        }

        if animated {
            withAnimation(.easeInOut(duration: 0.4)) {
                cameraPosition = targetPosition
            }
        } else {
            cameraPosition = targetPosition
        }
    }
}

// MARK: - Custom Day Stop Thumbnail Pin

private struct DayStopMapPin: View {
    let stop: TripMapDayStop
    let isSelected: Bool
    let accent: Color
    let onAccent: Color
    let cornerRadius: CGFloat
    let usesPolaroid: Bool
    let onTap: () -> Void

    @State private var thumb: NSImage?

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 3) {
                ZStack(alignment: .topLeading) {
                    ZStack {
                        Color.black.opacity(0.25)
                        if let thumb {
                            Image(nsImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: isSelected ? 64 : 52, height: isSelected ? 52 : 42)
                                .clipped()
                        } else {
                            Image(systemName: "photo")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .frame(width: isSelected ? 64 : 52, height: isSelected ? 52 : 42)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius * 0.7, style: .continuous))
                    .padding(usesPolaroid ? 4 : 3)
                    .padding(.bottom, usesPolaroid ? 6 : 0)
                    .background(
                        usesPolaroid ? Color(red: 0.98, green: 0.96, blue: 0.93) : Color.white,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(isSelected ? accent : .white, lineWidth: isSelected ? 2.5 : 1.5)
                    )
                    .shadow(color: .black.opacity(isSelected ? 0.35 : 0.24), radius: isSelected ? 7 : 4, y: 2)

                    Text("T\(stop.dayNumber)")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(onAccent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(accent, in: Capsule())
                        .offset(x: -5, y: -5)
                }

                if !stop.locationName.isEmpty {
                    Text(stop.locationName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(maxWidth: 120)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.72), in: Capsule())
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: stop.coverItem?.id) {
            if let cover = stop.coverItem {
                thumb = await ThumbnailService.shared.loadThumbnail(for: cover, maxPixelSize: 180)
            }
        }
    }
}

private struct MapStripThumb: View {
    let item: LibraryMediaItem
    let cornerRadius: CGFloat
    let onTap: () -> Void

    @State private var thumb: NSImage?

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .bottomTrailing) {
                Color.secondary.opacity(0.16)
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 92, height: 68)
                        .clipped()
                }
                if item.mediaKind == .video {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.65), in: Circle())
                        .padding(4)
                }
            }
            .frame(width: 92, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .task(id: item.id) {
            thumb = await ThumbnailService.shared.loadThumbnail(for: item, maxPixelSize: 220)
        }
    }
}
