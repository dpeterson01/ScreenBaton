#!/bin/bash
set -euo pipefail
mkdir -p .build/sparkle
archive=.build/Sparkle-2.11.1.tar.xz
if [[ ! -f "$archive" ]]; then
    curl -fL --retry 2 -o "$archive.part" https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz
    mv "$archive.part" "$archive"
fi
echo "d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98  $archive" | shasum -a 256 -c -
tar -xf "$archive" -C .build/sparkle
