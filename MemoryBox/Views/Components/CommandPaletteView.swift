import SwiftUI

struct CommandPaletteAction: Identifiable {
    let id: String
    let category: String
    let title: String
    let subtitle: String
    let icon: String
    let perform: @MainActor () -> Void
}

struct CommandPaletteView: View {
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let applePhotos: ApplePhotosService
    let themeManager: ThemeManager
    let updateService: UpdateService
    let settingsCoordinator: SettingsCoordinator
    @Binding var selection: SidebarDestination?
    let onOpenExport: () -> Void
    let onOpenShortcuts: () -> Void
    let onOpenApplePhotosPicker: () -> Void
    let onRunBatchGPSGeocode: () -> Void
    let onDismiss: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var query: String = ""
    @State private var highlightedIndex: Int = 0
    @FocusState private var isQueryFocused: Bool

    private var allActions: [CommandPaletteAction] {
        var list: [CommandPaletteAction] = []

        // Views & Navigation
        list.append(CommandPaletteAction(
            id: "nav-timeline",
            category: "Ansicht",
            title: "Tage & Reisetagebuch",
            subtitle: "Alle Tage von «\(tripStore.targetFolderName)»",
            icon: "calendar.day.timeline.left"
        ) { selection = .timeline })

        list.append(CommandPaletteAction(
            id: "nav-favorites",
            category: "Ansicht",
            title: "Favoriten",
            subtitle: "\(tripStore.favoriteCount) markierte Highlights",
            icon: "star.fill"
        ) { selection = .favorites })

        list.append(CommandPaletteAction(
            id: "nav-map",
            category: "Ansicht",
            title: "Interaktive Reisekarte & GPX",
            subtitle: "\(tripStore.mapDayStops.count) Etappen · \(tripStore.gpxTracks.count) GPX-Tracks",
            icon: "map.fill"
        ) { selection = .map })

        for device in deviceMonitor.devices {
            list.append(CommandPaletteAction(
                id: "dev-\(device.id)",
                category: "Gerät",
                title: device.name,
                subtitle: "Kamera / SD-Karte öffnen (\(device.transport.displayLabel))",
                icon: device.systemImage
            ) { selection = .device(device.id) })
        }

        // Core Actions
        if !tripStore.libraryItems.isEmpty {
            list.append(CommandPaletteAction(
                id: "act-slideshow",
                category: "Aktion",
                title: "Diashow starten (Kino-Modus)",
                subtitle: "⇧⌘P · Vollbild-Präsentation mit Ken Burns, Tageskarten & Videos",
                icon: "play.rectangle.fill"
            ) {
                settingsCoordinator.slideshowRequest = SlideshowRequest(
                    title: tripStore.targetFolderName,
                    days: tripStore.chronologicalDayGroups
                )
            })
        }

        if tripStore.totalPhotoCount > 0 {
            list.append(CommandPaletteAction(
                id: "act-cleanup",
                category: "Aktion",
                title: "Bibliothek aufräumen: Serien, Unscharfe & Duplikate…",
                subtitle: "Apple Vision prüft Bildfolgen & Schärfe lokal auf deinem Mac",
                icon: "sparkles"
            ) { settingsCoordinator.showingCleanupSheet = true })
        }

        if tripStore.targetFolderURL != nil {
            list.append(CommandPaletteAction(
                id: "act-stats",
                category: "Aktion",
                title: "Reise-Statistik & Kamera-Auswertung",
                subtitle: "Strecke, Kameras, Objektive, Tages-Aktivität & Speicher",
                icon: "chart.bar.xaxis"
            ) { settingsCoordinator.showingStatsSheet = true })
        }

        if !tripStore.geotaggedItems.isEmpty {
            list.append(CommandPaletteAction(
                id: "act-auto-gps",
                category: "Aktion",
                title: "Alle Tage automatisch aus Foto-GPS verorten",
                subtitle: "Füllt fehlende Ortsnamen & Karten-Pins aus EXIF-/iPhone-GPS",
                icon: "location.magnifyingglass"
            ) { onRunBatchGPSGeocode() })
        }

        list.append(CommandPaletteAction(
            id: "act-zoom-in",
            category: "Ansicht",
            title: "Kacheln vergrössern (⌘+)",
            subtitle: "Grössere Vorschau-Kacheln in der Tagesansicht",
            icon: "plus.magnifyingglass"
        ) { settingsCoordinator.zoomInGrid() })

        list.append(CommandPaletteAction(
            id: "act-zoom-out",
            category: "Ansicht",
            title: "Kacheln verkleinern (⌘-)",
            subtitle: "Kompakter Kontaktbogen (8–10 Bilder pro Zeile)",
            icon: "minus.magnifyingglass"
        ) { settingsCoordinator.zoomOutGrid() })

        list.append(CommandPaletteAction(
            id: "act-export",
            category: "Aktion",
            title: "Reise exportieren (PDF-Buch, Web-Galerie, Highlight-Reel)",
            subtitle: "⌘E · Export-Studio öffnen",
            icon: "square.and.arrow.up.on.square.fill"
        ) { onOpenExport() })

        list.append(CommandPaletteAction(
            id: "act-design",
            category: "Aktion",
            title: "Design-Studio & Farbwelt anpassen",
            subtitle: "⌘, · Stile, Farbpaletten & Titelbild",
            icon: "paintpalette.fill"
        ) { themeManager.showingDesignStudio = true })

        list.append(CommandPaletteAction(
            id: "act-cover",
            category: "Aktion",
            title: "Reise-Titelbild aus Datei wählen…",
            subtitle: "Farbwelt passt sich automatisch an",
            icon: "photo.artframe"
        ) { tripStore.chooseTripCoverFromDisk() })

        list.append(CommandPaletteAction(
            id: "act-folder",
            category: "Aktion",
            title: "Reiseordner hinzufügen…",
            subtitle: "⌘O · Bestehenden Ferienordner öffnen",
            icon: "folder.badge.plus"
        ) { tripStore.chooseTargetFolder() })

        list.append(CommandPaletteAction(
            id: "act-refresh",
            category: "Aktion",
            title: "Bibliothek & Geräte aktualisieren",
            subtitle: "⌘R · Ordner und Kameras neu scannen",
            icon: "arrow.clockwise"
        ) {
            tripStore.scanLibrary()
            deviceMonitor.refreshAll()
        })

        list.append(CommandPaletteAction(
            id: "act-shortcuts",
            category: "Hilfe",
            title: "Tastenkürzel-Übersicht anzeigen",
            subtitle: "? oder ⌘/ · Alle Shortcuts für Grid, Lightbox & Ingest",
            icon: "keyboard"
        ) { onOpenShortcuts() })

        list.append(CommandPaletteAction(
            id: "act-add-from-photos",
            category: "Apple Fotos",
            title: "Weitere Fotos aus Apple Fotos hinzufügen (Zeitraum / Album)…",
            subtitle: "⇧⌘I · Mediathek nach Datum oder Album durchsuchen",
            icon: "photo.badge.plus"
        ) { onOpenApplePhotosPicker() })

        if let sharedAlbum = applePhotos.defaultSharedAlbumOption(for: tripStore),
           !tripStore.localLibraryItems.isEmpty
        {
            list.append(CommandPaletteAction(
                id: "act-stage-shared-album",
                category: "Apple Fotos",
                title: "Fehlende Medien für «\(sharedAlbum.title)» bereitstellen",
                subtitle: "Sammelt fehlende Fotos & Videos im Übergabe-Album & öffnet Apple Fotos",
                icon: "tray.and.arrow.up.fill"
            ) {
                applePhotos.stageMissingForSharedAlbum(
                    tripStore: tripStore,
                    sharedAlbumID: sharedAlbum.id,
                    sharedAlbumTitle: sharedAlbum.title,
                    openPhotosWhenDone: true
                )
            })
        }

        list.append(CommandPaletteAction(
            id: "act-fav-sync",
            category: "Apple Fotos",
            title: "Favoriten (♥) mit Apple Fotos abgleichen",
            subtitle: "Zwei-Wege-Sync mit deiner Apple-Fotos-Mediathek",
            icon: "heart.fill"
        ) { applePhotos.syncAllFavoritesTwoWay(tripStore: tripStore) })

        list.append(CommandPaletteAction(
            id: "act-updates",
            category: "Aktion",
            title: "Nach MemoryBox-Updates suchen",
            subtitle: "Aktuell v\(updateService.currentVersion)",
            icon: "arrow.triangle.2.circlepath"
        ) { updateService.checkForUpdatesInteractively() })

        // Quick Style Switchers
        for style in MemoryBoxDesignStyle.allCases {
            list.append(CommandPaletteAction(
                id: "style-\(style.rawValue)",
                category: "Stil",
                title: "Stil: \(style.displayName)",
                subtitle: style.subtitle,
                icon: style.icon
            ) { themeManager.preferences.style = style })
        }

        // Saved Trips
        for trip in tripStore.savedTrips {
            list.append(CommandPaletteAction(
                id: "trip-\(trip.id.uuidString)",
                category: "Reise",
                title: trip.name,
                subtitle: trip.folderPath,
                icon: "suitcase.rolling.fill"
            ) {
                tripStore.selectTrip(trip)
                selection = .timeline
            })
        }

        // Trip Days & Places
        for (idx, day) in tripStore.chronologicalDayGroups.enumerated() {
            let meta = tripStore.dayMetadata(for: day.dayKey)
            let subtitleParts = [meta.location, meta.title, day.mediaSummary].filter { !$0.isEmpty }
            list.append(CommandPaletteAction(
                id: "day-\(day.dayKey)",
                category: "Tag",
                title: "Tag \(idx + 1) · \(day.formattedDate)",
                subtitle: subtitleParts.joined(separator: " · "),
                icon: "calendar"
            ) {
                selection = .timeline
                settingsCoordinator.scrollToDay(day.dayKey)
            })
        }

        return list
    }

    private var filteredActions: [CommandPaletteAction] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(allActions.prefix(14)) }
        return allActions.filter {
            $0.title.lowercased().contains(q)
                || $0.subtitle.lowercased().contains(q)
                || $0.category.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(theme.accent)
                TextField("Springe zu Reise, Tag, Ort, Stil oder Aktion…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isQueryFocused)
                    .onSubmit {
                        executeHighlighted()
                    }
                Text("⌘K")
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().overlay(theme.border)

            if filteredActions.isEmpty {
                VStack(spacing: 6) {
                    Text("Keine Treffer für «\(query)»")
                        .font(.subheadline.weight(.medium))
                    Text("Suche z. B. nach «Export», «Polaroid», «Karte» oder einem Reiseort.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(filteredActions.enumerated()), id: \.element.id) { idx, action in
                            let isHighlighted = idx == highlightedIndex
                            Button {
                                run(action)
                            } label: {
                                HStack(spacing: 11) {
                                    Image(systemName: action.icon)
                                        .font(.subheadline)
                                        .foregroundStyle(isHighlighted ? theme.onAccent : theme.accent)
                                        .frame(width: 24)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(action.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(isHighlighted ? theme.onAccent : .primary)
                                            .lineLimit(1)
                                        if !action.subtitle.isEmpty {
                                            Text(action.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(isHighlighted ? theme.onAccent.opacity(0.82) : .secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    Text(action.category)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(isHighlighted ? theme.onAccent : .secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            isHighlighted ? Color.black.opacity(0.18) : theme.inputBackground,
                                            in: Capsule()
                                        )
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    isHighlighted ? theme.accent : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering { highlightedIndex = idx }
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 360)
            }

            Divider().overlay(theme.border)

            HStack(spacing: 14) {
                Text("↑ ↓ Auswählen")
                Text("⏎ Ausführen")
                Text("Esc Schliessen")
                Spacer()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(theme.inputBackground.opacity(0.7))
        }
        .frame(width: 580)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1.2)
        )
        .shadow(color: .black.opacity(0.32), radius: 24, y: 10)
        .onAppear {
            isQueryFocused = true
            highlightedIndex = 0
        }
        .onChange(of: query) { _, _ in
            highlightedIndex = 0
        }
        .onKeyboardCommand(enabled: true) { command in
            switch command {
            case .downArrow:
                if !filteredActions.isEmpty {
                    highlightedIndex = (highlightedIndex + 1) % filteredActions.count
                }
                return true
            case .upArrow:
                if !filteredActions.isEmpty {
                    highlightedIndex = (highlightedIndex - 1 + filteredActions.count) % filteredActions.count
                }
                return true
            case .escape:
                onDismiss()
                return true
            default:
                return false
            }
        }
    }

    private func executeHighlighted() {
        guard filteredActions.indices.contains(highlightedIndex) else { return }
        run(filteredActions[highlightedIndex])
    }

    private func run(_ action: CommandPaletteAction) {
        onDismiss()
        action.perform()
    }
}
