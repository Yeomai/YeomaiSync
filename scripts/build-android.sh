#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/app"
flutter pub get
bash "$ROOT/scripts/patch-android-ci-deps.sh"
flutter analyze
flutter test
flutter build apk --release --split-per-abi
mkdir -p "$ROOT/artifacts"
app_version="$(
  awk '$1 == "version:" { split($2, parts, "+"); print parts[1]; exit }' \
    pubspec.yaml
)"
for abi in armeabi-v7a arm64-v8a x86_64; do
  cp "build/app/outputs/flutter-apk/app-${abi}-release.apk" \
    "$ROOT/artifacts/YeomaiSync-${app_version}-android-${abi}.apk"
done
du -h "$ROOT"/artifacts/YeomaiSync-"${app_version}"-android-*.apk

