import SwiftUI

struct ContentView: View {
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let applePhotos: ApplePhotosService
    @Bindable var updateService: UpdateService

    @State private var selection: SidebarDestination? = .timeline
    @State private var ingestViewModels: [String: IngestViewModel] = [:]

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selection: $selection,
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                updateService: updateService
            )
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .onChange(of: deviceMonitor.devices) { _, newDevices in
            // Clean up view models for disconnected devices and fall back to timeline if needed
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
}
