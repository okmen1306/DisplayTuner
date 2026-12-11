#!/bin/zsh
# DisplayTuner'ı derleyip /Applications'a kurar ve yeniden başlatır.
# Kullanım: ./scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD_DIR="$PWD/build"
xcodebuild -project DisplayTuner.xcodeproj -scheme DisplayTuner -configuration Release \
  -derivedDataPath "$BUILD_DIR" build | grep -E 'error:|BUILD (SUCCEEDED|FAILED)'

pkill -f 'DisplayTuner.app/Contents/MacOS/DisplayTuner' || true
# D-173: Eski Finder eklentisi süreci de kapatılır; yoksa güncellemeden sonra iki kopya çalışıp menü iki kez çıkıyordu.
pkill -f 'DisplayTunerFinder.appex/Contents/MacOS/DisplayTunerFinder' || true
sleep 1
rsync -a --delete "$BUILD_DIR/Build/Products/Release/DisplayTuner.app/" /Applications/DisplayTuner.app/

# D-141: Yerel imza sertifikası varsa onunla imzala; böylece macOS izinleri güncellemelerde korunur.
IDENTITY="DisplayTuner Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  # D-165: Finder eklentisi kendi yetkileriyle (sandbox) imzalanmalı; --deep yetkileri silerdi.
  APPEX=/Applications/DisplayTuner.app/Contents/PlugIns/DisplayTunerFinder.appex
  [ -d "$APPEX" ] && codesign --force --sign "$IDENTITY" --entitlements Config/FinderExtension.entitlements "$APPEX"
  codesign --force --sign "$IDENTITY" /Applications/DisplayTuner.app && echo "İmzalandı: $IDENTITY"
else
  echo "Uyarı: '$IDENTITY' sertifikası yok; ad-hoc imza (izinler her güncellemede sıfırlanır)."
fi
# Derleme kopyaları uygulama listelerinde (⌘Tab, Spotlight, Launchpad) görünmesin; sadece /Applications kayıtlı kalsın.
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
touch "$BUILD_DIR/.metadata_never_index"
for app in "$BUILD_DIR"/Build/Products/*/DisplayTuner.app; do "$LSR" -u "$app" 2>/dev/null || true; done
"$LSR" -f /Applications/DisplayTuner.app
# Finder eklentisini sisteme tanıt (açıp kapamak uygulamadaki Finder sayfasından).
pluginkit -a /Applications/DisplayTuner.app/Contents/PlugIns/DisplayTunerFinder.appex 2>/dev/null || true

open /Applications/DisplayTuner.app
echo "Kuruldu: /Applications/DisplayTuner.app"
