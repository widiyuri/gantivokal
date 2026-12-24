#!/bin/bash
# Membangun LAME 3.100 (LGPL) sebagai pustaka dinamis untuk macOS 13+ (arm64) ke third_party/lame
set -euo pipefail
cd "$(dirname "$0")/.."
DEST="$PWD/third_party/lame"
if [ -f "$DEST/lib/libmp3lame.0.dylib" ]; then exit 0; fi
rm -rf third_party/lame-src && mkdir -p third_party/lame-src
curl -fsSL -o third_party/lame.tgz https://deb.debian.org/debian/pool/main/l/lame/lame_3.100.orig.tar.gz
shasum -a 256 third_party/lame.tgz
tar -xzf third_party/lame.tgz -C third_party/lame-src --strip-components 1
cd third_party/lame-src
# lame_init_old ada di daftar ekspor tapi tidak didefinisikan (masalah dikenal di macOS)
sed -i '' '/lame_init_old/d' include/libmp3lame.sym
export MACOSX_DEPLOYMENT_TARGET=13.0
./configure --prefix="$DEST" --enable-shared --disable-static --disable-frontend --disable-decoder \
  --disable-dependency-tracking CFLAGS="-O2 -arch arm64 -mmacosx-version-min=13.0" LDFLAGS="-arch arm64 -mmacosx-version-min=13.0" >/dev/null
make -j3 >/dev/null
make install >/dev/null
cp COPYING "$DEST/LAME-COPYING.txt"
install_name_tool -id @rpath/libmp3lame.0.dylib "$DEST/lib/libmp3lame.0.dylib"
otool -L "$DEST/lib/libmp3lame.0.dylib" | head -3
echo "LAME siap di $DEST"
