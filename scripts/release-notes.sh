#!/bin/sh
# Print release notes for a tag, with a changelog built from Conventional Commits.
# Usage: release-notes.sh <tag> [ref]
# Pass a ref such as HEAD to preview a tag that does not exist yet.
# Lists feat, fix, perf, and style commits since the previous version tag.
set -eu

TAG="${1:?usage: release-notes.sh <tag> [ref]}"
REF="${2:-$TAG}"
REPO_URL="https://github.com/${GITHUB_REPO:-jedmund/skycurrent}"

git rev-parse --verify --quiet "$REF^{commit}" >/dev/null || {
  echo "Unknown ref: $REF" >&2
  exit 1
}

echo "SkyCurrent $TAG for macOS (Apple Silicon), Windows (x64), and Linux (GNOME & KDE Plasma, x64)."

PREVIOUS="$(git describe --tags --abbrev=0 --match 'v*' "$REF^" 2>/dev/null || true)"
[ -n "$PREVIOUS" ] || exit 0

git log --reverse --no-merges --format='%s' "$PREVIOUS..$REF" | awk '
  BEGIN {
    platform["macos"] = "macOS"
    platform["windows"] = "Windows"
    platform["linux"] = "Linux"
    platform["frontend"] = platform["go"] = platform["wails"] = "Windows and Linux"
    skip["ci"] = skip["scripts"] = skip["release"] = skip["build"] = skip["deps"] = 1
  }
  /^(feat|fix|perf|style)(\([^)]*\))?!?: / {
    colon = index($0, ": ")
    type = substr($0, 1, colon - 1)
    text = substr($0, colon + 2)
    sub(/!$/, "", type)
    scope = ""
    if (paren = index(type, "(")) {
      scope = tolower(substr(type, paren + 1, length(type) - paren - 1))
      type = substr(type, 1, paren - 1)
    }
    if (scope in skip) next
    line = "- " (scope in platform ? "**" platform[scope] ":** " : "") toupper(substr(text, 1, 1)) substr(text, 2) "\n"
    if (type == "feat") added = added line
    else if (type == "fix") fixed = fixed line
    else changed = changed line
  }
  END {
    if (added) printf "\n### New\n\n%s", added
    if (changed) printf "\n### Changed\n\n%s", changed
    if (fixed) printf "\n### Fixed\n\n%s", fixed
  }'

printf '\n[All changes since %s](%s/compare/%s...%s)\n' "$PREVIOUS" "$REPO_URL" "$PREVIOUS" "$TAG"
