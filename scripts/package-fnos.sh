#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APPNAME="yeomai-sync"
VERSION="$(awk '/^version:/{print $2; exit}' "$ROOT/app/pubspec.yaml" | cut -d+ -f1)"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/yeomai-sync-fnos.XXXXXX")"
PACKAGE_ROOT="$STAGE/$APPNAME"
OUTPUT_DIR="$ROOT/artifacts"
FNPACK_BIN="${FNPACK_BIN:-$(command -v fnpack || true)}"

cleanup() {
  rm -rf -- "$STAGE"
}
trap cleanup EXIT

if [ -z "$FNPACK_BIN" ]; then
  echo "fnpack not found; set FNPACK_BIN to the official 1.3.4 binary." >&2
  exit 1
fi

mkdir -p "$PACKAGE_ROOT" "$OUTPUT_DIR"
cp -R "$ROOT/fnos/." "$PACKAGE_ROOT/"

(
  cd "$ROOT/app"
  flutter pub get
  flutter build web \
    --release \
    --pwa-strategy=none \
    --base-href "/app/$APPNAME/"
)

(
  cd "$ROOT/server"
  rm -rf -- dist
  npm ci
  npm run build
)

mkdir -p \
  "$PACKAGE_ROOT/app/server/dist" \
  "$PACKAGE_ROOT/app/server/ui" \
  "$PACKAGE_ROOT/app/ui/images"
cp -R "$ROOT/server/dist/." "$PACKAGE_ROOT/app/server/dist/"
cp "$ROOT/server/package.json" "$ROOT/server/package-lock.json" \
  "$PACKAGE_ROOT/app/server/"
cp -R "$ROOT/app/build/web/." "$PACKAGE_ROOT/app/server/ui/"
find "$PACKAGE_ROOT/app/server/dist" -name '*.map' -delete
find "$PACKAGE_ROOT" \( -name .DS_Store -o -name .last_build_id \) -delete

(
  cd "$PACKAGE_ROOT/app/server"
  npm ci --omit=dev --ignore-scripts --os=linux --cpu=x64
)

sips -z 64 64 "$ROOT/app/assets/app_icon.png" --out "$PACKAGE_ROOT/ICON.PNG" >/dev/null
sips -z 256 256 "$ROOT/app/assets/app_icon.png" --out "$PACKAGE_ROOT/ICON_256.PNG" >/dev/null
cp "$PACKAGE_ROOT/ICON.PNG" "$PACKAGE_ROOT/app/ui/images/icon_64.png"
cp "$PACKAGE_ROOT/ICON_256.PNG" "$PACKAGE_ROOT/app/ui/images/icon_256.png"

find "$PACKAGE_ROOT" -type f \( -name '*.node' -o -name '*.so' -o -name '*.dylib' \) \
  -print -quit | grep -q . && {
  echo "Native binaries are incompatible with platform=all." >&2
  exit 1
}
if find "$PACKAGE_ROOT/app/server" -type f -exec file {} + |
  grep -E -q 'Mach-O|ELF'; then
  echo "Architecture-specific binary detected in server runtime." >&2
  exit 1
fi

node -e '
  const fs = require("node:fs");
  for (const file of process.argv.slice(1)) JSON.parse(fs.readFileSync(file, "utf8"));
' "$PACKAGE_ROOT/app/ui/config" \
  "$PACKAGE_ROOT/config/privilege" \
  "$PACKAGE_ROOT/config/resource" \
  "$PACKAGE_ROOT/wizard/install" \
  "$PACKAGE_ROOT/wizard/uninstall"

chmod 755 "$PACKAGE_ROOT"/cmd/*
grep -Fq "<base href=\"/app/$APPNAME/\">" "$PACKAGE_ROOT/app/server/ui/index.html"

(
  cd "$STAGE"
  if [ -n "${FNPACK_KEY:-}" ] || [ -n "${FNPACK_CERT:-}" ]; then
    if [ -z "${FNPACK_KEY:-}" ] || [ -z "${FNPACK_CERT:-}" ]; then
      echo "Set both FNPACK_KEY and FNPACK_CERT." >&2
      exit 1
    fi
    "$FNPACK_BIN" build \
      --directory "$PACKAGE_ROOT" \
      --key "$FNPACK_KEY" \
      --cert "$FNPACK_CERT"
  else
    "$FNPACK_BIN" build --directory "$PACKAGE_ROOT"
  fi
)

OUTPUT="$OUTPUT_DIR/${APPNAME}-${VERSION}-fnos-all.fpk"
mv "$STAGE/$APPNAME.fpk" "$OUTPUT"
echo "$OUTPUT"
