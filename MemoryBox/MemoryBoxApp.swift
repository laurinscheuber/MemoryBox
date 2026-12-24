import SwiftUI

@main
struct MemoryBoxApp: App {
    @State private var tripStore = TripStore()
    @State private var deviceMonitor = DeviceMonitorService()
    @State private var applePhotos = ApplePhotosService()
    @State private var backupService = BackupService()
    @State private var updateService = UpdateService()

    var body: some Scene {
        WindowGroup("MemoryBox") {
            ContentView(
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                applePhotos: applePhotos,
                backupService: backupService,
                updateService: updateService
            )
            .onAppear {
                deviceMonitor.startMonitoring()
                applePhotos.refreshAuthorizationStatus()
                updateService.checkOnLaunchIfNeeded()
            }
        }
        .defaultSize(width: 1320, height: 840)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Nach Updates suchen…") {
                    updateService.checkForUpdatesInteractively()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Reiseordner hinzufügen…") {
                    tripStore.chooseTargetFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Bibliothek & Geräte aktualisieren") {
                    tripStore.scanLibrary()
                    deviceMonitor.refreshAll()
                    applePhotos.refreshPendingPullCount(tripStore: tripStore)
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }
    }
}
