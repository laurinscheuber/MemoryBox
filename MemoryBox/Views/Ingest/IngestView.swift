import SwiftUI

struct IngestView: View {
    let device: ConnectedDevice
    @Bindable var viewModel: IngestViewModel
    let deviceMonitor: DeviceMonitorService
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let toastManager: ToastManager

    @Environment(\.memoryBoxTheme) private var theme

    @State private var gridColumnCount: Int = 4
    @State private var showingApplePhotosPopover: Bool = false
    @State private var showingClockOffsetPopover: Bool = false
    @State private var showingArmInstantDeleteAlert: Bool = false
    @State private var clockReferenceRealDate: Date = Date()
    @State private var qualityByGroupID: [String: PhotoQualityMetrics] = [:]
    @State private var burstByGroupID: [String: BurstInfo] = [:]
    @State private var isAnalyzingQuality: Bool = false
    @State private var qualityAnalysisTask: Task<Void, Never>?

    private let minTileWidth: CGFloat = 195
    private let gridSpacing: CGFloat = 14

    private var allItems: [DeviceMediaItem] {
        deviceMonitor.items(for: device.id)
    }

    private var visibleGroups: [IngestDisplayGroup] {
        viewModel.filteredGroups(from: allItems, tripStore: tripStore)
    }

    private var counts: (importCount: Int, deleteCount: Int, skipNewCount: Int, newCount: Int) {
        viewModel.counts(for: allItems, tripStore: tripStore)
    }

    private var lightboxGroup: IngestDisplayGroup? {
        viewModel.resolveLightboxGroup(in: visibleGroups)
    }

    var body: some View {
        ingestWithEvents
            .alert(
                "Dateien auf «\(viewModel.pendingDeletionBatch?.device.name ?? device.name)» löschen?",
                isPresented: Binding(
                    get: { viewModel.pendingDeletionBatch != nil },
                    set: { if !$0 { viewModel.declinePendingDeletion() } }
                ),
                presenting: viewModel.pendingDeletionBatch
            ) { batch in
                Button("Nicht löschen", role: .cancel) {
                    viewModel.declinePendingDeletion()
                }
                Button("\(batch.totalDeleteCount) Dateien unwiderruflich löschen", role: .destructive) {
                    viewModel.confirmPendingDeletion(deviceMonitor: deviceMonitor)
                }
            } message: { batch in
                Text(deletionConfirmationMessage(for: batch))
            }
            .alert(
                immediateDeleteAlertTitle(viewModel.pendingImmediateDeleteGroup),
                isPresented: Binding(
                    get: { viewModel.pendingImmediateDeleteGroup != nil },
                    set: { if !$0 { viewModel.pendingImmediateDeleteGroup = nil } }
                ),
                presenting: viewModel.pendingImmediateDeleteGroup
            ) { group in
                Button("Abbrechen", role: .cancel) {
                    viewModel.pendingImmediateDeleteGroup = nil
                }
                Button("Direkt löschen", role: .destructive) {
                    viewModel.pendingImmediateDeleteGroup = nil
                    performImmediateDelete(group)
                }
            } message: { group in
                Text(immediateDeleteAlertMessage(group))
            }
            .alert(
                "«Direkt löschen» aktivieren?",
                isPresented: $showingArmInstantDeleteAlert
            ) {
                Button("Abbrechen", role: .cancel) {}
                Button("Direkt löschen aktivieren", role: .destructive) {
                    viewModel.instantDeleteMode = true
                    toastManager.show(
                        "Direkt-Löschen aktiv: «Löschen» (X) löscht ab sofort direkt von «\(device.name)»",
                        icon: "trash.fill",
                        style: .warning
                    )
                }
            } message: {
                Text("Wenn «Direkt löschen» aktiv ist, wird jedes Foto oder Video bei Klick auf «Löschen» oder Taste X sofort und unwiderruflich von «\(device.name)» gelöscht (ohne auf «Aktionen ausführen» zu warten).")
            }
            .alert(
                "Kein Zielordner gewählt",
                isPresented: $viewModel.needsTargetFolderAlert
            ) {
                Button("Abbrechen", role: .cancel) {}
                Button("Zielordner wählen") {
                    tripStore.chooseTargetFolder()
                }
            } message: {
                Text("Bitte wähle zuerst einen lokalen Zielordner (z. B. «Südafrika 2026»), in den deine Fotos und Videos importiert werden sollen.")
            }
            .alert(
                reportAlertTitle(viewModel.lastReport),
                isPresented: Binding(
                    get: { viewModel.lastReport != nil },
                    set: { if !$0 { viewModel.lastReport = nil } }
                ),
                presenting: viewModel.lastReport
            ) { _ in
                Button("OK", role: .cancel) {
                    viewModel.lastReport = nil
                }
            } message: { report in
                Text(reportAlertMessage(report))
            }
    }

    private var ingestWithEvents: some View {
        ingestMainZStack
            .onAppear {
                viewModel.syncDecisions(for: allItems, tripStore: tripStore)
                viewModel.ensureValidSelection(in: visibleGroups)
            }
            .onChange(of: allItems) { _, newItems in
                viewModel.syncDecisions(for: newItems, tripStore: tripStore)
                viewModel.ensureValidSelection(in: visibleGroups)
            }
            .onChange(of: viewModel.filter) { _, _ in
                viewModel.ensureValidSelection(in: visibleGroups)
                if viewModel.resolveLightboxGroup(in: visibleGroups) == nil {
                    viewModel.closeLightbox()
                }
            }
            .onChange(of: viewModel.groupRawWithJpeg) { _, _ in
                viewModel.ensureValidSelection(in: visibleGroups)
                if viewModel.resolveLightboxGroup(in: visibleGroups) == nil {
                    viewModel.closeLightbox()
                }
            }
            .onKeyboardCommand(
                enabled: !viewModel.isExecuting
                    && !viewModel.isDeletingSingleItem
                    && viewModel.pendingDeletionBatch == nil
                    && viewModel.pendingImmediateDeleteGroup == nil
                    && !showingArmInstantDeleteAlert
            ) { command in
                handleKeyCommand(command)
            }
    }

    private var ingestMainZStack: some View {
        ZStack {
            VStack(spacing: 0) {
                headerToolbar
                Divider()

                if viewModel.isExecuting, let progress = viewModel.progress {
                    progressBanner(progress)
                    Divider()
                } else if applePhotos.isStagingForSharedAlbum, let photoProgress = applePhotos.uploadProgress {
                    HStack(spacing: 12) {
                        ProgressView(value: photoProgress.fractionCompleted)
                            .progressViewStyle(.linear)
                            .frame(maxWidth: 280)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(photoProgress.direction.title) (\(photoProgress.completedCount)/\(photoProgress.totalCount))")
                                .font(.subheadline.weight(.medium))
                            Text(photoProgress.currentFilename)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button("Abbrechen", role: .cancel) {
                            applePhotos.cancelCurrentUpload()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(0.08))
                    Divider()
                } else if !viewModel.recentlyImportedURLs.isEmpty {
                    recentlyImportedShareBanner
                    Divider()
                }

                filterBar
                Divider()

                gridContent

                Divider()
                shortcutLegendBar
            }

            if let currentGroup = lightboxGroup {
                let currentIndex = visibleGroups.firstIndex(where: { $0.id == currentGroup.id }) ?? 0
                let nextGroup = (currentIndex + 1 < visibleGroups.count) ? visibleGroups[currentIndex + 1] : nil
                IngestLightboxView(
                    group: currentGroup,
                    compareGroup: nextGroup,
                    index: currentIndex,
                    totalCount: visibleGroups.count,
                    decision: viewModel.decision(for: currentGroup.primaryItem, tripStore: tripStore),
                    compareDecision: nextGroup.map { viewModel.decision(for: $0.primaryItem, tripStore: tripStore) },
                    historyStatus: viewModel.historyStatus(for: currentGroup, tripStore: tripStore),
                    isCompareMode: $viewModel.isCompareMode,
                    autoAdvanceOnCull: $viewModel.autoAdvanceOnCull,
                    isInstantDeleteMode: viewModel.instantDeleteMode,
                    isDeletingCurrentItem: viewModel.isDeletingSingleItem,
                    deviceMonitor: deviceMonitor,
                    onDecisionChange: { newDecision in
                        applyDecisionOrInstantDelete(newDecision, for: currentGroup)
                    },
                    onDeleteImmediately: {
                        requestImmediateDelete(for: currentGroup)
                    },
                    onToggleInstantDeleteMode: {
                        toggleInstantDeleteMode()
                    },
                    onCompareDecisionChange: { newDecision in
                        if let nextGroup {
                            applyDecisionOrInstantDelete(newDecision, for: nextGroup)
                        }
                    },
                    onPrevious: {
                        viewModel.moveSelection(by: -1, in: visibleGroups)
                    },
                    onNext: {
                        viewModel.moveSelection(by: 1, in: visibleGroups)
                    },
                    onClose: {
                        viewModel.closeLightbox()
                    }
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
    }

    // MARK: - Header Toolbar

    private var headerToolbar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: device.systemImage)
                    .font(.title2)
                    .foregroundStyle(theme.onAccent)
                    .frame(width: 36, height: 36)
                    .background(theme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(theme.sectionTitleFont(size: 18))
                    HStack(spacing: 8) {
                        Text(device.transport.displayLabel)
                        Text("·")
                        Text("\(allItems.count) Dateien gesamt, \(counts.newCount) neu")
                        if let folder = tripStore.targetFolderURL {
                            Text("·")
                            Text("Ziel: \(folder.lastPathComponent)")
                        }
                        if let sourceStorage = StorageInfoService.info(for: device.volumeURL) {
                            Text("·")
                            Text("Karte: \(sourceStorage.freeText)")
                        }
                        if let targetStorage = StorageInfoService.info(for: tripStore.targetFolderURL) {
                            Text("·")
                            Text("Mac: \(targetStorage.freeText)")
                                .foregroundStyle(targetStorage.isLowSpace ? .orange : .secondary)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    statusPill(
                        count: counts.importCount,
                        label: "Importieren",
                        color: .green
                    )
                    statusPill(
                        count: counts.deleteCount,
                        label: "Löschen",
                        color: .red
                    )
                    if counts.skipNewCount > 0 {
                        statusPill(
                            count: counts.skipNewCount,
                            label: "Überspringen",
                            color: .secondary
                        )
                    }
                }

                Button {
                    viewModel.executeActions(
                        device: device,
                        allItems: allItems,
                        deviceMonitor: deviceMonitor,
                        tripStore: tripStore,
                        applePhotos: applePhotos
                    )
                } label: {
                    Label("Aktionen ausführen", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(
                    viewModel.isExecuting
                        || (counts.importCount == 0 && counts.deleteCount == 0 && counts.skipNewCount == 0)
                )
            }

            HStack(spacing: 16) {
                Toggle(isOn: $viewModel.deleteImportedAfterVerify) {
                    Text("Importierte Dateien nach verifiziertem Kopieren auf der Kamera löschen")
                        .font(.subheadline)
                }
                .toggleStyle(.checkbox)
                .disabled(viewModel.isExecuting)

                Divider()
                    .frame(height: 16)

                HStack(spacing: 6) {
                    Toggle(isOn: $viewModel.alsoImportToApplePhotos) {
                        Text("Zusätzlich in Apple Fotos importieren")
                            .font(.subheadline)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(viewModel.isExecuting)

                    Button {
                        showingApplePhotosPopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "photo.on.rectangle.angled")
                            Text(applePhotosAlbumBadge)
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $showingApplePhotosPopover, arrowEdge: .bottom) {
                        ApplePhotosSettingsPopover(
                            tripStore: tripStore,
                            applePhotos: applePhotos,
                            showBulkUploadAction: false
                        )
                    }
                    .help("Apple-Fotos-Album & RAW-Optionen konfigurieren")
                }

                Spacer()

                if device.isCataloging {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Lese Dateiliste (\(device.catalogProgress)%)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(theme.cardBackground)
    }

    private var clockReferenceItem: DeviceMediaItem? {
        if let selectedID = viewModel.selectedItemID,
           let group = visibleGroups.first(where: { $0.id == selectedID })
        {
            return group.primaryItem
        }
        return visibleGroups.first?.primaryItem ?? allItems.first
    }

    private var cameraClockCorrectionPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Kamerazeit beim Import korrigieren")
                        .font(.headline)
                    Text("Korrigiert EXIF/QuickTime & Tagesordner direkt beim Kopieren.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            if let ref = clockReferenceItem, let refDate = ref.captureDate {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Referenzdatei: \(ref.filename)")
                        .font(.caption.weight(.semibold))
                    Text("Kamera-Uhrzeit: \(DateFormatters.swissDateTime(from: refDate))")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Text("Echte Zeit:")
                            .font(.caption.weight(.medium))
                        DatePicker("", selection: $clockReferenceRealDate, displayedComponents: [.date, .hourAndMinute])
                            .labelsHidden()
                    }

                    HStack(spacing: 8) {
                        Button("Verschiebung berechnen") {
                            viewModel.cameraClockOffsetSeconds = clockReferenceRealDate.timeIntervalSince(refDate)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("Jetzt") {
                            clockReferenceRealDate = Date()
                            viewModel.cameraClockOffsetSeconds = clockReferenceRealDate.timeIntervalSince(refDate)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } else {
                Text("Keine Datei mit Aufnahmedatum als Referenz gefunden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 6) {
                Text("Schnellwahl:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("-1 h") { viewModel.cameraClockOffsetSeconds -= 3600 }.controlSize(.mini)
                Button("+1 h") { viewModel.cameraClockOffsetSeconds += 3600 }.controlSize(.mini)
                Button("-1 Tag") { viewModel.cameraClockOffsetSeconds -= 86_400 }.controlSize(.mini)
                Button("+1 Tag") { viewModel.cameraClockOffsetSeconds += 86_400 }.controlSize(.mini)
                Spacer()
                Button("Zurücksetzen") {
                    viewModel.cameraClockOffsetSeconds = 0
                }
                .controlSize(.mini)
                .disabled(abs(viewModel.cameraClockOffsetSeconds) < 1)
            }
            .buttonStyle(.bordered)

            Text("Aktiver Versatz: \(DateCorrectionService.formatTimeOffset(viewModel.cameraClockOffsetSeconds))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(abs(viewModel.cameraClockOffsetSeconds) >= 1 ? .orange : .secondary)
        }
        .padding(14)
        .frame(width: 360)
    }

    private var applePhotosAlbumBadge: String {
        if let album = tripStore.effectiveApplePhotosAlbumName, !album.isEmpty {
            return "«\(album)» · \(tripStore.applePhotosRawMode.shortLabel)"
        }
        return "Mediathek · \(tripStore.applePhotosRawMode.shortLabel)"
    }

    private var recentlyImportedShareBanner: some View {
        let shareURLs = ApplePhotosService.shareableURLs(from: viewModel.recentlyImportedURLs)
        let targetSharedAlbum = applePhotos.defaultSharedAlbumOption(for: tripStore)
        return HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)

            if let sharedAlbum = targetSharedAlbum {
                Text("\(viewModel.recentlyImportedURLs.count) Dateien importiert — bereit fürs Übergabe-Album zu «\(sharedAlbum.title)»:")
                    .font(.subheadline)
                    .lineLimit(1)
            } else {
                Text("\(viewModel.recentlyImportedURLs.count) Dateien erfolgreich importiert:")
                    .font(.subheadline)
            }

            Spacer()

            if let sharedAlbum = targetSharedAlbum {
                Button {
                    applePhotos.stageMissingForSharedAlbum(
                        tripStore: tripStore,
                        sharedAlbumID: sharedAlbum.id,
                        sharedAlbumTitle: sharedAlbum.title,
                        openPhotosWhenDone: true
                    )
                } label: {
                    Label("Übergabe-Album für «\(sharedAlbum.title)» füllen", systemImage: "tray.and.arrow.up.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(applePhotos.isBusy)
                .help("Apple blockiert direkten Schreibzugriff auf Geteilte Alben. Legt nur fehlende Medien im Übergabe-Album «→ Teilen: \(sharedAlbum.title)» ab — in Fotos ⌘A drücken & aufs Geteilte Album ziehen.")
            } else {
                Button {
                    applePhotos.openApplePhotosApp()
                } label: {
                    Label("Apple Fotos öffnen", systemImage: "photo.on.rectangle.angled")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            ShareSheetButton(items: { shareURLs }, disabled: shareURLs.isEmpty) {
                Label("Teilen…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Per AirDrop oder Nachrichten teilen")

            Button {
                viewModel.dismissRecentlyImportedBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Hinweis ausblenden")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Color.green.opacity(0.08))
    }

    // MARK: - Progress Banner

    private func progressBanner(_ progress: IngestProgress) -> some View {
        HStack(spacing: 14) {
            ProgressView(value: progress.fractionCompleted)
                .progressViewStyle(.linear)
                .frame(maxWidth: 320)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(progress.phase.label) (\(progress.completedCount)/\(progress.totalCount))")
                    .font(.subheadline.weight(.medium))
                Text(progress.currentFilename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Abbrechen", role: .cancel) {
                viewModel.cancelExecution()
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
            HStack(spacing: 12) {
                Picker("Filter", selection: $viewModel.filter) {
                    ForEach(IngestFilter.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 390)

                Toggle("RAW+JPG bündeln", isOn: $viewModel.groupRawWithJpeg)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Paart zusammengehörige JPEG- und RAW-Aufnahmen (z. B. Nikon NEF+JPG) auf einer Kachel")

                Toggle("Auto-Weiter", isOn: $viewModel.autoAdvanceOnCull)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .help("Nach K / X / S automatisch zur nächsten Aufnahme springen")

                Button {
                    toggleInstantDeleteMode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.instantDeleteMode ? "trash.fill" : "trash")
                        Text("Direkt löschen")
                    }
                    .font(.caption.weight(viewModel.instantDeleteMode ? .semibold : .regular))
                }
                .buttonStyle(.bordered)
                .tint(viewModel.instantDeleteMode ? .red : nil)
                .disabled(viewModel.isExecuting)
                .help(viewModel.instantDeleteMode
                    ? "Aktiv: «Löschen» (X) löscht sofort unwiderruflich von der Kamera"
                    : "Wenn aktiv, löscht «Löschen» (X) Fotos & Videos sofort von der Kamera")

                Button {
                    if let refDate = clockReferenceItem?.captureDate {
                        clockReferenceRealDate = refDate.addingTimeInterval(viewModel.cameraClockOffsetSeconds)
                    } else {
                        clockReferenceRealDate = Date()
                    }
                    showingClockOffsetPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.2.circlepath")
                        Text(abs(viewModel.cameraClockOffsetSeconds) >= 1
                            ? DateCorrectionService.formatTimeOffset(viewModel.cameraClockOffsetSeconds)
                            : "Kamerazeit")
                    }
                    .font(.caption.weight(abs(viewModel.cameraClockOffsetSeconds) >= 1 ? .semibold : .regular))
                }
                .buttonStyle(.bordered)
                .tint(abs(viewModel.cameraClockOffsetSeconds) >= 1 ? .orange : nil)
                .popover(isPresented: $showingClockOffsetPopover, arrowEdge: .bottom) {
                    cameraClockCorrectionPopover
                }
                .help("Kamerauhr beim Import automatisch korrigieren (Datum & Uhrzeit inkl. EXIF/QuickTime)")

                Button {
                    runQualityAndBurstAnalysis()
                } label: {
                    HStack(spacing: 4) {
                        if isAnalyzingQuality {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(qualityByGroupID.isEmpty ? "Schärfe & Serien" : "Geprüft (\(qualityByGroupID.count))")
                    }
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .disabled(visibleGroups.isEmpty || isAnalyzingQuality || viewModel.isExecuting)
                .help("Analysiert lokale Fotos mit Apple Vision auf Schärfe, Verwacklungen und Serienbild-Stapel (Bestes Bild)")

                Spacer()

                Text("\(visibleGroups.count) angezeigt")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Menu {
                    Button("Alle sichtbaren auf «Importieren» setzen") {
                        viewModel.setDecisionForAllGroups(.importItem, groups: visibleGroups)
                    }
                    Button("Alle sichtbaren auf «Überspringen» setzen") {
                        viewModel.setDecisionForAllGroups(.skip, groups: visibleGroups)
                    }
                    if !qualityByGroupID.isEmpty {
                        Divider()
                        Button("Unscharfe Fotos auf «Auf Kamera löschen» setzen") {
                            for group in visibleGroups where qualityByGroupID[group.id]?.isBlurry == true {
                                viewModel.setDecision(.deleteFromDevice, for: group)
                            }
                        }
                        if !burstByGroupID.isEmpty {
                            Button("In Serien nur «Bestes Bild» importieren (Rest überspringen)") {
                                for group in visibleGroups {
                                    if let burst = burstByGroupID[group.id] {
                                        viewModel.setDecision(burst.isBestInBurst ? .importItem : .skip, for: group)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Alle sichtbaren auf «Auf Kamera löschen» setzen", role: .destructive) {
                        viewModel.setDecisionForAllGroups(.deleteFromDevice, groups: visibleGroups)
                    }
                } label: {
                    Label("Auswahl", systemImage: "checklist")
                        .font(.subheadline)
                }
                .menuStyle(.borderedButton)
                .disabled(visibleGroups.isEmpty || viewModel.isExecuting)
            }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(theme.cardBackground.opacity(0.65))
    }

    // MARK: - Responsive Grid

    @ViewBuilder
    private var gridContent: some View {
        if device.isCataloging && allItems.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text("Lese Fotos und Videos von «\(device.name)»…")
                    .font(.headline)
                Text("Je nach Anzahl Dateien dauert das einen Moment.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleGroups.isEmpty {
            ContentUnavailableView {
                Label(
                    viewModel.filter == .onlyNew ? "Keine neuen Dateien" : "Keine passenden Dateien",
                    systemImage: viewModel.filter == .onlyNew ? "checkmark.seal" : "photo.on.rectangle.angled"
                )
            } description: {
                if viewModel.filter == .onlyNew && !allItems.isEmpty {
                    Text("Alle \(allItems.count) Dateien auf «\(device.name)» wurden bereits importiert oder übersprungen.")
                } else {
                    Text("Für den gewählten Filter wurden keine Fotos oder Videos gefunden.")
                }
            } actions: {
                if viewModel.filter != .all && !allItems.isEmpty {
                    Button("Alle Dateien anzeigen") {
                        viewModel.filter = .all
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let horizontalPadding: CGFloat = 36
                let availableWidth = max(minTileWidth, geo.size.width - horizontalPadding)
                let computedColumns = max(1, Int((availableWidth + gridSpacing) / (minTileWidth + gridSpacing)))
                let columns = Array(
                    repeating: GridItem(.flexible(minimum: minTileWidth), spacing: gridSpacing),
                    count: computedColumns
                )

                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: gridSpacing) {
                            ForEach(visibleGroups) { group in
                                IngestGridItemView(
                                    group: group,
                                    decision: viewModel.decision(for: group.primaryItem, tripStore: tripStore),
                                    historyStatus: viewModel.historyStatus(for: group, tripStore: tripStore),
                                    quality: qualityByGroupID[group.id],
                                    burstInfo: burstByGroupID[group.id],
                                    isSelected: viewModel.selectedItemID == group.id,
                                    isInstantDeleteMode: viewModel.instantDeleteMode,
                                    deviceMonitor: deviceMonitor,
                                    onSelectAndPreview: {
                                        viewModel.openLightbox(for: group)
                                    },
                                    onDecisionChange: { newDecision in
                                        viewModel.selectGroup(group)
                                        applyDecisionOrInstantDelete(newDecision, for: group)
                                    },
                                    onDeleteImmediately: {
                                        viewModel.selectGroup(group)
                                        requestImmediateDelete(for: group)
                                    }
                                )
                                .id(group.id)
                            }
                        }
                        .padding(18)
                    }
                    .onChange(of: viewModel.selectedItemID) { _, newSelectedID in
                        guard let newSelectedID else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            scrollProxy.scrollTo(newSelectedID, anchor: .center)
                        }
                    }
                }
                .onAppear {
                    gridColumnCount = computedColumns
                }
                .onChange(of: computedColumns) { _, newCount in
                    gridColumnCount = newCount
                }
            }
        }
    }

    // MARK: - Shortcut Legend

    private var shortcutLegendBar: some View {
        HStack(spacing: 14) {
            shortcutBadge("← ↑ ↓ →", "Navigieren")
            shortcutBadge("Leertaste", "Grossvorschau")
            shortcutBadge("C", "Vergleichen")
            shortcutBadge("K", "Importieren")
            shortcutBadge("X", viewModel.instantDeleteMode ? "Sofort löschen" : "Löschen")
            shortcutBadge("⌘⌫", "Sofort löschen")
            shortcutBadge("S", "Überspringen")
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .background(theme.cardBackground)
    }

    private func shortcutBadge(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption2.weight(.semibold).monospaced())
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            Text(label)
        }
    }

    private func statusPill(count: Int, label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text("\(count) \(label)")
                .font(.caption.weight(.medium).monospacedDigit())
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
    }

    // MARK: - Vision Sharpness & Burst Analysis

    private func runQualityAndBurstAnalysis() {
        qualityAnalysisTask?.cancel()
        let groupsSnapshot = visibleGroups
        isAnalyzingQuality = true

        qualityAnalysisTask = Task { @MainActor in
            var newQuality = qualityByGroupID
            let photoGroups = groupsSnapshot.filter { $0.primaryItem.mediaKind == .photo }

            for group in photoGroups {
                if Task.isCancelled { break }
                if newQuality[group.id] != nil { continue }
                if let url = group.primaryItem.sourceURL {
                    if let metrics = await QualityAnalysisService.shared.analyzePhoto(at: url) {
                        newQuality[group.id] = metrics
                        qualityByGroupID[group.id] = metrics
                    }
                } else if let camFile = deviceMonitor.cameraFile(for: group.primaryItem.id),
                          let thumb = await ThumbnailService.shared.loadPTPThumbnail(itemID: group.primaryItem.id, cameraFile: camFile, maxPixelSize: 420),
                          let metrics = await QualityAnalysisService.shared.analyzeImage(thumb, cacheKey: group.id)
                {
                    newQuality[group.id] = metrics
                    qualityByGroupID[group.id] = metrics
                }
            }

            let burstEntries = photoGroups.map { (id: $0.id, date: $0.primaryItem.captureDate) }
            burstByGroupID = QualityAnalysisService.detectBursts(entries: burstEntries, qualityByID: newQuality)
            isAnalyzingQuality = false
        }
    }

    // MARK: - Keyboard Handling

    private func handleKeyCommand(_ command: KeyCommand) -> Bool {
        guard !visibleGroups.isEmpty else { return false }
        let isLightboxOpen = viewModel.lightboxItemID != nil

        switch command {
        case .leftArrow:
            viewModel.moveSelection(by: -1, in: visibleGroups)
            return true
        case .rightArrow:
            viewModel.moveSelection(by: 1, in: visibleGroups)
            return true
        case .upArrow:
            viewModel.moveSelection(by: isLightboxOpen ? -1 : -gridColumnCount, in: visibleGroups)
            return true
        case .downArrow:
            viewModel.moveSelection(by: isLightboxOpen ? 1 : gridColumnCount, in: visibleGroups)
            return true
        case .space:
            // When watching a video in Lightbox, let Space play/pause the video instead of closing
            if isLightboxOpen, lightboxGroup?.primaryItem.mediaKind == .video {
                return false
            }
            viewModel.toggleLightbox(in: visibleGroups)
            return true
        case .escape:
            if isLightboxOpen {
                viewModel.closeLightbox()
                return true
            }
            return false
        case .character("c"):
            if isLightboxOpen {
                viewModel.isCompareMode.toggle()
                return true
            }
            return false
        case .character("k"):
            viewModel.applyDecisionToSelection(.importItem, in: visibleGroups)
            return true
        case .character("x"):
            if let group = viewModel.activeTargetGroup(in: visibleGroups) {
                applyDecisionOrInstantDelete(.deleteFromDevice, for: group)
                return true
            }
            return false
        case .deleteSelection:
            if let group = viewModel.activeTargetGroup(in: visibleGroups) {
                requestImmediateDelete(for: group)
                return true
            }
            return false
        case .character("s"):
            viewModel.applyDecisionToSelection(.skip, in: visibleGroups)
            return true
        default:
            return false
        }
    }

    // MARK: - Direct Camera Deletion Helpers

    private func toggleInstantDeleteMode() {
        if viewModel.instantDeleteMode {
            viewModel.instantDeleteMode = false
            toastManager.show(
                "Direkt-Löschen deaktiviert — «Löschen» merkt wieder nur vor",
                icon: "checkmark.shield",
                style: .info
            )
        } else {
            showingArmInstantDeleteAlert = true
        }
    }

    private func applyDecisionOrInstantDelete(_ decision: IngestDecision, for group: IngestDisplayGroup) {
        if decision == .deleteFromDevice && viewModel.instantDeleteMode {
            performImmediateDelete(group)
            return
        }
        viewModel.setDecision(decision, for: group)
        if viewModel.autoAdvanceOnCull {
            viewModel.moveSelection(by: 1, in: visibleGroups)
        }
    }

    private func requestImmediateDelete(for group: IngestDisplayGroup) {
        if viewModel.instantDeleteMode {
            performImmediateDelete(group)
        } else {
            viewModel.pendingImmediateDeleteGroup = group
        }
    }

    private func performImmediateDelete(_ group: IngestDisplayGroup) {
        viewModel.deleteGroupImmediately(
            group,
            device: device,
            visibleGroups: visibleGroups,
            deviceMonitor: deviceMonitor
        ) { success, message in
            toastManager.show(
                message,
                icon: success ? "trash.fill" : "exclamationmark.triangle.fill",
                style: success ? .info : .warning
            )
        }
    }

    private func immediateDeleteAlertTitle(_ group: IngestDisplayGroup?) -> String {
        guard let group else { return "Direkt löschen?" }
        return group.isRawJpegPair
            ? "«\(group.primaryItem.filename)» (+ RAW) sofort löschen?"
            : "«\(group.primaryItem.filename)» sofort löschen?"
    }

    private func immediateDeleteAlertMessage(_ group: IngestDisplayGroup) -> String {
        let sizeText = MediaKind.formatFileSize(group.combinedFileSize)
        return "Diese Datei (\(sizeText)) wird sofort und unwiderruflich direkt von «\(device.name)» gelöscht.\n\nTipp: Aktiviere «Direkt löschen», damit die Taste X künftig ohne Rückfrage direkt löscht."
    }

    // MARK: - Alert Copy (Schweizer Hochdeutsch)

    private func deletionConfirmationMessage(for batch: PendingDeletionBatch) -> String {
        var parts: [String] = []
        if batch.importedCount > 0 {
            parts.append("\(batch.importedCount) Dateien wurden erfolgreich kopiert und anhand der exakten Dateigrösse verifiziert.")
        }
        var deleteParts: [String] = []
        if !batch.markedForDeletion.isEmpty {
            deleteParts.append("\(batch.markedForDeletion.count) als «Löschen» markierte Dateien")
        }
        if !batch.verifiedImportedForDeletion.isEmpty {
            deleteParts.append("\(batch.verifiedImportedForDeletion.count) verifiziert importierte Dateien")
        }
        parts.append("Sollen \(deleteParts.joined(separator: " sowie ")) jetzt unwiderruflich von «\(batch.device.name)» gelöscht werden?")
        return parts.joined(separator: "\n\n")
    }

    private func reportAlertTitle(_ report: IngestReport?) -> String {
        guard let report else { return "Abgeschlossen" }
        if report.wasCancelled {
            return "Vorgang abgebrochen"
        }
        if !report.errors.isEmpty {
            return "Mit Hinweisen abgeschlossen"
        }
        return "Aktionen abgeschlossen"
    }

    private func reportAlertMessage(_ report: IngestReport) -> String {
        var lines: [String] = []
        if report.importedCount > 0 {
            lines.append("Importiert & verifiziert: \(report.importedCount)")
        }
        if report.applePhotosImportedCount > 0 {
            if let album = tripStore.effectiveApplePhotosAlbumName {
                lines.append("In Apple Fotos (Album «\(album)»): \(report.applePhotosImportedCount)")
            } else {
                lines.append("In Apple Fotos (Mediathek): \(report.applePhotosImportedCount)")
            }
        }
        if report.deletedCount > 0 {
            lines.append("Auf Gerät gelöscht: \(report.deletedCount)")
        }
        if report.ignoredCount > 0 {
            lines.append("Als übersprungen gemerkt: \(report.ignoredCount)")
        }
        if !report.errors.isEmpty {
            lines.append("\nFehler (\(report.errors.count)):")
            lines.append(contentsOf: report.errors.prefix(5))
            if report.errors.count > 5 {
                lines.append("… und \(report.errors.count - 5) weitere.")
            }
        }
        return lines.isEmpty ? "Keine Änderungen vorgenommen." : lines.joined(separator: "\n")
    }
}
