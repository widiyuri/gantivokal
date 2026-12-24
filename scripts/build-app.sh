#!/bin/bash
# Build "Ganti Vokal.app" (Apple silicon). Ditandatangani ad-hoc, tanpa akun Apple Developer berbayar.
# Model ONNX dibuat oleh model/export_onnx.py (lihat workflow); lokasinya lewat GV_MODEL.
set -euo pipefail
cd "$(dirname "$0")/.."

MODEL="${GV_MODEL:-model-out/htdemucs_vocals.onnx}"
[ -f "$MODEL" ] || { echo "Model tidak ditemukan: $MODEL"; exit 1; }
./scripts/fetch-onnxruntime.sh osx-arm64
./scripts/fetch-lame.sh

echo "==> Compile (release, arm64)"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/GantiVokal"

APP="build/Ganti Vokal.app"
echo "==> Menyusun $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/GantiVokal"
cp Info.plist "$APP/Contents/Info.plist"
iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cp "$MODEL" "$APP/Contents/Resources/htdemucs_vocals.onnx"
cp THIRD_PARTY_NOTICES.txt "$APP/Contents/Resources/"
cp third_party/lame/LAME-COPYING.txt "$APP/Contents/Resources/"
DYLIB="$(ls third_party/onnxruntime/lib/libonnxruntime.*.dylib | head -1)"
cp "$DYLIB" "$APP/Contents/Frameworks/"
cp third_party/lame/lib/libmp3lame.0.dylib "$APP/Contents/Frameworks/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
otool -L "$APP/Contents/MacOS/GantiVokal" | grep -iE 'onnx|lame'

echo "==> Tanda tangan ad-hoc"
codesign --force --sign - "$APP/Contents/Frameworks/"*.dylib
codesign --force --sign - --identifier com.uwais.gantivokal "$APP"
codesign --verify --verbose "$APP"
du -sh "$APP"
echo "Selesai: $(pwd)/$APP"
