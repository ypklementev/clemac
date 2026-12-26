#!/bin/bash
source "$(dirname "$0")/common.sh"
swiftc "${FLAGS[@]}" -o "$BUILD/make-icon" scripts/make-icon.swift
"$BUILD/make-icon" "$BUILD/AppIcon.iconset"
mkdir -p Resources
iconutil -c icns "$BUILD/AppIcon.iconset" -o Resources/AppIcon.icns
cp "$BUILD/AppIcon.iconset/icon_256x256.png" Resources/icon.png
