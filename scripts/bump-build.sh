#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/version.json"
WAILS_JSON="$ROOT_DIR/wails/wails.json"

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

if command -v node >/dev/null 2>&1; then
  node -e '
const fs = require("fs");
const versionPath = process.argv[1];
const wailsPath = process.argv[2];
const bump = process.argv[3] === "1";
const newVersion = process.argv[4];

const data = JSON.parse(fs.readFileSync(versionPath, "utf8"));
if (newVersion) data.version = newVersion;
if (bump) data.build = (Number(data.build) || 0) + 1;
fs.writeFileSync(versionPath, JSON.stringify(data, null, 2) + "\n");

const wails = JSON.parse(fs.readFileSync(wailsPath, "utf8"));
wails.info = wails.info || {};
wails.info.companyName = wails.info.companyName || "Justin Edmund";
wails.info.productName = wails.info.productName || "SkyCurrent";
wails.info.productVersion = `${data.version}.${data.build}`;
wails.info.copyright = wails.info.copyright || "Copyright © 2026 Justin Edmund";
wails.info.comments = wails.info.comments || "Granblue Fantasy Akamai edge node finder";
fs.writeFileSync(wailsPath, JSON.stringify(wails, null, 2) + "\n");

process.stdout.write(`${data.version} ${data.build}\n`);
' "$VERSION_FILE" "$WAILS_JSON" "$BUMP" "$NEW_VERSION"
else
  python3 - "$VERSION_FILE" "$WAILS_JSON" "$BUMP" "$NEW_VERSION" <<'PY'
import json, sys
version_path, wails_path, bump_flag, new_version = sys.argv[1:5]
with open(version_path, "r", encoding="utf-8") as f:
    data = json.load(f)
if new_version:
    data["version"] = new_version
if bump_flag == "1":
    data["build"] = int(data.get("build", 0)) + 1
with open(version_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")

with open(wails_path, "r", encoding="utf-8") as f:
    wails = json.load(f)
info = wails.setdefault("info", {})
info.setdefault("companyName", "Justin Edmund")
info.setdefault("productName", "SkyCurrent")
info["productVersion"] = f'{data["version"]}.{data["build"]}'
info.setdefault("copyright", "Copyright © 2026 Justin Edmund")
info.setdefault("comments", "Granblue Fantasy Akamai edge node finder")
with open(wails_path, "w", encoding="utf-8") as f:
    json.dump(wails, f, indent=2)
    f.write("\n")

print(f'{data["version"]} {data["build"]}')
PY
fi
