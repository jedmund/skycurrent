#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [ -n "$(git status --porcelain)" ]; then
  echo "Working tree has uncommitted changes. Commit or stash them before cutting a release." >&2
  exit 1
fi

NEW_VERSION="${1:-}"
if [ -n "$NEW_VERSION" ]; then
  NEW_VERSION="${NEW_VERSION#v}"
  read -r APP_VERSION APP_BUILD < <("$ROOT_DIR/scripts/bump-build.sh" --set-version "$NEW_VERSION")
else
  read -r APP_VERSION APP_BUILD < <("$ROOT_DIR/scripts/bump-build.sh")
fi

TAG="v${APP_VERSION}"
if git rev-parse "$TAG" >/dev/null 2>&1; then
  TAG="v${APP_VERSION}-build.${APP_BUILD}"
fi

git add version.json wails/wails.json
git commit -m "Release ${TAG} (build ${APP_BUILD})"
git tag -a "$TAG" -m "SkyCurrent ${TAG} (build ${APP_BUILD})"

echo "Release notes:"
"$ROOT_DIR/scripts/release-notes.sh" "$TAG"
echo

git push origin main "$TAG"

echo "Pushed ${TAG}. GitLab CI will build macOS, Windows, and Linux and publish the release:"
echo "  https://github.com/jedmund/skycurrent/releases"
