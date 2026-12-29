#!/bin/sh
# Собирает готовые версии. Запуск из корня проекта:
#   sh Scripts/release.sh            — приёмник для Mac в dist/Mac Remote.app
#   sh Scripts/release.sh iphone     — ещё и установка пульта на подключённый iPhone
# Установка на iPhone просит Xcode создать профиль разработки в вашей учётной записи Apple.
set -e
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null
xcodebuild -quiet -project MacRemote.xcodeproj -scheme Receiver -configuration Release \
  -destination 'platform=macOS' -derivedDataPath .build/Release build
rm -rf "dist/Mac Remote.app"
mkdir -p dist
ditto ".build/Release/Build/Products/Release/Mac Remote.app" "dist/Mac Remote.app"
codesign --verify --deep --strict "dist/Mac Remote.app"
echo "Mac: dist/Mac Remote.app"

if [ "$1" = "iphone" ]; then
  DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /available/ {for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i}' | head -1)
  [ -n "$DEVICE" ] || { echo "iPhone не найден: подключите его кабелем и разблокируйте"; exit 1; }
  xcodebuild -quiet -project MacRemote.xcodeproj -scheme Remote -configuration Release \
    -destination "id=$DEVICE" -derivedDataPath .build/Device -allowProvisioningUpdates build
  xcrun devicectl device install app --device "$DEVICE" .build/Device/Build/Products/Release-iphoneos/Remote.app
  echo "iPhone: Mac Remote установлен"
fi
