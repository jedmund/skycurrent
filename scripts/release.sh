#!/usr/bin/env bash
# Cut a release from main. CI builds and publishes it once the tag is pushed.
#
# Usage:
#   ./scripts/release.sh                  next patch: fixes, polish, small changes
#   ./scripts/release.sh minor            users can do something new
#   ./scripts/release.sh major            redesign or breaking change
#   ./scripts/release.sh 1.4.2            exact version
#   ./scripts/release.sh [version] --yes  skip the confirmation prompt
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BUMP="patch"
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=1 ;;
    patch|minor|major) BUMP="$arg" ;;
    *)
      BUMP="${arg#v}"
      if ! [[ "$BUMP" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "usage: $0 [patch | minor | major | X.Y.Z] [--yes]" >&2
        exit 2
      fi
      ;;
  esac
done

if [ -n "$(git status --porcelain)" ]; then
  echo "Working tree has uncommitted changes. Commit or stash them before cutting a release." >&2
  exit 1
fi
if [ "$(git branch --show-current)" != "main" ]; then
  echo "Releases are cut from main." >&2
  exit 1
fi
git fetch --quiet --tags origin main
if [ "$(git rev-parse HEAD)" != "$(git rev-parse FETCH_HEAD)" ]; then
  echo "main is not in sync with origin. Pull or push first." >&2
  exit 1
fi

# Count from the last released tag, not version.json
LAST_TAG="$(git tag --list 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)"
IFS=. read -r MAJOR MINOR PATCH <<<"${LAST_TAG#v}"
case "$BUMP" in
  patch) NEW_VERSION="${MAJOR:-0}.${MINOR:-0}.$((${PATCH:-0} + 1))" ;;
  minor) NEW_VERSION="${MAJOR:-0}.$((${MINOR:-0} + 1)).0" ;;
  major) NEW_VERSION="$((${MAJOR:-0} + 1)).0.0" ;;
  *) NEW_VERSION="$BUMP" ;;
esac

TAG="v${NEW_VERSION}"
if git rev-parse --verify --quiet "refs/tags/$TAG" >/dev/null; then
  echo "$TAG already exists." >&2
  exit 1
fi

echo "Releasing ${TAG} (last release: ${LAST_TAG:-none})"
echo
"$ROOT_DIR/scripts/release-notes.sh" "$TAG" HEAD
echo

if [ "$ASSUME_YES" != "1" ]; then
  REPLY=""
  read -r -p "Publish ${TAG}? [y/N] " REPLY || true
  if ! [[ "$REPLY" =~ ^[Yy]$ ]]; then
    echo "Cancelled. Nothing was changed."
    exit 1
  fi
fi

read -r APP_VERSION APP_BUILD < <("$ROOT_DIR/scripts/bump-build.sh" --set-version "$NEW_VERSION")

git add version.json wails/wails.json
git commit -m "Release ${TAG} (build ${APP_BUILD})"
git tag -a "$TAG" -m "SkyCurrent ${TAG} (build ${APP_BUILD})"
git push origin main "$TAG"

echo "Pushed ${TAG}. GitLab CI will build macOS, Windows, and Linux and publish the release:"
echo "  https://github.com/jedmund/skycurrent/releases"
