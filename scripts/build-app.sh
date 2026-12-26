#!/bin/bash
# Собирает dist/CleMac.app
source "$(dirname "$0")/common.sh"
OUT="$BUILD/release"
APP="$BUILD/CleMac.app" # готовую копию подменяем целиком, чтобы не сломать запущенную
build_core "$OUT" -O
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
swiftc "${FLAGS[@]}" -O -parse-as-library -module-name CleMac -I "$OUT" -L "$OUT" -lCleMacCore \
  -o "$APP/Contents/MacOS/CleMac" Sources/CleMac/*.swift
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>ru.ypklementev.CleMac</string>
  <key>CFBundleName</key><string>CleMac</string>
  <key>CFBundleExecutable</key><string>CleMac</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>ru</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP"
mkdir -p dist
rm -rf dist/CleMac.app
mv "$APP" dist/CleMac.app
echo "Готово: $PWD/dist/CleMac.app"
