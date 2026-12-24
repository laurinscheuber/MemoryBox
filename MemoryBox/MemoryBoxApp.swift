import SwiftUI

@main
struct MemoryBoxApp: App {
    @State private var tripStore = TripStore()
    @State private var deviceMonitor = DeviceMonitorService()
    @State private var applePhotos = ApplePhotosService()
    @State private var backupService = BackupService()
    @State private var updateService = UpdateService()
    @State private var themeManager = ThemeManager()

    var body: some Scene {
        WindowGroup("MemoryBox") {
            ContentView(
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                applePhotos: applePhotos,
                backupService: backupService,
                updateService: updateService,
                themeManager: themeManager
            )
            .onAppear {
                deviceMonitor.startMonitoring()
                applePhotos.refreshAuthorizationStatus()
                updateService.checkOnLaunchIfNeeded()
            }
        }
        .defaultSize(width: 1340, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Design & Stil anpassen…") {
                    themeManager.showingDesignStudio = true
                }
                .keyboardShortcut(",", modifiers: [.command])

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
