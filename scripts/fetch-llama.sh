#!/bin/bash
# Downloads the official llama.cpp macOS arm64 release into a cache outside the repository.
set -euo pipefail

TAG=b13368
SHA256=615d610946ca893197d29d6fe4fced29db4a65aafc06c6883617902cdf8b066c
CACHE="$HOME/Library/Caches/incipit-build/llama-$TAG"
ARCHIVE="$CACHE/dl/llama.tar.gz"

mkdir -p "$CACHE/dl" "$CACHE/x"
if [ ! -f "$ARCHIVE" ]; then
  curl -fL --retry 3 -o "$ARCHIVE.part" \
    "https://github.com/ggml-org/llama.cpp/releases/download/$TAG/llama-$TAG-bin-macos-arm64.tar.gz"
  mv "$ARCHIVE.part" "$ARCHIVE"
fi
echo "$SHA256  $ARCHIVE" | shasum -a 256 -c - >/dev/null
if [ ! -x "$CACHE/x/llama-$TAG/llama-server" ]; then
  tar -xzf "$ARCHIVE" -C "$CACHE/x"
fi
