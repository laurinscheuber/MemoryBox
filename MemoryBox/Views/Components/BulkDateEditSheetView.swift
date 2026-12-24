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

    private var targetItems: [LibraryMediaItem] {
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

    private var referenceItem: LibraryMediaItem? {
        targetItems.first { $0.id == referenceItemID } ?? targetItems.first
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
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if request.allowCameraScopeFilter && camerasInRequest.count > 1 {
                        cameraFilterSection
                    }

                    modeSection

                    previewSection

                    optionsSection
                }
                .padding(.trailing, 4)
            }

            Divider()

            footerButtons
        }
        .padding(20)
        .frame(width: 600, height: 640)
        .onAppear {
            if let first = targetItems.first {
                referenceItemID = first.id
                correctedReferenceDate = Date()
                fixedBaseDate = Date()
            }
        }
        .onChange(of: selectedCameraScope) { _, _ in
            if let first = targetItems.first {
                referenceItemID = first.id
            }
        }
        .task(id: referenceItem?.id) {
            if let ref = referenceItem {
                referenceThumbnail = await ThumbnailService.shared.loadThumbnail(for: ref.url, kind: ref.mediaKind, maxPixelSize: 180)
            } else {
                referenceThumbnail = nil
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.2.circlepath")
                .font(.system(size: 30))
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 2) {
                Text("Datum & Uhrzeit korrigieren")
                    .font(.title3.weight(.semibold))
                Text("\(request.title) · \(targetItems.count) \(targetItems.count == 1 ? "Datei" : "Dateien") ausgewählt")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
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
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }

    private var referenceShiftControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Wähle ein Referenzfoto und gib dessen tatsächliches Datum & Uhrzeit ein. Alle anderen Dateien werden exakt um dieselbe Differenz verschoben.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let ref = referenceItem {
                HStack(spacing: 12) {
                    ZStack {
                        Color(nsColor: .quaternaryLabelColor).opacity(0.15)
                        if let referenceThumbnail {
                            Image(nsImage: referenceThumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: ref.mediaKind == .video ? "video" : "photo")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 64, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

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

            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                    .foregroundStyle(.tint)
                Text("Berechnete Verschiebung: \(DateCorrectionService.formatTimeOffset(computedDeltaSeconds))")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.1), in: Capsule())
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
                    .foregroundStyle(.tint)
                Text("Verschiebung: \(DateCorrectionService.formatTimeOffset(computedDeltaSeconds))")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.1), in: Capsule())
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
        }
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
                            .foregroundStyle(.tint)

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
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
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
