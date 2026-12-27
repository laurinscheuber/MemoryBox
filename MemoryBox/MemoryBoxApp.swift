import SwiftUI

@MainActor
@Observable
final class SettingsCoordinator {
    var selectedTab: MemoryBoxSettingsTab = .design
    private(set) var openRequestToken: Int = 0
    var showingShortcutsOverlay: Bool = false
    var showingApplePhotosPicker: Bool = false
    private(set) var requestedDestination: SidebarDestination?
    private(set) var destinationRequestToken: Int = 0
    private(set) var searchFocusRequestToken: Int = 0

    func open(tab: MemoryBoxSettingsTab) {
        selectedTab = tab
        openRequestToken &+= 1
    }

    func navigate(to destination: SidebarDestination) {
        requestedDestination = destination
        destinationRequestToken &+= 1
    }

    func requestSearchFocus() {
        searchFocusRequestToken &+= 1
    }
}

@main
struct MemoryBoxApp: App {
    @State private var tripStore = TripStore()
    @State private var deviceMonitor = DeviceMonitorService()
    @State private var applePhotos = ApplePhotosService()
    @State private var backupService = BackupService()
    @State private var updateService = UpdateService()
    @State private var themeManager = ThemeManager()
    @State private var toastManager = ToastManager()
    @State private var settingsCoordinator = SettingsCoordinator()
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
                toastManager: toastManager,
                settingsCoordinator: settingsCoordinator,
                showingExportSheet: $showingExportSheet,
                showingCommandPalette: $showingCommandPalette
            )
            .onAppear {
                deviceMonitor.startMonitoring()
                applePhotos.refreshAuthorizationStatus()
                updateService.onBeforeTerminateForUpdate = {
                    applePhotos.cancelCurrentUpload()
                    backupService.cancelBackup()
                    tripStore.flushSaveImmediately()
                }
                updateService.checkOnLaunchIfNeeded()
            }
        }
        .defaultSize(width: 1360, height: 870)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Nach Updates suchen…") {
                    settingsCoordinator.open(tab: .updates)
                    updateService.checkForUpdates(silent: false)
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Schnellzugriff / Befehlspalette…") {
                    showingCommandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("In Reise suchen…") {
                    settingsCoordinator.requestSearchFocus()
                }
                .keyboardShortcut("f", modifiers: [.command])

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

                Button("Aus Apple Fotos hinzufügen…") {
                    settingsCoordinator.showingApplePhotosPicker = true
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(tripStore.targetFolderURL == nil)

                Button("Bibliothek & Geräte aktualisieren") {
                    tripStore.scanLibrary()
                    deviceMonitor.refreshAll()
                    if tripStore.isDirectApplePhotosStreamMode {
                        applePhotos.refreshCloudStreamItems(tripStore: tripStore)
                    } else {
                        applePhotos.refreshPendingPullCount(tripStore: tripStore)
                    }
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
            CommandMenu("Navigation") {
                Button("Tage & Reisetagebuch") {
                    settingsCoordinator.navigate(to: .timeline)
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Favoriten") {
                    settingsCoordinator.navigate(to: .favorites)
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("Interaktive Reisekarte") {
                    settingsCoordinator.navigate(to: .map)
                }
                .keyboardShortcut("3", modifiers: [.command])

                Divider()

                Button("Favoriten mit Apple Fotos abgleichen") {
                    applePhotos.syncAllFavoritesTwoWay(tripStore: tripStore)
                }
                .disabled(tripStore.targetFolderURL == nil || applePhotos.isSyncingFavorites)
            }
            CommandGroup(replacing: .help) {
                Button("Tastenkürzel-Übersicht") {
                    settingsCoordinator.showingShortcutsOverlay.toggle()
                }
                .keyboardShortcut("/", modifiers: [.command])
            }
        }

        Settings {
            NativeSettingsWindowContainer(
                tripStore: tripStore,
                themeManager: themeManager,
                backupService: backupService,
                updateService: updateService,
                settingsCoordinator: settingsCoordinator
            )
        }
    }
}

private struct NativeSettingsWindowContainer: View {
    let tripStore: TripStore
    @Bindable var themeManager: ThemeManager
    let backupService: BackupService
    @Bindable var updateService: UpdateService
    @Bindable var settingsCoordinator: SettingsCoordinator

    @Environment(\.colorScheme) private var systemColorScheme

    private var resolvedTheme: ResolvedAppTheme {
        themeManager.resolvedTheme(systemColorScheme: systemColorScheme)
    }

    var body: some View {
        SettingsSheetView(
            tripStore: tripStore,
            themeManager: themeManager,
            backupService: backupService,
            updateService: updateService,
            selectedTab: $settingsCoordinator.selectedTab,
            isNativeSettingsWindow: true
        )
        .environment(\.memoryBoxTheme, resolvedTheme)
        .tint(resolvedTheme.accent)
        .preferredColorScheme(resolvedTheme.preferredColorScheme)
    }
}
