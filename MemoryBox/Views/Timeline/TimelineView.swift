import SwiftUI

struct TimelineView: View {
    let tripStore: TripStore
    let favoritesOnlyMode: Bool

    @State private var searchText: String = ""
    @State private var mediaFilter: LibraryMediaFilter = .all
    @State private var selectedCamera: String = ""
    @State private var sortOrder: DaySortOrder = .newestFirst
    @State private var lightboxItemID: String?

    private var effectiveMediaFilter: LibraryMediaFilter {
        favoritesOnlyMode ? .favorites : mediaFilter
    }

    private var dayGroups: [DayGroup] {
        tripStore.filteredDayGroups(
            searchText: searchText,
            mediaFilter: effectiveMediaFilter,
            cameraFilter: selectedCamera.isEmpty ? nil : selectedCamera,
            sortOrder: sortOrder
        )
    }

    private var flattenedVisibleItems: [LibraryMediaItem] {
        dayGroups.flatMap(\.items)
    }

    private var lightboxItem: LibraryMediaItem? {
        guard let id = lightboxItemID else { return nil }
        return flattenedVisibleItems.first { $0.id == id }
    }

    var body: some View {
        ZStack {
            if tripStore.targetFolderURL == nil {
                onboardingView
            } else {
                VStack(spacing: 0) {
                    filterToolbar
                    Divider()
                    timelineContent
                }
            }

            if let currentItem = lightboxItem {
                let currentIndex = flattenedVisibleItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
                LibraryLightboxView(
                    item: currentItem,
                    index: currentIndex,
                    totalCount: flattenedVisibleItems.count,
                    tripStore: tripStore,
                    onPrevious: {
                        navigateLightbox(by: -1)
                    },
                    onNext: {
                        navigateLightbox(by: 1)
                    },
                    onClose: {
                        lightboxItemID = nil
                    }
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .onChange(of: favoritesOnlyMode) { _, _ in
            lightboxItemID = nil
        }
        .onChange(of: tripStore.targetFolderURL) { _, _ in
            selectedCamera = ""
            lightboxItemID = nil
        }
        .onKeyboardCommand(enabled: lightboxItemID != nil) { command in
            handleLightboxKeyCommand(command)
        }
    }

    // MARK: - Onboarding (No Folder Selected)

    private var onboardingView: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.stack")
                .font(.system(size: 54))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("Willkommen bei MemoryBox")
                    .font(.title.weight(.semibold))
                Text("Wähle einen lokalen Projektordner für deine Reise (z. B. «Südafrika 2026»), um Fotos und Videos nach Tagen zu organisieren, Ortsinfos festzuhalten und neue Aufnahmen von deinen Kameras zu importieren.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            Button {
                tripStore.chooseTargetFolder()
            } label: {
                Label("Zielordner wählen", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Filter Toolbar

    private var filterToolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(favoritesOnlyMode ? "Favoriten" : tripStore.targetFolderName)
                        .font(.title3.weight(.semibold))
                    HStack(spacing: 6) {
                        Text("\(dayGroups.count) \(dayGroups.count == 1 ? "Tag" : "Tage")")
                        Text("·")
                        Text("\(flattenedVisibleItems.count) \(flattenedVisibleItems.count == 1 ? "Medium" : "Medien")")
                        if tripStore.isScanningLibrary {
                            Text("·")
                            ProgressView()
                                .controlSize(.mini)
                            Text("Scanne Ordner…")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                // Search bar for location, day title, day note, item note, filename
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Ort, Titel, Notiz suchen…", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 210)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )

                Button {
                    tripStore.scanLibrary()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .help("Zielordner neu scannen")
            }

            HStack(spacing: 12) {
                if !favoritesOnlyMode {
                    Picker("Medienfilter", selection: $mediaFilter) {
                        ForEach(LibraryMediaFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 340)
                }

                Picker("Kamera", selection: $selectedCamera) {
                    Text("Alle Kameras").tag("")
                    ForEach(tripStore.availableCameraModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                .frame(maxWidth: 210)

                Spacer()

                Picker("Sortierung", selection: $sortOrder) {
                    ForEach(DaySortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - Day List Content

    @ViewBuilder
    private var timelineContent: some View {
        if tripStore.isScanningLibrary && tripStore.libraryItems.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Scanne «\(tripStore.targetFolderName)»…")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if dayGroups.isEmpty {
            ContentUnavailableView {
                Label(
                    emptyStateTitle,
                    systemImage: favoritesOnlyMode ? "star" : "photo.on.rectangle.angled"
                )
            } description: {
                Text(emptyStateDescription)
            } actions: {
                if !searchText.isEmpty || !selectedCamera.isEmpty || (!favoritesOnlyMode && mediaFilter != .all) {
                    Button("Filter zurücksetzen") {
                        searchText = ""
                        selectedCamera = ""
                        mediaFilter = .all
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(dayGroups) { group in
                        DaySectionView(
                            dayGroup: group,
                            tripStore: tripStore,
                            onSelectItem: { item in
                                lightboxItemID = item.id
                            }
                        )
                    }
                }
                .padding(20)
            }
        }
    }

    private var emptyStateTitle: String {
        if tripStore.libraryItems.isEmpty {
            return "Noch keine Fotos oder Videos im Ordner"
        }
        if favoritesOnlyMode || effectiveMediaFilter == .favorites {
            return "Noch keine Favoriten"
        }
        return "Keine Treffer"
    }

    private var emptyStateDescription: String {
        if tripStore.libraryItems.isEmpty {
            return "Schliesse deine Nikon Z fc oder DJI Osmo Action 5 Pro an und importiere deine ersten Aufnahmen über die Sidebar unter «Geräte»."
        }
        if favoritesOnlyMode || effectiveMediaFilter == .favorites {
            return "Markiere deine schönsten Fotos und Videos mit dem Stern-Symbol, um sie hier gesammelt anzuzeigen."
        }
        return "Passe die Suche oder die Filterleiste oben an."
    }

    // MARK: - Lightbox Keyboard Navigation

    private func navigateLightbox(by delta: Int) {
        guard let currentID = lightboxItemID,
              let currentIndex = flattenedVisibleItems.firstIndex(where: { $0.id == currentID })
        else { return }
        let nextIndex = max(0, min(flattenedVisibleItems.count - 1, currentIndex + delta))
        lightboxItemID = flattenedVisibleItems[nextIndex].id
    }

    private func handleLightboxKeyCommand(_ command: KeyCommand) -> Bool {
        switch command {
        case .leftArrow, .upArrow:
            navigateLightbox(by: -1)
            return true
        case .rightArrow, .downArrow:
            navigateLightbox(by: 1)
            return true
        case .escape, .space:
            lightboxItemID = nil
            return true
        case .character("f"):
            if let currentID = lightboxItemID {
                tripStore.toggleFavorite(for: currentID)
                return true
            }
            return false
        default:
            return false
        }
    }
}
