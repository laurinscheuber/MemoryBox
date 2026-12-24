# MemoryBox

Native macOS-App (Swift & SwiftUI, macOS 14.0+, Apple Silicon) zum schnellen abendlichen Sichten, Aussortieren, verifizierten Importieren und chronologischen Darstellen von Ferienfotos und -videos – optimiert für **Nikon Z fc** (USB-C via PTP/MTP oder SD-Karte) und **DJI Osmo Action 5 Pro** (USB-C Mass Storage / Volume).

## Funktionen

- **Gleichzeitige Geräte-Erkennung (`DeviceMonitorService`):**
  - USB-C PTP/MTP-Kameras über `ImageCaptureCore` (`ICDeviceBrowser`).
  - Gemountete Wechselmedien & SD-Karten über `NSWorkspace` und automatischen Scan nach `DCIM`-Ordnern.
  - Duplikat-Erkennung anhand von Dateiname, Dateigrösse und Aufnahmedatum (`importedKeys` / `ignoredKeys` in `trip-data.json`). Beim Anstecken werden standardmässig nur neue Dateien zum Import markiert.
- **Schnelles Aussortieren & Importieren (`IngestView`):**
  - Responsives Grid mit Thumbnails (`ICCameraItem` für PTP, `QuickLookThumbnailing` für Volumes).
  - Filter: *Nur neue* (Standard), *Alle*, *Nur Fotos*, *Nur Videos*.
  - Grossvorschau (Lightbox) mit Zoom für Fotos (`JPEG`, `NEF`, `DNG`, `HEIC`, …) und integriertem `AVPlayer` für Videos (`MP4`, `MOV`).
  - Tastaturkürzel im Grid und in der Lightbox:
    - `←` `↑` `↓` `→`: Navigieren
    - `Leertaste`: Grossvorschau öffnen / schliessen (`Esc` zum Schliessen)
    - `K`: **Importieren** (grün)
    - `X`: **Auf Kamera löschen** (rot)
    - `S`: **Überspringen** (grau)
  - Sortierter Import in `YYYY-MM-DD/` anhand des EXIF-/QuickTime-Aufnahmedatums inkl. **exakter Dateigrössen-Verifizierung** vor jedem optionalen Löschen (mit Bestätigungsabfrage).
- **Reisetagebuch & Tagesansicht (`TimelineView`):**
  - Frei wählbarer lokaler Zielordner (dauerhaft in `UserDefaults` gespeichert).
  - Chronologische Gruppierung nach Tagen (neueste oder älteste zuerst) mit Schweizer Datumsformat (z. B. *Mittwoch, 23. Dezember 2026*) und Medienzähler.
  - Inline editierbare Felder pro Tag für **Ort**, **Tagestitel** und **Tagesnotiz**.
  - Medien-Kacheln mit Video-Dauer-Badge, Kamera-Badge aus EXIF-Daten (z. B. *Nikon Z fc*, *Osmo Action 5 Pro*) und Favoriten-Stern.
  - Lightbox mit Pfeiltasten-Navigation, Favoriten-Taste (`F`), EXIF-Details und Feld für Einzelnotizen.
  - Filterleiste für Suche nach Ort/Titel/Notiz, Medientyp (*Alle / Fotos / Videos / Favoriten*) und Kamera-Modell.
- **Mehrere Ferien-Ablagen (Multi-Trip):**
  - Verwalte beliebig viele Reisen (z. B. *Südafrika 2026*, *Japan 2027*) direkt in der Sidebar unter **Reisen** – jede Ablage besitzt eine eigene `trip-data.json` mit Orten, Notizen, Favoriten, Import- & Apple-Fotos-Einstellungen.
- **Zwei-Wege-Sync mit Apple Fotos & Geteilte Alben (`ApplePhotosService`):**
  - **Aus Apple Fotos in Ordner synchronisieren:** Importiere automatisch oder per 1-Klick Fotos & Videos aus **Geteilten Alben**, eigenen Alben oder einem **Datumsbereich** (z. B. iPhone-Aufnahmen) inkl. Live-Erkennung (`PHPhotoLibraryChangeObserver`) und vollständigem Duplikat-/Endlosschleifen-Schutz.
  - **In Apple Fotos hochladen:** Optionaler automatischer Upload direkt nach verifiziertem Kamera-Import sowie pro Tag, per Mehrfachauswahl oder für die ganze Reise (mit frei wählbarem Ziel-Album und RAW+JPEG-Bündelung).
  - **1-Klick-Teilen in Geteilte Alben:** Natives macOS Teilen-Menü (`NSSharingServicePicker`) direkt nach dem Import, pro Tag, für Mehrfachauswahlen und in der Lightbox.
- **Bulk Datum- & Uhrzeit-Korrektur (`DateCorrectionService`):**
  - Verstellte Kamerauhren lassen sich nachträglich (für die ganze Reise, gefiltert nach Kamera-Modell, pro Tag oder per Mehrfachauswahl) sowie direkt beim Import über ein **Referenzfoto**, relative Verschiebung (`± Tage/Std./Min.`) oder festes Datum korrigieren – inkl. verlustfreier EXIF-/QuickTime-Aktualisierung (`JPEG`, `HEIC`, `MP4`, `MOV`), sicherer `trip-data.json`-Korrektur für RAW (`NEF`/`DNG`) und automatischem Verschieben in die passenden `YYYY-MM-DD/`-Tagesordner.
- **Turbo-Culling, Reisekarte, Video-Trimmer & Backup-SSD:**
  - **RAW+JPEG-Gruppierung** beim Aussortieren (Nikon `.NEF` + `.JPG` auf einer gemeinsamen Kachel), **Auto-Weiter**, **2-Bild-Direktvergleich** (Taste `C`) und **Zeitzonen-Korrektur** (`±h`).
  - **Mehrfachauswahl** in der Timeline (`⌘`-Klick / *Auswählen*), interaktive **Reisekarte** (`MapKit`) inkl. automatischer GPS-Orts-Erkennung, verlustfreier **Video-Trimmer** für Action-Cam-Clips sowie verifizierte **Backup-SSD-Spiegelung**.
- **In-App-Updates:**
  - Sichtbarer **«Nach Updates suchen»**-Button links unten in der Sidebar sowie im Menü *MemoryBox -> Nach Updates suchen…* mit 1-Klick-Download & Neustart.
- **Lokale Datenhaltung (`TripStore`):**
  - Alle Metadaten werden automatisch (mit Debounce) als menschenlesbare Datei `trip-data.json` direkt im gewählten Zielordner gespeichert.

## Voraussetzungen

- macOS 14.0 (Sonoma) oder neuer auf Apple Silicon (`arm64`)
- Xcode 15.4 oder neuer (inkl. Command Line Tools)
- XcodeGen und GitHub CLI (für Releases):

```bash
brew install xcodegen gh
```

## Projekt generieren & lokal bauen

1. Xcode-Projekt mit XcodeGen erzeugen:

```bash
xcodegen generate
```

2. Projekt in Xcode öffnen und starten (`⌘R`):

```bash
open MemoryBox.xcodeproj
```

Hinweis: Die App Sandbox ist bewusst deaktiviert (`com.apple.security.app-sandbox = false`), damit uneingeschränkter Zugriff auf externe Volumes, PTP-Kameras und lokale Zielordner möglich ist.

## Release-Build, GitHub Release & Updates

### Neue Version über GitHub Actions veröffentlichen
Das Repository enthält den Workflow `.github/workflows/release.yml`. Sobald ein neuer Versionstag gepusht wird, baut GitHub Actions automatisch `MemoryBox.app` (Apple Silicon, Ad-hoc signiert) und veröffentlicht `MemoryBox-v<VERSION>.zip` als GitHub Release:

```bash
git push origin main
git tag -a v1.2.0 -m "MemoryBox v1.2.0"
git push origin v1.2.0
```

### Installierte App updaten
- **Direkt in MemoryBox:** Menü **MemoryBox -> Nach Updates suchen…** (prüft GitHub Releases automatisch auch beim Start und installiert neue Versionen per 1-Klick inkl. Neustart).
- **Per Terminal-Skript:**

```bash
./scripts/update.sh
```

### Lokales Release-Build (mit lokalem Xcode)
Das Skript `scripts/release.sh` übernimmt Projekt-Generierung, Apple-Silicon-Release-Build (mit Ad-hoc Code Signing `CODE_SIGN_IDENTITY="-"`, ohne Apple Developer Account), ZIP-Verpackung via `ditto` und optional das Hochladen als GitHub Release via `gh`:

```bash
# Nur lokal bauen und als build/MemoryBox-v1.0.0.zip verpacken:
./scripts/release.sh 1.0.0 --no-publish

# Bauen, verpacken und direkt als GitHub Release veröffentlichen:
./scripts/release.sh 1.0.0 --publish

# Interaktiv (fragt am Schluss nach, ob ein GitHub Release erstellt werden soll):
./scripts/release.sh 1.0.0
```

## Projektstruktur

```text
MemoryBox/
├── MemoryBoxApp.swift
├── Info.plist
├── MemoryBox.entitlements
├── Resources/Assets.xcassets/
├── Models/
│   ├── MediaKind.swift
│   ├── DeviceModels.swift
│   └── TripModels.swift
├── Services/
│   ├── DeviceMonitorService.swift
│   ├── IngestService.swift
│   ├── MetadataService.swift
│   ├── ThumbnailService.swift
│   └── TripStore.swift
├── ViewModels/
│   └── IngestViewModel.swift
└── Views/
    ├── ContentView.swift
    ├── SidebarView.swift
    ├── Components/
    │   ├── KeyboardEventMonitor.swift
    │   ├── VideoPlayerView.swift
    │   └── ZoomableImageView.swift
    ├── Ingest/
    │   ├── IngestView.swift
    │   ├── IngestGridItemView.swift
    │   └── IngestLightboxView.swift
    └── Timeline/
        ├── TimelineView.swift
        ├── DaySectionView.swift
        ├── LibraryGridItemView.swift
        └── LibraryLightboxView.swift
```
