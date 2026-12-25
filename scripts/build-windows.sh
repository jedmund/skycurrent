#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WAILS_DIR="$ROOT_DIR/wails"
export PATH="$PATH:$(go env GOPATH)/bin"

BUMP_ARGS=()
for arg in "$@"; do
  if [ "$arg" = "--no-bump" ]; then
    BUMP_ARGS+=(--no-bump)
  fi
done

read -r APP_VERSION APP_BUILD < <("$ROOT_DIR/scripts/bump-build.sh" ${BUMP_ARGS[@]+"${BUMP_ARGS[@]}"})

echo "Building SkyCurrent $APP_VERSION ($APP_BUILD) for Windows (amd64)..."
cd "$WAILS_DIR"
wails build -platform windows/amd64 -ldflags "-X main.appVersion=${APP_VERSION} -X main.appBuild=${APP_BUILD}"
mkdir -p "$ROOT_DIR/build/bin"
cp "$WAILS_DIR/build/bin/SkyCurrent.exe" "$ROOT_DIR/build/bin/"
echo "Built Windows binary v${APP_VERSION} (${APP_BUILD}) at: $ROOT_DIR/build/bin/SkyCurrent.exe"
ls -lh "$ROOT_DIR/build/bin/SkyCurrent.exe"
