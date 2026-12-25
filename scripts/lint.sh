#!/usr/bin/env bash
# Unified lint script for SkyCurrent (SwiftLint, gofmt, go vet, TypeScript).
#
# Usage:
#   ./scripts/lint.sh                    run all applicable lint checks
#   ./scripts/lint.sh --swift-only       run SwiftLint only
#   ./scripts/lint.sh --fix              apply safe SwiftLint + gofmt fixes, then check
#   ./scripts/lint.sh --update-baseline  rewrite .swiftlint-baseline.json after fixing violations
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BASELINE=".swiftlint-baseline.json"
MODE="${1:-all}"

run_swiftlint() {
  if ! command -v swiftlint >/dev/null 2>&1; then
    echo "swiftlint not found on PATH (install via Homebrew: brew install swiftlint)" >&2
    return 1
  fi
  case "$MODE" in
    --fix)
      swiftlint --fix --quiet
      swiftlint lint --quiet --strict --baseline "$BASELINE"
      ;;
    --update-baseline)
      swiftlint lint --quiet --write-baseline "$BASELINE" >/dev/null || true
      echo "lint: wrote $BASELINE"
      ;;
    *)
      swiftlint lint --quiet --strict --baseline "$BASELINE"
      ;;
  esac
}

run_go_checks() {
  if [ "$MODE" = "--fix" ]; then
    gofmt -w wails/*.go
  fi
  local unformatted
  unformatted="$(gofmt -l wails/*.go)"
  if [ -n "$unformatted" ]; then
    echo "Unformatted Go files (run gofmt -w):" >&2
    echo "$unformatted" >&2
    return 1
  fi
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go vet -C wails ./...
}

run_frontend_checks() {
  if [ ! -d wails/frontend/node_modules ]; then
    echo "lint: skipping frontend checks (wails/frontend/node_modules not installed)"
    return 0
  fi
  (cd wails/frontend && npx tsc --noEmit && npm test)
}

case "$MODE" in
  --update-baseline)
    run_swiftlint
    ;;
  --swift-only)
    run_swiftlint
    ;;
  --fix|all|"")
    if [ "$(uname -s)" = "Darwin" ] || command -v swiftlint >/dev/null 2>&1; then
      run_swiftlint
    fi
    run_go_checks
    run_frontend_checks
    echo "lint: all checks passed"
    ;;
  *)
    echo "usage: $0 [--fix | --swift-only | --update-baseline]" >&2
    exit 2
    ;;
esac
