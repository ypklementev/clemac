# Общие настройки сборки. Собираем напрямую swiftc: полный Xcode не нужен.
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD="$PWD/.build"
mkdir -p "$BUILD"
FLAGS=(-swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-cache-path "$BUILD/modules")

# После обновления Command Line Tools мог остаться старый module.modulemap, который
# конфликтует с bridging.modulemap. Прячем его от компилятора, не меняя систему.
STALE="$(xcode-select -p)/usr/include/swift/module.modulemap"
if [[ -f "$STALE" && -f "$(dirname "$STALE")/bridging.modulemap" ]]; then
  : > "$BUILD/empty.modulemap"
  cat > "$BUILD/overlay.yaml" <<Y
{"version":0,"case-sensitive":"false","roots":[{"type":"file","name":"$STALE","external-contents":"$BUILD/empty.modulemap"}]}
Y
  FLAGS+=(-vfsoverlay "$BUILD/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$BUILD/overlay.yaml")
fi

build_core() { # каталог, доп. флаги
  local out="$1"; shift
  mkdir -p "$out"
  swiftc "${FLAGS[@]}" "$@" -parse-as-library -module-name CleMacCore \
    -emit-module -emit-module-path "$out/CleMacCore.swiftmodule" \
    -emit-library -static -o "$out/libCleMacCore.a" Sources/CleMacCore/*.swift
}
