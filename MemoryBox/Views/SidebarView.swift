import SwiftUI

struct SidebarView: View {
    @Binding var selection: SidebarDestination?
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let updateService: UpdateService

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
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

            if let update = updateService.availableUpdate {
                Divider()
                Button {
                    updateService.showingUpdateSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Update verfügbar")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("MemoryBox \(update.tagName) installieren")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Divider()

            targetFolderFooter
        }
        .navigationSplitViewColumnWidth(min: 225, ideal: 255, max: 320)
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

    private var targetFolderFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(tripStore.targetFolderURL == nil ? Color.secondary : Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tripStore.targetFolderName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if let url = tripStore.targetFolderURL {
                        Text(abbreviatedPath(url))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Noch kein Reiseordner gewählt")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if tripStore.targetFolderURL != nil {
                    Button {
                        tripStore.revealTargetFolderInFinder()
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Zielordner im Finder öffnen")
                }
            }

            Button {
                tripStore.chooseTargetFolder()
            } label: {
                Label("Zielordner wählen", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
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
