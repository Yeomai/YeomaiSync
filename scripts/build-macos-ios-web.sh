#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/app"
ARTIFACTS="$ROOT/artifacts"
mkdir -p "$ARTIFACTS"

cd "$APP"
flutter pub get
flutter analyze
flutter test
flutter build web --release --pwa-strategy=none
flutter build macos --release
flutter build ios --release --no-codesign

ditto -c -k --sequesterRsrc --keepParent \
  "$APP/build/macos/Build/Products/Release/yeomai_sync.app" \
  "$ARTIFACTS/YeomaiSync-macos.zip"

ios_temp="$(mktemp -d "${TMPDIR:-/tmp}/yeomai-ios.XXXXXX")"
trap 'rm -rf "$ios_temp"' EXIT
mkdir -p "$ios_temp/Payload"
ditto "$APP/build/ios/iphoneos/Runner.app" "$ios_temp/Payload/Runner.app"
ditto -c -k --sequesterRsrc --keepParent \
  "$ios_temp/Payload" \
  "$ARTIFACTS/YeomaiSync-unsigned.ipa"

echo "Artifacts:"
du -sh "$APP/build/web" "$ARTIFACTS/YeomaiSync-macos.zip" "$ARTIFACTS/YeomaiSync-unsigned.ipa"

