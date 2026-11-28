#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/app"
flutter pub get
flutter analyze
flutter test
flutter build apk --release --split-per-abi
mkdir -p "$ROOT/artifacts"
cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk \
  "$ROOT/artifacts/YeomaiSync-android-arm64.apk"
du -h "$ROOT/artifacts/YeomaiSync-android-arm64.apk"

