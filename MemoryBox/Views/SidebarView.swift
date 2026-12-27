import AppKit
import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarDestination?
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let applePhotos: ApplePhotosService
    let updateService: UpdateService
    let onOpenSettings: (MemoryBoxSettingsTab) -> Void

    @Environment(\.memoryBoxTheme) private var theme

    @State private var showingNewTripSheet: Bool = false
    @State private var renamingTrip: SavedTrip?
    @State private var renameDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            brandHeader

            Divider()
                .overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    tripsSection
                    librarySection
                    devicesSection
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }

            Divider()
                .overlay(theme.border)

            sidebarFooter
        }
        .background(theme.sidebarBackground)
        .navigationSplitViewColumnWidth(min: 238, ideal: 262, max: 320)
        .sheet(isPresented: $showingNewTripSheet) {
            NewTripSheetView(tripStore: tripStore, applePhotos: applePhotos)
                .environment(\.memoryBoxTheme, theme)
                .tint(theme.accent)
        }
        .alert(
            "Reise-Ablage umbenennen",
            isPresented: Binding(
                get: { renamingTrip != nil },
                set: { if !$0 { renamingTrip = nil } }
            ),
            presenting: renamingTrip
        ) { trip in
            TextField("Name der Reise", text: $renameDraft)
            Button("Abbrechen", role: .cancel) {
                renamingTrip = nil
            }
            Button("Speichern") {
                tripStore.renameTrip(trip, to: renameDraft)
                renamingTrip = nil
            }
        } message: { _ in
            Text("Ändert nur den Anzeigenamen in MemoryBox (der lokale Ordner auf der Festplatte bleibt unverändert).")
        }
    }

    // MARK: - Calm Brand Header

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [theme.accent, theme.secondaryAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 30, height: 30)

                Image(systemName: "camera.aperture")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.onAccent)
            }

            Text("MemoryBox")
                .font(theme.heroTitleFont(size: 16))
                .foregroundStyle(.primary)

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Trips Section

    private var tripsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionHeader("REISEN") {
                Button {
                    showingNewTripSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.accent)
                        .frame(width: 20, height: 20)
                        .background(theme.subtleAccentFill, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Neue Ferien-Ablage erstellen oder Ordner hinzufügen")
            }

            if tripStore.savedTrips.isEmpty {
                Button {
                    showingNewTripSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(theme.accent)
                        Text("Erste Reise erstellen…")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(10)
                    .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 5) {
                    ForEach(tripStore.savedTrips) { trip in
                        tripRow(trip)
                    }
                }
            }
        }
    }

    private func tripRow(_ trip: SavedTrip) -> some View {
        let isActive = tripStore.activeTripID == trip.id
        let avatarURL = isActive ? (tripStore.effectiveCoverImageURL ?? trip.coverImageURL) : trip.coverImageURL
        let avatarAssetID = isActive ? tripStore.effectiveCoverApplePhotosAssetID : trip.coverApplePhotosAssetID

        return Button {
            tripStore.selectTrip(trip)
            if case .device = selection {
                // Keep device view open if user is importing into the newly chosen trip
            } else if selection == nil {
                selection = .timeline
            }
        } label: {
            HStack(spacing: 10) {
                TripAvatarThumb(
                    imageURL: avatarURL,
                    applePhotosAssetID: avatarAssetID,
                    tripName: trip.name,
                    accent: theme.accent,
                    secondaryAccent: theme.secondaryAccent,
                    isActive: isActive
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(trip.name)
                        .font(.system(size: 13, weight: isActive ? .semibold : .medium, design: theme.style.headingDesign))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(abbreviatedPath(trip.folderURL))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if isActive {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                isActive ? theme.cardBackground : Color.clear,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isActive ? theme.accent.opacity(0.55) : Color.clear, lineWidth: 1.2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Öffnen") {
                tripStore.selectTrip(trip)
            }
            Button("Titelbild ändern…") {
                if tripStore.activeTripID != trip.id {
                    tripStore.selectTrip(trip)
                }
                tripStore.chooseTripCoverFromDisk()
            }
            Button("Im Finder zeigen") {
                NSWorkspace.shared.open(trip.folderURL)
            }
            Button("Umbenennen…") {
                renameDraft = trip.name
                renamingTrip = trip
            }
            Divider()
            Button("Aus Liste entfernen", role: .destructive) {
                tripStore.removeTripFromList(trip)
            }
        }
    }

    // MARK: - Library Section

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader("BIBLIOTHEK")

            VStack(spacing: 4) {
                navRow(
                    title: "Tage",
                    icon: "calendar.day.timeline.left",
                    count: tripStore.libraryItems.isEmpty ? nil : tripStore.libraryItems.count,
                    destination: .timeline
                )
                navRow(
                    title: "Favoriten",
                    icon: "star.fill",
                    count: tripStore.favoriteCount > 0 ? tripStore.favoriteCount : nil,
                    destination: .favorites
                )
                navRow(
                    title: "Reisekarte",
                    icon: "map.fill",
                    count: tripStore.mapBadgeCount > 0 ? tripStore.mapBadgeCount : nil,
                    destination: .map
                )
            }
        }
    }

    private func navRow(title: String, icon: String, count: Int?, destination: SidebarDestination) -> some View {
        let isSelected = selection == destination
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selection = destination
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? theme.onAccent : theme.accent)
                    .frame(width: 18)

                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? theme.onAccent : .primary)

                Spacer()

                if let count {
                    Text("\(count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? theme.onAccent.opacity(0.92) : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            isSelected ? Color.black.opacity(0.16) : theme.cardBackground,
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? theme.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Devices Section

    private var devicesSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionHeader("GERÄTE") {
                Button {
                    deviceMonitor.refreshAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Kameras & SD-Karten neu scannen")
            }

            if deviceMonitor.devices.isEmpty {
                Text("Kamera per USB-C oder SD-Karte anschliessen.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 5) {
                    ForEach(deviceMonitor.devices) { device in
                        deviceRow(device)
                    }
                }
            }
        }
    }

    private func deviceRow(_ device: ConnectedDevice) -> some View {
        let isSelected = selection == .device(device.id)
        let newCount = deviceMonitor.newItemCount(for: device.id, tripStore: tripStore)

        return Button {
            selection = .device(device.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: device.systemImage)
                    .foregroundStyle(isSelected ? theme.onAccent : theme.accent)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isSelected ? theme.onAccent : .primary)
                        .lineLimit(1)
                    Text(device.isCataloging ? "Lese Inhalt…" : device.transport.displayLabel)
                        .font(.caption2)
                        .foregroundStyle(isSelected ? theme.onAccent.opacity(0.8) : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if device.isCataloging {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else if newCount > 0 {
                    Text("\(newCount)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? theme.accent : theme.onAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(isSelected ? theme.onAccent : theme.accent, in: Capsule())
                        .help("\(newCount) neue Dateien")
                }

                if device.isEjectable {
                    Button {
                        deviceMonitor.ejectDevice(device)
                    } label: {
                        Image(systemName: "eject.fill")
                            .font(.caption2)
                            .foregroundStyle(isSelected ? theme.onAccent.opacity(0.85) : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help("«\(device.name)» auswerfen")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isSelected ? theme.accent : theme.cardBackground.opacity(0.7),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? theme.accent : theme.border.opacity(0.8), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Neu scannen") {
                deviceMonitor.refreshAll()
            }
            if device.isEjectable {
                Button("Auswerfen") {
                    deviceMonitor.ejectDevice(device)
                }
            }
        }
    }

    // MARK: - Minimal Single-Row Footer

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Button {
                onOpenSettings(updateService.availableUpdate != nil ? .updates : .design)
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "gearshape")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Einstellungen")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    if let update = updateService.availableUpdate {
                        Text(update.tagName)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(theme.accent, in: Capsule())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Design, Titelbild, Backup-SSD & Updates (⌘,)")

            Button {
                showingNewTripSheet = true
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .help("Neue Reise-Ablage erstellen oder Ordner hinzufügen")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func sectionHeader(_ title: String, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: theme.style.metaDesign))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 4)
    }

    private func abbreviatedPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct TripAvatarThumb: View {
    let imageURL: URL?
    var applePhotosAssetID: String? = nil
    let tripName: String
    let accent: Color
    let secondaryAccent: Color
    let isActive: Bool

    @State private var thumb: NSImage?

    private var initialLetter: String {
        let trimmed = tripName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "M"
    }

    private var thumbTaskID: String {
        "\(applePhotosAssetID ?? "")|\(imageURL?.path ?? "")"
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [accent.opacity(0.88), secondaryAccent.opacity(0.78)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let thumb {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 34)
                    .clipped()
            } else {
                Text(initialLetter)
                    .font(.system(size: 14, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isActive ? accent : .white.opacity(0.25), lineWidth: isActive ? 1.8 : 1)
        )
        .task(id: thumbTaskID) {
            if let assetID = applePhotosAssetID, !assetID.isEmpty {
                thumb = await ThumbnailService.shared.loadPhotoKitThumbnail(assetID: assetID, maxPixelSize: 256)
            } else if let imageURL {
                if let sharp = await ThumbnailService.shared.loadFullPhoto(for: imageURL, maxPixelSize: 256) {
                    thumb = sharp
                } else {
                    thumb = await ThumbnailService.shared.loadThumbnail(for: imageURL, kind: .photo, maxPixelSize: 256)
                }
            } else {
                thumb = nil
            }
        }
    }
}
