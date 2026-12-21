#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

BUMP_ARGS=()
for arg in "$@"; do
  if [ "$arg" = "--no-bump" ]; then
    BUMP_ARGS+=(--no-bump)
  fi
done

# Bump once so macOS and Windows share the same build number
read -r APP_VERSION APP_BUILD < <("$ROOT_DIR/scripts/bump-build.sh" ${BUMP_ARGS[@]+"${BUMP_ARGS[@]}"})
echo "Building SkyCurrent v${APP_VERSION} (build ${APP_BUILD}) for macOS and Windows..."

"$ROOT_DIR/scripts/build-macos.sh" --no-bump
"$ROOT_DIR/scripts/build-windows.sh" --no-bump
