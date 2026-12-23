import SwiftUI

@main
struct MemoryBoxApp: App {
    @State private var tripStore = TripStore()
    @State private var deviceMonitor = DeviceMonitorService()
    @State private var applePhotos = ApplePhotosService()
    @State private var updateService = UpdateService()

    var body: some Scene {
        WindowGroup("MemoryBox") {
            ContentView(
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                applePhotos: applePhotos,
                updateService: updateService
            )
            .onAppear {
                deviceMonitor.startMonitoring()
                applePhotos.refreshAuthorizationStatus()
                updateService.checkOnLaunchIfNeeded()
            }
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Nach Updates suchen…") {
                    updateService.checkForUpdatesInteractively()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Zielordner wählen…") {
                    tripStore.chooseTargetFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Bibliothek & Geräte aktualisieren") {
                    tripStore.scanLibrary()
                    deviceMonitor.refreshAll()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }
    }
}
