#!/bin/bash
# Installs one exact version of XcodeGen and checks the file before it runs. To update it,
# change the version and the checksum (shasum -a 256 xcodegen.zip) together.
set -euo pipefail
version=2.49.1
checksum=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
folder="$RUNNER_TEMP/xcodegen-$version"
mkdir -p "$folder"
curl -fsSL --retry 3 -o "$folder/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
echo "$checksum  $folder/xcodegen.zip" | shasum -a 256 -c -
unzip -q -o "$folder/xcodegen.zip" -d "$folder"
echo "$folder/xcodegen/bin" >> "$GITHUB_PATH"
"$folder/xcodegen/bin/xcodegen" --version
