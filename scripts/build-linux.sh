#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WAILS_DIR="$ROOT_DIR/wails"
BUMP_ARGS=()
USE_DOCKER=0
LINUX_ARCH="amd64"

if [ "$(uname -s)" != "Linux" ]; then
  USE_DOCKER=1
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-bump)
      BUMP_ARGS+=(--no-bump)
      shift
      ;;
    --docker)
      USE_DOCKER=1
      shift
      ;;
    --arch)
      LINUX_ARCH="${2:?--arch requires amd64 or arm64}"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

read -r APP_VERSION APP_BUILD < <("$ROOT_DIR/scripts/bump-build.sh" ${BUMP_ARGS[@]+"${BUMP_ARGS[@]}"})

if [ "$USE_DOCKER" = "1" ]; then
  echo "Building SkyCurrent $APP_VERSION ($APP_BUILD) for Linux ($LINUX_ARCH) via Docker..."
  export PATH="$PATH:$(go env GOPATH)/bin"
  (cd "$WAILS_DIR" && wails generate module)
  (cd "$WAILS_DIR/frontend" && npm run build)

  IMAGE_TAG="skycurrent-linux-builder:${LINUX_ARCH}"
  docker build --platform "linux/${LINUX_ARCH}" -t "$IMAGE_TAG" -f "$WAILS_DIR/build/linux/Dockerfile" "$WAILS_DIR/build/linux"
  mkdir -p "$ROOT_DIR/build/bin"
  docker run --rm --platform "linux/${LINUX_ARCH}" \
    -v "$WAILS_DIR:/src" \
    -w /src \
    "$IMAGE_TAG" \
    /bin/bash -lc "go vet -tags webkit2_41 ./... && wails build -s -skipbindings -tags webkit2_41 -o SkyCurrent-linux-${LINUX_ARCH} -ldflags \"-X main.appVersion=${APP_VERSION} -X main.appBuild=${APP_BUILD}\""
  cp "$WAILS_DIR/build/bin/SkyCurrent-linux-${LINUX_ARCH}" "$ROOT_DIR/build/bin/"
  echo "Built Linux binary v${APP_VERSION} (${APP_BUILD}) at: $ROOT_DIR/build/bin/SkyCurrent-linux-${LINUX_ARCH}"
  ls -lh "$ROOT_DIR/build/bin/SkyCurrent-linux-${LINUX_ARCH}"
  exit 0
fi

export PATH="$PATH:$(go env GOPATH)/bin"
echo "Building SkyCurrent $APP_VERSION ($APP_BUILD) for Linux natively..."
cd "$WAILS_DIR"

WAILS_TAGS=()
if pkg-config --exists webkit2gtk-4.1 2>/dev/null; then
  WAILS_TAGS=(-tags webkit2_41)
fi

wails build "${WAILS_TAGS[@]}" -o SkyCurrent-linux -ldflags "-X main.appVersion=${APP_VERSION} -X main.appBuild=${APP_BUILD}"
mkdir -p "$ROOT_DIR/build/bin"
cp "$WAILS_DIR/build/bin/SkyCurrent-linux" "$ROOT_DIR/build/bin/"
echo "Built Linux binary v${APP_VERSION} (${APP_BUILD}) at: $ROOT_DIR/build/bin/SkyCurrent-linux"
ls -lh "$ROOT_DIR/build/bin/SkyCurrent-linux"
