#!/bin/bash
# Mengunduh ONNX Runtime (MIT, Microsoft) untuk macOS arm64 ke third_party/onnxruntime
set -euo pipefail
cd "$(dirname "$0")/.."
VER="${ORT_VERSION:-1.22.0}"
PLAT="${1:-osx-arm64}"
DEST="third_party/onnxruntime"
if [ -f "$DEST/VERSION-$PLAT-$VER" ]; then exit 0; fi
rm -rf "$DEST" third_party/ort.tgz
mkdir -p third_party
curl -fsSL -o third_party/ort.tgz "https://github.com/microsoft/onnxruntime/releases/download/v${VER}/onnxruntime-${PLAT}-${VER}.tgz"
tar -xzf third_party/ort.tgz -C third_party
mv "third_party/onnxruntime-${PLAT}-${VER}" "$DEST"
rm third_party/ort.tgz
touch "$DEST/VERSION-$PLAT-$VER"
echo "ONNX Runtime $VER ($PLAT) siap di $DEST"
