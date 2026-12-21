#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/version.json"
WAILS_JSON="$ROOT_DIR/wails.json"

BUMP=1
NEW_VERSION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-bump)
      BUMP=0
      shift
      ;;
    --set-version)
      NEW_VERSION="${2:?--set-version requires a value (e.g. 1.1.0)}"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

node -e '
const fs = require("fs");
const versionPath = process.argv[1];
const wailsPath = process.argv[2];
const bump = process.argv[3] === "1";
const newVersion = process.argv[4];

const data = JSON.parse(fs.readFileSync(versionPath, "utf8"));
if (newVersion) {
  data.version = newVersion;
}
if (bump) {
  data.build = (Number(data.build) || 0) + 1;
}
fs.writeFileSync(versionPath, JSON.stringify(data, null, 2) + "\n");

const wails = JSON.parse(fs.readFileSync(wailsPath, "utf8"));
wails.info = wails.info || {};
wails.info.companyName = wails.info.companyName || "Justin Edmund";
wails.info.productName = wails.info.productName || "SkyCurrent";
wails.info.productVersion = `${data.version}.${data.build}`;
wails.info.copyright = wails.info.copyright || "Copyright © 2026 Justin Edmund";
wails.info.comments = wails.info.comments || "Granblue Fantasy Akamai edge PoP finder";
fs.writeFileSync(wailsPath, JSON.stringify(wails, null, 2) + "\n");

process.stdout.write(`${data.version} ${data.build}\n`);
' "$VERSION_FILE" "$WAILS_JSON" "$BUMP" "$NEW_VERSION"
