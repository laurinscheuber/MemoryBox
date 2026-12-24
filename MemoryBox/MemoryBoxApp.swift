import SwiftUI

@main
struct MemoryBoxApp: App {
    @State private var tripStore = TripStore()
    @State private var deviceMonitor = DeviceMonitorService()
    @State private var applePhotos = ApplePhotosService()
    @State private var backupService = BackupService()
    @State private var updateService = UpdateService()
    @State private var themeManager = ThemeManager()
    @State private var showingExportSheet = false
    @State private var showingCommandPalette = false

    var body: some Scene {
        WindowGroup("MemoryBox") {
            ContentView(
                tripStore: tripStore,
                deviceMonitor: deviceMonitor,
                applePhotos: applePhotos,
                backupService: backupService,
                updateService: updateService,
                themeManager: themeManager,
                showingExportSheet: $showingExportSheet,
                showingCommandPalette: $showingCommandPalette
            )
            .onAppear {
                deviceMonitor.startMonitoring()
                applePhotos.refreshAuthorizationStatus()
                updateService.checkOnLaunchIfNeeded()
            }
        }
        .defaultSize(width: 1360, height: 870)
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
                Button("Schnellzugriff / Befehlspalette…") {
                    showingCommandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("Reise exportieren (PDF / Web / Reel)…") {
                    showingExportSheet = true
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(tripStore.targetFolderURL == nil)

                Divider()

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
