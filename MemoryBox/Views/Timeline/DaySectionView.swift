import SwiftUI

struct DaySectionView: View {
    let dayGroup: DayGroup
    let tripStore: TripStore
    let applePhotos: ApplePhotosService
    let onSelectItem: (LibraryMediaItem) -> Void

    private let gridColumns = [
        GridItem(.adaptive(minimum: 185, maximum: 245), spacing: 12)
    ]

    private var locationBinding: Binding<String> {
        Binding(
            get: { tripStore.dayMetadata(for: dayGroup.dayKey).location },
            set: { tripStore.updateDayLocation($0, for: dayGroup.dayKey) }
        )
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { tripStore.dayMetadata(for: dayGroup.dayKey).title },
            set: { tripStore.updateDayTitle($0, for: dayGroup.dayKey) }
        )
    }

    private var noteBinding: Binding<String> {
        Binding(
            get: { tripStore.dayMetadata(for: dayGroup.dayKey).note },
            set: { tripStore.updateDayNote($0, for: dayGroup.dayKey) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            dayHeaderCard

            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(dayGroup.items) { item in
                    LibraryGridItemView(
                        item: item,
                        isFavorite: tripStore.isFavorite(relativePath: item.relativePath),
                        hasNote: !tripStore.itemMetadata(for: item.relativePath).note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        onToggleFavorite: {
                            tripStore.toggleFavorite(for: item.relativePath)
                        },
                        onSelect: {
                            onSelectItem(item)
                        }
                    )
                }
            }
        }
    }

    private var dayHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(dayGroup.formattedDate)
                    .font(.title2.weight(.semibold))

                Spacer()

                Text(dayGroup.mediaSummary)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .quaternaryLabelColor).opacity(0.18), in: Capsule())

                let unsyncedDayItems = tripStore.unsyncedApplePhotosItems(from: dayGroup.items)
                if unsyncedDayItems.isEmpty {
                    Label("In Fotos", systemImage: "checkmark.icloud.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.12), in: Capsule())
                        .help("Alle Medien dieses Tages wurden bereits in Apple Fotos importiert")
                } else {
                    Button {
                        applePhotos.startLibraryUpload(items: dayGroup.items, tripStore: tripStore)
                    } label: {
                        Label("In Fotos (\(unsyncedDayItems.count))", systemImage: "icloud.and.arrow.up")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(applePhotos.isUploading)
                    .help("Noch nicht synchronisierte Medien dieses Tages in Apple Fotos importieren")
                }

                ShareSheetButton(items: { dayGroup.items.map(\.url) }, disabled: dayGroup.items.isEmpty) {
                    Label("Geteiltes Album", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Medien dieses Tages über macOS teilen (z. B. «Geteilte Alben»)")
            }

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(.tint)
                        .frame(width: 16)
                    TextField("Ort (z. B. Kapstadt, Kirstenbosch)", text: locationBinding)
                        .textFieldStyle(.plain)
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )

                HStack(spacing: 6) {
                    Image(systemName: "text.quote")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    TextField("Tagestitel hinzufügen…", text: titleBinding)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "note.text")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .padding(.top, 2)
                TextField("Kurze Tagesnotiz…", text: noteBinding, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .lineLimit(1...5)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
            )
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
        )
    }
}
