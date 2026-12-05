#!/bin/sh
# Fetches the PrismML llama.cpp iOS XCFramework into Packages/LlamaKit/llama.xcframework.
# Idempotent: skips when the framework already has an iOS slice.
set -e
cd "$(dirname "$0")/.."
DEST="Packages/LlamaKit/llama.xcframework"
if [ -d "$DEST/ios-arm64" ] && [ -d "$DEST/ios-arm64_x86_64-simulator" ]; then
  echo "llama.xcframework already present"
  exit 0
fi
rm -rf "$DEST" Packages/LlamaKit/.download
mkdir -p Packages/LlamaKit/.download
curl -sL -o Packages/LlamaKit/.download/llama.zip \
  https://github.com/PrismML-Eng/llama.cpp/releases/download/prism-b12303-ba8becb/llama-prism-b12303-ba8becb-xcframework.zip
cd Packages/LlamaKit/.download
unzip -q llama.zip
cd ..
BUILD_DIR=$(find .download -type d -name "llama.xcframework" | head -1)
mv "$BUILD_DIR" llama.xcframework
rm -rf .download
ls llama.xcframework
echo "ok"
