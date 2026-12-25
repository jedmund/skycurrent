#!/bin/sh
# Publish a GitHub release for a tag that GitLab has already mirrored.
# Usage: publish-github-release.sh <tag> <dist-dir>
# <dist-dir> holds the built files, SHA256SUMS.txt, and RELEASE_NOTES.md.
# Needs gh, authenticated through GH_TOKEN or `gh auth login`.
set -eu

TAG="${1:?usage: publish-github-release.sh <tag> <dist-dir>}"
DIST="${2:?usage: publish-github-release.sh <tag> <dist-dir>}"
REPO="${GITHUB_REPO:-jedmund/skycurrent}"

set -- \
  "$DIST/SkyCurrent-macos-arm64.zip" \
  "$DIST/SkyCurrent-windows-amd64.exe" \
  "$DIST/SkyCurrent-linux-amd64.tar.gz" \
  "$DIST/SHA256SUMS.txt"

NOTES="$DIST/RELEASE_NOTES.md"
[ -s "$NOTES" ] || { echo "Missing $NOTES. Create it with release-notes.sh." >&2; exit 1; }

(cd "$DIST" && sha256sum -c SHA256SUMS.txt)

gh repo view "$REPO" --json name >/dev/null

# Mirroring is asynchronous. Without the real tag, GitHub would create its own.
tries=0
until gh api "repos/$REPO/git/ref/tags/$TAG" >/dev/null 2>&1; do
  tries=$((tries + 1))
  if [ "$tries" -ge 60 ]; then
    echo "Tag $TAG has not reached $REPO after 10 minutes. Check the GitLab push mirror." >&2
    exit 1
  fi
  echo "Waiting for $TAG to be mirrored to $REPO..."
  sleep 10
done

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  gh release upload "$TAG" "$@" --repo "$REPO" --clobber
  gh release edit "$TAG" --repo "$REPO" --notes-file "$NOTES"
else
  gh release create "$TAG" "$@" --repo "$REPO" --verify-tag \
    --title "SkyCurrent $TAG" \
    --notes-file "$NOTES"
fi
