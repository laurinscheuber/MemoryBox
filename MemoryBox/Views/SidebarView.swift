import AppKit
import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarDestination?
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let backupService: BackupService
    let updateService: UpdateService

    @State private var showingNewTripSheet: Bool = false
    @State private var showingBackupPopover: Bool = false
    @State private var renamingTrip: SavedTrip?
    @State private var renameDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                Section {
                    if tripStore.savedTrips.isEmpty {
                        Button {
                            showingNewTripSheet = true
                        } label: {
                            Label("Erste Ferien-Ablage erstellen…", systemImage: "plus.circle.fill")
                                .font(.subheadline)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .padding(.vertical, 2)
                    } else {
                        ForEach(tripStore.savedTrips) { trip in
                            tripRow(trip)
                        }
                    }
                } header: {
                    HStack {
                        Text("Reisen")
                        Spacer()
                        Button {
                            showingNewTripSheet = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Neue Ferien-Ablage erstellen oder Ordner hinzufügen")
                    }
                }

                Section("Bibliothek") {
                    NavigationLink(value: SidebarDestination.timeline) {
                        HStack {
                            Label("Tage", systemImage: "calendar.day.timeline.left")
                            Spacer()
                            if !tripStore.libraryItems.isEmpty {
                                Text("\(tripStore.libraryItems.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink(value: SidebarDestination.favorites) {
                        HStack {
                            Label("Favoriten", systemImage: "star.fill")
                                .symbolRenderingMode(.hierarchical)
                            Spacer()
                            if tripStore.favoriteCount > 0 {
                                Text("\(tripStore.favoriteCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink(value: SidebarDestination.map) {
                        HStack {
                            Label("Karte", systemImage: "map.fill")
                                .symbolRenderingMode(.hierarchical)
                            Spacer()
                            let gpsCount = tripStore.geotaggedItems.count
                            if gpsCount > 0 {
                                Text("\(gpsCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    if deviceMonitor.devices.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Keine Geräte verbunden", systemImage: "cable.connector.horizontal")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("Kamera per USB-C oder SD-Karte anschliessen.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        ForEach(deviceMonitor.devices) { device in
                            deviceRow(device)
                                .tag(SidebarDestination.device(device.id))
                        }
                    }
                } header: {
                    HStack {
                        Text("Geräte")
                        Spacer()
                        Button {
                            deviceMonitor.refreshAll()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Geräte neu scannen")
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            sidebarFooter
        }
        .navigationSplitViewColumnWidth(min: 235, ideal: 265, max: 330)
        .sheet(isPresented: $showingNewTripSheet) {
            NewTripSheetView(tripStore: tripStore)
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

    private func tripRow(_ trip: SavedTrip) -> some View {
        let isActive = tripStore.activeTripID == trip.id
        return Button {
            tripStore.selectTrip(trip)
            if case .device = selection {
                // Keep device view open if user is importing into the newly chosen trip
            } else if selection == nil {
                selection = .timeline
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isActive ? "folder.fill" : "folder")
                    .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    Text(trip.name)
                        .font(.subheadline.weight(isActive ? .semibold : .regular))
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
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .contextMenu {
            Button("Öffnen") {
                tripStore.selectTrip(trip)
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

    private func deviceRow(_ device: ConnectedDevice) -> some View {
        let newCount = deviceMonitor.newItemCount(for: device.id, tripStore: tripStore)
        return HStack(spacing: 8) {
            Image(systemName: device.systemImage)
                .foregroundStyle(.tint)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(device.isCataloging ? "Lese Inhalt…" : device.transport.displayLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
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
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.accentColor, in: Capsule())
                    .help("\(newCount) neue Dateien")
            } else {
                Text("0")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .help("Keine neuen Dateien")
            }

            if device.isEjectable {
                Button {
                    deviceMonitor.ejectDevice(device)
                } label: {
                    Image(systemName: "eject.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("«\(device.name)» auswerfen")
            }
        }
        .padding(.vertical, 2)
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

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    showingNewTripSheet = true
                } label: {
                    Label("Neue Ablage", systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if tripStore.targetFolderURL != nil {
                    Button {
                        showingBackupPopover.toggle()
                    } label: {
                        Image(systemName: backupService.isBackingUp ? "arrow.triangle.2.circlepath" : "externaldrive.fill.badge.checkmark")
                            .foregroundStyle(tripStore.backupFolderURL != nil ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $showingBackupPopover, arrowEdge: .trailing) {
                        BackupPopoverView(tripStore: tripStore, backupService: backupService)
                    }
                    .help("Backup-SSD Spiegelung")

                    Button {
                        tripStore.revealTargetFolderInFinder()
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Aktiven Reiseordner im Finder öffnen")
                }
            }

            Divider()

            // Always-visible Update button (also highlighted when a newer GitHub Release is available)
            Button {
                updateService.checkForUpdatesInteractively()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: updateService.availableUpdate != nil ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(updateService.availableUpdate != nil ? .white : .secondary)

                    if let update = updateService.availableUpdate {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Update \(update.tagName) verfügbar")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Klicken zum Installieren")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    } else {
                        Text("Nach Updates suchen")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text("v\(updateService.currentVersion)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(updateService.availableUpdate != nil ? .white.opacity(0.9) : .secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    updateService.availableUpdate != nil
                        ? Color.accentColor
                        : Color(nsColor: .quaternaryLabelColor).opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .help("Prüft auf GitHub nach einer neueren Version von MemoryBox")
        }
        .padding(12)
        .background(.regularMaterial)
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
