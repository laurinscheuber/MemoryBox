import SwiftUI

struct ContentView: View {
    let tripStore: TripStore
    let deviceMonitor: DeviceMonitorService
    let applePhotos: ApplePhotosService
    let backupService: BackupService
    @Bindable var updateService: UpdateService
    @Bindable var themeManager: ThemeManager

    @Environment(\.colorScheme) private var systemColorScheme

    @State private var selection: SidebarDestination? = .timeline
    @State private var ingestViewModels: [String: IngestViewModel] = [:]

    private var resolvedTheme: ResolvedAppTheme {
        themeManager.resolvedTheme(systemColorScheme: systemColorScheme)
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selection: $selection,
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                backupService: backupService,
                updateService: updateService,
                themeManager: themeManager
            )
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(canvasBackdrop)
        }
        .environment(\.memoryBoxTheme, resolvedTheme)
        .tint(resolvedTheme.accent)
        .preferredColorScheme(resolvedTheme.preferredColorScheme)
        .toolbar {
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    themeManager.showingDesignStudio = true
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(resolvedTheme.accent)
                            .frame(width: 9, height: 9)
                        Text("Design")
                    }
                }
                .help("Design-Stil, Farbwelt & Reise-Titelbild anpassen (⌘,)")

                Button {
                    updateService.checkForUpdatesInteractively()
                } label: {
                    if let update = updateService.availableUpdate {
                        Label("Update \(update.tagName)", systemImage: "arrow.down.circle.fill")
                    } else {
                        Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .tint(updateService.availableUpdate != nil ? resolvedTheme.accent : nil)
                .help("Auf GitHub nach neuen MemoryBox-Releases suchen (aktuell v\(updateService.currentVersion))")
            }
        }
        .onAppear {
            applePhotos.attachTripStore(tripStore)
            themeManager.updateActiveTripCover(tripStore.effectiveCoverImageURL)
        }
        .onChange(of: tripStore.targetFolderURL) { _, _ in
            applePhotos.attachTripStore(tripStore)
            themeManager.updateActiveTripCover(tripStore.effectiveCoverImageURL)
        }
        .onChange(of: tripStore.effectiveCoverImageURL) { _, newCoverURL in
            themeManager.updateActiveTripCover(newCoverURL)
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
                .background(resolvedTheme.cardBackground)
                .overlay(alignment: .top) {
                    Divider().overlay(resolvedTheme.border)
                }
            }
        }
        .sheet(isPresented: $updateService.showingUpdateSheet) {
            UpdateSheetView(updateService: updateService)
                .environment(\.memoryBoxTheme, resolvedTheme)
                .tint(resolvedTheme.accent)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
        }
        .sheet(isPresented: $themeManager.showingDesignStudio) {
            DesignStudioSheetView(tripStore: tripStore, themeManager: themeManager)
                .environment(\.memoryBoxTheme, resolvedTheme)
                .tint(resolvedTheme.accent)
                .preferredColorScheme(resolvedTheme.preferredColorScheme)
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
    private var canvasBackdrop: some View {
        ZStack {
            resolvedTheme.canvasBackground
            if resolvedTheme.style == .atelier {
                RadialGradient(
                    colors: [
                        resolvedTheme.accent.opacity(resolvedTheme.isDark ? 0.14 : 0.10),
                        resolvedTheme.secondaryAccent.opacity(resolvedTheme.isDark ? 0.08 : 0.06),
                        .clear,
                    ],
                    center: .topTrailing,
                    startRadius: 20,
                    endRadius: 640
                )
            } else if resolvedTheme.style == .editorial {
                LinearGradient(
                    colors: [
                        resolvedTheme.accent.opacity(resolvedTheme.isDark ? 0.07 : 0.045),
                        .clear,
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .timeline, .none:
            TimelineView(
                tripStore: tripStore,
                applePhotos: applePhotos,
                themeManager: themeManager,
                favoritesOnlyMode: false,
                onOpenMap: { selection = .map }
            )
        case .favorites:
            TimelineView(
                tripStore: tripStore,
                applePhotos: applePhotos,
                themeManager: themeManager,
                favoritesOnlyMode: true,
                onOpenMap: { selection = .map }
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
