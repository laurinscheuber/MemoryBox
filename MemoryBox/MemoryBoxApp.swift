import SwiftUI

@main
struct MemoryBoxApp: App {
    @State private var tripStore = TripStore()
    @State private var deviceMonitor = DeviceMonitorService()

    var body: some Scene {
        WindowGroup("MemoryBox") {
            ContentView(
                tripStore: tripStore,
                deviceMonitor: deviceMonitor
            )
            .onAppear {
                deviceMonitor.startMonitoring()
            }
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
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
