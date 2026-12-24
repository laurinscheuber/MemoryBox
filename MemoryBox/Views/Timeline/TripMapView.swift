import AppKit
import MapKit
import SwiftUI

struct TripMapView: View {
    let tripStore: TripStore
    let applePhotos: ApplePhotosService

    @State private var selectedItem: LibraryMediaItem?
    @State private var selectedThumbnail: NSImage?
    @State private var lightboxItemID: String?
    @State private var cameraPosition: MapCameraPosition = .automatic

    private var geotaggedItems: [LibraryMediaItem] {
        tripStore.geotaggedItems
    }

    private var lightboxItem: LibraryMediaItem? {
        guard let id = lightboxItemID else { return nil }
        return geotaggedItems.first { $0.id == id }
    }

    var body: some View {
        ZStack {
            if tripStore.targetFolderURL == nil {
                ContentUnavailableView(
                    "Keine Reise gewählt",
                    systemImage: "map",
                    description: Text("Wähle oder erstelle links eine Reise-Ablage, um GPS-Standorte auf der Karte anzuzeigen.")
                )
            } else if geotaggedItems.isEmpty {
                ContentUnavailableView(
                    "Keine GPS-Daten gefunden",
                    systemImage: "location.slash",
                    description: Text("In «\(tripStore.targetFolderName)» enthalten bisher keine Fotos oder Videos GPS-Koordinaten. Fotos von iPhone, Geteilten Alben oder Kameras mit GPS-Verknüpfung erscheinen hier automatisch.")
                )
            } else {
                ZStack(alignment: .bottomLeading) {
                    Map(position: $cameraPosition) {
                        ForEach(geotaggedItems) { item in
                            if let lat = item.exif.latitude, let lon = item.exif.longitude {
                                Annotation(
                                    item.filename,
                                    coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                    anchor: .bottom
                                ) {
                                    mapPin(for: item)
                                }
                                .annotationTitles(.hidden)
                            }
                        }
                    }
                    .mapControls {
                        MapCompass()
                        MapZoomStepper()
                        MapScaleView()
                    }

                    // Top floating summary badge
                    VStack {
                        HStack {
                            HStack(spacing: 8) {
                                Image(systemName: "map.fill")
                                    .foregroundStyle(.tint)
                                Text("\(tripStore.targetFolderName) · \(geotaggedItems.count) verortete Aufnahmen")
                                    .font(.subheadline.weight(.medium))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)

                            Spacer()
                        }
                        .padding(16)
                        Spacer()
                    }

                    if let selectedItem {
                        selectedPreviewCard(for: selectedItem)
                            .padding(16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }

            if let currentItem = lightboxItem {
                let currentIndex = geotaggedItems.firstIndex(where: { $0.id == currentItem.id }) ?? 0
                LibraryLightboxView(
                    item: currentItem,
                    index: currentIndex,
                    totalCount: geotaggedItems.count,
                    tripStore: tripStore,
                    applePhotos: applePhotos,
                    onPrevious: {
                        if currentIndex > 0 {
                            lightboxItemID = geotaggedItems[currentIndex - 1].id
                        }
                    },
                    onNext: {
                        if currentIndex + 1 < geotaggedItems.count {
                            lightboxItemID = geotaggedItems[currentIndex + 1].id
                        }
                    },
                    onClose: {
                        lightboxItemID = nil
                    }
                )
                .transition(.opacity)
                .zIndex(10)
            }
        }
        .onChange(of: selectedItem?.id) { _, _ in
            Task {
                if let item = selectedItem {
                    selectedThumbnail = await ThumbnailService.shared.loadThumbnail(for: item.url, kind: item.mediaKind, maxPixelSize: 280)
                } else {
                    selectedThumbnail = nil
                }
            }
        }
        .onChange(of: tripStore.targetFolderURL) { _, _ in
            selectedItem = nil
            lightboxItemID = nil
            cameraPosition = .automatic
        }
    }

    private func mapPin(for item: LibraryMediaItem) -> some View {
        let isSelected = selectedItem?.id == item.id
        let isFav = tripStore.isFavorite(relativePath: item.relativePath)

        return Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                selectedItem = item
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isSelected ? Color.accentColor : (isFav ? Color.orange : Color.teal))
                    .frame(width: isSelected ? 34 : 26, height: isSelected ? 34 : 26)
                    .shadow(color: .black.opacity(0.28), radius: 3, y: 1)

                Image(systemName: item.mediaKind == .video ? "video.fill" : (isFav ? "star.fill" : "camera.fill"))
                    .font(.system(size: isSelected ? 14 : 11, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay(
                Circle()
                    .strokeBorder(.white, lineWidth: isSelected ? 2.5 : 1.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func selectedPreviewCard(for item: LibraryMediaItem) -> some View {
        let dayMeta = tripStore.dayMetadata(for: item.dayKey)
        return HStack(spacing: 14) {
            ZStack {
                Color(nsColor: .quaternaryLabelColor).opacity(0.15)
                if let selectedThumbnail {
                    Image(nsImage: selectedThumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: item.mediaKind == .video ? "video" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 96, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(DateFormatters.swissDayHeader(fromDayKey: item.dayKey))
                    .font(.subheadline.weight(.semibold))
                if !dayMeta.location.isEmpty {
                    Label(dayMeta.location, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
                HStack(spacing: 6) {
                    Text(item.filename)
                    if let camera = item.exif.displayCameraName {
                        Text("·")
                        Text(camera)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Button {
                lightboxItemID = item.id
            } label: {
                Label("Ansehen", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                withAnimation {
                    selectedItem = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}
