#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/app"
dart run flutter_launcher_icons
cp windows/runner/resources/app_icon.ico assets/tray_icon.ico
cp macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_32.png assets/tray_icon.png
cp macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png assets/app_icon_ui.png
echo "Application and tray icons regenerated from app/assets/app_icon.png."

