import SwiftUI

private struct ShortcutEntry: Identifiable {
    let id = UUID()
    let keys: [String]
    let description: String
}

private struct ShortcutGroup: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    let items: [ShortcutEntry]
}

struct ShortcutsCheatSheetView: View {
    let onDismiss: () -> Void

    @Environment(\.memoryBoxTheme) private var theme

    private let groups: [ShortcutGroup] = [
        ShortcutGroup(
            title: "Global & Navigation",
            icon: "command",
            items: [
                ShortcutEntry(keys: ["⌘", "K"], description: "Schnellzugriff / Befehlspalette"),
                ShortcutEntry(keys: ["⌘", ","], description: "Einstellungen, Design & Updates"),
                ShortcutEntry(keys: ["⌘", "1"], description: "Ansicht: Tage & Reisetagebuch"),
                ShortcutEntry(keys: ["⌘", "2"], description: "Ansicht: Favoriten"),
                ShortcutEntry(keys: ["⌘", "3"], description: "Ansicht: Interaktive Reisekarte"),
                ShortcutEntry(keys: ["⌘", "F"], description: "In Reise suchen (Ort, Titel, Notiz)"),
                ShortcutEntry(keys: ["⌘", "E"], description: "Reise exportieren (PDF / Web / Reel)"),
                ShortcutEntry(keys: ["⇧", "⌘", "I"], description: "Aus Apple Fotos hinzufügen (Zeitraum)"),
                ShortcutEntry(keys: ["⇧", "⌘", "P"], description: "Diashow starten (Kino-Modus)"),
                ShortcutEntry(keys: ["⌘", "+ / -"], description: "Kacheln vergrössern / verkleinern (⌘0 Reset)"),
                ShortcutEntry(keys: ["⌘", "O"], description: "Reiseordner hinzufügen"),
                ShortcutEntry(keys: ["⌘", "R"], description: "Bibliothek & Geräte aktualisieren"),
                ShortcutEntry(keys: ["⌘", "Z"], description: "Rückgängig (⇧⌘Z Wiederholen)"),
                ShortcutEntry(keys: ["?"], description: "Diese Tastenkürzel-Übersicht (auch ⌘/)"),
            ]
        ),
        ShortcutGroup(
            title: "Tagesansicht (Grid)",
            icon: "square.grid.2x2",
            items: [
                ShortcutEntry(keys: ["←", "→", "↑", "↓"], description: "Zwischen Bildern navigieren"),
                ShortcutEntry(keys: ["Leertaste"], description: "Grossvorschau öffnen (auch Enter)"),
                ShortcutEntry(keys: ["F"], description: "Favorit umschalten (synchronisiert mit Fotos)"),
                ShortcutEntry(keys: ["1–5"], description: "Sterne-Bewertung setzen (0 löscht)"),
                ShortcutEntry(keys: ["⌘", "A"], description: "Alle sichtbaren Medien auswählen"),
                ShortcutEntry(keys: ["⌘", "Klick"], description: "Einzelne Bilder zur Auswahl hinzufügen"),
                ShortcutEntry(keys: ["⇧", "Klick"], description: "Ganzen Bereich markieren"),
                ShortcutEntry(keys: ["⌘", "⌫"], description: "Ausgewählte Medien in den Papierkorb"),
                ShortcutEntry(keys: ["Esc"], description: "Auswahl aufheben / Suche verlassen"),
            ]
        ),
        ShortcutGroup(
            title: "Grossvorschau — Fotos",
            icon: "photo",
            items: [
                ShortcutEntry(keys: ["←", "→"], description: "Vorheriges / nächstes Medium"),
                ShortcutEntry(keys: ["F"], description: "Favorit umschalten"),
                ShortcutEntry(keys: ["1–5"], description: "1–5 Sterne vergeben (0 löscht)"),
                ShortcutEntry(keys: ["Z"], description: "100 %-Fokus-Loupe an Mausposition (auch Doppelklick)"),
                ShortcutEntry(keys: ["Ziehen"], description: "Im gezoomten Foto verschieben (auch 2-Finger-Scroll / Minimap)"),
                ShortcutEntry(keys: ["⌥", "Scroll"], description: "Stufenlos auf Mauszeiger zoomen (auch Pinch)"),
                ShortcutEntry(keys: ["H"], description: "Live-Belichtungshistogramm"),
                ShortcutEntry(keys: ["P"], description: "Fokus-Peaking für Schärfekontrolle"),
                ShortcutEntry(keys: ["R"], description: "Foto um 90° drehen"),
                ShortcutEntry(keys: ["E"], description: "Quick-Edit & Film-Looks"),
                ShortcutEntry(keys: ["I"], description: "Details, Notiz & EXIF-Infos"),
                ShortcutEntry(keys: ["Leertaste"], description: "Grossvorschau schliessen (auch Esc)"),
            ]
        ),
        ShortcutGroup(
            title: "Grossvorschau — Videos",
            icon: "video",
            items: [
                ShortcutEntry(keys: ["Leertaste"], description: "Abspielen / Pausieren (auch Enter)"),
                ShortcutEntry(keys: ["J", "L"], description: "5 Sekunden zurück / vor"),
                ShortcutEntry(keys: ["M"], description: "Ton stumm / an"),
                ShortcutEntry(keys: ["F"], description: "Favorit umschalten"),
                ShortcutEntry(keys: ["1–5"], description: "Sterne-Bewertung setzen"),
                ShortcutEntry(keys: ["I"], description: "Video-Details & Notiz"),
                ShortcutEntry(keys: ["Esc"], description: "Grossvorschau schliessen"),
            ]
        ),
        ShortcutGroup(
            title: "Kamera-Import (Ingest)",
            icon: "camera",
            items: [
                ShortcutEntry(keys: ["K"], description: "Zum Importieren markieren (Keep)"),
                ShortcutEntry(keys: ["X"], description: "Zum Löschen vormerken (bzw. direkt löschen)"),
                ShortcutEntry(keys: ["⌘", "⌫"], description: "Aktuelles Medium sofort von Kamera löschen"),
                ShortcutEntry(keys: ["S"], description: "Überspringen (Skip)"),
                ShortcutEntry(keys: ["C"], description: "2-Bild-Direktvergleich in der Lightbox"),
                ShortcutEntry(keys: ["Leertaste"], description: "Grossvorschau öffnen / Video Play"),
            ]
        ),
    ]

    var body: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 700
            let modalWidth = min(760, max(360, geo.size.width - 40))
            let modalHeight = min(620, max(340, geo.size.height - 60))

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "keyboard")
                        .font(.title3)
                        .foregroundStyle(theme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Tastenkürzel")
                            .font(theme.sectionTitleFont(size: 18))
                        Text("Schneller sichten, bewerten und navigieren in MemoryBox")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Schliessen (Esc oder ?)")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(theme.cardBackground)

                Divider().overlay(theme.border)

                ScrollView {
                    let cols = isCompact
                        ? [GridItem(.flexible())]
                        : [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

                    LazyVGrid(columns: cols, alignment: .leading, spacing: 16) {
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(18)
                }
            }
            .frame(width: modalWidth, height: modalHeight)
            .background(theme.canvasBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(theme.border, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.35), radius: 28, y: 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func groupCard(_ group: ShortcutGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: group.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.accent)
                Text(group.title)
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.bottom, 2)

            ForEach(group.items) { entry in
                HStack(alignment: .center, spacing: 8) {
                    Text(entry.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    Spacer(minLength: 6)

                    HStack(spacing: 3) {
                        ForEach(Array(entry.keys.enumerated()), id: \.offset) { _, key in
                            Text(key)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(theme.inputBackground, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(theme.border, lineWidth: 1)
                                )
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(theme.cardBackground, in: RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.style.cardCornerRadius, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1)
        )
    }
}
