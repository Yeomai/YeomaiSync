$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$App = Join-Path $Root "app"

Set-Location $App
flutter pub get
flutter analyze
flutter test
flutter build windows --release

$Artifacts = Join-Path $Root "artifacts"
New-Item -ItemType Directory -Force -Path $Artifacts | Out-Null
$Release = Join-Path $App "build\windows\x64\runner\Release"
Compress-Archive -Path (Join-Path $Release "*") `
  -DestinationPath (Join-Path $Artifacts "YeomaiSync-windows.zip") -Force

Write-Host "Build the installer with app/windows/installer.iss after installing Inno Setup."

