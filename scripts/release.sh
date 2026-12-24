#!/usr/bin/env bash
set -euo pipefail

APP_NAME="MemoryBox"
SCHEME_NAME="MemoryBox"
PROJECT_FILE="${APP_NAME}.xcodeproj"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
DERIVED_DATA_DIR="${BUILD_DIR}/DerivedData"

VERSION=""
PUBLISH_MODE="ask" # ask | yes | no

usage() {
  cat <<EOF
Verwendung: $(basename "$0") [VERSION] [--publish | --no-publish]

Erstellt ein Release-Build von ${APP_NAME}.app (Apple Silicon, Ad-hoc signiert),
verpackt es als build/${APP_NAME}-v<VERSION>.dmg (Drag-to-Applications Installer)
sowie build/${APP_NAME}-v<VERSION>.zip (für In-App-Updates) und lädt beide optional
als GitHub Release hoch.

Optionen:
  VERSION       Versionsnummer ohne führendes 'v' (Standard: MARKETING_VERSION aus project.yml)
  --publish     Direkt als GitHub Release über 'gh release create' hochladen
  --no-publish  Kein GitHub Release erstellen (nur lokale DMG/ZIP erzeugen)
  -h, --help    Diese Hilfe anzeigen
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --publish)
      PUBLISH_MODE="yes"
      shift
      ;;
    --no-publish)
      PUBLISH_MODE="no"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      if [[ -z "${VERSION}" ]]; then
        VERSION="${1#v}"
      else
        echo "Unbekanntes Argument: $1" >&2
        usage
        exit 1
      fi
      shift
      ;;
  esac
done

cd "${ROOT_DIR}"

if [[ -z "${VERSION}" ]]; then
  VERSION="$(awk -F'"' '/MARKETING_VERSION:/ { print $2; exit }' project.yml || true)"
  VERSION="${VERSION:-1.0.0}"
fi

# Voraussetzungen prüfen
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Fehler: 'xcodegen' wurde nicht gefunden. Installiere es via: brew install xcodegen" >&2
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
  echo "Fehler: 'xcodebuild' benötigt eine installierte Xcode-App (xcode-select -s /Applications/Xcode.app)." >&2
  exit 1
fi

echo "==> 1/5: Xcode-Projekt generieren (xcodegen generate)"
xcodegen generate

echo "==> 2/5: Release-Build erstellen (${APP_NAME} v${VERSION}, Apple Silicon, Ad-hoc Signing)"
rm -rf "${DERIVED_DATA_DIR}"
mkdir -p "${BUILD_DIR}"

xcodebuild \
  -project "${PROJECT_FILE}" \
  -scheme "${SCHEME_NAME}" \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath "${DERIVED_DATA_DIR}" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="${VERSION}" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=YES \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  clean build

APP_PATH="${DERIVED_DATA_DIR}/Build/Products/Release/${APP_NAME}.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "Fehler: Gebaute App nicht gefunden unter ${APP_PATH}" >&2
  exit 1
fi

file "${APP_PATH}/Contents/MacOS/${APP_NAME}"

# Ad-hoc Signatur sauber über das gesamte App-Bundle sicherstellen
codesign --force --deep --sign - "${APP_PATH}"

ZIP_PATH="${BUILD_DIR}/${APP_NAME}-v${VERSION}.zip"
DMG_PATH="${BUILD_DIR}/${APP_NAME}-v${VERSION}.dmg"
rm -f "${ZIP_PATH}" "${DMG_PATH}"

echo "==> 3/5: App als ZIP verpacken (für In-App-Updates) -> ${ZIP_PATH}"
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_PATH}"

echo "==> 4/5: macOS DMG-Installer erstellen (Drag-to-Applications) -> ${DMG_PATH}"
DMG_STAGE="${BUILD_DIR}/dmg-stage"
RW_DMG="${BUILD_DIR}/${APP_NAME}-rw.dmg"
rm -rf "${DMG_STAGE}" "${RW_DMG}"
mkdir -p "${DMG_STAGE}/.background"

cp -R "${APP_PATH}" "${DMG_STAGE}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGE}/Applications"

if [[ -f "${SCRIPT_DIR}/dmg-background.png" ]]; then
  cp "${SCRIPT_DIR}/dmg-background.png" "${DMG_STAGE}/.background/background.png"
fi

if [[ -f "${APP_PATH}/Contents/Resources/AppIcon.icns" ]]; then
  cp "${APP_PATH}/Contents/Resources/AppIcon.icns" "${DMG_STAGE}/.VolumeIcon.icns"
fi

STAGE_KB="$(du -sk "${DMG_STAGE}" | awk '{ print $1 }')"
DMG_SIZE_MB=$(( (STAGE_KB / 1024) + 48 ))
if [[ "${DMG_SIZE_MB}" -lt 80 ]]; then
  DMG_SIZE_MB=80
fi

hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${DMG_STAGE}" \
  -ov \
  -format UDRW \
  -fs HFS+ \
  -size "${DMG_SIZE_MB}m" \
  "${RW_DMG}"

ATTACH_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "${RW_DMG}")"
DEVICE_NODE="$(echo "${ATTACH_OUTPUT}" | awk '/Apple_HFS/ { print $1; exit }')"
MOUNT_POINT="$(echo "${ATTACH_OUTPUT}" | awk -F'\t' '/\/Volumes\// { print $NF; exit }')"

if [[ -n "${MOUNT_POINT}" && -d "${MOUNT_POINT}" ]]; then
  VOLUME_NAME="$(basename "${MOUNT_POINT}")"

  # Hintergrundordner im Finder sauber verstecken
  chflags hidden "${MOUNT_POINT}/.background" 2>/dev/null || true

  # Custom Volume Icon aktivieren falls SetFile vorhanden
  if [[ -f "${MOUNT_POINT}/.VolumeIcon.icns" ]] && command -v SetFile >/dev/null 2>&1; then
    SetFile -c icnC "${MOUNT_POINT}/.VolumeIcon.icns" || true
    SetFile -a C "${MOUNT_POINT}" || true
  fi

  # Finder-Fensterlayout (Drag-to-Applications) konfigurieren; fehlertolerant & mit Timeout auf Headless-Systemen
  if perl -e 'alarm 45; exec @ARGV' -- osascript <<EOF
tell application "Finder"
  tell disk "${VOLUME_NAME}"
    open
    delay 1
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 860, 548}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 116
    set text size of viewOptions to 13
    try
      set background picture of viewOptions to file ".background:background.png"
    end try
    set position of item "${APP_NAME}.app" to {185, 195}
    set position of item "Applications" to {475, 195}
    update without registering applications
    delay 2
    close
  end tell
end tell
EOF
  then
    echo "Finder-Layout für DMG erfolgreich geschrieben."
  else
    echo "Hinweis: Finder-Layout übersprungen (Headless-Umgebung oder fehlende Automation-Rechte)."
  fi

  # Automatisches Öffnen des Finder-Popups beim Doppelklick auf das DMG aktivieren
  bless --folder "${MOUNT_POINT}" --openfolder "${MOUNT_POINT}" || true
  sync
  sleep 1
  if [[ -f "${MOUNT_POINT}/.DS_Store" ]]; then
    echo "DMG .DS_Store vorhanden ($(stat -f%z "${MOUNT_POINT}/.DS_Store") Bytes)."
  fi
  hdiutil detach "${DEVICE_NODE:-${MOUNT_POINT}}" -quiet || hdiutil detach "${MOUNT_POINT}" -force || true
fi

hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -ov -o "${DMG_PATH}"
rm -rf "${DMG_STAGE}" "${RW_DMG}"

echo "Fertig erstellt:"
echo "  - ${DMG_PATH}"
echo "  - ${ZIP_PATH}"

# Optionales GitHub Release
SHOULD_PUBLISH="no"
if [[ "${PUBLISH_MODE}" == "yes" ]]; then
  SHOULD_PUBLISH="yes"
elif [[ "${PUBLISH_MODE}" == "ask" && -t 0 ]]; then
  read -r -p "==> 5/5: Als GitHub Release «v${VERSION}» hochladen? [j/N] " REPLY
  if [[ "${REPLY}" =~ ^[JjYy]$ ]]; then
    SHOULD_PUBLISH="yes"
  fi
fi

if [[ "${SHOULD_PUBLISH}" == "yes" ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "Fehler: GitHub CLI 'gh' wurde nicht gefunden. Installiere es via: brew install gh" >&2
    exit 1
  fi
  echo "==> 5/5: GitHub Release erstellen (v${VERSION})"
  gh release create "v${VERSION}" "${DMG_PATH}" "${ZIP_PATH}" \
    --title "${APP_NAME} v${VERSION}" \
    --generate-notes
  echo "GitHub Release v${VERSION} erfolgreich veröffentlicht."
else
  echo "==> 5/5: GitHub Release übersprungen. Zum späteren Hochladen:"
  echo "    gh release create \"v${VERSION}\" \"build/${APP_NAME}-v${VERSION}.dmg\" \"build/${APP_NAME}-v${VERSION}.zip\" --title \"${APP_NAME} v${VERSION}\" --generate-notes"
fi
