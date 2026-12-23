#!/usr/bin/env bash
set -euo pipefail

REPO="laurinscheuber/MemoryBox"
INSTALL_DIR="/Applications"
APP_NAME="MemoryBox.app"
TMP_DIR="$(mktemp -d /tmp/memorybox-update.XXXXXX)"

cleanup() {
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

if ! command -v gh >/dev/null 2>&1; then
  echo "Fehler: GitHub CLI 'gh' nicht gefunden. Installiere sie via: brew install gh" >&2
  exit 1
fi

echo "==> Lade das neuste Release von ${REPO} herunter…"
gh release download --repo "${REPO}" --pattern "MemoryBox-v*.zip" --dir "${TMP_DIR}" --clobber

ZIP_FILE="$(find "${TMP_DIR}" -maxdepth 1 -name 'MemoryBox-v*.zip' | head -n 1)"
if [[ -z "${ZIP_FILE}" ]]; then
  echo "Fehler: Kein MemoryBox-v*.zip Asset im neusten Release gefunden." >&2
  exit 1
fi

echo "==> Entpacke $(basename "${ZIP_FILE}")…"
ditto -x -k "${ZIP_FILE}" "${TMP_DIR}"

if [[ ! -d "${TMP_DIR}/${APP_NAME}" ]]; then
  echo "Fehler: ${APP_NAME} wurde im Archiv nicht gefunden." >&2
  exit 1
fi

# Laufende Instanz sauber beenden
osascript -e 'tell application "MemoryBox" to quit' >/dev/null 2>&1 || true
sleep 1

echo "==> Installiere nach ${INSTALL_DIR}/${APP_NAME}…"
rm -rf "${INSTALL_DIR}/${APP_NAME}"
mv "${TMP_DIR}/${APP_NAME}" "${INSTALL_DIR}/${APP_NAME}"

echo "==> Entferne Gatekeeper-Quarantäne (Ad-hoc Signing)…"
xattr -dr com.apple.quarantine "${INSTALL_DIR}/${APP_NAME}" 2>/dev/null || true

echo "==> Starte MemoryBox…"
open "${INSTALL_DIR}/${APP_NAME}"
echo "Fertig! MemoryBox wurde erfolgreich aktualisiert."
