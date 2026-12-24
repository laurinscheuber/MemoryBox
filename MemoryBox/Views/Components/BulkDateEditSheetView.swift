import AppKit
import SwiftUI

struct BulkDateEditRequest: Identifiable {
    let id = UUID()
    let title: String
    let items: [LibraryMediaItem]
    let allowCameraScopeFilter: Bool
}

struct BulkDateEditSheetView: View {
    let request: BulkDateEditRequest
    let tripStore: TripStore
    let dateCorrectionService: DateCorrectionService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.memoryBoxTheme) private var theme

    @State private var includedItemIDs: Set<String> = []
    @State private var selectedCameraScope: String = ""
    @State private var mode: DateCorrectionMode = .shiftByReference
    @State private var referenceItemID: String = ""
    @State private var correctedReferenceDate: Date = Date()
    @State private var relativeDays: Int = 0
    @State private var relativeHours: Int = 0
    @State private var relativeMinutes: Int = 0
    @State private var fixedBaseDate: Date = Date()
    @State private var writeEmbeddedMetadata: Bool = true
    @State private var moveToDayFolders: Bool = true
    @State private var referenceThumbnail: NSImage?

    private var camerasInRequest: [String] {
        let names = Set(request.items.compactMap { $0.exif.displayCameraName })
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var scopeItems: [LibraryMediaItem] {
        let filtered: [LibraryMediaItem]
        if selectedCameraScope.isEmpty {
            filtered = request.items
        } else {
            filtered = request.items.filter { $0.exif.displayCameraName == selectedCameraScope }
        }
        return filtered.sorted { lhs, rhs in
            if lhs.captureDate != rhs.captureDate {
                return lhs.captureDate < rhs.captureDate
            }
            return lhs.filename.localizedStandardCompare(rhs.filename) == .orderedAscending
        }
    }

    private var targetItems: [LibraryMediaItem] {
        scopeItems.filter { includedItemIDs.contains($0.id) }
    }

    private var referenceItem: LibraryMediaItem? {
        targetItems.first { $0.id == referenceItemID } ?? targetItems.first
    }

    /// Other days already in the trip — handy 1-click presets when a camera's year/date was completely off.
    private var tripDayQuickPresets: [(dayKey: String, date: Date, label: String)] {
        let selectedDayKeys = Set(targetItems.map(\.dayKey))
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "de_CH")
        formatter.dateFormat = "d. MMM yyyy"

        return tripStore.chronologicalDayGroups.compactMap { group in
            guard let date = group.date, !selectedDayKeys.contains(group.dayKey) else { return nil }
            return (group.dayKey, date, formatter.string(from: date))
        }
    }

    private var computedDeltaSeconds: TimeInterval {
        switch mode {
        case .shiftByReference:
            guard let ref = referenceItem else { return 0 }
            return correctedReferenceDate.timeIntervalSince(ref.captureDate)
        case .shiftRelative:
            return TimeInterval(relativeDays * 86_400 + relativeHours * 3600 + relativeMinutes * 60)
        case .setFixed:
            return 0
        }
    }

    private var canApply: Bool {
        guard !targetItems.isEmpty else { return false }
        switch mode {
        case .shiftByReference, .shiftRelative:
            return abs(computedDeltaSeconds) >= 1
        case .setFixed:
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            Divider().overlay(theme.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if request.allowCameraScopeFilter && camerasInRequest.count > 1 {
                        cameraFilterSection
                    }

                    selectableThumbnailStrip

                    modeSection

                    previewSection

                    optionsSection
                }
                .padding(.trailing, 4)
            }

            Divider().overlay(theme.border)

            footerButtons
        }
        .padding(20)
        .frame(width: 650, height: 700)
        .background(theme.canvasBackground)
        .onAppear {
            includedItemIDs = Set(request.items.map(\.id))
            if let first = scopeItems.first {
                referenceItemID = first.id
                // Suggest the most recent other trip day (keeping original hour/minute) or today
                if let suggestedDay = tripDayQuickPresets.first?.date {
                    correctedReferenceDate = combine(dayDate: suggestedDay, keepingTimeOf: first.captureDate)
                    fixedBaseDate = correctedReferenceDate
                } else {
                    correctedReferenceDate = Date()
                    fixedBaseDate = Date()
                }
            }
        }
        .onChange(of: selectedCameraScope) { _, _ in
            includedItemIDs = Set(scopeItems.map(\.id))
            if let first = targetItems.first {
                referenceItemID = first.id
            }
        }
        .task(id: referenceItem?.id) {
            if let ref = referenceItem {
                referenceThumbnail = await ThumbnailService.shared.loadThumbnail(for: ref.url, kind: ref.mediaKind, maxPixelSize: 220)
            } else {
                referenceThumbnail = nil
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.accent)
                    .frame(width: 38, height: 38)
                Image(systemName: "clock.arrow.2.circlepath")
                    .font(.title3)
                    .foregroundStyle(theme.onAccent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Datum & Uhrzeit korrigieren")
                    .font(theme.sectionTitleFont(size: 18))
                Text("\(request.title) · \(targetItems.count) von \(scopeItems.count) \(scopeItems.count == 1 ? "Datei" : "Dateien") aktiv")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }

    // MARK: - Interactive Selected Images Strip

    private var selectableThumbnailStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Ausgewählte Bilder (\(targetItems.count)/\(scopeItems.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Alle") {
                    includedItemIDs = Set(scopeItems.map(\.id))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(targetItems.count == scopeItems.count)

                Button("Keine") {
                    includedItemIDs.removeAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(targetItems.isEmpty)
            }

            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    ForEach(scopeItems.prefix(120)) { item in
                        let isIncluded = includedItemIDs.contains(item.id)
                        let isRef = referenceItem?.id == item.id
                        BulkDateThumbTile(
                            item: item,
                            isIncluded: isIncluded,
                            isReference: isRef,
                            accent: theme.accent,
                            onToggleInclude: {
                                if isIncluded {
                                    includedItemIDs.remove(item.id)
                                } else {
                                    includedItemIDs.insert(item.id)
                                }
                            },
                            onSetReference: {
                                includedItemIDs.insert(item.id)
                                referenceItemID = item.id
                            }
                        )
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .padding(10)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
    }

    // MARK: - Optional Camera Filter

    private var cameraFilterSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nach Kamera eingrenzen (optional)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("Kamera", selection: $selectedCameraScope) {
                Text("Alle Kameras (\(request.items.count))").tag("")
                ForEach(camerasInRequest, id: \.self) { camera in
                    let count = request.items.filter { $0.exif.displayCameraName == camera }.count
                    Text("Nur \(camera) (\(count))").tag(camera)
                }
            }
            .labelsHidden()
        }
    }

    // MARK: - Correction Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Modus", selection: $mode) {
                ForEach(DateCorrectionMode.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch mode {
            case .shiftByReference:
                referenceShiftControls
            case .shiftRelative:
                relativeShiftControls
            case .setFixed:
                fixedDateControls
            }
        }
        .padding(12)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
    }

    private var referenceShiftControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Wähle ein Referenzfoto und gib dessen tatsächliches Datum & Uhrzeit ein. Alle markierten Dateien werden exakt um dieselbe Differenz verschoben.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let ref = referenceItem {
                HStack(spacing: 12) {
                    ZStack {
                        theme.inputBackground
                        if let referenceThumbnail {
                            Image(nsImage: referenceThumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: ref.mediaKind == .video ? "video" : "photo")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 68, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Referenzfoto", selection: $referenceItemID) {
                            ForEach(targetItems.prefix(150)) { item in
                                Text("\(item.filename)  (\(DateFormatters.swissDateTime(from: item.captureDate)))")
                                    .tag(item.id)
                            }
                        }
                        .labelsHidden()

                        Text("Aktuell in Datei: \(DateFormatters.swissDateTime(from: ref.captureDate))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("Korrektes Datum & Zeit:")
                    .font(.subheadline.weight(.medium))
                DatePicker(
                    "",
                    selection: $correctedReferenceDate,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()

                Spacer()

                Button("Jetzt") {
                    correctedReferenceDate = Date()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !tripDayQuickPresets.isEmpty, let ref = referenceItem {
                HStack(spacing: 6) {
                    Text("Auf Reisetag legen:")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tripDayQuickPresets.prefix(8), id: \.dayKey) { preset in
                                Button(preset.label) {
                                    correctedReferenceDate = combine(dayDate: preset.date, keepingTimeOf: ref.captureDate)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                    .foregroundStyle(theme.accent)
                Text("Berechnete Verschiebung: \(DateCorrectionService.formatTimeOffset(computedDeltaSeconds))")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.subtleAccentFill, in: Capsule())
        }
    }

    private var relativeShiftControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Verschiebe alle gewählten Dateien um feste Tage, Stunden und Minuten (z. B. bei falscher Zeitzone oder Sommerzeit).")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 14) {
                offsetStepper(title: "Tage", value: $relativeDays, range: -3650...3650)
                offsetStepper(title: "Stunden", value: $relativeHours, range: -23...23)
                offsetStepper(title: "Minuten", value: $relativeMinutes, range: -59...59)
            }

            HStack(spacing: 6) {
                Text("Schnellwahl:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                quickPresetButton("-1 Std.") { relativeHours = -1; relativeDays = 0; relativeMinutes = 0 }
                quickPresetButton("+1 Std.") { relativeHours = 1; relativeDays = 0; relativeMinutes = 0 }
                quickPresetButton("+2 Std.") { relativeHours = 2; relativeDays = 0; relativeMinutes = 0 }
                quickPresetButton("-1 Tag") { relativeDays = -1; relativeHours = 0; relativeMinutes = 0 }
                quickPresetButton("+1 Tag") { relativeDays = 1; relativeHours = 0; relativeMinutes = 0 }
                quickPresetButton("Reset") { relativeDays = 0; relativeHours = 0; relativeMinutes = 0 }
            }

            HStack(spacing: 6) {
                Image(systemName: "clock.badge.checkmark")
                    .foregroundStyle(theme.accent)
                Text("Verschiebung: \(DateCorrectionService.formatTimeOffset(computedDeltaSeconds))")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(theme.subtleAccentFill, in: Capsule())
        }
    }

    private var fixedDateControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Setzt alle gewählten Dateien auf dieses Datum & Uhrzeit (fortlaufend +1 Sekunde pro Datei, damit die Reihenfolge erhalten bleibt).")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text("Neues Datum & Zeit:")
                    .font(.subheadline.weight(.medium))
                DatePicker(
                    "",
                    selection: $fixedBaseDate,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .labelsHidden()
            }

            if !tripDayQuickPresets.isEmpty {
                HStack(spacing: 6) {
                    Text("Auf Reisetag legen:")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tripDayQuickPresets.prefix(8), id: \.dayKey) { preset in
                                Button(preset.label) {
                                    fixedBaseDate = combine(dayDate: preset.date, keepingTimeOf: fixedBaseDate)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            }
        }
    }

    private func combine(dayDate: Date, keepingTimeOf timeSource: Date) -> Date {
        let cal = Calendar(identifier: .gregorian)
        var dayComps = cal.dateComponents([.year, .month, .day], from: dayDate)
        let timeComps = cal.dateComponents([.hour, .minute, .second], from: timeSource)
        dayComps.hour = timeComps.hour
        dayComps.minute = timeComps.minute
        dayComps.second = timeComps.second
        return cal.date(from: dayComps) ?? dayDate
    }

    private func offsetStepper(title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                TextField(title, value: value, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 68)
                Stepper("", value: value, in: range)
                    .labelsHidden()
            }
        }
    }

    private func quickPresetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.mini)
    }

    // MARK: - Live Before -> After Preview

    private var previewSection: some View {
        let previewRows = previewSampleItems()
        return VStack(alignment: .leading, spacing: 6) {
            Text("Vorschau (Vorher → Nachher)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 6) {
                ForEach(previewRows, id: \.item.id) { entry in
                    HStack(spacing: 8) {
                        Text(entry.item.filename)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .frame(width: 150, alignment: .leading)

                        Text(DateFormatters.swissDateTime(from: entry.item.captureDate))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Image(systemName: "arrow.right")
                            .font(.caption2)
                            .foregroundStyle(theme.accent)

                        Text(DateFormatters.swissDateTime(from: entry.newDate))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)

                        Spacer()
                    }
                }

                if targetItems.count > previewRows.count {
                    Text("… und \(targetItems.count - previewRows.count) weitere Dateien")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(10)
            .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 1)
            )
        }
    }

    private func previewSampleItems() -> [(item: LibraryMediaItem, newDate: Date)] {
        let items = targetItems
        guard !items.isEmpty else { return [] }
        var indices: [Int] = Array(0..<min(4, items.count))
        if items.count > 4 {
            indices.append(items.count - 1)
        }
        return indices.map { idx in
            let item = items[idx]
            return (item, computeNewDate(for: item, at: idx))
        }
    }

    private func computeNewDate(for item: LibraryMediaItem, at index: Int) -> Date {
        switch mode {
        case .shiftByReference, .shiftRelative:
            return item.captureDate.addingTimeInterval(computedDeltaSeconds)
        case .setFixed:
            return fixedBaseDate.addingTimeInterval(TimeInterval(index))
        }
    }

    // MARK: - Options

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Dateien automatisch in neuen Tagesordner (YYYY-MM-DD/) verschieben", isOn: $moveToDayFolders)
                .toggleStyle(.checkbox)
                .font(.subheadline)

            Toggle("EXIF- / QuickTime-Datum verlustfrei in Datei schreiben (JPEG, HEIC, MP4, MOV)", isOn: $writeEmbeddedMetadata)
                .toggleStyle(.checkbox)
                .font(.subheadline)

            Text("RAW-Dateien (z. B. Nikon NEF, DNG) bleiben bit-genau unberührt und erhalten das korrigierte Dateisystem-Datum sowie den korrigierten Zeitstempel in trip-data.json (wird auch beim Apple-Fotos-Import übernommen).")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Footer

    private var footerButtons: some View {
        HStack {
            Spacer()

            Button("Abbrechen") {
                dismiss()
            }
            .buttonStyle(.bordered)

            Button {
                applyAndDismiss()
            } label: {
                Label("Auf \(targetItems.count) \(targetItems.count == 1 ? "Datei" : "Dateien") anwenden", systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canApply || dateCorrectionService.isRunning)
        }
    }

    private func applyAndDismiss() {
        let items = targetItems
        let selectedMode = mode
        let delta = computedDeltaSeconds
        let fixedBase = fixedBaseDate
        let writeMeta = writeEmbeddedMetadata
        let moveFolders = moveToDayFolders

        dateCorrectionService.applyCorrection(
            items: items,
            dateTransform: { item, index in
                switch selectedMode {
                case .shiftByReference, .shiftRelative:
                    return item.captureDate.addingTimeInterval(delta)
                case .setFixed:
                    return fixedBase.addingTimeInterval(TimeInterval(index))
                }
            },
            writeEmbeddedMetadata: writeMeta,
            moveToDayFolders: moveFolders,
            tripStore: tripStore
        )
        dismiss()
    }
}

private struct BulkDateThumbTile: View {
    let item: LibraryMediaItem
    let isIncluded: Bool
    let isReference: Bool
    let accent: Color
    let onToggleInclude: () -> Void
    let onSetReference: () -> Void

    @State private var thumb: NSImage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                Color.secondary.opacity(0.15)
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 74, height: 56)
                        .clipped()
                }
            }
            .frame(width: 74, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isIncluded ? 1.0 : 0.35)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isReference ? accent : (isIncluded ? accent.opacity(0.55) : .clear), lineWidth: isReference ? 2.4 : 1.2)
            )
            .onTapGesture {
                onToggleInclude()
            }
            .contextMenu {
                Button("Als Referenzfoto verwenden") {
                    onSetReference()
                }
                Button(isIncluded ? "Abwählen" : "Auswählen") {
                    onToggleInclude()
                }
            }

            Button(action: onToggleInclude) {
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white, isIncluded ? accent : .black.opacity(0.5))
                    .padding(4)
            }
            .buttonStyle(.plain)
        }
        .overlay(alignment: .bottomTrailing) {
            if isReference {
                Text("REF")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(accent, in: Capsule())
                    .padding(3)
            }
        }
        .help("\(item.filename) · Klicken zum An-/Abwählen (Rechtsklick = Referenzfoto)")
        .task(id: item.id) {
            thumb = await ThumbnailService.shared.loadThumbnail(for: item.url, kind: item.mediaKind, maxPixelSize: 180)
        }
    }
}
