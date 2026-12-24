import SwiftUI

struct ContentView: View {
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let applePhotos: ApplePhotosService
    let backupService: BackupService
    @Bindable var updateService: UpdateService

    @State private var selection: SidebarDestination? = .timeline
    @State private var ingestViewModels: [String: IngestViewModel] = [:]

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selection: $selection,
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                backupService: backupService,
                updateService: updateService
            )
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    updateService.checkForUpdatesInteractively()
                } label: {
                    if let update = updateService.availableUpdate {
                        Label("Update \(update.tagName)", systemImage: "arrow.down.circle.fill")
                    } else {
                        Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .tint(updateService.availableUpdate != nil ? .accentColor : nil)
                .help("Auf GitHub nach neuen MemoryBox-Releases suchen (aktuell v\(updateService.currentVersion))")
            }
        }
        .onAppear {
            applePhotos.attachTripStore(tripStore)
        }
        .onChange(of: tripStore.targetFolderURL) { _, _ in
            applePhotos.attachTripStore(tripStore)
        }
        .onChange(of: deviceMonitor.devices) { _, newDevices in
            let activeIDs = Set(newDevices.map(\.id))
            ingestViewModels = ingestViewModels.filter { activeIDs.contains($0.key) }

            if case .device(let currentID) = selection, !activeIDs.contains(currentID) {
                selection = .timeline
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let errorMessage = tripStore.lastSaveError ?? deviceMonitor.lastErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .sheet(isPresented: $updateService.showingUpdateSheet) {
            UpdateSheetView(updateService: updateService)
        }
        .alert(
            backupReportTitle(backupService.lastReport),
            isPresented: Binding(
                get: { backupService.lastReport != nil },
                set: { if !$0 { backupService.lastReport = nil } }
            ),
            presenting: backupService.lastReport
        ) { _ in
            Button("OK", role: .cancel) {
                backupService.lastReport = nil
            }
        } message: { report in
            Text(backupReportMessage(report))
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .timeline, .none:
            TimelineView(
                tripStore: tripStore,
                applePhotos: applePhotos,
                favoritesOnlyMode: false
            )
        case .favorites:
            TimelineView(
                tripStore: tripStore,
                applePhotos: applePhotos,
                favoritesOnlyMode: true
            )
        case .map:
            TripMapView(
                tripStore: tripStore,
                applePhotos: applePhotos
            )
        case .device(let deviceID):
            if let device = deviceMonitor.device(for: deviceID) {
                IngestView(
                    device: device,
                    viewModel: viewModel(for: deviceID),
                    deviceMonitor: deviceMonitor,
                    tripStore: tripStore,
                    applePhotos: applePhotos
                )
                .id(deviceID)
            } else {
                ContentUnavailableView(
                    "Gerät getrennt",
                    systemImage: "cable.connector.slash",
                    description: Text("Das ausgewählte Gerät ist nicht mehr angeschlossen.")
                )
            }
        }
    }

    private func viewModel(for deviceID: String) -> IngestViewModel {
        if let existing = ingestViewModels[deviceID] {
            return existing
        }
        let created = IngestViewModel()
        ingestViewModels[deviceID] = created
        return created
    }

    private func backupReportTitle(_ report: BackupReport?) -> String {
        guard let report else { return "Backup" }
        if report.wasCancelled { return "Backup abgebrochen" }
        if !report.errors.isEmpty { return "Backup mit Hinweisen abgeschlossen" }
        return "Backup auf SSD abgeschlossen"
    }

    private func backupReportMessage(_ report: BackupReport) -> String {
        var lines: [String] = []
        lines.append("Ziel: \(report.destinationName)")
        lines.append("Neu kopiert & verifiziert: \(report.copiedCount)")
        lines.append("Bereits aktuell (übersprungen): \(report.skippedAlreadySyncedCount)")
        if !report.errors.isEmpty {
            lines.append("\nFehler (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
        }
        return lines.joined(separator: "\n")
    }
}
