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
verpackt es als build/${APP_NAME}-v<VERSION>.zip und lädt es optional als GitHub Release hoch.

Optionen:
  VERSION       Versionsnummer ohne führendes 'v' (Standard: MARKETING_VERSION aus project.yml)
  --publish     Direkt als GitHub Release über 'gh release create' hochladen
  --no-publish  Kein GitHub Release erstellen (nur lokales ZIP erzeugen)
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

echo "==> 1/4: Xcode-Projekt generieren (xcodegen generate)"
xcodegen generate

echo "==> 2/4: Release-Build erstellen (${APP_NAME} v${VERSION}, Apple Silicon, Ad-hoc Signing)"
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
rm -f "${ZIP_PATH}"

echo "==> 3/4: App verpacken -> ${ZIP_PATH}"
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_PATH}"

echo "Fertig erstellt: ${ZIP_PATH}"

# Optionales GitHub Release
SHOULD_PUBLISH="no"
if [[ "${PUBLISH_MODE}" == "yes" ]]; then
  SHOULD_PUBLISH="yes"
elif [[ "${PUBLISH_MODE}" == "ask" && -t 0 ]]; then
  read -r -p "==> 4/4: Als GitHub Release «v${VERSION}» hochladen? [j/N] " REPLY
  if [[ "${REPLY}" =~ ^[JjYy]$ ]]; then
    SHOULD_PUBLISH="yes"
  fi
fi

if [[ "${SHOULD_PUBLISH}" == "yes" ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "Fehler: GitHub CLI 'gh' wurde nicht gefunden. Installiere es via: brew install gh" >&2
    exit 1
  fi
  echo "==> 4/4: GitHub Release erstellen (v${VERSION})"
  gh release create "v${VERSION}" "${ZIP_PATH}" \
    --title "${APP_NAME} v${VERSION}" \
    --generate-notes
  echo "GitHub Release v${VERSION} erfolgreich veröffentlicht."
else
  echo "==> 4/4: GitHub Release übersprungen. Zum späteren Hochladen:"
  echo "    gh release create \"v${VERSION}\" \"build/${APP_NAME}-v${VERSION}.zip\" --title \"${APP_NAME} v${VERSION}\" --generate-notes"
fi
