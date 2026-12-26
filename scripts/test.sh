#!/bin/bash
source "$(dirname "$0")/common.sh"
OUT="$BUILD/test"
DEV="$(xcode-select -p)/Library/Developer"
build_core "$OUT" -Onone -enable-testing
cat > "$OUT/main.swift" <<'S'
import Testing
await Testing.__swiftPMEntryPoint() as Never
S
swiftc "${FLAGS[@]}" -module-name CleMacCoreTests -Xfrontend -disable-cross-import-overlays -I "$OUT" -L "$OUT" -lCleMacCore \
  -F "$DEV/Frameworks" -plugin-path "$(xcode-select -p)/usr/lib/swift/host/plugins/testing" \
  -Xlinker -rpath -Xlinker "$DEV/Frameworks" -Xlinker -rpath -Xlinker "$DEV/usr/lib" \
  -o "$OUT/tests" "$OUT/main.swift" Tests/CleMacCoreTests/*.swift
"$OUT/tests"
