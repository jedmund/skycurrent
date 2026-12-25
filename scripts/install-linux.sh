#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN_SRC="${1:-}"

if [ -z "$BIN_SRC" ]; then
  for candidate in \
    "$ROOT_DIR/build/bin/SkyCurrent-linux" \
    "$ROOT_DIR/build/bin/SkyCurrent-linux-amd64" \
    "$ROOT_DIR/build/bin/SkyCurrent-linux-arm64" \
    "$ROOT_DIR/build/bin/SkyCurrent"
  do
    if [ -x "$candidate" ] && [ ! -d "$candidate" ]; then
      BIN_SRC="$candidate"
      break
    fi
  done
fi

if [ -z "$BIN_SRC" ] || [ ! -f "$BIN_SRC" ]; then
  echo "No Linux binary found. Build first with ./scripts/build-linux.sh" >&2
  exit 1
fi

BIN_DIR="${XDG_BIN_HOME:-$HOME/.local/bin}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
APP_DIR="$DATA_DIR/applications"
ICON_DIR="$DATA_DIR/icons/hicolor/512x512/apps"

mkdir -p "$BIN_DIR" "$APP_DIR" "$ICON_DIR"
install -m 755 "$BIN_SRC" "$BIN_DIR/skycurrent"
install -m 644 "$ROOT_DIR/wails/build/appicon.png" "$ICON_DIR/skycurrent.png"

sed "s|^Exec=.*|Exec=$BIN_DIR/skycurrent|" "$ROOT_DIR/wails/build/linux/skycurrent.desktop" > "$APP_DIR/skycurrent.desktop"
chmod 644 "$APP_DIR/skycurrent.desktop"

command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$APP_DIR" 2>/dev/null || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -f -t "$DATA_DIR/icons/hicolor" 2>/dev/null || true

echo "Installed SkyCurrent to $BIN_DIR/skycurrent"
echo "Desktop entry installed to $APP_DIR/skycurrent.desktop"
