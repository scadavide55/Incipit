#!/bin/bash
# Copies llama-server and the libraries it links into the app bundle and ad-hoc signs them.
set -euo pipefail

"$SRCROOT/scripts/fetch-llama.sh"

TAG=b13368
SOURCE="$HOME/Library/Caches/incipit-build/llama-$TAG/x/llama-$TAG"
DEST="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers/llama"

rm -rf "$DEST"
mkdir -p "$DEST"
cp "$SOURCE/llama-server" "$DEST/"
for lib in libllama-server-impl.dylib libllama-common.1.dylib libmtmd.1.dylib libllama.1.dylib \
           libggml.1.dylib libggml-cpu.1.dylib libggml-blas.1.dylib libggml-metal.1.dylib \
           libggml-rpc.1.dylib libggml-base.1.dylib; do
  cp -L "$SOURCE/$lib" "$DEST/$lib"
done
# The license travels with the binaries it covers.
mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
cp "$SOURCE/LICENSE" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/llama.cpp-LICENSE.txt"

for file in "$DEST"/*.dylib "$DEST/llama-server"; do
  codesign --force --sign - --timestamp=none "$file"
done
